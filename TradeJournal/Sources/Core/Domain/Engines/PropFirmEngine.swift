import Foundation
import CryptoKit

// MARK: - Engine Functions & Financial Math

// MARK: - Engine Functions & Financial Math

public enum PropFirmEngine {
    
    private static let zeroDecimalCurrencies: Set<String> = [
        "BIF", "CLP", "DJF", "GNF", "JPY", "KMF", "KRW", "MGA",
        "PYG", "RWF", "UGX", "VND", "VUV", "XAF", "XOF", "XPF"
    ]
    
    private static let threeDecimalCurrencies: Set<String> = [
        "BHD", "IQD", "JOD", "KWD", "LYD", "OMR", "TND"
    ]
    
    /// Currencies that are valid but not part of the traded FX set.
    private static let additionalCurrencies: Set<String> = [
        "AED", "AFN", "ALL", "AMD", "ANG", "AWG", "AZN", "BAM", "BIF", "BOB", "BYN", "BZD",
        "CDF", "CLP", "CRC", "CVE", "DJF", "ERN", "ETB", "GHS", "GMD", "GNF", "GTQ", "GYD",
        "HNL", "HTG", "IQD", "JMD", "KES", "KGS", "KHR", "KMF", "KPW", "KRW", "KZT", "LAK",
        "LBP", "LKR", "LRD", "LSL", "LYD", "MGA", "MKD", "MMK", "MNT", "MRO", "MRU",
        "MUR", "MVR", "MWK", "MZN", "NAD", "NIO", "PAB", "PEN", "PGK", "PKR", "PYG",
        "RWF", "SBD", "SCR", "SDG", "SLE", "SLL", "SOS", "SSP", "STN", "SVC", "SYP",
        "SZL", "TJS", "TOP", "TTD", "TWD", "TZS", "UAH", "UGX", "UYU", "UZS", "VES",
        "VND", "VUV", "WST", "XAF", "XCD", "XOF", "XPF", "YER", "ZMW", "ZWL"
    ]
    
    /// Returns decimal digit precision for currency (0 for JPY, 3 for BHD/KWD, 2 for USD/EUR/etc.)
    public static func currencyDigits(_ currency: String) throws -> Int {
        let code = currency.trimmingCharacters(in: .whitespaces).uppercased()
        guard code.count == 3, code.range(of: "^[A-Z]{3}$", options: .regularExpression) != nil else {
            throw PropFirmError.validation("Choose a supported three-letter currency code.")
        }
        // Fail closed: an unknown currency must never be silently treated as a 2 decimal currency.
        guard AssetContractEngine.currencyCodes.contains(code)
            || additionalCurrencies.contains(code)
            || threeDecimalCurrencies.contains(code)
            || zeroDecimalCurrencies.contains(code) else {
            throw PropFirmError.validation("\(code) is not a supported currency code.")
        }
        if zeroDecimalCurrencies.contains(code) { return 0 }
        if threeDecimalCurrencies.contains(code) { return 3 }
        return 2
    }
    
    /// Converts decimal string to minor currency units (cents)
    public static func toMinor(value: Any?, currency: String) throws -> Int64 {
        let digits = try currencyDigits(currency)
        guard let str = value as? String else {
            throw PropFirmError.validation("Enter a nonnegative decimal amount.")
        }
        let trimmed = str.trimmingCharacters(in: .whitespaces)
        guard let regex = try? NSRegularExpression(pattern: "^\\d+(?:\\.\\d+)?$"),
              regex.firstMatch(in: trimmed, range: NSRange(location: 0, length: (trimmed as NSString).length)) != nil else {
            throw PropFirmError.validation("Enter a nonnegative decimal amount.")
        }
        
        let parts = trimmed.split(separator: ".", omittingEmptySubsequences: false)
        let wholeStr = parts.first.map(String.init) ?? ""
        let fractionStr = parts.count > 1 ? String(parts[1]) : ""
        
        if fractionStr.count > digits {
            throw PropFirmError.validation("\(currency) accepts \(digits) decimal places.")
        }
        
        guard let whole = Int64(wholeStr) else {
            throw PropFirmError.validation("Amount is too large.")
        }
        
        let fractionValue: Int64
        if digits == 0 {
            // Zero-decimal currencies (JPY/KRW/VND...) have no fraction part. Fractional input
            // was already rejected above, so the minor-unit value is the whole amount.
            fractionValue = 0
        } else {
            let paddedFraction = fractionStr.padding(toLength: digits, withPad: "0", startingAt: 0)
            guard let parsedFraction = Int64(paddedFraction) else {
                throw PropFirmError.validation("Amount is too large.")
            }
            fractionValue = parsedFraction
        }
        let factor = Int64(pow(10.0, Double(digits)))
        let (scaledWhole, mulOverflow) = whole.multipliedReportingOverflow(by: factor)
        let (result, addOverflow) = scaledWhole.addingReportingOverflow(fractionValue)
        if mulOverflow || addOverflow || result > 10_000_000_000 || result < 0 {
            throw PropFirmError.validation("Amount is too large.")
        }
        return result
    }
    
    /// Formats minor currency units back to localized decimal string
    public static func fromMinor(_ value: Int64, currency: String) throws -> String {
        let digits = try currencyDigits(currency)
        let factor = pow(10.0, Double(digits))
        let doubleVal = Double(value) / factor
        return String(format: "%.\(digits)f", doubleVal)
    }
    
    /// Calculates expected net payout taking into account profit split and fees: ((amountMinor * splitBps + 5000) / 10000) - feeMinor
    public static func expectedPayout(entry: PropEntryItem) -> Int64 {
        let amount = entry.amountMinor
        let split = Int64(entry.splitBps)
        let calc = (amount * split + 5000) / 10000
        return calc - entry.feeMinor
    }
    
    /// Computes total received payout factoring in any reversals
    public static func receivedPayout(id: String, receipts: [PropReceiptItem]) -> Int64 {
        receipts.reduce(0) { sum, row in
            guard !row.voided && row.payoutId == id else { return sum }
            let signed = normalizedKind(row.kind) == "reversal" ? -row.amountMinor : row.amountMinor
            return sum + signed
        }
    }

    private static func normalizedKind(_ kind: String) -> String {
        kind.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }
    
    public static func receiptSettlementDate(receipt: PropReceiptItem) -> String? {
        if receipt.notes.hasPrefix("[settlement-date-unknown]") {
            return nil
        }
        return receipt.occurredOn
    }
    
    /// Normalizes payout IDs by stripping canonical provider prefixes (the5ers_payout_, payout_, the5ers_rcpt_, rcpt_, etc.)
    public static func canonicalPayoutId(_ id: String) -> String {
        var clean = id.trimmingCharacters(in: .whitespacesAndNewlines)
        let prefixes = ["the5ers_payout_", "payout_", "the5ers_rcpt_", "rcpt_", "THE5ERS-", "the5ers_"]
        var changed = true
        while changed {
            changed = false
            for prefix in prefixes {
                if clean.hasPrefix(prefix) {
                    clean = String(clean.dropFirst(prefix.count))
                    changed = true
                }
            }
        }
        return clean
    }
    
    /// Normalized payout identity used for matching receipt payout references to payout entries.
    /// Strips canonical provider prefixes only and never performs loose suffix matching.
    static func payoutMatchKey(_ id: String) -> String {
        let trimmed = id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        // Preserve broker/provider namespaces (`ctrader_123` != `exness_123`) while canonicalizing
        // provider payout prefixes (`payout_ctrader_123` -> `ctrader_123`).
        return canonicalPayoutId(trimmed).normalizedAccountIdentity
    }
    
    /// Exact normalized payout ID comparison (no suffix/contains heuristics).
    static func payoutIdsMatch(_ lhs: String, _ rhs: String) -> Bool {
        let left = lhs.trimmingCharacters(in: .whitespacesAndNewlines)
        let right = rhs.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !left.isEmpty, !right.isEmpty else { return false }
        if left == right { return true }
        let leftKey = payoutMatchKey(left)
        let rightKey = payoutMatchKey(right)
        return !leftKey.isEmpty && leftKey == rightKey
    }
    
    static func isPayoutEntry(_ entry: PropEntryItem) -> Bool {
        normalizedKind(entry.kind) == "payout" || entry.category.lowercased() == "payout"
    }
    
    /// Resolves a receipt's payout reference to a payout entry by exact or normalized ID.
    static func matchingPayoutEntry(payoutId: String, entries: [PropEntryItem]) -> PropEntryItem? {
        let trimmed = payoutId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let candidates = entries.filter(isPayoutEntry)
        if let exact = candidates.first(where: { $0.id == payoutId || $0.id == trimmed }) {
            return exact
        }
        let key = payoutMatchKey(trimmed)
        guard !key.isEmpty else { return nil }
        return candidates.first(where: { payoutMatchKey($0.id) == key })
    }
    
    /// Derives a best-effort firm/currency when a standalone receipt has no parent entry.
    /// Uses the common metadata when all known entries/accounts agree; otherwise returns blanks
    /// instead of hardcoding The5ers/USD.
    static func derivedFirmCurrency(entries: [PropEntryItem], accounts: [PropAccountItem]) -> (firm: String, currency: String) {
        let sourceEntries = entries.filter { !$0.voided }
        let firmValues = (sourceEntries.map { $0.firm } + accounts.map { $0.firm })
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        let normalizedFirms = Set(firmValues.map { $0.lowercased() }.filter { !$0.isEmpty })
        let displayFirm = firmValues.first(where: { !$0.isEmpty }) ?? ""
        let currencyValues = (sourceEntries.map { $0.currency } + accounts.map { $0.currency })
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() }
            .filter { !$0.isEmpty }
        let currencies = Set(currencyValues)
        let firm = normalizedFirms.count == 1 ? displayFirm : ""
        let currency = currencies.count == 1 ? (currencies.first ?? "") : ""
        return (firm, currency)
    }
    
    private static func resolvedFirm(_ entry: PropEntryItem?, fallback: String) -> String {
        guard let entry = entry else { return fallback }
        let trimmed = entry.firm.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? fallback : trimmed
    }
    
    private static func resolvedCurrency(_ entry: PropEntryItem?, fallback: String) -> String {
        guard let entry = entry else { return fallback }
        let trimmed = entry.currency.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        return trimmed.isEmpty ? fallback : trimmed
    }
    
    /// Constructs unified cash movement timeline combining expenses, payouts, and refunds
    public static func cashMovements(
        entries: [PropEntryItem],
        receipts: [PropReceiptItem],
        accounts: [PropAccountItem] = []
    ) -> [CashMovementItem] {
        let activeEntries = entries.filter { !$0.voided }
        let payoutEntries = activeEntries.filter(isPayoutEntry)
        let fallback = derivedFirmCurrency(entries: entries, accounts: accounts)
        
        var movements: [CashMovementItem] = []
        
        // 1. Direct expenses and fee refunds
        for e in activeEntries where !isPayoutEntry(e) {
            movements.append(CashMovementItem(
                id: e.id,
                entryId: e.id,
                accountId: e.accountId,
                firm: e.firm,
                currency: e.currency,
                date: e.occurredOn,
                kind: e.kind,
                amountMinor: e.amountMinor,
                category: e.category,
                reference: e.reference
            ))
        }
        
        // 2. Receipt movements (actual payouts cash received)
        var processedPayoutEntryIds = Set<String>()
        for r in receipts where !r.voided {
            if let entry = matchingPayoutEntry(payoutId: r.payoutId, entries: payoutEntries) {
                processedPayoutEntryIds.insert(entry.id)
                let matchKey = payoutMatchKey(entry.id)
                if !matchKey.isEmpty {
                    processedPayoutEntryIds.insert(matchKey)
                }
                movements.append(CashMovementItem(
                    id: r.id,
                    entryId: entry.id,
                    accountId: entry.accountId,
                    firm: entry.firm,
                    currency: entry.currency,
                    date: receiptSettlementDate(receipt: r),
                    kind: r.kind,
                    amountMinor: r.amountMinor,
                    category: "payout",
                    reference: r.reference
                ))
            } else {
                // No active payout entry matched. Derive metadata from a parent entry (including a
                // voided one) or the common firm/currency instead of hardcoding a provider.
                let metadataEntry = matchingPayoutEntry(payoutId: r.payoutId, entries: entries)
                movements.append(CashMovementItem(
                    id: r.id,
                    entryId: r.payoutId,
                    accountId: metadataEntry?.accountId,
                    firm: resolvedFirm(metadataEntry, fallback: fallback.firm),
                    currency: resolvedCurrency(metadataEntry, fallback: fallback.currency),
                    date: receiptSettlementDate(receipt: r),
                    kind: r.kind,
                    amountMinor: r.amountMinor,
                    category: "payout",
                    reference: r.reference
                ))
            }
        }
        
        // 3. Completed payouts that don't have a separate receipt record
        let unreceiptedCompletedPayouts = payoutEntries.filter {
            $0.status == .completed &&
            !processedPayoutEntryIds.contains($0.id) &&
            !(payoutMatchKey($0.id).isEmpty ? false : processedPayoutEntryIds.contains(payoutMatchKey($0.id)))
        }
        for p in unreceiptedCompletedPayouts {
            let actualNet = expectedPayout(entry: p)
            // Never inflate an unreceived/negative expected payout back to the gross amount.
            let netMinor = max(0, actualNet)
            guard netMinor > 0 else { continue }
            movements.append(CashMovementItem(
                id: "payout_net_\(p.id)",
                entryId: p.id,
                accountId: p.accountId,
                firm: p.firm,
                currency: p.currency,
                date: p.occurredOn,
                kind: "receipt",
                amountMinor: netMinor,
                category: "payout",
                reference: p.reference
            ))
        }
        
        return movements.sorted {
            let dateA = $0.date ?? ""
            let dateB = $1.date ?? ""
            if dateA != dateB {
                return dateA < dateB
            }
            return $0.id < $1.id
        }
    }
    
    /// Aggregates net spend, total payouts, and overall ROI across prop firm activities.
    /// Throws when rows mix currencies, because minor units are not comparable across currencies.
    public static func cashSummary(rows: [CashMovementItem]) throws -> CashSummaryResult {
        let currencies = Set(rows.map { row -> String in
            let code = row.currency.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
            return code.isEmpty ? "USD" : code
        })
        if currencies.count > 1 {
            throw PropFirmError.validation("Cannot summarize cash movements across multiple currencies (\(currencies.sorted().joined(separator: ", "))).")
        }
        var spent: Int64 = 0
        var refunds: Int64 = 0
        var received: Int64 = 0
        
        for row in rows {
            let kind = normalizedKind(row.kind)
            if kind == "expense" {
                spent += row.amountMinor
            } else if kind == "refund" {
                refunds += row.amountMinor
            } else {
                received += row.amountMinor * (kind == "reversal" ? -1 : 1)
            }
        }
        
        let netSpend = spent - refunds
        let net = received - netSpend
        let roi: Double? = netSpend > 0 ? Double(net) / Double(netSpend) : nil
        
        return CashSummaryResult(
            spentMinor: spent,
            refundsMinor: refunds,
            netSpendMinor: netSpend,
            receivedMinor: received,
            netMinor: net,
            roi: roi
        )
    }
    
    /// Builds chronological cumulative net balance curve from cash movements
    public static func cashTimeline(rows: [CashMovementItem]) throws -> [CashTimelinePoint] {
        _ = try cashSummary(rows: rows)
        var daysMap: [String: Int64] = [:]
        for row in rows {
            // Undated movements still contribute to cashSummary; keep them in a leading
            // undated bucket so the final cumulative timeline point matches the summary net.
            let bucket = row.date ?? ""
            let kind = normalizedKind(row.kind)
            let mult: Int64 = (kind == "expense" || kind == "reversal") ? -1 : 1
            daysMap[bucket, default: 0] += row.amountMinor * mult
        }
        let sortedDates = daysMap.keys.sorted()
        var runningNet: Int64 = 0
        var points: [CashTimelinePoint] = []
        for d in sortedDates {
            runningNet += daysMap[d] ?? 0
            points.append(CashTimelinePoint(date: d, netMinor: runningNet))
        }
        return points
    }
    
    /// Evaluates payout request progress, remaining balances, and overdue status
    public static func payoutProgress(
        entries: [PropEntryItem],
        receipts: [PropReceiptItem],
        today: String,
        accounts: [PropAccountItem] = []
    ) -> [PayoutProgressResult] {
        let activePayoutEntries = entries.filter { isPayoutEntry($0) && !$0.voided }
        let fallback = derivedFirmCurrency(entries: entries, accounts: accounts)
        
        func signedAmount(_ receipt: PropReceiptItem) -> Int64 {
            normalizedKind(receipt.kind) == "reversal" ? -receipt.amountMinor : receipt.amountMinor
        }
        
        var mapped = activePayoutEntries.map { entry -> PayoutProgressResult in
            let linkedReceipts = receipts.filter { !$0.voided && payoutIdsMatch($0.payoutId, entry.id) }
            let rawNet = linkedReceipts.reduce(Int64(0)) { partial, receipt in
                partial + signedAmount(receipt)
            }
            // Reversals cannot drive received cash below zero.
            let receivedFromReceipts = max(0, rawNet)
            let expected = expectedPayout(entry: entry)
            let actual: Int64
            if entry.status == .completed && linkedReceipts.isEmpty {
                // If entry is marked completed but has no separate receipt object, actual received is the expected net.
                actual = max(0, expected)
            } else {
                // A completed entry with linked receipts (including fully reversed net zero) must use
                // the actual signed receipt total instead of pretending it was received in full.
                actual = receivedFromReceipts
            }
            let isOpen = entry.status == .requested || entry.status == .approved
            let remaining = isOpen ? max(0, expected - actual) : 0
            let variance = actual - expected
            let isPartial = isOpen && actual > 0 && actual < expected
            let isOverdue = isOpen && (entry.dueOn.map { $0 < today } ?? false) && actual < expected
            
            return PayoutProgressResult(
                entry: entry,
                actualMinor: actual,
                expectedMinor: expected,
                remainingMinor: remaining,
                varianceMinor: variance,
                isPartial: isPartial,
                isOverdue: isOverdue
            )
        }
        
        // Include standalone receipts that have no matching active payout entry. Group by
        // normalized payout identity so a receipt and its reversal cancel out.
        var standaloneGroups: [String: [PropReceiptItem]] = [:]
        var standaloneKeys: [String] = []
        for rcpt in receipts where !rcpt.voided {
            if matchingPayoutEntry(payoutId: rcpt.payoutId, entries: activePayoutEntries) != nil {
                continue
            }
            let trimmedPayout = rcpt.payoutId.trimmingCharacters(in: .whitespacesAndNewlines)
            let normalized = payoutMatchKey(trimmedPayout)
            let key = trimmedPayout.isEmpty
                ? "receipt:\(rcpt.id)"
                : (normalized.isEmpty ? trimmedPayout : normalized)
            if standaloneGroups[key] == nil {
                standaloneKeys.append(key)
                standaloneGroups[key] = []
            }
            standaloneGroups[key, default: []].append(rcpt)
        }
        
        for key in standaloneKeys {
            guard let group = standaloneGroups[key], let first = group.first else { continue }
            let rawNet = group.reduce(Int64(0)) { partial, receipt in
                partial + signedAmount(receipt)
            }
            let actual = max(0, rawNet)
            // A reversal-only (or fully reversed) standalone group must not synthesize a positive payout.
            guard actual > 0 else { continue }
            let grossReceipts = group.reduce(Int64(0)) { partial, receipt in
                partial + (normalizedKind(receipt.kind) == "reversal" ? 0 : max(0, receipt.amountMinor))
            }
            let expected = max(actual, grossReceipts)
            let metadataEntry = matchingPayoutEntry(payoutId: first.payoutId, entries: entries)
            let resolvedCurrencyValue = resolvedCurrency(
                metadataEntry,
                fallback: fallback.currency.isEmpty ? "USD" : fallback.currency
            )
            let syntheticEntry = PropEntryItem(
                id: first.payoutId.isEmpty ? first.id : first.payoutId,
                accountId: metadataEntry?.accountId,
                firm: resolvedFirm(metadataEntry, fallback: fallback.firm),
                kind: "payout",
                category: "payout",
                currency: resolvedCurrencyValue.isEmpty ? "USD" : resolvedCurrencyValue,
                amountMinor: expected,
                splitBps: 10000,
                feeMinor: 0,
                occurredOn: first.occurredOn,
                status: .completed,
                reference: first.reference.isEmpty ? "Payout #\(first.id.prefix(8))" : first.reference,
                notes: first.notes
            )
            mapped.append(PayoutProgressResult(
                entry: syntheticEntry,
                actualMinor: actual,
                expectedMinor: expected,
                remainingMinor: 0,
                varianceMinor: actual - expected,
                isPartial: false,
                isOverdue: false
            ))
        }
        
        return mapped
    }
    
    /// Computes percentage of challenge phases successfully passed
    public static func resolvedPhasePassRate(accounts: [PropAccountItem]) -> Double? {
        let relevant = accounts.filter {
            ($0.program == .evaluation || $0.program == .verification) &&
            ($0.status == .passed || $0.status == .breached)
        }
        if relevant.isEmpty { return nil }
        let passed = relevant.filter { $0.status == .passed }.count
        return Double(passed) / Double(relevant.count)
    }
    
}