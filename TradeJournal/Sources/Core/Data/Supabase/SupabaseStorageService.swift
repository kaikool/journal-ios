import Foundation

// MARK: - Supabase Attachments & Storage Service
extension SupabaseService {
    
    public func fetchAttachments() async throws -> [Attachment] {
        guard isConfigured else { return [] }
        let records = try await fetchPaginated(SupabaseAttachmentRecord.self, baseEndpoint: "attachments", order: "id.asc")
        return records.map { $0.toAttachment() }
    }
    
    public func upsertAttachments(_ items: [Attachment]) async throws {
        guard isConfigured, !items.isEmpty else { return }
        let dtos = items.map { SupabaseAttachmentRecord(attachment: $0) }
        try await upsertBatches(endpoint: "attachments", items: dtos)
    }

    public func deleteAttachmentRecord(id: String) async throws {
        guard isConfigured else { return }
        try await deleteRows(endpoint: "attachments?\(eqFilter("id", id))")
    }

    /// Builds an HTTPS Storage object URL with a percent-encoded object path.
    private func storageObjectURL(storagePath: String) throws -> URL {
        guard let baseUrl = SupabaseService.normalizeAndValidateHTTPSURL(supabaseUrl),
              let encodedPath = PostgrestEncoding.encodeStoragePath(storagePath),
              let url = URL(string: "\(baseUrl)/storage/v1/object/journal-attachments/\(encodedPath)"),
              url.scheme?.lowercased() == "https" else {
            throw SupabaseError.invalidUrl
        }
        return url
    }
    
    public func uploadAttachmentFile(storagePath: String, data: Data, mime: String) async throws {
        guard isConfigured else { return }
        guard hasAuthenticatedSession else {
            throw SupabaseError.unauthorized(message: "Sign in to Supabase before uploading attachments.")
        }
        let url = try storageObjectURL(storagePath: storagePath)
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue(mime, forHTTPHeaderField: "Content-Type")
        request.setValue("true", forHTTPHeaderField: "x-upsert")
        request.setValue(supabaseAnonKey, forHTTPHeaderField: "apikey")
        request.httpBody = data
        // performRequest refreshes the session and attaches only the user access token as Bearer.
        let (respData, response) = try await performRequest(request)
        try validateResponse(response, data: respData, endpoint: "storage/upload")
    }
    
    public func deleteAttachmentFile(storagePath: String) async throws {
        guard isConfigured else { return }
        guard hasAuthenticatedSession else {
            throw SupabaseError.unauthorized(message: "Sign in to Supabase before deleting attachments.")
        }
        let url = try storageObjectURL(storagePath: storagePath)
        var request = URLRequest(url: url)
        request.httpMethod = "DELETE"
        request.setValue(supabaseAnonKey, forHTTPHeaderField: "apikey")
        // performRequest refreshes the session and attaches only the user access token as Bearer.
        let (respData, response) = try await performRequest(request)
        if (response as? HTTPURLResponse)?.statusCode == 404 { return }
        try validateResponse(response, data: respData, endpoint: "storage/delete")
    }
}
