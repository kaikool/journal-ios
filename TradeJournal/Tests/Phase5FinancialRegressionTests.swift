import XCTest
@testable import TradeJournal

final class Phase5FinancialRegressionTests: XCTestCase {
    
    private func calendarComponents(_ date: Date) -> DateComponents {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar.dateComponents([.year, .month, .day, .hour, .minute], from: date)
    }
    
    private func makeTrade(
        symbol: String,
        assetClass: String? = nil,
        avgEntry: Decimal,
        stop: Decimal? = nil,
        netPnl: Decimal = 0,
        quantity: Decimal = 1,
        direction: TradeDirection = .long,
        accountId: String = "acc-1",
        contractMultiplier: Decimal? = nil
    ) -> Trade {
        var trade = Trade(
            key: "test-\(symbol)-\(accountId)",
            accountId: accountId,
            symbol: symbol,
            assetClass: assetClass,
            direction: direction,
            status: .win,
            openedAt: Date(timeIntervalSince1970: 1_000),
            closedAt: Date(timeIntervalSince1970: 2_000),
            quantity: quantity,
            openQuantity: 0,
            avgEntry: avgEntry,
            grossPnl: netPnl,
            fees: 0,
            netPnl: netPnl,
            executionCount: 2,
            executionIds: [],
            contractMultiplier: contractMultiplier
        )
        trade.stopLoss = stop
        return trade
    }
    
    // MARK: - PropFirm zero-decimal currencies
    
    func testZeroDecimalCurrenciesConvertWithoutEmptyFraction() throws {
        XCTAssertEqual(try PropFirmEngine.toMinor(value: "101", currency: "JPY"), 101)
        XCTAssertEqual(try PropFirmEngine.toMinor(value: "1234", currency: "KRW"), 1234)
        XCTAssertEqual(try PropFirmEngine.toMinor(value: "500000", currency: "VND"), 500000)
        XCTAssertEqual(try PropFirmEngine.toMinor(value: "1.234", currency: "KWD"), 1234)
        
        XCTAssertThrowsError(try PropFirmEngine.toMinor(value: "1.0", currency: "JPY"))
        XCTAssertThrowsError(try PropFirmEngine.toMinor(value: "999999999999999999999999", currency: "JPY"))
        XCTAssertThrowsError(try PropFirmEngine.toMinor(value: "100000001", currency: "USD"))
    }
    
    // MARK: - PropFirm cash movements and payout progress
    
    func testCashMovementsMatchesExactPayoutIdsAndDoesNotInflateUnreceivedPayouts() {
        // Prefix stripping must remain exact: "payout_1123" must not swallow a receipt for "123".
        let p1123 = PropEntryItem(
            id: "payout_1123",
            accountId: "acc-2",
            firm: "OtherFirm",
            kind: "payout",
            category: "payout",
            currency: "GBP",
            amountMinor: 10_000,
            splitBps: 10_000,
            occurredOn: "2026-01-01",
            status: .requested
        )
        let p123 = PropEntryItem(
            id: "payout_123",
            accountId: "acc-1",
            firm: "FTMO",
            kind: "payout",
            category: "payout",
            currency: "EUR",
            amountMinor: 10_000,
            splitBps: 10_000,
            occurredOn: "2026-01-01",
            status: .completed
        )
        let receipt = PropReceiptItem(
            id: "r1",
            payoutId: "123",
            kind: "receipt",
            amountMinor: 8_000,
            occurredOn: "2026-01-02"
        )
        
        let movements = PropFirmEngine.cashMovements(entries: [p1123, p123], receipts: [receipt])
        let received = movements.filter { $0.kind == "receipt" || $0.kind == "reversal" }
        XCTAssertEqual(received.count, 1)
        XCTAssertEqual(received.first?.entryId, "payout_123")
        XCTAssertEqual(received.first?.firm, "FTMO")
        XCTAssertEqual(received.first?.amountMinor, 8_000)
        XCTAssertEqual(received.first?.currency, "EUR")
        
        // A completed payout whose expected net is negative must not fall back to the gross amount.
        let feeExceedsPayout = PropEntryItem(
            id: "bad",
            firm: "FTMO",
            kind: "payout",
            category: "payout",
            currency: "EUR",
            amountMinor: 1_000,
            splitBps: 10_000,
            feeMinor: 2_000,
            occurredOn: "2026-01-03",
            status: .completed
        )
        let badMovements = PropFirmEngine.cashMovements(entries: [feeExceedsPayout], receipts: [])
        XCTAssertTrue(badMovements.filter { $0.kind == "receipt" || $0.kind == "reversal" }.isEmpty)
        
        // Unmatched receipt derives metadata from available entries instead of The5ers/USD.
        let unmatchedReceipt = PropReceiptItem(
            id: "r2",
            payoutId: "9999",
            kind: "receipt",
            amountMinor: 5_000,
            occurredOn: "2026-01-04"
        )
        let unmatchedMovements = PropFirmEngine.cashMovements(entries: [p123], receipts: [unmatchedReceipt])
        let unmatchedRow = unmatchedMovements.first(where: { $0.id == "r2" })
        XCTAssertEqual(unmatchedRow?.firm, "FTMO")
        XCTAssertEqual(unmatchedRow?.currency, "EUR")
    }
    
    func testPayoutProgressUsesSignedReceiptsAndDoesNotSynthesizePositiveReversals() {
        let completed = PropEntryItem(
            id: "p1",
            firm: "Firm",
            kind: "payout",
            category: "payout",
            currency: "USD",
            amountMinor: 10_000,
            splitBps: 10_000,
            occurredOn: "2026-01-01",
            status: .completed
        )
        
        // Fully reversed completed payout: actual received must be 0, not expected 10,000.
        let reversedReceipts = [
            PropReceiptItem(id: "r1", payoutId: "p1", kind: "receipt", amountMinor: 8_000, occurredOn: "2026-01-02"),
            PropReceiptItem(id: "r2", payoutId: "p1", kind: "reversal", amountMinor: 8_000, occurredOn: "2026-01-03")
        ]
        let reversed = PropFirmEngine.payoutProgress(
            entries: [completed],
            receipts: reversedReceipts,
            today: "2026-01-04"
        )
        XCTAssertEqual(reversed.count, 1)
        XCTAssertEqual(reversed.first?.actualMinor, 0)
        XCTAssertEqual(reversed.first?.expectedMinor, 10_000)
        XCTAssertEqual(reversed.first?.varianceMinor, -10_000)
        
        // Reversals cannot drive received cash below zero.
        let overReversed = PropFirmEngine.payoutProgress(
            entries: [completed],
            receipts: [
                PropReceiptItem(id: "r3", payoutId: "p1", kind: "receipt", amountMinor: 5_000, occurredOn: "2026-01-02"),
                PropReceiptItem(id: "r4", payoutId: "p1", kind: "reversal", amountMinor: 9_000, occurredOn: "2026-01-03")
            ],
            today: "2026-01-04"
        )
        XCTAssertEqual(overReversed.first?.actualMinor, 0)
        
        // Completed entry without any receipt still falls back to the expected net.
        let completedNoReceipt = PropFirmEngine.payoutProgress(
            entries: [completed],
            receipts: [],
            today: "2026-01-04"
        )
        XCTAssertEqual(completedNoReceipt.first?.actualMinor, 10_000)
        
        // Completed entry whose fees exceed the payout must not report positive cash received.
        let negativeExpected = PropEntryItem(
            id: "neg",
            firm: "Firm",
            kind: "payout",
            category: "payout",
            currency: "USD",
            amountMinor: 1_000,
            splitBps: 10_000,
            feeMinor: 2_000,
            occurredOn: "2026-01-01",
            status: .completed
        )
        let negativeProgress = PropFirmEngine.payoutProgress(
            entries: [negativeExpected],
            receipts: [],
            today: "2026-01-04"
        )
        XCTAssertEqual(negativeProgress.first?.actualMinor, 0)
        XCTAssertEqual(negativeProgress.first?.expectedMinor, -1_000)
        
        // A standalone reversal must not create a positive synthetic received payout.
        let standaloneReversal = PropFirmEngine.payoutProgress(
            entries: [],
            receipts: [
                PropReceiptItem(id: "rx", payoutId: "missing", kind: "reversal", amountMinor: 5_000, occurredOn: "2026-01-04")
            ],
            today: "2026-01-05"
        )
        XCTAssertTrue(standaloneReversal.isEmpty)
        
        // Standalone receipts derive firm/currency from the available journal metadata.
        let metadataEntry = PropEntryItem(
            id: "e1",
            firm: "FTMO",
            kind: "expense",
            category: "evaluation",
            currency: "EUR",
            amountMinor: 1_000,
            occurredOn: "2026-01-01"
        )
        let standalone = PropFirmEngine.payoutProgress(
            entries: [metadataEntry],
            receipts: [
                PropReceiptItem(id: "rs", payoutId: "external-1", kind: "receipt", amountMinor: 5_000, occurredOn: "2026-01-04")
            ],
            today: "2026-01-05"
        )
        XCTAssertEqual(standalone.count, 1)
        XCTAssertEqual(standalone.first?.entry.firm, "FTMO")
        XCTAssertEqual(standalone.first?.entry.currency, "EUR")
        XCTAssertEqual(standalone.first?.actualMinor, 5_000)
    }
    
    // MARK: - Prop CSV refunds
    
    func testPropCsvRefundIsOrderIndependentAndValidatesFirm() throws {
        let header = "id,kind,firm,account_id,currency,date,amount,category,expense_id,reference,notes"
        let refundBeforeExpense = """
        \(header)
        rf,refund,Firm,acc-1,USD,2026-01-02,25,refund,exp1,,
        exp1,expense,Firm,acc-1,USD,2026-01-01,100,evaluation,,,
        """
        let output = try PropFirmEngine.importPropCsv(
            csvText: refundBeforeExpense,
            preview: false,
            existingAccounts: [],
            existingEntries: [],
            existingReceipts: [],
            existingAudits: []
        )
        XCTAssertEqual(output.result.imported, 2)
        let expense = output.entries.first { $0.kind == "expense" }
        let refund = output.entries.first { $0.kind == "refund" }
        XCTAssertNotNil(expense)
        XCTAssertEqual(refund?.parentId, expense?.id)
        
        let existingExpense = PropEntryItem(
            id: "e1",
            firm: "Firm",
            kind: "expense",
            category: "evaluation",
            currency: "USD",
            amountMinor: 10_000,
            occurredOn: "2026-01-01"
        )
        let differentFirm = """
        \(header)
        rf,refund,Other,,USD,2026-01-02,10,refund,e1,,
        """
        XCTAssertThrowsError(try PropFirmEngine.importPropCsv(
            csvText: differentFirm,
            preview: true,
            existingAccounts: [],
            existingEntries: [existingExpense],
            existingReceipts: [],
            existingAudits: []
        ))
    }
    
    // MARK: - Reconstruction fees and ordering
    
    func testReconstructionAllocatesDefaultExecutionFeeOncePerFillAcrossFlip() {
        let defaults = JournalDefaults(feeRules: [
            FeeRule(accountId: "acc", symbol: "AAPL", amount: 10, mode: "execution")
        ])
        let t0 = Date(timeIntervalSince1970: 1_000)
        let executions = [
            Execution(id: "e1", accountId: "acc", symbol: "AAPL", side: .buy, quantity: 3, price: 100, executedAt: t0),
            Execution(id: "e2", accountId: "acc", symbol: "AAPL", side: .sell, quantity: 6, price: 110, executedAt: t0.addingTimeInterval(1)),
            Execution(id: "e3", accountId: "acc", symbol: "AAPL", side: .buy, quantity: 3, price: 105, executedAt: t0.addingTimeInterval(2))
        ]
        let trades = TradeReconstructionEngine.buildRoundTrips(
            executions: executions,
            options: .init(defaults: defaults)
        )
        XCTAssertEqual(trades.count, 2)
        let totalFees = trades.reduce(Decimal(0)) { $0 + $1.fees }
        XCTAssertEqual(totalFees, 30)
        XCTAssertEqual(trades[0].fees, 15)
        XCTAssertEqual(trades[1].fees, 15)
    }
    
    func testReconstructionPreservesExplicitExecutionFeeAcrossFlipChunks() {
        let defaults = JournalDefaults(feeRules: [
            FeeRule(accountId: "acc", symbol: "AAPL", amount: 10, mode: "execution")
        ])
        let t0 = Date(timeIntervalSince1970: 2_000)
        let executions = [
            Execution(id: "e1", accountId: "acc", symbol: "AAPL", side: .buy, quantity: 3, price: 100, executedAt: t0),
            Execution(id: "e2", accountId: "acc", symbol: "AAPL", side: .sell, quantity: 6, price: 110, fee: 6, executedAt: t0.addingTimeInterval(1)),
            Execution(id: "e3", accountId: "acc", symbol: "AAPL", side: .buy, quantity: 3, price: 105, executedAt: t0.addingTimeInterval(2))
        ]
        let trades = TradeReconstructionEngine.buildRoundTrips(
            executions: executions,
            options: .init(defaults: defaults)
        )
        XCTAssertEqual(trades.count, 2)
        let totalFees = trades.reduce(Decimal(0)) { $0 + $1.fees }
        XCTAssertEqual(totalFees, 26)
        XCTAssertEqual(trades[0].fees, 13)
        XCTAssertEqual(trades[1].fees, 13)
    }
    
    func testReconstructionSameSecondOrderUsesSourceSequenceNotRandomId() {
        let t = Date(timeIntervalSince1970: 3_000)
        let executions = [
            Execution(id: "z-buy", accountId: "acc", symbol: "AAPL", side: .buy, quantity: 1, price: 100, executedAt: t),
            Execution(id: "a-sell", accountId: "acc", symbol: "AAPL", side: .sell, quantity: 1, price: 110, executedAt: t)
        ]
        let trades = TradeReconstructionEngine.buildRoundTrips(executions: executions)
        XCTAssertEqual(trades.count, 1)
        guard let trade = trades.first else {
            XCTFail("Expected one reconstructed trade")
            return
        }
        XCTAssertEqual(trade.direction, .long)
        XCTAssertEqual(trade.grossPnl, 10)
        XCTAssertEqual(trade.executionIds, ["z-buy", "a-sell"])
    }
    
    // MARK: - Trade analysis R-multiple and account filters
    
    func testTradeRiskConvertsQuoteCurrencyForRMultipleAndKeepsFuturesGuard() {
        let us30 = makeTrade(
            symbol: "US30",
            assetClass: "cfd",
            avgEntry: 43_000,
            stop: 42_900,
            netPnl: 100
        )
        XCTAssertEqual(TradeAnalysisEngine.tradeRisk(trade: us30), 100)
        XCTAssertEqual(TradeAnalysisEngine.tradeR(trade: us30)!, 1.0, accuracy: 1e-9)
        
        let esWithoutMultiplier = makeTrade(
            symbol: "ES",
            assetClass: "futures",
            avgEntry: 5_000,
            stop: 4_999,
            netPnl: 100
        )
        XCTAssertNil(TradeAnalysisEngine.tradeRisk(trade: esWithoutMultiplier))
        XCTAssertNil(TradeAnalysisEngine.tradeR(trade: esWithoutMultiplier))
        
        let usdJpy = makeTrade(
            symbol: "USDJPY",
            assetClass: "forex",
            avgEntry: 150,
            stop: 149,
            netPnl: 1_000
        )
        guard let jpyRisk = TradeAnalysisEngine.tradeRisk(trade: usdJpy) else {
            XCTFail("Expected converted USDJPY risk")
            return
        }
        let expectedJpyRisk = 100_000.0 / 149.0
        XCTAssertEqual(NSDecimalNumber(decimal: jpyRisk).doubleValue, expectedJpyRisk, accuracy: 0.0001)
        XCTAssertEqual(TradeAnalysisEngine.tradeR(trade: usdJpy)!, 1_000.0 / expectedJpyRisk, accuracy: 1e-9)
        
        let ger = makeTrade(
            symbol: "GER40",
            assetClass: "cfd",
            avgEntry: 20_000,
            stop: 19_900,
            netPnl: 108
        )
        guard let gerRisk = TradeAnalysisEngine.tradeRisk(trade: ger) else {
            XCTFail("Expected converted GER40 risk")
            return
        }
        XCTAssertEqual(NSDecimalNumber(decimal: gerRisk).doubleValue, 108.0, accuracy: 1e-9)
        XCTAssertEqual(TradeAnalysisEngine.tradeR(trade: ger)!, 1.0, accuracy: 1e-9)
    }
    
    func testAnalysisAccountFilterUsesEquivalentAccountIDs() {
        let trade = makeTrade(symbol: "AAPL", assetClass: "equity", avgEntry: 100, accountId: "the5ers_123")
        XCTAssertTrue(TradeAnalysisEngine.matchesFilters(trade: trade, filters: ["accounts": "123"]))
        XCTAssertTrue(TradeAnalysisEngine.matchesFilters(trade: trade, filters: ["accounts": "the5ers_123"]))
        XCTAssertFalse(TradeAnalysisEngine.matchesFilters(trade: trade, filters: ["accounts": "ctrader_123"]))
    }
    
    // MARK: - Net return and index contract specs
    
    func testNetReturnConvertsQuoteCurrencyAndHandlesIndexWithoutExplicitMultiplier() {
        let noSymbolDerivative = ReturnInputs(
            netPnl: 100,
            avgEntry: 100,
            quantity: 1,
            assetClass: "cfd"
        )
        XCTAssertNil(NetReturnEngine.netReturnOnEntry(trade: noSymbolDerivative))
        
        let indexFuturesWithoutMultiplier = ReturnInputs(
            netPnl: 100,
            avgEntry: 5_000,
            quantity: 1,
            assetClass: "futures",
            symbol: "ES"
        )
        XCTAssertNil(NetReturnEngine.netReturnOnEntry(trade: indexFuturesWithoutMultiplier))
        
        let us30 = ReturnInputs(
            netPnl: 430,
            avgEntry: 43_000,
            quantity: 1,
            assetClass: "cfd",
            symbol: "US30"
        )
        XCTAssertEqual(NetReturnEngine.netReturnOnEntry(trade: us30)!, 0.01, accuracy: 1e-9)
        
        let ger = ReturnInputs(
            netPnl: 1_080,
            avgEntry: 20_000,
            quantity: 1,
            assetClass: "cfd",
            symbol: "GER40",
            context: .default
        )
        XCTAssertEqual(NetReturnEngine.netReturnOnEntry(trade: ger)!, 0.05, accuracy: 1e-9)
        
        let usdJpy = ReturnInputs(
            netPnl: 1_000,
            avgEntry: 150,
            quantity: 1,
            assetClass: "forex",
            symbol: "USDJPY",
            context: .default
        )
        XCTAssertEqual(NetReturnEngine.netReturnOnEntry(trade: usdJpy)!, 0.01, accuracy: 1e-9)
    }
    
    func testGermanIndexSpecsUseEuroQuoteAndConvertPnl() {
        let gerSpec = AssetContractEngine.spec(for: "GER40")
        XCTAssertEqual(gerSpec.assetCategory, .index)
        XCTAssertEqual(gerSpec.quoteCurrency, "EUR")
        XCTAssertEqual(AssetContractEngine.spec(for: "DAX").quoteCurrency, "EUR")
        XCTAssertEqual(AssetContractEngine.spec(for: "US30").quoteCurrency, "USD")
        
        let result = AssetContractEngine.calculateGrossPnlDetailed(
            symbol: "GER40",
            direction: .long,
            quantity: 1,
            entryPrice: 20_000,
            exitPrice: 20_100,
            context: .default
        )
        XCTAssertEqual(result.quoteAmount, 100)
        XCTAssertEqual(NSDecimalNumber(decimal: result.amount).doubleValue, 108.0, accuracy: 1e-9)
        XCTAssertTrue(result.isConverted)
    }
    
    // MARK: - Standard CSV importer
    
    func testCSVDateOrderCanBeSelectedExplicitly() {
        let csv = """
        symbol,side,quantity,price,date
        AAPL,buy,1,100,03/04/2026 10:00:00
        """
        let dmy = StandardCSVImporter.preview(
            csvText: csv,
            accountId: "acc",
            timeZone: TimeZone(identifier: "UTC")!
        )
        let mdy = StandardCSVImporter.preview(
            csvText: csv,
            accountId: "acc",
            timeZone: TimeZone(identifier: "UTC")!,
            dateOrder: .monthDayYear
        )
        guard let dmyDate = dmy.usableExecutions.first?.executedAt,
              let mdyDate = mdy.usableExecutions.first?.executedAt else {
            XCTFail("Expected parsed executions")
            return
        }
        let dmyParts = calendarComponents(dmyDate)
        XCTAssertEqual(dmyParts.day, 3)
        XCTAssertEqual(dmyParts.month, 4)
        
        let mdyParts = calendarComponents(mdyDate)
        XCTAssertEqual(mdyParts.day, 4)
        XCTAssertEqual(mdyParts.month, 3)
    }
    
    func testCSVDecimalLocaleHintResolvesAmbiguousSingleSeparators() {
        let csv = """
        symbol;side;quantity;price;fee;date
        EURUSD;buy;1,234;1.234;1,5;2026-04-01 10:00:00
        """
        let german = StandardCSVImporter.preview(
            csvText: csv,
            accountId: "acc",
            timeZone: TimeZone(identifier: "UTC")!,
            locale: Locale(identifier: "de_DE")
        )
        XCTAssertEqual(german.usableExecutions.count, 1)
        XCTAssertEqual(german.usableExecutions.first?.quantity, Decimal(string: "1.234"))
        XCTAssertEqual(german.usableExecutions.first?.price, 1234)
        XCTAssertEqual(german.usableExecutions.first?.fee, Decimal(string: "1.5"))
        
        let us = StandardCSVImporter.preview(
            csvText: csv,
            accountId: "acc",
            timeZone: TimeZone(identifier: "UTC")!,
            locale: Locale(identifier: "en_US")
        )
        XCTAssertEqual(us.usableExecutions.count, 1)
        XCTAssertEqual(us.usableExecutions.first?.quantity, 1234)
        XCTAssertEqual(us.usableExecutions.first?.price, Decimal(string: "1.234"))
        XCTAssertEqual(us.usableExecutions.first?.fee, Decimal(string: "1.5"))
    }
    
    func testCSVDecimalParsingPreservesSignsWithCurrencyPrefixes() {
        let csv = """
        symbol,side,quantity,price,swap,date
        EURUSD,buy,0.25,1.08,$-3.50,2026-04-01 10:00:00
        """
        let preview = StandardCSVImporter.preview(
            csvText: csv,
            accountId: "acc",
            timeZone: TimeZone(identifier: "UTC")!
        )
        XCTAssertEqual(preview.usableExecutions.first?.swap, Decimal(string: "-3.5"))
    }

    func testCSVDistinctSameSecondFillsAndReimportDedup() {
        let csv = """
        Ticket,Open Time,Type,Volume,Symbol,Price,Commission,Swap,Profit
        101,2026.04.01 14:30:00,buy,1,AAPL,100,-1,0,0
        102,2026.04.01 14:30:00,buy,1,AAPL,100,-1,0,0
        """
        let preview = StandardCSVImporter.preview(
            csvText: csv,
            accountId: "acc",
            timeZone: TimeZone(identifier: "UTC")!
        )
        XCTAssertEqual(preview.usableExecutions.count, 2)
        let hashes = Set(preview.usableExecutions.map { $0.contentHash })
        XCTAssertEqual(hashes.count, 2)
        
        let reimport = StandardCSVImporter.preview(
            csvText: csv,
            accountId: "acc",
            existingHashes: hashes,
            timeZone: TimeZone(identifier: "UTC")!
        )
        XCTAssertEqual(reimport.usableExecutions.count, 0)
        XCTAssertEqual(reimport.duplicateCount, 2)
        
        let noTicketCsv = """
        symbol,side,quantity,price,fee,date
        AAPL,buy,1,100,1,2026-04-01 14:30:00
        AAPL,buy,1,100,1,2026-04-01 14:30:00
        """
        let noTicket = StandardCSVImporter.preview(
            csvText: noTicketCsv,
            accountId: "acc",
            timeZone: TimeZone(identifier: "UTC")!
        )
        XCTAssertEqual(noTicket.usableExecutions.count, 2)
        XCTAssertEqual(Set(noTicket.usableExecutions.map { $0.contentHash }).count, 2)
    }
}
