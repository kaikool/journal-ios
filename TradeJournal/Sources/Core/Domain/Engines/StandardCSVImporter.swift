import Foundation

public struct ImportRowProblem: Identifiable, Equatable {
    public var id: String { "\(lineNumber)-\(reason)" }
    public let lineNumber: Int
    public let symbol: String
    public let reason: String
}

public struct ImportPreview: Equatable {
    public let totalRows: Int
    public let usableExecutions: [Execution]
    public let problems: [ImportRowProblem]
    public var duplicateCount: Int
    
    public var isValid: Bool {
        !usableExecutions.isEmpty
    }
}

/// Universal CSV trade importer supporting standard broker formats and column auto-mapping
public enum StandardCSVImporter {
    
    public enum DateOrder: String, Sendable, Equatable {
        case dayMonthYear
        case monthDayYear
        case yearMonthDay
        
        public static let dmy = DateOrder.dayMonthYear
        public static let mdy = DateOrder.monthDayYear
        public static let ymd = DateOrder.yearMonthDay
    }
    
    private static let isoFormatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
    
    /// Formats whose year comes first are unambiguous and tried before locale-dependent orders.
    private static let yearFirstDateFormats = [
        "yyyy-MM-dd'T'HH:mm:ss.SSSZ",
        "yyyy-MM-dd'T'HH:mm:ssZ",
        "yyyy-MM-dd HH:mm:ss",
        "yyyy-MM-dd HH:mm",
        "yyyy.MM.dd HH:mm:ss",
        "yyyy.MM.dd HH:mm",
        "yyyy/MM/dd HH:mm:ss",
        "yyyy/MM/dd HH:mm",
        "yyyy-MM-dd",
        "yyyy/MM/dd"
    ]
    
    private static let dayMonthDateFormats = [
        "dd.MM.yyyy HH:mm:ss",
        "dd.MM.yyyy HH:mm",
        "dd/MM/yyyy HH:mm:ss",
        "dd/MM/yyyy HH:mm",
        "dd-MM-yyyy HH:mm:ss",
        "dd-MM-yyyy HH:mm",
        "dd.MM.yyyy",
        "dd/MM/yyyy",
        "dd-MM-yyyy"
    ]
    
    private static let monthDayDateFormats = [
        "MM/dd/yyyy HH:mm:ss",
        "MM/dd/yyyy HH:mm",
        "MM.dd.yyyy HH:mm:ss",
        "MM.dd.yyyy HH:mm",
        "MM-dd-yyyy HH:mm:ss",
        "MM-dd-yyyy HH:mm",
        "MM/dd/yyyy",
        "MM.dd.yyyy",
        "MM-dd-yyyy"
    ]
    
    // MARK: - Column Aliases (ordered by priority: the first alias wins)
    
    private static let symbolAliases = ["symbol", "ticker", "instrument", "contract", "pair", "market", "product"]
    private static let sideAliases = ["side", "action", "type", "direction", "b/s", "buy/sell", "deal type", "order type"]
    private static let quantityAliases = ["quantity", "qty", "size", "volume", "lots", "shares", "contracts", "units", "amount"]
    private static let priceAliases = ["price", "fill price", "exec price", "execution price", "rate", "open price", "entry price"]
    private static let feeAliases = ["commission", "fee", "fees", "comm", "order fee", "brokerage"]
    private static let rebateAliases = ["rebate", "cashback", "commission rebate"]
    private static let swapAliases = ["swap", "interest", "financing", "overnight interest", "swap charge"]
    private static let ticketAliases = [
        "ticket", "ticket #", "ticket id", "order id", "order #", "order",
        "deal id", "deal #", "deal ticket", "deal", "position id", "position #",
        "position ticket", "position", "trade id", "trade #", "id"
    ]
    /// The open timestamp is preferred; a close timestamp is only used as a last resort.
    private static let dateAliases = [
        "open time", "open_time", "opentime", "entry time", "entrytime",
        "executed date", "executeddate", "execution date", "executiondate",
        "trade time", "tradetime", "deal time", "dealtime", "filled at", "filledat",
        "datetime", "timestamp", "executed_at", "executedat", "fill time", "filltime",
        "date", "time",
        "close time", "close_time", "closetime"
    ]
    private static let timeOnlyAliases = ["time_only", "time", "clock", "thời gian", "heure", "zeit", "time (utc)", "utc time", "time utc"]
    private static let reportedProfitAliases = ["profit", "s/l", "p/l", "pnl", "realized profit", "realised profit"]
    
    /// Multi-format date parser supporting ISO-8601, US, European, and standard timestamps.
    /// `dateOrder` chooses which ambiguous slash/dot order is attempted first; the other order is
    /// still used as a fallback when a component is out of range (e.g. 25/03 under month-first).
    private static func parseDateTime(
        _ string: String,
        timeZone: TimeZone = .current,
        dateOrder: DateOrder = .dayMonthYear
    ) -> Date? {
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        if let d = isoFormatter.date(from: trimmed) { return d }
        
        var formats = yearFirstDateFormats
        switch dateOrder {
        case .dayMonthYear:
            formats.append(contentsOf: dayMonthDateFormats)
            formats.append(contentsOf: monthDayDateFormats)
        case .monthDayYear:
            formats.append(contentsOf: monthDayDateFormats)
            formats.append(contentsOf: dayMonthDateFormats)
        case .yearMonthDay:
            formats.append(contentsOf: dayMonthDateFormats)
            formats.append(contentsOf: monthDayDateFormats)
        }
        
        let df = DateFormatter()
        df.timeZone = timeZone
        df.locale = Locale(identifier: "en_US_POSIX")
        
        for format in formats {
            df.dateFormat = format
            if let date = df.date(from: trimmed) {
                return date
            }
        }
        return nil
    }
    
    private static func applyDecimalExponent(_ normalized: String, exponent: Int) -> String? {
        guard exponent != 0 else {
            var value = normalized
            if value.hasPrefix(".") { value = "0" + value }
            if value.hasSuffix(".") { value = String(value.dropLast()) }
            return value
        }
        let parts = normalized.split(separator: ".", omittingEmptySubsequences: false)
        let integerPart = parts.first.map(String.init) ?? ""
        let fractionPart = parts.count > 1 ? String(parts[1]) : ""
        let digits = integerPart + fractionPart
        guard digits.contains(where: { $0.isNumber }) else { return nil }
        let decimalPosition = integerPart.count + exponent
        if decimalPosition <= 0 {
            let zeros = String(repeating: "0", count: -decimalPosition)
            return "0." + zeros + digits
        }
        if decimalPosition >= digits.count {
            let zeros = String(repeating: "0", count: decimalPosition - digits.count)
            return digits + zeros
        }
        let splitIndex = digits.index(digits.startIndex, offsetBy: decimalPosition)
        return String(digits[..<splitIndex]) + "." + String(digits[splitIndex...])
    }

    /// Parses localized numbers, currency symbols, signs, scientific notation, and accounting
    /// negative formats (e.g. ($100), $-3.50, 1e-5). Handles both `1,234.56` (US) and
    /// `1.234,56` / `1,5` (European) without turning `1,5` into `15`.
    /// When `decimalSeparator` (or a locale hint) is supplied, ambiguous single separators follow it.
    private static func parseDecimal(_ string: String, decimalSeparator: Character? = nil) -> Decimal? {
        var clean = string.trimmingCharacters(in: .whitespacesAndNewlines)
        clean = clean.replacingOccurrences(of: "\u{00A0}", with: "")
        clean = clean.replacingOccurrences(of: " ", with: "")
        guard !clean.isEmpty else { return nil }

        var negative = false
        if clean.hasPrefix("(") && clean.hasSuffix(")") {
            negative = true
            clean = String(clean.dropFirst().dropLast())
        }

        // Only characters before the numeric mantissa can carry the sign; a minus in the
        // scientific exponent (`1e-5`) must not make the whole value negative.
        guard let firstDigit = clean.firstIndex(where: { $0.isNumber }) else { return nil }
        let prefix = clean[..<firstDigit]
        if prefix.contains("-") {
            negative = true
        }

        var mantissa = ""
        if firstDigit > clean.startIndex {
            let leading = clean[clean.index(before: firstDigit)]
            if leading == "." || leading == "," {
                mantissa.append(leading)
            }
        }
        var index = firstDigit
        while index < clean.endIndex {
            let ch = clean[index]
            if ch.isNumber || ch == "." || ch == "," {
                mantissa.append(ch)
                index = clean.index(after: index)
            } else {
                break
            }
        }
        guard !mantissa.isEmpty else { return nil }

        var exponent = 0
        if index < clean.endIndex {
            let marker = clean[index]
            if marker == "e" || marker == "E" {
                var expIndex = clean.index(after: index)
                var expSign = 1
                if expIndex < clean.endIndex {
                    let signChar = clean[expIndex]
                    if signChar == "-" {
                        expSign = -1
                        expIndex = clean.index(after: expIndex)
                    } else if signChar == "+" {
                        expIndex = clean.index(after: expIndex)
                    }
                }
                var expDigits = ""
                while expIndex < clean.endIndex, clean[expIndex].isNumber {
                    expDigits.append(clean[expIndex])
                    expIndex = clean.index(after: expIndex)
                }
                if !expDigits.isEmpty {
                    guard let parsedExponent = Int(expDigits), parsedExponent <= 1000 else { return nil }
                    exponent = expSign * parsedExponent
                }
            }
        }

        let dotCount = mantissa.filter { $0 == "." }.count
        let commaCount = mantissa.filter { $0 == "," }.count
        var normalized = mantissa

        if dotCount > 0 && commaCount > 0 {
            // Both separators present: the last one is the decimal separator.
            let lastDot = mantissa.lastIndex(of: ".")!
            let lastComma = mantissa.lastIndex(of: ",")!
            if lastComma > lastDot {
                // 1.234,56 -> 1234.56
                normalized = mantissa.replacingOccurrences(of: ".", with: "").replacingOccurrences(of: ",", with: ".")
            } else {
                // 1,234.56 -> 1234.56
                normalized = mantissa.replacingOccurrences(of: ",", with: "")
            }
        } else if commaCount == 1 && dotCount == 0 {
            let parts = mantissa.split(separator: ",", omittingEmptySubsequences: false)
            let integerPart = parts.first.map(String.init) ?? ""
            let fractionPart = parts.count > 1 ? String(parts[1]) : ""
            if decimalSeparator == "," {
                // A comma-decimal locale treats 1,234 as 1.234, even with three decimals.
                normalized = mantissa.replacingOccurrences(of: ",", with: ".")
            } else if fractionPart.count == 3 && !integerPart.isEmpty && integerPart != "0" {
                // No hint (or dot locale): 1,234 is conventionally a thousands group.
                normalized = mantissa.replacingOccurrences(of: ",", with: "")
            } else {
                normalized = mantissa.replacingOccurrences(of: ",", with: ".")
            }
        } else if commaCount > 1 {
            normalized = mantissa.replacingOccurrences(of: ",", with: "")
        } else if dotCount == 1 && commaCount == 0 {
            if decimalSeparator == "," {
                let parts = mantissa.split(separator: ".", omittingEmptySubsequences: false)
                let integerPart = parts.first.map(String.init) ?? ""
                let fractionPart = parts.count > 1 ? String(parts[1]) : ""
                if fractionPart.count == 3 && !integerPart.isEmpty && integerPart != "0" {
                    // Comma-decimal locale treats 1.234 as a thousands group.
                    normalized = mantissa.replacingOccurrences(of: ".", with: "")
                }
            }
        } else if dotCount > 1 {
            normalized = mantissa.replacingOccurrences(of: ".", with: "")
        }

        guard let shifted = applyDecimalExponent(normalized, exponent: exponent),
              let value = Decimal(string: shifted, locale: Locale(identifier: "en_US_POSIX")) else {
            return nil
        }
        return negative ? -value : value
    }
    
    /// Returns the column index of the alias with the highest priority.
    private static func bestIndex(_ headers: [String], aliases: [String]) -> Int? {
        var bestIndex: Int?
        var bestRank = Int.max
        for (index, header) in headers.enumerated() {
            guard let rank = aliases.firstIndex(of: header) else { continue }
            if rank < bestRank {
                bestRank = rank
                bestIndex = index
            }
        }
        return bestIndex
    }
    
    /// Parses CSV content and builds an import preview with conflict detection.
    ///
    /// - Parameters:
    ///   - timeZone: Timezone used to interpret timestamps that do not carry an explicit offset.
    ///     Using a fixed timezone (the configured import timezone) keeps the content hash stable
    ///     across devices, so re-importing the same statement can no longer duplicate fills.
    ///   - legacyTimeZone: Timezone used to build the legacy content hash so that statements
    ///     imported with an older build are still recognised as duplicates.
    public static func preview(
        csvText: String,
        accountId: String,
        existingHashes: Set<String> = [],
        timeZone: TimeZone = .current,
        legacyTimeZone: TimeZone? = nil,
        dateOrder: DateOrder = .dayMonthYear,
        locale: Locale? = nil,
        decimalSeparator: Character? = nil
    ) -> ImportPreview {
        let rows = CSVParser.parse(csvText)
        guard rows.count > 1, let firstRow = rows.first else {
            return ImportPreview(totalRows: 0, usableExecutions: [], problems: [
                ImportRowProblem(lineNumber: 1, symbol: "-", reason: "CSV file is empty or contains only the header row.")
            ], duplicateCount: 0)
        }
        
        let headers = firstRow.map { $0.lowercased().trimmingCharacters(in: .whitespacesAndNewlines) }
        
// Find column header indices
        let symbolIdx = bestIndex(headers, aliases: symbolAliases)
        let sideIdx = bestIndex(headers, aliases: sideAliases)
        let qtyIdx = bestIndex(headers, aliases: quantityAliases)
        let priceIdx = bestIndex(headers, aliases: priceAliases)
        let feeIdx = bestIndex(headers, aliases: feeAliases)
        let rebateIdx = bestIndex(headers, aliases: rebateAliases)
        let swapIdx = bestIndex(headers, aliases: swapAliases)
        let dateIdx = bestIndex(headers, aliases: dateAliases)
        let rawTimeIdx = bestIndex(headers, aliases: timeOnlyAliases)
        let timeIdx = (rawTimeIdx == dateIdx) ? nil : rawTimeIdx
        let reportedProfitIdx = bestIndex(headers, aliases: reportedProfitAliases)
        let ticketIdx = bestIndex(headers, aliases: ticketAliases)
        
        let decimalHint: Character? = {
            if let decimalSeparator = decimalSeparator {
                return decimalSeparator
            }
            guard let locale = locale else { return nil }
            let formatter = NumberFormatter()
            formatter.locale = locale
            return formatter.decimalSeparator?.first
        }()
        
        guard let sIdx = symbolIdx, let sdIdx = sideIdx, let qIdx = qtyIdx, let pIdx = priceIdx else {
            return ImportPreview(
                totalRows: rows.count - 1,
                usableExecutions: [],
                problems: [
                    ImportRowProblem(lineNumber: 1, symbol: "-", reason: "Required columns not found: Symbol, Side (Buy/Sell), Quantity, Price.")
                ],
                duplicateCount: 0
            )
        }
        
        var usable: [Execution] = []
        var problems: [ImportRowProblem] = []
        var duplicateCount = 0
        var batchHashes = Set<String>()
        var rowOccurrenceCounts: [String: Int] = [:]
        var consumedExistingHashes = Set<String>()
        
        let legacyTz = legacyTimeZone ?? timeZone
        let legacyDiffers = legacyTz != timeZone
        
        for lineNum in 2...rows.count {
            let row = rows[lineNum - 1]
            if row.allSatisfy({ $0.isEmpty }) { continue }
            
            let symbol = sIdx < row.count ? row[sIdx].trimmingCharacters(in: .whitespacesAndNewlines).uppercased() : ""
            if symbol.isEmpty {
                problems.append(ImportRowProblem(lineNumber: lineNum, symbol: "N/A", reason: "Asset symbol is missing."))
                continue
            }
            
            let rawSide = sdIdx < row.count ? row[sdIdx].lowercased().trimmingCharacters(in: .whitespacesAndNewlines) : ""
            let side: ExecutionSide
            if ["buy", "b", "bot", "long"].contains(rawSide) {
                side = .buy
            } else if ["sell", "s", "sld", "short"].contains(rawSide) {
                side = .sell
            } else {
                problems.append(ImportRowProblem(lineNumber: lineNum, symbol: symbol, reason: "Side must be Buy or Sell (parsed: '\(rawSide)')."))
                continue
            }
            
            let rawQty = qIdx < row.count ? row[qIdx] : ""
            guard let quantity = parseDecimal(rawQty, decimalSeparator: decimalHint), quantity > 0 else {
                problems.append(ImportRowProblem(lineNumber: lineNum, symbol: symbol, reason: "Quantity must be a valid positive number."))
                continue
            }
            
            let rawPrice = pIdx < row.count ? row[pIdx] : ""
            guard let price = parseDecimal(rawPrice, decimalSeparator: decimalHint), price >= 0 else {
                problems.append(ImportRowProblem(lineNumber: lineNum, symbol: symbol, reason: "Price must be a valid non-negative number."))
                continue
            }
            
            // Commission is a cost: broker statements list it as a positive or negative amount.
            // Blank or dash-only cells are valid "no fee" entries; malformed non-blank values are
            // reported instead of silently becoming zero.
            var fee: Decimal = 0
            var invalidFeeOrRebate = false
            if let fIdx = feeIdx, fIdx < row.count {
                let rawFee = row[fIdx].trimmingCharacters(in: .whitespacesAndNewlines)
                if !rawFee.isEmpty && rawFee != "-" && rawFee != "--" && rawFee != "—" {
                    if let parsedFee = parseDecimal(rawFee, decimalSeparator: decimalHint) {
                        fee = abs(parsedFee)
                    } else {
                        problems.append(ImportRowProblem(
                            lineNumber: lineNum,
                            symbol: symbol,
                            reason: "Commission/fee must be a valid number (parsed: '\(rawFee)')."
                        ))
                        invalidFeeOrRebate = true
                    }
                }
            }
            // A rebate is a credit and therefore reduces the total cost.
            if let rIdx = rebateIdx, rIdx < row.count {
                let rawRebate = row[rIdx].trimmingCharacters(in: .whitespacesAndNewlines)
                if !rawRebate.isEmpty && rawRebate != "-" && rawRebate != "--" && rawRebate != "—" {
                    if let parsedRebate = parseDecimal(rawRebate, decimalSeparator: decimalHint) {
                        fee -= abs(parsedRebate)
                    } else {
                        problems.append(ImportRowProblem(
                            lineNumber: lineNum,
                            symbol: symbol,
                            reason: "Rebate/fee must be a valid number (parsed: '\(rawRebate)')."
                        ))
                        invalidFeeOrRebate = true
                    }
                }
            }
            if invalidFeeOrRebate { continue }
            
            // Swap / overnight interest: negative = cost charged, positive = credit received.
            let swap: Decimal?
            if let swIdx = swapIdx, swIdx < row.count,
               let parsedSwap = parseDecimal(row[swIdx], decimalSeparator: decimalHint), parsedSwap != 0 {
                swap = parsedSwap
            } else {
                swap = nil
            }
            
            var executedAt: Date?
            var dateStr = ""
            if let dIdx = dateIdx, dIdx < row.count {
                dateStr = row[dIdx]
                if let tIdx = timeIdx, tIdx < row.count {
                    dateStr += " " + row[tIdx]
                }
                executedAt = parseDateTime(dateStr, timeZone: timeZone, dateOrder: dateOrder)
            }
            
            guard let validDate = executedAt else {
                problems.append(ImportRowProblem(lineNumber: lineNum, symbol: symbol, reason: "Execution timestamp is invalid or missing."))
                continue
            }
            
            // Unique signature deduplicating identical fills across batches.
            // The canonical symbol keeps "EURUSD" and "EURUSDm" pointing at the same fill and the
            // timestamp text keeps the hash independent of the device timezone, so re-importing the
            // same statement can no longer duplicate fills.
            let canonical = AssetContractEngine.canonicalSymbol(symbol)
            let rawTimeKey = dateStr.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
            let legacyBaseHash = "\(accountId)|\(canonical)|\(side.rawValue)|\(quantity)|\(price)|\(rawTimeKey)"
            // Extend the signature with fee/swap and a broker ticket. When no ticket is present,
            // use a per-content occurrence index instead of the physical row number so the hash
            // is stable when headers/footers are added or rows are reordered, while still keeping
            // same-second partial fills distinct.
            let ticketValue: String
            if let tIdx = ticketIdx, tIdx < row.count {
                ticketValue = row[tIdx].trimmingCharacters(in: .whitespacesAndNewlines)
            } else {
                ticketValue = ""
            }
            let feeKey = JournalIds.toPrecision12(fee)
            let swapKey = JournalIds.toPrecision12(swap ?? 0)
            let rowContentKey = "\(legacyBaseHash)|fee:\(feeKey)|swap:\(swapKey)"
            let hash: String
            if ticketValue.isEmpty {
                let occurrence = rowOccurrenceCounts[rowContentKey, default: 0]
                rowOccurrenceCounts[rowContentKey] = occurrence + 1
                hash = "\(rowContentKey)|content:\(occurrence)"
            } else {
                hash = "\(rowContentKey)|ticket:\(ticketValue)"
            }
            
            // Legacy hashes (raw symbol / old signature + legacy timezone) so statements imported by
            // older builds are still detected as duplicates instead of being imported twice.
            var legacyHashes: [String] = []
            if legacyDiffers, let legacyDate = parseDateTime(dateStr, timeZone: legacyTz, dateOrder: dateOrder) {
                let legacyIso = ISO8601DateFormatter().string(from: legacyDate)
                legacyHashes.append("\(accountId)|\(symbol)|\(side.rawValue)|\(quantity)|\(price)|\(legacyIso)")
                legacyHashes.append("\(accountId)|\(canonical)|\(side.rawValue)|\(quantity)|\(price)|\(legacyIso)")
            }
            
            // Old signatures are only matched against existing imports, never against the current
            // batch, otherwise same-second partial fills within one CSV would collapse. Each legacy
            // signature can deduplicate at most one row in this preview, so one old fill cannot hide
            // multiple new same-second partial fills.
            var isDuplicate = existingHashes.contains(hash) || batchHashes.contains(hash)
            if !isDuplicate {
                let legacyRowPrefix = rowContentKey + "|row:"
                let legacyRowMatch = existingHashes.first { candidate in
                    guard !consumedExistingHashes.contains(candidate), candidate.hasPrefix(legacyRowPrefix) else {
                        return false
                    }
                    let suffix = candidate.dropFirst(legacyRowPrefix.count)
                    return !suffix.isEmpty && suffix.allSatisfy { $0.isNumber }
                }
                let legacyTimezoneMatch = legacyHashes.first { candidate in
                    existingHashes.contains(candidate) && !consumedExistingHashes.contains(candidate)
                }
                let legacyBaseMatch: String? = (existingHashes.contains(legacyBaseHash) && !consumedExistingHashes.contains(legacyBaseHash))
                    ? legacyBaseHash
                    : nil
                if let matched = legacyRowMatch ?? legacyTimezoneMatch ?? legacyBaseMatch {
                    consumedExistingHashes.insert(matched)
                    isDuplicate = true
                }
            }
            if isDuplicate {
                duplicateCount += 1
                continue
            }
            batchHashes.insert(hash)
            
            // Keep the broker reported P&L for auditing purposes; the app recomputes it from prices.
            var importMetadata: String? = nil
            if let rpIdx = reportedProfitIdx, rpIdx < row.count,
               let reported = parseDecimal(row[rpIdx], decimalSeparator: decimalHint) {
                importMetadata = "{\"reportedProfit\":\"\(reported)\"}"
            }
            
            let execution = Execution(
                id: UUID().uuidString,
                accountId: accountId,
                symbol: symbol,
                side: side,
                quantity: quantity,
                price: price,
                fee: fee,
                swap: swap,
                executedAt: validDate,
                source: "import",
                contentHash: hash,
                importMetadataJson: importMetadata
            )
            usable.append(execution)
        }
        
        return ImportPreview(
            totalRows: rows.count - 1,
            usableExecutions: usable,
            problems: problems,
            duplicateCount: duplicateCount
        )
    }
}
