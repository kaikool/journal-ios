import Foundation

/// Deduplication of raw executions and reconstructed trades.
///
/// Executions are matched by id, content hash and a semantic signature
/// (account, instrument, side, quantity, price and second of the fill).
///
/// Trades are matched by their key and a semantic signature
/// (account, instrument, direction, open second, quantity and entry price).
/// The signature keeps a one second tolerance so that slight timestamp differences between
/// two syncs of the same trade still collapse into one entry, while two distinct scalps
/// opened in the same second are kept apart by their entry price.
public enum TradeDeduplicator {
    
    // MARK: - Executions
    
    public static func executionSemanticKey(for fill: Execution) -> String {
        let cleanAcc = fill.accountId.cleanAccountId
        let fillSec = Int64(fill.executedAt.timeIntervalSince1970.rounded())
        let symbol = AssetContractEngine.canonicalSymbol(fill.symbol)
        return "\(cleanAcc)|\(symbol)|\(fill.side.rawValue)|\(fill.quantity)|\(fill.price)|\(fillSec)"
    }
    
    /// Removes duplicate executions (same id, same content hash or same semantic signature).
    public static func deduplicate(_ executions: [Execution]) -> [Execution] {
        var seenIds = Set<String>()
        var seenHashes = Set<String>()
        var seenSemantics = Set<String>()
        var cleaned: [Execution] = []
        
        for fill in executions {
            if seenIds.contains(fill.id) || seenHashes.contains(fill.contentHash) {
                continue
            }
            // Distinct MT5 deals are uniquely keyed by deal ticket (`mt5-<ticket>`), so simultaneous fills
            // opened in the same second with identical lot size and price must not be collapsed.
            if !fill.id.hasPrefix("mt5-") {
                let semantic = executionSemanticKey(for: fill)
                if seenSemantics.contains(semantic) {
                    continue
                }
                seenSemantics.insert(semantic)
            }
            seenIds.insert(fill.id)
            seenHashes.insert(fill.contentHash)
            cleaned.append(fill)
        }
        return cleaned
    }
    
    // MARK: - Trades
    
    public static func tradeSemanticKey(for trade: Trade) -> String {
        let openSec = Int64(trade.openedAt.timeIntervalSince1970.rounded())
        let closedSec = trade.closedAt.map { Int64($0.timeIntervalSince1970.rounded()) } ?? 0
        let qtyStr = NSDecimalNumber(decimal: trade.quantity).stringValue
        let entryStr = NSDecimalNumber(decimal: trade.avgEntry).stringValue
        let exitStr = trade.avgExit.map { NSDecimalNumber(decimal: $0).stringValue } ?? "open"
        let pnlStr = NSDecimalNumber(decimal: trade.netPnl).stringValue
        let symbol = AssetContractEngine.canonicalSymbol(trade.symbol)
        return "\(symbol)|\(trade.direction.rawValue)|\(openSec)|\(closedSec)|\(qtyStr)|\(entryStr)|\(exitStr)|\(pnlStr)"
    }
    
    /// Removes duplicate trades. Trades carrying annotations and stable IDs win over bare ones.
    /// Incorporates a 1-second tolerance so slight timestamp differences between syncs collapse into one entry.
    public static func deduplicate(_ trades: [Trade]) -> [Trade] {
        // Prioritize trades that contain notes, tags, executionIds, stable canonical account IDs, or non-zero P&L
        let sorted = trades.sorted { a, b in
            score(a) > score(b)
        }
        
        // Track execution IDs owned by authoritative MT5 position trades (`mt5_<acc>_<posId>`)
        // so any non-`mt5_` reconstructed duplicate built from those same `mt5-<ticket>` fills is dropped.
        let mt5OwnedExecIds: Set<String> = Set(
            sorted
                .filter { $0.key.hasPrefix("mt5_") }
                .flatMap { $0.executionIds }
                .filter { $0.hasPrefix("mt5-") }
        )
        
        var seenKeys = Set<String>()
        var seenSemantics = Set<String>()
        var cleaned: [Trade] = []
        
        for trade in sorted {
            // Never keep legacy synthetic summary/midnight placeholder trades
            if trade.symbol == "ACCOUNT" || trade.key.contains("_midnight_") || trade.key.hasSuffix("_summary") {
                continue
            }
            if seenKeys.contains(trade.key) {
                continue
            }
            
            // Drop reconstructed non-mt5 duplicates that share MT5 deal tickets with an authoritative mt5_ trade
            if !trade.key.hasPrefix("mt5_") &&
               trade.executionIds.contains(where: { mt5OwnedExecIds.contains($0) }) {
                continue
            }
            
            // Distinct provider-ticketed positions (The5ers tickets/entry hashes and MT5 position IDs)
            // must never be collapsed against each other by semantic similarity (e.g. rapid-fire MT5 orders).
            let hasExplicitTicketDiscriminator =
                (trade.key.hasPrefix("the5ers_") && (trade.key.contains("|provider:") || trade.key.contains("|entry:"))) ||
                trade.key.hasPrefix("mt5_")
            if !hasExplicitTicketDiscriminator {
                let openSec = Int64(trade.openedAt.timeIntervalSince1970.rounded())
                let closedSec = trade.closedAt.map { Int64($0.timeIntervalSince1970.rounded()) } ?? 0
                let qtyStr = NSDecimalNumber(decimal: trade.quantity).stringValue
                let entryStr = NSDecimalNumber(decimal: trade.avgEntry).stringValue
                let exitStr = trade.avgExit.map { NSDecimalNumber(decimal: $0).stringValue } ?? "open"
                let pnlStr = NSDecimalNumber(decimal: trade.netPnl).stringValue
                let symbol = AssetContractEngine.canonicalSymbol(trade.symbol)
                let cleanAcc = trade.accountId.cleanAccountId
                let baseSemantic = "\(cleanAcc)|\(symbol)|\(trade.direction.rawValue)"
                let tailSemantic = "\(closedSec)|\(qtyStr)|\(entryStr)|\(exitStr)|\(pnlStr)"
                let exactKey = "\(baseSemantic)|\(openSec)|\(tailSemantic)"
                let prevSecKey = "\(baseSemantic)|\(openSec - 1)|\(tailSemantic)"
                let nextSecKey = "\(baseSemantic)|\(openSec + 1)|\(tailSemantic)"
                
                if seenSemantics.contains(exactKey) || seenSemantics.contains(prevSecKey) || seenSemantics.contains(nextSecKey) {
                    continue
                }
                seenSemantics.insert(exactKey)
            }
            
            seenKeys.insert(trade.key)
            cleaned.append(trade)
        }
        
        return cleaned.sorted { $0.openedAt < $1.openedAt }
    }
    
    private static func score(_ trade: Trade) -> Int {
        let hasNotes = trade.notes != nil && trade.notes?.isEmpty == false ? 2 : 0
        let hasTags = !trade.tags.isEmpty ? 1 : 0
        let hasPnl = trade.netPnl != 0 ? 2 : 0
        let hasFees = trade.fees > 0 ? 3 : 0
        let isStableAcc = !trade.accountId.contains("opaque") ? 2 : 0
        return hasNotes + hasTags + hasPnl + hasFees + isStableAcc + trade.executionCount
    }
}
