import Foundation

public typealias AssetClass = String // "equity" | "option" | "futures" | "forex" | "crypto" | "cfd" | "other"
public typealias ExecutionSource = String // "sync" | "import" | "manual"

/// Atomic execution fill model (Execution Fill)
public struct Execution: Identifiable, Codable, Equatable, Hashable, Sendable {
    public let id: String
    public let accountId: String
    public let symbol: String
    public let side: ExecutionSide
    public let quantity: Decimal
    public let price: Decimal
    public let fee: Decimal
    /// Signed swap / overnight interest booked by the broker on this fill.
    /// Negative = cost charged, positive = credit received. `nil` for brokers that do not report it.
    public let swap: Decimal?
    public let executedAt: Date
    public let assetClass: AssetClass?
    public let source: ExecutionSource
    public let contentHash: String
    public let importMetadataJson: String?
    
    public init(
        id: String = UUID().uuidString,
        accountId: String,
        symbol: String,
        side: ExecutionSide,
        quantity: Decimal,
        price: Decimal,
        fee: Decimal = 0,
        swap: Decimal? = nil,
        executedAt: Date,
        assetClass: AssetClass? = nil,
        source: ExecutionSource = "manual",
        contentHash: String? = nil,
        importMetadataJson: String? = nil
    ) {
        self.id = id
        self.accountId = accountId
        self.symbol = symbol
        self.side = side
        self.quantity = quantity
        self.price = price
        self.fee = fee
        self.swap = swap
        self.executedAt = executedAt
        self.assetClass = assetClass
        self.source = source
        self.importMetadataJson = importMetadataJson
        
        if let contentHash = contentHash {
            self.contentHash = contentHash
        } else {
            let f = ISO8601DateFormatter()
            f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            let isoTime = f.string(from: executedAt)
            self.contentHash = JournalIds.executionHash(
                symbol: symbol,
                side: side.rawValue,
                quantity: quantity,
                price: price,
                executedAt: isoTime
            )
        }
    }

    /// Account-scoped dedup key: identical fills on different accounts must never collapse into one.
    public var dedupKey: String {
        Execution.dedupKey(accountId: accountId, contentHash: contentHash)
    }

    public static func dedupKey(accountId: String, contentHash: String) -> String {
        "\(accountId.normalizedAccountIdentity)|\(contentHash)"
    }
}

public enum ExecutionSide: String, Codable, Equatable {
    case buy = "buy"
    case sell = "sell"
}

public enum TradeDirection: String, Codable, Equatable {
    case long = "long"
    case short = "short"
}

public enum TradeStatus: String, Codable, Equatable {
    case open = "open"
    case win = "win"
    case loss = "loss"
    case breakeven = "breakeven"
    
    public var isClosed: Bool {
        self != .open
    }
}

/// Domain specification matching core web repository
public struct ExitAttribution: Codable, Equatable, Hashable {
    public let executionId: String
    public let grossPnl: Decimal
    public let quantity: Decimal
    
    public init(executionId: String, grossPnl: Decimal, quantity: Decimal) {
        self.executionId = executionId
        self.grossPnl = grossPnl
        self.quantity = quantity
    }
}

/// Flat-to-Flat round-trip trade cycle (RoundTrip / Trade)
public struct Trade: Identifiable, Codable, Equatable, Hashable {
    public var id: String { key }
    public var key: String
    public var accountId: String
    public let symbol: String
    public let assetClass: AssetClass?
    public let direction: TradeDirection
    public var status: TradeStatus
    public let openedAt: Date
    public var closedAt: Date?
    public var quantity: Decimal
    public var openQuantity: Decimal
    public var avgEntry: Decimal
    public var avgExit: Decimal?
    public var grossPnl: Decimal
    public var fees: Decimal
    /// Signed swap / overnight interest booked on the trade.
    /// Negative = cost charged, positive = credit received.
    /// Invariant: `netPnl == grossPnl - fees + swapAmount`.
    public var swap: Decimal?
    public var netPnl: Decimal
    public var executionCount: Int
    public var executionIds: [String]
    public var exits: [ExitAttribution]
    public var durationMs: Int64?
    public var contractMultiplier: Decimal?
    
    public var side: String { direction.rawValue }
    public var entryPrice: Decimal { avgEntry }
    
// User-annotated properties (User Annotations)
    public var notes: String?
    public var tags: [String]
    public var mistakes: [String]
    public var playbookId: String?
    public var rating: Int?
    public var stopLoss: Decimal?
    public var profitTarget: Decimal?
    public var reviewedAt: Date?
    
    // Quantitative Excursions (MAE / MFE)
    public var mae: Decimal?
    public var mfe: Decimal?
    public var maePoints: Decimal?
    public var mfePoints: Decimal?

    /// Last local mutation timestamp used for cloud conflict resolution.
    public var updatedAt: Date?
    
    public init(
        key: String,
        accountId: String,
        symbol: String,
        assetClass: AssetClass? = nil,
        direction: TradeDirection,
        status: TradeStatus,
        openedAt: Date,
        closedAt: Date? = nil,
        quantity: Decimal,
        openQuantity: Decimal,
        avgEntry: Decimal,
        avgExit: Decimal? = nil,
        grossPnl: Decimal,
        fees: Decimal,
        swap: Decimal? = nil,
        netPnl: Decimal,
        executionCount: Int,
        executionIds: [String],
        exits: [ExitAttribution] = [],
        durationMs: Int64? = nil,
        contractMultiplier: Decimal? = nil,
        notes: String? = nil,
        tags: [String] = [],
        mistakes: [String] = [],
        playbookId: String? = nil,
        rating: Int? = nil,
        stopLoss: Decimal? = nil,
        profitTarget: Decimal? = nil,
        reviewedAt: Date? = nil,
        mae: Decimal? = nil,
        mfe: Decimal? = nil,
        maePoints: Decimal? = nil,
        mfePoints: Decimal? = nil,
        updatedAt: Date? = nil
    ) {
        self.key = key
        self.accountId = accountId
        self.symbol = symbol
        self.assetClass = assetClass
        self.direction = direction
        self.status = status
        self.openedAt = openedAt
        self.closedAt = closedAt
        self.quantity = quantity
        self.openQuantity = openQuantity
        self.avgEntry = avgEntry
        self.avgExit = avgExit
        self.grossPnl = grossPnl
        self.fees = fees
        self.swap = swap
        self.netPnl = netPnl
        self.executionCount = executionCount
        self.executionIds = executionIds
        self.exits = exits
        self.durationMs = durationMs
        self.contractMultiplier = contractMultiplier
        self.notes = notes
        self.tags = tags
        self.mistakes = mistakes
        self.playbookId = playbookId
        self.rating = rating
        self.stopLoss = stopLoss
        self.profitTarget = profitTarget
        self.reviewedAt = reviewedAt
        self.mae = mae
        self.mfe = mfe
        self.maePoints = maePoints
        self.mfePoints = mfePoints
        self.updatedAt = updatedAt
    }
    
    public var annotations: TradeAnnotations? {
        TradeAnnotations(
            notes: notes,
            tags: tags,
            mistakes: mistakes,
            playbook: playbookId,
            rating: rating,
            stopLoss: stopLoss,
            profitTarget: profitTarget,
            reviewedAt: reviewedAt
        )
    }

    /// EA-owned canonical MT5 position row (`mt5_<accountId>_<positionId>`).
    public var isMT5Canonical: Bool {
        key.hasPrefix("mt5_")
    }

    /// True when this row references an MT5 EA deal fill (`mt5-<dealTicket>`).
    public var usesMT5Fills: Bool {
        executionIds.contains { $0.hasPrefix("mt5-") }
    }

    /// Reconstructed rows built from MT5 deals are never authoritative; only the EA's canonical
    /// position key is allowed. Manual/import rows have their own execution IDs and are preserved.
    public func isReconstructedMT5Ghost(onMT5BackedAccount isMT5Backed: Bool) -> Bool {
        guard !isMT5Canonical else { return false }
        if usesMT5Fills { return true }
        guard isMT5Backed && executionIds.isEmpty else { return false }
        if key.hasPrefix("\(accountId)|") { return true }
        let keyAccountId = key.split(separator: "|", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? ""
        return !keyAccountId.isEmpty && keyAccountId.isEquivalentAccountId(to: accountId)
    }
    
    /// Signed swap amount (negative = cost, positive = credit). `0` when the broker reports no swap.
    public var swapAmount: Decimal { swap ?? 0 }
    
    /// Total trading costs deducted from gross P&L (commission plus swap cost).
    public var totalCosts: Decimal { fees + max(0, -swapAmount) }
    
    /// Whether the trade is currently open with a portion already realized/closed, or had multiple partial exits.
    public var isPartiallyClosed: Bool {
        if status == .open {
            return (openQuantity > 0 && openQuantity < quantity) || !exits.isEmpty
        } else {
            return exits.count > 1
        }
    }
    
    /// The volume closed so far
    public var closedQuantity: Decimal {
        if status == .open {
            return max(0, quantity - openQuantity)
        } else {
            return quantity
        }
    }
    
    /// Whether Stop Loss has been trailed into profit (Buy: SL > Entry, Sell: SL < Entry).
    public var isStopLossInProfit: Bool {
        guard let sl = stopLoss, avgEntry > 0 else { return false }
        if direction == .long {
            return sl > avgEntry
        } else {
            return sl < avgEntry
        }
    }
    
    /// Whether Stop Loss is set exactly at or very close to Breakeven (within 0.00001).
    public var isStopLossAtBreakeven: Bool {
        guard let sl = stopLoss, avgEntry > 0 else { return false }
        return abs(sl - avgEntry) <= Decimal(0.00001)
    }
    
    /// Locked profit points if Stop Loss is trailed into profit.
    public var lockedProfitPoints: Decimal? {
        guard isStopLossInProfit, let sl = stopLoss else { return nil }
        return direction == .long ? (sl - avgEntry) : (avgEntry - sl)
    }
}

public struct TradeAnnotations: Codable, Equatable, Sendable {
    public var tags: [String]
    public var mistakes: [String]
    public var playbook: String?
    public var notes: String?
    public var rating: Int?
    public var stopLoss: Decimal?
    public var profitTarget: Decimal?
    public var reviewedAt: Date?
    
    public init(
        notes: String? = nil,
        tags: [String]? = nil,
        mistakes: [String]? = nil,
        playbook: String? = nil,
        rating: Int? = nil,
        stopLoss: Decimal? = nil,
        profitTarget: Decimal? = nil,
        reviewedAt: Date? = nil
    ) {
        self.notes = notes
        self.tags = tags ?? []
        self.mistakes = mistakes ?? []
        self.playbook = playbook
        self.rating = rating
        self.stopLoss = stopLoss
        self.profitTarget = profitTarget
        self.reviewedAt = reviewedAt
    }
}
