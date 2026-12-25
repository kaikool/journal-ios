import Foundation

public struct ReturnInputs {
    public let netPnl: Decimal
    public let avgEntry: Decimal
    public let quantity: Decimal
    public let assetClass: String?
    public let quantityUnitsUnknown: Bool?
    public let contractMultiplier: Decimal?
    /// Optional instrument symbol used to resolve contract specs and quote-currency conversion.
    public let symbol: String?
    /// Currency context used to convert the quote-currency entry notional into the reporting currency.
    public let context: CurrencyContext
    
    public init(
        netPnl: Decimal,
        avgEntry: Decimal,
        quantity: Decimal,
        assetClass: String? = nil,
        quantityUnitsUnknown: Bool? = nil,
        contractMultiplier: Decimal? = nil,
        symbol: String? = nil,
        context: CurrencyContext = .default
    ) {
        self.netPnl = netPnl
        self.avgEntry = avgEntry
        self.quantity = quantity
        self.assetClass = assetClass
        self.quantityUnitsUnknown = quantityUnitsUnknown
        self.contractMultiplier = contractMultiplier
        self.symbol = symbol
        self.context = context
    }
    
    /// Convenience initializer mapping a reconstructed trade into return inputs.
    public init(trade: Trade, context: CurrencyContext = .default) {
        self.init(
            netPnl: trade.netPnl,
            avgEntry: trade.avgEntry,
            quantity: trade.quantity,
            assetClass: trade.assetClass,
            quantityUnitsUnknown: nil,
            contractMultiplier: trade.contractMultiplier,
            symbol: trade.symbol,
            context: context
        )
    }
}

/// Net return on absolute entry notional, as a ratio (not return on margin).
/// Ported 1:1 from `packages/core/src/returns.ts`.
public enum NetReturnEngine {
    
    public static func netReturnOnEntry(trade: ReturnInputs) -> Double? {
        evaluate(trade: trade, context: trade.context)
    }
    
    public static func netReturnOnEntry(trade: ReturnInputs, context: CurrencyContext) -> Double? {
        evaluate(trade: trade, context: context)
    }
    
    public static func netReturnOnEntry(trade: Trade, context: CurrencyContext = .default) -> Double? {
        evaluate(trade: ReturnInputs(trade: trade, context: context), context: context)
    }
    
    private static func evaluate(trade: ReturnInputs, context: CurrencyContext) -> Double? {
        if trade.quantityUnitsUnknown == true { return nil }
        
        let trimmedSymbol = trade.symbol?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let spec: AssetContractEngine.SymbolSpec? = trimmedSymbol.isEmpty ? nil : AssetContractEngine.spec(for: trimmedSymbol)
        // Indices/metals/FX/etc. have a meaningful spec contract size; the generic equity fallback
        // used for unknown symbols must not turn a derivative into a multiplier-1 instrument.
        let recognizedSpec: AssetContractEngine.SymbolSpec? = {
            guard let spec = spec else { return nil }
            if spec.assetCategory == .equity || spec.assetCategory == .custom {
                return nil
            }
            return spec
        }()
        
        let derivativeClasses: Set<String> = ["futures", "option", "forex", "cfd"]
        let multiplier: Decimal?
        if let explicit = trade.contractMultiplier {
            multiplier = explicit
        } else if let recognizedSpec = recognizedSpec {
            if let asset = trade.assetClass,
               derivativeClasses.contains(asset),
               recognizedSpec.contractSize == 1 {
                // Known-size index CFDs are valid without an explicit multiplier; other
                // derivatives (e.g. ES futures) still need their real contract multiplier.
                let knownIndexCfd = (asset == "cfd" && recognizedSpec.assetCategory == .index)
                multiplier = knownIndexCfd ? recognizedSpec.contractSize : nil
            } else {
                multiplier = recognizedSpec.contractSize
            }
        } else {
            if let asset = trade.assetClass, derivativeClasses.contains(asset) {
                multiplier = nil
            } else {
                multiplier = 1
            }
        }
        
        guard let mult = multiplier, mult > 0 else { return nil }
        guard trade.quantity > 0 else { return nil }
        
        let quoteNotional = abs(trade.avgEntry) * trade.quantity * mult
        guard quoteNotional > 0 else { return nil }
        
        // Convert the entry notional from the instrument's quote currency into the reporting
        // currency, mirroring AssetContractEngine's gross P&L conversion order.
        var notional = quoteNotional
        if let spec = spec {
            let reporting = context.reportingCurrency
            let quote = spec.quoteCurrency
            if quote == reporting {
                notional = quoteNotional
            } else if quote == "USDT" && reporting == "USD" {
                notional = quoteNotional
            } else if spec.isForex && spec.baseCurrency == reporting && trade.avgEntry != 0 {
                let price = abs(trade.avgEntry)
                notional = price > 0 ? (quoteNotional / price) : quoteNotional
            } else if let rate = context.rateToReporting(currency: quote) {
                notional = quoteNotional * rate
            }
        }
        
        guard notional > 0 else { return nil }
        let result = NSDecimalNumber(decimal: trade.netPnl).doubleValue / NSDecimalNumber(decimal: notional).doubleValue
        guard result.isFinite else { return nil }
        return result
    }
}
