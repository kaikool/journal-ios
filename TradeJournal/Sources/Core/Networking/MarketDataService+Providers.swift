import Foundation

// MARK: - MarketDataService OANDA v20 & Binance Provider Implementations
extension MarketDataService {
    
    // MARK: - 0. Effective OANDA Credentials
    internal func effectiveOandaCredentials(config: MarketConnectionConfig) -> (apiKey: String, accountId: String)? {
        func clean(_ value: String?) -> String {
            (value ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let apiKeyCandidates = [
            clean(config.oandaApiKey),
            clean(KeychainManager.get(forKey: "oanda_api_key")),
            clean(AppSecretsLoader.loadSecret(named: "OANDA_API_KEY"))
        ]
        guard let apiKey = apiKeyCandidates.first(where: { !$0.isEmpty }) else { return nil }
        let accountCandidates = [
            clean(config.oandaAccountId),
            clean(AppSettingsStore.shared.oandaAccountId),
            clean(AppSecretsLoader.loadSecret(named: "OANDA_ACCOUNT_ID"))
        ]
        let accountId = accountCandidates.first(where: { !$0.isEmpty }) ?? ""
        return (apiKey, accountId)
    }

    // MARK: - 1. Symbol Normalization (Ported 1:1 from `market-normalize.ts`)
    public func normalizeMarketSymbol(symbol: String, provider: String) -> String {
        guard !symbol.isEmpty else { return "" }
        var clean = symbol.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        
        clean = clean.replacingOccurrences(of: "^#", with: "", options: .regularExpression)
        let canonical = AssetContractEngine.canonicalSymbol(clean)
        if !canonical.isEmpty {
            clean = canonical
        }
        clean = clean.replacingOccurrences(
            of: "(\\.[a-z0-9]+|\\+|#|_sb|_i|_pro|-m)$",
            with: "",
            options: [.regularExpression, .caseInsensitive]
        )
        
        if provider == "oanda" {
            if clean.contains("_") { return clean }
            
            let aliases: [String: String] = [
                "GOLD": "XAU_USD",
                "SILVER": "XAG_USD",
                "OIL": "WTICO_USD",
                "WTI": "WTICO_USD",
                "USOIL": "WTICO_USD",
                "BRENT": "BCO_USD",
                "UKOIL": "BCO_USD",
                "US30": "US30_USD",
                "DJ30": "US30_USD",
                "DJI": "US30_USD",
                "NAS100": "NAS100_USD",
                "USTEC": "NAS100_USD",
                "NDX": "NAS100_USD",
                "SPX500": "SPX500_USD",
                "US500": "SPX500_USD",
                "SP500": "SPX500_USD",
                "GER30": "DE30_EUR",
                "GER40": "DE30_EUR",
                "DAX": "DE30_EUR"
            ]
            if let alias = aliases[clean] { return alias }
            
            clean = clean.replacingOccurrences(of: "[/\\-\\.]", with: "", options: .regularExpression)
            
            if clean.count == 6 {
                let base = String(clean.prefix(3))
                let quote = String(clean.suffix(3))
                return "\(base)_\(quote)"
            }
            
            if clean.hasSuffix("USD") && clean.count > 3 {
                let base = String(clean.dropLast(3))
                return "\(base)_USD"
            }
            return clean
        }
        
        if provider == "binance" {
            clean = clean.replacingOccurrences(of: "[/\\-_\\.]", with: "", options: .regularExpression)
            
            if clean.hasPrefix("XBT") {
                clean = "BTC" + clean.dropFirst(3)
            }
            
            let singleCrypto = ["BTC", "ETH", "SOL", "BNB", "XRP", "ADA", "DOGE", "AVAX", "LINK", "DOT", "NEAR", "LTC"]
            if singleCrypto.contains(clean) {
                return "\(clean)USDT"
            }
            
            if clean.hasSuffix("USD") && !clean.hasSuffix("USDT") {
                let base = String(clean.dropLast(3))
                return "\(base)USDT"
            }
            
            return clean
        }
        
        return clean
    }
    
    public func detectProviderForSymbol(symbol: String, assetClass: String? = nil) -> String {
        let clean = symbol.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        let cryptoTokens = ["BTC", "ETH", "SOL", "BNB", "XRP", "ADA", "DOGE", "AVAX", "LINK", "DOT", "NEAR", "LTC", "USDT", "XBT"]
        
        if let asset = assetClass?.lowercased(), asset.contains("crypto") {
            return "binance"
        }
        
        for token in cryptoTokens {
            if clean.contains(token) {
                return "binance"
            }
        }
        
        return "oanda"
    }
    
    // MARK: - 2. Binance Public Spot Candlesticks (No API Key Required)
    private func binanceIntervalMilliseconds(_ interval: String) -> Int64? {
        let trimmed = interval.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let unit = trimmed.last, let amount = Int64(trimmed.dropLast()), amount > 0 else {
            return nil
        }
        switch unit {
        case "s": return amount * 1_000
        case "m": return amount * 60_000
        case "h": return amount * 3_600_000
        case "d": return amount * 86_400_000
        case "w": return amount * 7 * 86_400_000
        case "M": return amount * 30 * 86_400_000
        default: return nil
        }
    }

    private func fetchBinancePage(
        normalizedSymbol: String,
        interval: String,
        startTimeMs: Int64?,
        endTimeMs: Int64?,
        limit: Int
    ) async throws -> [MarketBar] {
        let pageLimit = min(max(limit, 1), 1000)
        var lastError: Error?

        for baseUrl in binanceBaseUrls {
            guard var components = URLComponents(string: "\(baseUrl)/api/v3/klines") else { continue }
            
            var queryItems: [URLQueryItem] = [
                URLQueryItem(name: "symbol", value: normalizedSymbol),
                URLQueryItem(name: "interval", value: interval),
                URLQueryItem(name: "limit", value: String(pageLimit))
            ]
            
            if let s = startTimeMs {
                queryItems.append(URLQueryItem(name: "startTime", value: String(s)))
            }
            if let e = endTimeMs {
                queryItems.append(URLQueryItem(name: "endTime", value: String(e)))
            }
            
            components.queryItems = queryItems
            guard let url = components.url else { continue }
            
            var request = URLRequest(url: url)
            request.httpMethod = "GET"
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            request.timeoutInterval = 8
            
            do {
                let (data, response) = try await session.data(for: request)
                guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
                    let status = (response as? HTTPURLResponse)?.statusCode ?? -1
                    lastError = NSError(domain: "BinanceAPI", code: status, userInfo: [NSLocalizedDescriptionKey: "Binance returned status \(status)"])
                    continue
                }
                
                guard let rawArray = try JSONSerialization.jsonObject(with: data) as? [[Any]] else {
                    lastError = NSError(domain: "BinanceAPI", code: -1, userInfo: [NSLocalizedDescriptionKey: "Invalid Binance klines response"])
                    continue
                }
                if rawArray.isEmpty { return [] }
                
                var bars: [MarketBar] = []
                for item in rawArray {
                    guard item.count >= 6,
                          let timeNum = item.first as? NSNumber else {
                        continue
                    }
                    
                    let openStr = (item[1] as? String) ?? "\(item[1])"
                    let highStr = (item[2] as? String) ?? "\(item[2])"
                    let lowStr = (item[3] as? String) ?? "\(item[3])"
                    let closeStr = (item[4] as? String) ?? "\(item[4])"
                    let volStr = (item[5] as? String) ?? "\(item[5])"
                    
                    guard let o = Decimal(string: openStr),
                          let h = Decimal(string: highStr),
                          let l = Decimal(string: lowStr),
                          let c = Decimal(string: closeStr) else {
                        continue
                    }
                    
                    let v = Decimal(string: volStr) ?? 0
                    bars.append(MarketBar(
                        timestamp: timeNum.int64Value,
                        open: o,
                        high: h,
                        low: l,
                        close: c,
                        volume: v
                    ))
                }
                
                return validateBars(bars)
            } catch {
                lastError = error
            }
        }
        
        if let err = lastError {
            throw err
        }
        return []
    }
    
    public func fetchBinanceBars(
        symbol: String,
        interval: String = "15m",
        startTimeMs: Int64? = nil,
        endTimeMs: Int64? = nil,
        limit: Int = 1000
    ) async throws -> [MarketBar] {
        let normalized = normalizeMarketSymbol(symbol: symbol, provider: "binance")

        // Single-request path: no explicit range and requested count fits Binance's 1000-bar cap.
        if startTimeMs == nil && limit <= 1000 {
            return try await fetchBinancePage(
                normalizedSymbol: normalized,
                interval: interval,
                startTimeMs: nil,
                endTimeMs: endTimeMs,
                limit: limit
            )
        }

        let intervalMs = binanceIntervalMilliseconds(interval)
        let maxPages = 40
        let maxBars = 40_000
        let isRecentDerivedRequest = (startTimeMs == nil && limit > 1000)

        var effectiveStart = startTimeMs
        let effectiveEnd: Int64?
        if isRecentDerivedRequest {
            let stepMs = intervalMs ?? 60_000
            let end = endTimeMs ?? Int64(Date().timeIntervalSince1970 * 1000)
            effectiveStart = end - (stepMs * Int64(limit + 10))
            effectiveEnd = end
        } else {
            effectiveEnd = endTimeMs
        }

        if let s = effectiveStart, let e = effectiveEnd, let stepMs = intervalMs, stepMs > 0, e > s {
            let maxSpan = stepMs * Int64(maxBars + 100)
            if e - s > maxSpan {
                effectiveStart = e - maxSpan
            }
        }

        var collected: [MarketBar] = []
        var cursorStart = effectiveStart
        var pages = 0

        while pages < maxPages && collected.count < maxBars {
            if Task.isCancelled { throw CancellationError() }
            if let e = effectiveEnd, let c = cursorStart, c > e { break }

            let page: [MarketBar]
            do {
                page = try await fetchBinancePage(
                    normalizedSymbol: normalized,
                    interval: interval,
                    startTimeMs: cursorStart,
                    endTimeMs: effectiveEnd,
                    limit: 1000
                )
            } catch {
                if collected.isEmpty { throw error }
                break
            }

            guard !page.isEmpty else { break }
            collected.append(contentsOf: page)
            pages += 1

            guard let lastTimestamp = page.last?.timestamp else { break }
            if page.count < 1000 { break }

            let nextCursor = lastTimestamp + 1
            if let e = effectiveEnd, nextCursor > e { break }
            if let c = cursorStart, nextCursor <= c { break }
            cursorStart = nextCursor
        }

        let valid = validateBars(collected)
        let capped = valid.count > maxBars ? Array(valid.suffix(maxBars)) : valid
        if isRecentDerivedRequest && capped.count > limit {
            return Array(capped.suffix(limit))
        }
        return capped
    }

    // MARK: - 3. OANDA v20 Midpoint Candlesticks
    public func fetchOandaBars(
        symbol: String,
        apiKey: String,
        accountId: String,
        environment: String,
        from: Date,
        to: Date,
        resolution: String = "15m"
    ) async throws -> [MarketBar] {
        let normalized = normalizeMarketSymbol(symbol: symbol, provider: "oanda")
        let base = environment.lowercased() == "live" ? "https://api-fxtrade.oanda.com" : "https://api-fxpractice.oanda.com"
        
        let granularityMap: [String: String] = [
            "1m": "M1", "5m": "M5", "15m": "M15", "30m": "M30", "1h": "H1", "4h": "H4", "1d": "D", "d1": "D"
        ]
        let granularity = granularityMap[resolution] ?? "M15"
        
        let granSeconds: Double = {
            switch resolution.lowercased() {
            case "1m": return 60
            case "5m": return 300
            case "15m": return 900
            case "30m": return 1800
            case "1h": return 3600
            case "4h": return 14400
            case "1d", "d1": return 86400
            default: return 900
            }
        }()
        
        // OANDA allows at most 5000 candles per request. Chunk the range into <=5000-bar pages
        // (4999-bar span + includeFirst yields at most 5000 inclusive candles) and cap total pages.
        let pageBarLimit = 5000.0
        let pageSpan = granSeconds * (pageBarLimit - 1.0)
        let maxPages = 20
        let maxCoveredSpan = pageSpan * Double(maxPages)

        let effectiveFrom: Date
        if to.timeIntervalSince(from) > maxCoveredSpan {
            effectiveFrom = to.addingTimeInterval(-maxCoveredSpan)
            AppLogger.warning("OANDA range for \(normalized) \(resolution) exceeds \(maxPages) pages; capped to the most recent \(Int(maxCoveredSpan / granSeconds)) bars.")
        } else {
            effectiveFrom = from
        }

        guard effectiveFrom < to else {
            let bars = try await fetchOandaBarsPage(
                normalized: normalized,
                base: base,
                apiKey: apiKey,
                from: effectiveFrom,
                to: to,
                granularity: granularity
            )
            return validateBars(bars)
        }

        var collected: [MarketBar] = []
        var cursor = effectiveFrom
        var pageIndex = 0
        while pageIndex < maxPages && cursor < to {
            if Task.isCancelled { throw CancellationError() }
            let chunkEnd = min(cursor.addingTimeInterval(pageSpan), to)
            let page = try await fetchOandaBarsPage(
                normalized: normalized,
                base: base,
                apiKey: apiKey,
                from: cursor,
                to: chunkEnd,
                granularity: granularity
            )
            collected.append(contentsOf: page)
            pageIndex += 1
            if chunkEnd >= to { break }
            cursor = chunkEnd
        }

        return validateBars(collected)
    }

    private func fetchOandaBarsPage(
        normalized: String,
        base: String,
        apiKey: String,
        from: Date,
        to: Date,
        granularity: String
    ) async throws -> [MarketBar] {
        let fromStr = Formatters.iso8601String(from: from)
        let toStr = Formatters.iso8601String(from: to)
        
        guard var components = URLComponents(string: "\(base)/v3/instruments/\(normalized)/candles") else {
            throw URLError(.badURL)
        }
        
        var queryItems: [URLQueryItem] = [
            URLQueryItem(name: "from", value: fromStr),
            URLQueryItem(name: "to", value: toStr),
            URLQueryItem(name: "granularity", value: granularity),
            URLQueryItem(name: "price", value: "M"),
            URLQueryItem(name: "smooth", value: "false"),
            URLQueryItem(name: "includeFirst", value: "true")
        ]
        
        if granularity == "D" {
            queryItems.append(URLQueryItem(name: "dailyAlignment", value: "17"))
            queryItems.append(URLQueryItem(name: "alignmentTimezone", value: "America/New_York"))
        }
        
        components.queryItems = queryItems
        guard let url = components.url else { throw URLError(.badURL) }
        
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("RFC3339", forHTTPHeaderField: "Accept-Datetime-Format")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("gzip, deflate", forHTTPHeaderField: "Accept-Encoding")
        request.timeoutInterval = 12
        
        var (data, response) = try await session.data(for: request)
        if let http = response as? HTTPURLResponse, http.statusCode == 429 {
            let retrySec = Double(http.value(forHTTPHeaderField: "Retry-After") ?? "") ?? 1.2
            try? await Task.sleep(nanoseconds: UInt64(retrySec * 1_000_000_000))
            (data, response) = try await session.data(for: request)
        }
        
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            let errorText = String(data: data, encoding: .utf8) ?? "OANDA error"
            throw NSError(domain: "OandaAPI", code: (response as? HTTPURLResponse)?.statusCode ?? -1, userInfo: [NSLocalizedDescriptionKey: errorText])
        }
        
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let candles = json["candles"] as? [[String: Any]] else {
            throw NSError(domain: "OandaAPI", code: -1, userInfo: [NSLocalizedDescriptionKey: "Invalid candles structure from OANDA"])
        }
        
        var bars: [MarketBar] = []
        for c in candles {
            guard let timeStr = c["time"] as? String,
                  let date = parseOandaDate(timeStr),
                  let mid = c["mid"] as? [String: Any],
                  let oStr = mid["o"] as? String,
                  let hStr = mid["h"] as? String,
                  let lStr = mid["l"] as? String,
                  let cStr = mid["c"] as? String,
                  let o = Decimal(string: oStr),
                  let h = Decimal(string: hStr),
                  let l = Decimal(string: lStr),
                  let close = Decimal(string: cStr) else {
                continue
            }
            
            let vol = (c["volume"] as? NSNumber)?.intValue ?? 0
            bars.append(MarketBar(
                timestamp: Int64(date.timeIntervalSince1970 * 1000),
                open: o,
                high: h,
                low: l,
                close: close,
                volume: Decimal(vol)
            ))
        }
        
        return bars
    }
    
    internal func parseOandaDate(_ str: String) -> Date? {
        if let d = Formatters.parseISO8601(str) { return d }
        if let dotIndex = str.firstIndex(of: ".") {
            let remaining = str[str.index(after: dotIndex)...]
            let endCharIndex = remaining.firstIndex(where: { $0 == "Z" || $0 == "+" || $0 == "-" }) ?? remaining.endIndex
            let prefix = str[...dotIndex]
            let frac = remaining[..<endCharIndex]
            let suffix = remaining[endCharIndex...]
            let clampedFrac = frac.prefix(3)
            let normalized = "\(prefix)\(clampedFrac)\(suffix)"
            if let d = Formatters.parseISO8601(normalized) { return d }
        }
        if let sec = Double(str) {
            return Date(timeIntervalSince1970: sec)
        }
        return nil
    }
    
    // MARK: - 3c. Diagnostic Connection Tests
    public func testOandaConnection(
        apiKey: String,
        accountId: String,
        environment: String
    ) async -> (success: Bool, message: String) {
        let cleanKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanAcc = accountId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanKey.isEmpty, !cleanAcc.isEmpty else {
            return (false, "Please enter both OANDA Access Token and v20 Account ID.")
        }
        
        let base = environment.lowercased() == "live" ? "https://api-fxtrade.oanda.com" : "https://api-fxpractice.oanda.com"
        let summaryUrlStr = "\(base)/v3/accounts/\(cleanAcc)/summary"
        guard let summaryUrl = URL(string: summaryUrlStr) else {
            return (false, "Invalid OANDA URL.")
        }
        
        var request = URLRequest(url: summaryUrl)
        request.httpMethod = "GET"
        request.setValue("Bearer \(cleanKey)", forHTTPHeaderField: "Authorization")
        request.setValue("RFC3339", forHTTPHeaderField: "Accept-Datetime-Format")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.timeoutInterval = 8
        
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                return (false, "No response received from OANDA server.")
            }
            if (200...299).contains(http.statusCode) {
                var currencyStr = ""
                if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                   let acc = json["account"] as? [String: Any],
                   let cur = acc["currency"] as? String {
                    currencyStr = " [\(cur)]"
                }
                return (true, "OANDA v20 connected! Account \(cleanAcc)\(currencyStr) (\(environment)) is verified.")
            } else if http.statusCode == 401 {
                return (false, "Error 401: Invalid or expired OANDA Access Token.")
            } else if http.statusCode == 404 {
                return (false, "Error 404: Account ID '\(cleanAcc)' not found in \(environment) environment.")
            } else {
                let errJson = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
                let errMsg = errJson?["errorMessage"] as? String ?? (String(data: data, encoding: .utf8) ?? "HTTP \(http.statusCode)")
                return (false, "OANDA returned error: \(errMsg)")
            }
        } catch {
            return (false, "OANDA connection error: \(error.localizedDescription)")
        }
    }
    
    public func testBinanceConnection() async -> (success: Bool, message: String) {
        do {
            let bars = try await fetchBinanceBars(symbol: "BTCUSDT", interval: "1m", limit: 1)
            if !bars.isEmpty {
                return (true, "Binance Public Spot API connected. Crypto candles ready.")
            } else {
                return (false, "Binance returned no candle data.")
            }
        } catch {
            return (false, "Binance connection error: \(error.localizedDescription)")
        }
    }
}
