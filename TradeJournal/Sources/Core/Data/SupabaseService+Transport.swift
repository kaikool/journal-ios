import Foundation

// MARK: - Supabase PostgREST Transport, Filtering & Batch Upsert

extension SupabaseService {
    // MARK: - PostgREST Filter & Delete Helpers

    /// Builds a percent-encoded `column=eq.value` filter.
    internal func eqFilter(_ column: String, _ value: String) -> String {
        "\(column)=eq.\(PostgrestEncoding.filterValue(value))"
    }

    /// Builds a percent-encoded `column=in.(...)` filter with correctly escaped/encoded quoted values.
    internal func inFilter(_ column: String, _ values: [String]) -> String {
        "\(column)=in.(\(PostgrestEncoding.inListValues(values)))"
    }

    /// Executes a validated DELETE request; errors are propagated to the caller.
    internal func deleteRows(endpoint: String) async throws {
        let request = try makeRequest(endpoint: endpoint, method: "DELETE")
        let (data, response) = try await performRequest(request)
        try validateResponse(response, data: data, endpoint: endpoint)
    }

    /// Deletes optional audit payload rows, tolerating only missing-table or RLS restrictions.
    internal func deleteOptionalAuditRows(endpoint: String) async throws {
        do {
            try await deleteRows(endpoint: endpoint)
        } catch let error as SupabaseError {
            switch error {
            case .tableNotFound, .rlsBlocked:
                AppLogger.warning("Supabase: Skipping optional prop_audit cleanup: \(error.localizedDescription)")
            default:
                throw error
            }
        }
    }
    
    /// Validates HTTP status and parses PostgREST error messages
    internal func validateResponse(_ response: URLResponse, data: Data, endpoint: String) throws {
        guard let http = response as? HTTPURLResponse else {
            throw SupabaseError.networkError("No HTTP response received from Supabase.")
        }
        
        if (200...299).contains(http.statusCode) {
            return
        }
        
        let tableName = endpoint.components(separatedBy: "?").first ?? endpoint
        let errPayload = try? JSONDecoder().decode(PostgrestErrorPayload.self, from: data)
        let msg = errPayload?.message ?? (String(data: data, encoding: .utf8) ?? "HTTP \(http.statusCode)")
        let code = errPayload?.code
        let hint = errPayload?.hint
        
        if http.statusCode == 404 || code == "42P01" || msg.contains("does not exist") {
            throw SupabaseError.tableNotFound(table: tableName, message: msg)
        } else if http.statusCode == 401 || code == "PGRST301" {
            throw SupabaseError.unauthorized(message: msg)
        } else if http.statusCode == 403 || msg.contains("row-level security") {
            throw SupabaseError.rlsBlocked(table: tableName, message: msg)
        } else {
            throw SupabaseError.postgrestError(statusCode: http.statusCode, code: code, message: msg, hint: hint)
        }
    }
    
    internal var jsonDecoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .useDefaultKeys
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            if let dateStr = try? container.decode(String.self) {
                if let d = FlexibleDateParser.parse(dateStr) {
                    return d
                }
                throw DecodingError.dataCorruptedError(in: container, debugDescription: "Invalid date string: \(dateStr)")
            }
            if let timestamp = try? container.decode(Double.self) {
                if timestamp > 1_000_000_000_000 {
                    return Date(timeIntervalSince1970: timestamp / 1000.0)
                }
                return Date(timeIntervalSince1970: timestamp)
            }
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Unsupported date value")
        }
        return decoder
    }
    
    internal var jsonEncoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .useDefaultKeys
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }
    
    /// Resilient array decoding supporting both arrays and single JSON objects.
    /// Throws when the payload is not valid JSON for `T` so sync never mistakes a corrupt response for an empty table.
    public func decodeArray<T: Decodable>(_ type: T.Type, from data: Data) throws -> [T] {
        if data.isEmpty { return [] }
        if let str = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
           str == "null" || str == "[]" || str.isEmpty {
            return []
        }
        
        // Try standard array decoding
        if let decoded = try? jsonDecoder.decode([T].self, from: data) {
            return decoded
        }
        
        // Try single object decoding wrapped into array
        if let singleItem = try? jsonDecoder.decode(T.self, from: data) {
            return [singleItem]
        }
        
        // Fallback to row-by-row parsing so one bad row reports a precise decoding error
        guard let jsonArray = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            throw SupabaseError.decodingError("Expected a JSON array for \(T.self), received: \(String(data: data, encoding: .utf8)?.prefix(200) ?? "<binary>")")
        }
        
        var results: [T] = []
        results.reserveCapacity(jsonArray.count)
        for itemDict in jsonArray {
            do {
                let itemData = try JSONSerialization.data(withJSONObject: itemDict)
                let item = try jsonDecoder.decode(T.self, from: itemData)
                results.append(item)
            } catch {
                throw SupabaseError.decodingError("Invalid row of \(T.self): \(error.localizedDescription)")
            }
        }
        return results
    }
    
    /// Fetches every row of a PostgREST collection using limit/offset pagination with a stable order.
    /// Continues until an empty page so server-side `max_rows` smaller than `batchSize` does not truncate data.
    internal func fetchPaginated<T: Decodable>(
        _ type: T.Type,
        baseEndpoint: String,
        order: String,
        batchSize: Int = 1000,
        maxPages: Int = 2_000
    ) async throws -> [T] {
        guard isConfigured else { return [] }
        let safeBatchSize = max(1, batchSize)
        let safeMaxPages = max(1, maxPages)
        var results: [T] = []
        var offset = 0
        var page = 0
        while page < safeMaxPages {
            let separator = baseEndpoint.contains("?") ? "&" : "?"
            let endpoint = "\(baseEndpoint)\(separator)select=*&limit=\(safeBatchSize)&offset=\(offset)&order=\(order)"
            let request = try makeRequest(endpoint: endpoint)
            let (data, response) = try await performRequest(request)
            try validateResponse(response, data: data, endpoint: endpoint)
            let records = try decodeArray(type, from: data)
            if records.isEmpty { break }
            results.append(contentsOf: records)
            offset += records.count
            page += 1
        }
        if page >= safeMaxPages {
            AppLogger.warning("Supabase: fetchPaginated reached max-page guard (\(safeMaxPages)) for '\(baseEndpoint)'; results may be truncated.")
        }
        return results
    }

    // MARK: - PostgREST Batching & Dynamic Schema Resilience
    
    internal func extractMissingColumn(from message: String) -> String? {
        // e.g. "Could not find the 'swap' column of 'trades' in the schema cache"
        let pattern = #"Could not find the '([^']+)' column"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: message, range: NSRange(message.startIndex..., in: message)),
              let range = Range(match.range(at: 1), in: message) else {
            return nil
        }
        return String(message[range])
    }
    
    /// Normalizes a JSON dictionary array so that every object has the exact same set of keys (with NSNull for nil values)
    internal func normalizeJsonArrayForPostgrest(_ jsonArray: [[String: Any]]) throws -> Data {
        guard !jsonArray.isEmpty else { return Data("[]".utf8) }
        
        var allKeys = Set<String>()
        for dict in jsonArray {
            for key in dict.keys {
                allKeys.insert(key)
            }
        }
        
        var normalizedArray: [[String: Any]] = []
        normalizedArray.reserveCapacity(jsonArray.count)
        for var dict in jsonArray {
            for key in allKeys {
                if dict[key] == nil {
                    dict[key] = NSNull()
                }
            }
            normalizedArray.append(dict)
        }
        
        return try JSONSerialization.data(withJSONObject: normalizedArray, options: [])
    }
    
    /// Encodes and normalizes a batch of records for PostgREST bulk upsert
    internal func encodeNormalizedBatch<T: Encodable>(_ items: [T]) throws -> Data {
        let rawData = try jsonEncoder.encode(items)
        guard let jsonArray = try JSONSerialization.jsonObject(with: rawData, options: []) as? [[String: Any]],
              !jsonArray.isEmpty else {
            return rawData
        }
        return try normalizeJsonArrayForPostgrest(jsonArray)
    }
    
    /// Executes bulk upsert in chunks of 200 items, with automatic schema-resilient column stripping
    /// when remote Supabase database is missing new schema columns (e.g. 'swap').
    internal func upsertBatches<T: Encodable>(endpoint: String, items: [T], batchSize: Int = 200) async throws {
        guard isConfigured, !items.isEmpty else { return }
        
        let endpointName = endpoint.components(separatedBy: "?").first ?? endpoint
        let chunks = stride(from: 0, to: items.count, by: batchSize).map {
            Array(items[$0..<min($0 + batchSize, items.count)])
        }
        
        for chunk in chunks {
            let rawData = try jsonEncoder.encode(chunk)
            guard var jsonArray = try JSONSerialization.jsonObject(with: rawData, options: []) as? [[String: Any]] else {
                continue
            }
            
            // 1. Strip known missing columns for this endpoint from previous schema cache misses
            if let knownMissing = withStateLock({ missingColumnsByEndpoint[endpointName] }) {
                for i in jsonArray.indices {
                    for col in knownMissing {
                        jsonArray[i].removeValue(forKey: col)
                    }
                }
            }

            // Stamp explicit tenant ownership so RLS WITH CHECK and composite-key upserts do not rely on defaults.
            if let ownerId = authenticatedUserId {
                for i in jsonArray.indices where jsonArray[i]["user_id"] == nil {
                    jsonArray[i]["user_id"] = ownerId
                }
            }
            
            // 2. Post batch with dynamic fallback retry on column schema cache miss
            var retryCount = 0
            var lastError: Error?
            var batchCompleted = false
            while retryCount < 5 {
                let body = try normalizeJsonArrayForPostgrest(jsonArray)
                let request = try makeRequest(endpoint: endpoint, method: "POST", body: body, preferMerge: true)
                let (data, response) = try await performRequest(request)
                
                do {
                    try validateResponse(response, data: data, endpoint: endpoint)
                    batchCompleted = true
                    break // Successfully synced batch
                } catch {
                    lastError = error
                    let errMsg = error.localizedDescription
                    if let missingCol = extractMissingColumn(from: errMsg), retryCount < 5 {
                        AppLogger.warning("Supabase: Remote table '\(endpointName)' is missing column '\(missingCol)'. Stripping from payload and retrying...")
                        withStateLock {
                            if missingColumnsByEndpoint[endpointName] == nil {
                                missingColumnsByEndpoint[endpointName] = Set<String>()
                            }
                            missingColumnsByEndpoint[endpointName]?.insert(missingCol)
                        }
                        for i in jsonArray.indices {
                            jsonArray[i].removeValue(forKey: missingCol)
                        }
                        retryCount += 1
                        continue
                    } else if endpointName == "prop_audit" && (errMsg.contains("row-level security") || errMsg.contains("RLS") || errMsg.contains("403")) {
                        // Tolerate remote prop_audit RLS restriction without aborting the sync
                        AppLogger.warning("Supabase: prop_audit skipped due to remote RLS policy: \(errMsg)")
                        batchCompleted = true
                        break
                    } else {
                        throw error
                    }
                }
            }
            if !batchCompleted, let lastError {
                throw lastError
            }
        }
    }
}
