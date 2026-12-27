import XCTest
@testable import TradeJournal

final class Phase3RegressionTests: XCTestCase {

    // MARK: - Position sizing

    func testPositionSizeTreatsRiskPercentageAsPercent() {
        let onePercent = AssetContractEngine.calculatePositionSize(
            symbol: "XAUUSD",
            balance: 10_000,
            riskPercentage: 1,
            entryPrice: 2000,
            stopLoss: 1990
        )
        XCTAssertEqual(onePercent?.riskAmount, 100)
        XCTAssertEqual(onePercent?.lots, Decimal(string: "0.1"))

        let halfPercent = AssetContractEngine.calculatePositionSize(
            symbol: "XAUUSD",
            balance: 10_000,
            riskPercentage: Decimal(string: "0.5")!,
            entryPrice: 2000,
            stopLoss: 1990
        )
        XCTAssertEqual(halfPercent?.riskAmount, 50)
        XCTAssertEqual(halfPercent?.lots, Decimal(string: "0.05"))
    }

    // MARK: - Prop firm minor units & refunds

    func testToMinorRejectsOverflowButAllowsMaximum() throws {
        XCTAssertEqual(try PropFirmEngine.toMinor(value: "100000000", currency: "USD"), 10_000_000_000)
        XCTAssertThrowsError(try PropFirmEngine.toMinor(value: "100000000.01", currency: "USD"))
        XCTAssertThrowsError(try PropFirmEngine.toMinor(value: "92233720368547758.08", currency: "USD"))
    }

    func testPropCsvRefundRequiresMatchingExpenseCurrencyAndKind() throws {
        let header = "id,kind,firm,account_id,currency,date,amount,category,expense_id,reference,notes"
        let expense = PropEntryItem(
            id: "e1",
            firm: "Firm",
            kind: "expense",
            category: "evaluation",
            currency: "USD",
            amountMinor: 10000,
            occurredOn: "2026-01-01"
        )

        let mismatchedCurrency = """
        \(header)
        rf,refund,Firm,,EUR,2026-01-02,10,refund,e1,,
        """
        XCTAssertThrowsError(try PropFirmEngine.importPropCsv(
            csvText: mismatchedCurrency,
            preview: false,
            existingAccounts: [],
            existingEntries: [expense],
            existingReceipts: [],
            existingAudits: []
        ))

        let matching = """
        \(header)
        rf,refund,Firm,,USD,2026-01-02,10,refund,e1,,
        """
        let output = try PropFirmEngine.importPropCsv(
            csvText: matching,
            preview: false,
            existingAccounts: [],
            existingEntries: [expense],
            existingReceipts: [],
            existingAudits: []
        )
        XCTAssertEqual(output.result.imported, 1)
        XCTAssertEqual(output.entries.count, 2)
    }

    @MainActor
    func testReversalCannotExceedReceivedPayout() throws {
        let store = TradeDataStore(loadFromDisk: false)
        store.propEntries = [
            PropEntryItem(
                id: "p1",
                firm: "Firm",
                kind: "payout",
                category: "payout",
                currency: "USD",
                amountMinor: 100000,
                occurredOn: "2026-01-01"
            )
        ]
        store.propReceipts = []

        try store.addPropReceipt(item: PropReceiptItem(
            id: "r1",
            payoutId: "p1",
            kind: "receipt",
            amountMinor: 5000,
            occurredOn: "2026-01-02"
        ))

        XCTAssertThrowsError(try store.addPropReceipt(item: PropReceiptItem(
            id: "rev1",
            payoutId: "p1",
            kind: "reversal",
            amountMinor: 6000,
            occurredOn: "2026-01-03"
        )))

        XCTAssertNoThrow(try store.addPropReceipt(item: PropReceiptItem(
            id: "rev2",
            payoutId: "p1",
            kind: "reversal",
            amountMinor: 5000,
            occurredOn: "2026-01-03"
        )))
    }

    // MARK: - Currency conversion & index R-multiples

    func testCentCurrenciesConvertToReportingCurrency() {
        let ctx = CurrencyContext(reportingCurrency: "USD", rates: [:])
        XCTAssertEqual(ctx.convert(250, from: "USC", to: "USD"), Decimal(string: "2.5"))
        let rate = ctx.rate(from: "USD", to: "USC")
        XCTAssertNotNil(rate)
        XCTAssertEqual(NSDecimalNumber(decimal: rate ?? 0).doubleValue, 100, accuracy: 0.0001)
    }

    func testIndexCfdTradeRiskAllowsRMultiple() {
        let trade = Trade(
            key: "idx-1",
            accountId: "acc",
            symbol: "US30",
            assetClass: "cfd",
            direction: .long,
            status: .win,
            openedAt: Date(),
            closedAt: Date(),
            quantity: 1,
            openQuantity: 0,
            avgEntry: 43000,
            avgExit: 43100,
            grossPnl: 100,
            fees: 0,
            netPnl: 100,
            executionCount: 2,
            executionIds: [],
            stopLoss: 42900
        )
        XCTAssertEqual(TradeAnalysisEngine.tradeRisk(trade: trade), 100)
        XCTAssertEqual(TradeAnalysisEngine.tradeR(trade: trade) ?? 0, 1.0, accuracy: 0.0001)
    }

    // MARK: - Intraday curve

    func testIntradayCurveAllocatesFeesAndFallsBackToCloseDate() {
        let iso = ISO8601DateFormatter()
        let closeA = iso.date(from: "2026-04-01T12:00:00Z")!
        let exitA = iso.date(from: "2026-04-01T09:00:00Z")!
        let closeB = iso.date(from: "2026-04-01T15:00:00Z")!

        let tradeA = Trade(
            key: "a",
            accountId: "acc",
            symbol: "EURUSD",
            direction: .long,
            status: .win,
            openedAt: iso.date(from: "2026-04-01T08:00:00Z")!,
            closedAt: closeA,
            quantity: 2,
            openQuantity: 0,
            avgEntry: 1.1,
            avgExit: 1.2,
            grossPnl: 100,
            fees: 2,
            netPnl: 98,
            executionCount: 2,
            executionIds: ["e1", "e2"],
            exits: [
                ExitAttribution(executionId: "e1", grossPnl: 60, quantity: 1),
                ExitAttribution(executionId: "e2", grossPnl: 40, quantity: 1)
            ]
        )
        let tradeB = Trade(
            key: "b",
            accountId: "acc",
            symbol: "XAUUSD",
            direction: .long,
            status: .win,
            openedAt: iso.date(from: "2026-04-01T10:00:00Z")!,
            closedAt: closeB,
            quantity: 1,
            openQuantity: 0,
            avgEntry: 2000,
            avgExit: 2010,
            grossPnl: 50,
            fees: 0,
            netPnl: 50,
            executionCount: 2,
            executionIds: ["e3", "e4"],
            exits: [ExitAttribution(executionId: "missing-exec", grossPnl: 50, quantity: 1)]
        )

        let curve = FinancialMetricsEngine.intradayCurve(
            trades: [tradeA, tradeB],
            executionTimes: ["e1": exitA],
            date: "2026-04-01",
            timeZone: FinancialMetricsEngine.utcTimeZone
        )

        XCTAssertEqual(curve.count, 2)
        XCTAssertEqual(curve.first?.cumNetPnl, 59)
        XCTAssertEqual(curve.last?.cumNetPnl, 109)
    }

    // MARK: - Account-scoped execution dedup

    func testExecutionDedupIsScopedByAccount() {
        let time = Date(timeIntervalSince1970: 1_775_000_000)
        let a = Execution(
            id: "a1",
            accountId: "acc-1",
            symbol: "EURUSD",
            side: .buy,
            quantity: 1,
            price: 1.1,
            executedAt: time,
            contentHash: "same-hash"
        )
        let b = Execution(
            id: "a2",
            accountId: "acc-2",
            symbol: "EURUSD",
            side: .buy,
            quantity: 1,
            price: 1.1,
            executedAt: time,
            contentHash: "same-hash"
        )
        let duplicateA = Execution(
            id: "a3",
            accountId: "acc-1",
            symbol: "EURUSD",
            side: .buy,
            quantity: 1,
            price: 1.1,
            executedAt: time,
            contentHash: "same-hash"
        )
        XCTAssertNotEqual(a.dedupKey, b.dedupKey)

        let deduped = TradeDeduplicator.deduplicate([a, b, duplicateA])
        XCTAssertEqual(deduped.map(\.id), ["a1", "a2"])
    }

    // MARK: - MT5 ghost trade cleanup

    func testDeduplicatorDropsReconstructedMT5GhostsButKeepsManualTrades() {
        let openedAt = Date(timeIntervalSince1970: 1_775_000_000)
        let mt5Trade = Trade(
            key: "mt5_mt5-vps-01_101",
            accountId: "mt5-vps-01",
            symbol: "XAUUSD",
            direction: .long,
            status: .open,
            openedAt: openedAt,
            quantity: 1,
            openQuantity: 1,
            avgEntry: 2000,
            grossPnl: 0,
            fees: 0,
            netPnl: 0,
            executionCount: 1,
            executionIds: ["mt5-9001"]
        )
        let reconstructedGhosts = (0..<5).map { index in
            Trade(
                key: "mt5-vps-01|XAUUSD|long|2026-04-01T00:00:0\(index)Z",
                accountId: "mt5-vps-01",
                symbol: "XAUUSD",
                direction: .long,
                status: .open,
                openedAt: openedAt,
                quantity: 1,
                openQuantity: 1,
                avgEntry: 2000,
                grossPnl: 0,
                fees: 0,
                netPnl: 0,
                executionCount: 1,
                executionIds: ["mt5-\(7000 + index)"]
            )
        }
        let legacyGhostWithoutFills = Trade(
            key: "mt5-vps-01|XAUUSD|long|2026-04-01T00:00:09Z",
            accountId: "mt5-vps-01",
            symbol: "XAUUSD",
            direction: .long,
            status: .open,
            openedAt: openedAt,
            quantity: 1,
            openQuantity: 1,
            avgEntry: 2000,
            grossPnl: 0,
            fees: 0,
            netPnl: 0,
            executionCount: 0,
            executionIds: []
        )
        let manualTrade = Trade(
            key: "manual-xau-1",
            accountId: "mt5-vps-01",
            symbol: "XAUUSD",
            direction: .long,
            status: .open,
            openedAt: openedAt.addingTimeInterval(60),
            quantity: 0.5,
            openQuantity: 0.5,
            avgEntry: 2010,
            grossPnl: 0,
            fees: 0,
            netPnl: 0,
            executionCount: 1,
            executionIds: ["manual-fill-1"]
        )

        let deduped = TradeDeduplicator.deduplicate([mt5Trade, manualTrade] + reconstructedGhosts + [legacyGhostWithoutFills])
        XCTAssertEqual(Set(deduped.map(\.key)), ["mt5_mt5-vps-01_101", "manual-xau-1"])
    }

    @MainActor
    func testManualTradeCreationIsRejectedOnMT5Account() {
        let store = TradeDataStore(loadFromDisk: false)
        store.accounts = [Account(id: "mt5-vps-01", name: "MT5 VPS", broker: "Exness", kind: .sync)]
        let now = Date(timeIntervalSince1970: 1_775_000_000)
        store.addManualTrade(
            accountId: "mt5-vps-01",
            symbol: "XAUUSD",
            direction: .long,
            quantity: 1,
            entryPrice: 2000,
            exitPrice: 2010,
            openedAt: now,
            closedAt: now.addingTimeInterval(60)
        )
        XCTAssertTrue(store.trades.isEmpty)
        XCTAssertTrue(store.executions.isEmpty)
    }

    @MainActor
    func testLegacyThe5ersCleanupDoesNotMutateMT5OpenTrade() {
        let store = TradeDataStore(loadFromDisk: false)
        store.accounts = [Account(id: "mt5-vps-01", name: "MT5 VPS", broker: "Exness", kind: .sync)]
        let trade = Trade(
            key: "mt5_mt5-vps-01_101",
            accountId: "mt5-vps-01",
            symbol: "XAUUSD",
            direction: .long,
            status: .open,
            openedAt: Date(timeIntervalSince1970: 1_775_000_000),
            quantity: 1,
            openQuantity: 1,
            avgEntry: 2000,
            grossPnl: 12.5,
            fees: 1.25,
            swap: -0.5,
            netPnl: 11,
            executionCount: 1,
            executionIds: ["mt5-9001"]
        )
        store.trades = [trade]
        store.deduplicateAndCleanAccounts()
        XCTAssertEqual(store.trades.first?.status, .open)
        XCTAssertEqual(store.trades.first?.grossPnl, 12.5)
        XCTAssertEqual(store.trades.first?.fees, 1.25)
        XCTAssertEqual(store.trades.first?.netPnl, 11)
    }

    // MARK: - CSV parsing edge cases

    private func calendarComponents(_ date: Date) -> DateComponents {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar.dateComponents([.year, .month, .day, .hour, .minute], from: date)
    }

    func testStandardCSVImporterHandlesBOMDelimiterDecimalCommaAndDateOrder() {
        let csv = "\u{FEFF}symbol;side;quantity;price;fee;date\nEURUSD;buy;1,5;1,2345;0;05/04/2026 10:00:00\n"
        let preview = StandardCSVImporter.preview(
            csvText: csv,
            accountId: "acc",
            timeZone: TimeZone(identifier: "UTC")!
        )
        XCTAssertTrue(preview.isValid)
        XCTAssertEqual(preview.problems, [])
        guard let fill = preview.usableExecutions.first else {
            XCTFail("Missing execution")
            return
        }
        XCTAssertEqual(fill.quantity, Decimal(string: "1.5"))
        XCTAssertEqual(fill.price, Decimal(string: "1.2345"))
        let comps = calendarComponents(fill.executedAt)
        XCTAssertEqual(comps.day, 5)
        XCTAssertEqual(comps.month, 4)
        XCTAssertEqual(comps.hour, 10)
    }

    func testStandardCSVImporterParsesThousandsAndEuropeanFormats() {
        let csv = """
        symbol;side;quantity;price;fee;date
        AAPL;buy;1.234,0;1.234,56;0;2026-04-01 14:30:00
        AAPL;sell;1.000,5;995,5;(1,50);2026-04-01 15:30:00
        """
        let preview = StandardCSVImporter.preview(
            csvText: csv,
            accountId: "acc",
            timeZone: TimeZone(identifier: "UTC")!
        )
        XCTAssertEqual(preview.usableExecutions.count, 2)
        XCTAssertEqual(preview.usableExecutions.first?.quantity, 1234)
        XCTAssertEqual(preview.usableExecutions.first?.price, Decimal(string: "1234.56"))
        XCTAssertEqual(preview.usableExecutions.last?.quantity, Decimal(string: "1000.5"))
        XCTAssertEqual(preview.usableExecutions.last?.price, Decimal(string: "995.5"))
        XCTAssertEqual(preview.usableExecutions.last?.fee, Decimal(string: "1.5"))
    }

    func testStandardCSVImporterDoesNotDuplicateFullDateTimeColumn() {
        let csvWithOnlyTime = """
        symbol,side,quantity,price,time
        AAPL,buy,10,150,2026-04-01 14:30:00
        """
        let previewOnly = StandardCSVImporter.preview(csvText: csvWithOnlyTime, accountId: "acc")
        XCTAssertEqual(previewOnly.usableExecutions.count, 1)
        XCTAssertEqual(previewOnly.problems, [])

        let csvWithDateAndTime = """
        symbol,side,quantity,price,date,time
        AAPL,buy,10,150,2026-04-01,14:30:00
        """
        let previewBoth = StandardCSVImporter.preview(csvText: csvWithDateAndTime, accountId: "acc")
        XCTAssertEqual(previewBoth.usableExecutions.count, 1)
        XCTAssertEqual(previewBoth.problems, [])
        if let date = previewBoth.usableExecutions.first?.executedAt {
            let comps = calendarComponents(date)
            XCTAssertEqual(comps.hour, 14)
            XCTAssertEqual(comps.minute, 30)
        }
    }

    func testCSVParserDetectsBOMAndDelimiter() {
        let rows = CSVParser.parse("\u{FEFF}a;b;c\n1;\"2;3\";4\n")
        XCTAssertEqual(rows.count, 2)
        XCTAssertEqual(rows[0], ["a", "b", "c"])
        XCTAssertEqual(rows[1], ["1", "2;3", "4"])
    }
}

extension Phase3RegressionTests {
    func testSizeNeverRoundsAboveBudget() {
        XCTAssertNil(AssetContractEngine.calculatePositionSize(
            symbol: "XAUUSD", balance: 100, riskPercentage: 1, entryPrice: 2000, stopLoss: 1990
        ))
        let result = AssetContractEngine.calculatePositionSize(
            symbol: "XAUUSD", balance: 1999, riskPercentage: 1, entryPrice: 2000, stopLoss: 1990
        )
        XCTAssertEqual(result?.lots, Decimal(string: "0.01"))
        XCTAssertEqual(result?.riskAmount, 10)
    }

    func testMissingRateDefersReconstructionAndSizing() {
        let context = CurrencyContext(reportingCurrency: "USD", rates: [:])
        XCTAssertNil(AssetContractEngine.calculateGrossPnl(
            symbol: "EURGBP", direction: .long, quantity: 1, entryPrice: 0.85, exitPrice: 0.86, context: context
        ))
        XCTAssertNil(AssetContractEngine.calculatePositionSize(
            symbol: "EURGBP", balance: 10000, riskPercentage: 1, entryPrice: 0.85, stopLoss: 0.84, context: context
        ))
        let fills = [
            Execution(accountId: "a", symbol: "EURGBP", side: .buy, quantity: 1, price: 0.85, executedAt: Date(timeIntervalSince1970: 1)),
            Execution(accountId: "a", symbol: "EURGBP", side: .sell, quantity: 1, price: 0.86, executedAt: Date(timeIntervalSince1970: 2))
        ]
        XCTAssertNil(TradeReconstructionEngine.checkedRoundTrips(executions: fills, options: .init(context: context)))
    }

    func testAdvisorReplacesUnsafeVolumeUsingAccountCurrencyAndMultiplier() {
        let text = #"{"direction":"BUY","entry":2000,"stopLoss":1990,"takeProfit1":2030,"volume":"10 lots"}"#
        let engine = AIAdvisorMemoryEngine.shared
        let context = CurrencyContext(reportingCurrency: "USD", rates: ["EUR": 2])
        let sized = engine.extractCommitment(from: text, symbol: "XAUUSD", accountBalance: 10000,
                                             riskPercentage: 1, context: context, accountCurrency: "EUR", customMultiplier: 50)
        XCTAssertEqual(sized.volume, "0.40 lots (Rủi ro 100.00 EUR)")
        let small = engine.extractCommitment(from: text, symbol: "XAUUSD", accountBalance: 100,
                                             riskPercentage: 1, context: context, accountCurrency: "USD")
        XCTAssertNil(small.volume)
    }
}

extension Phase3RegressionTests {
    func testForwardDirectionExcludesIncompleteOverlappingAndForeignPlans() {
        let bars = (1...4).map { i in
            MarketBar(timestamp: Int64(i * 900_000), open: 10, high: 12, low: 9, close: 11, volume: 1)
        }
        var plan = AdvisorCommitmentRecord(symbol: "TEST", timestamp: Date(timeIntervalSince1970: 20),
                                           bias: "BUY", thesisSummary: "test")
        plan.accountId = "A"
        let restored = AIMemoryRecord.from(commitment: plan).toAdvisorCommitmentRecord()
        XCTAssertEqual(restored?.accountId, "A")
        var foreign = plan
        foreign.accountId = "B"
        func score(_ data: [MarketBar], at seconds: Double) -> MarketEvidence.Score {
            MarketEvidence.score(plans: [foreign, plan, plan], account: "A", symbol: "TEST",
                                 bars: data, now: Date(timeIntervalSince1970: seconds))
        }
        XCTAssertEqual(score(bars, at: 4499).evaluated, 0)
        XCTAssertEqual(score(bars, at: 4500).evaluated, 1)
        XCTAssertEqual(score(bars, at: 4500).correct, 1)
        XCTAssertEqual(score(bars, at: 4500).up, 1)
        XCTAssertEqual(score([bars[0], bars[2], bars[3]], at: 4500).evaluated, 0)
        XCTAssertFalse(MarketEvidence.usable(bars, interval: 900, now: Date(timeIntervalSince1970: 6000)))
        XCTAssertNotEqual(AICoachSessionStore.planKey(account: "A", symbol: "TEST"),
                          AICoachSessionStore.planKey(account: "B", symbol: "TEST"))
    }

    func testInvalidOrAbstainingPlanCannotBecomeActionable() {
        for text in [
            #"{"direction":"BUY","entry":100,"stopLoss":101,"takeProfit1":110}"#,
            #"{"direction":"SELL","entry":100,"stopLoss":101,"takeProfit1":110}"#,
            #"{"direction":"FLAT","entry":100,"stopLoss":99,"takeProfit1":110}"#,
            "Direction: BUY\nEntry: 100\nStop Loss: 99\nTP1: 110"
        ] {
            let plan = AIAdvisorMemoryEngine.shared.extractCommitment(
                from: text, symbol: "TEST", accountBalance: 10000, accountCurrency: "USD")
            XCTAssertFalse(plan.hasActionableSetup)
            XCTAssertNil(plan.volume)
        }
        XCTAssertFalse(AIReflectionTemplates.all.contains { $0.id == "prop_drawdown_guard" })
    }
}
