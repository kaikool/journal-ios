import XCTest
@testable import TradeJournal

final class Phase5UIAIRegressionTests: XCTestCase {

    // MARK: - Helpers

    private func makeTrade(
        key: String,
        accountId: String,
        status: TradeStatus,
        netPnl: Decimal,
        openedAt: Date,
        closedAt: Date? = nil,
        mae: Decimal? = nil,
        mfe: Decimal? = nil,
        maePoints: Decimal? = nil,
        mfePoints: Decimal? = nil
    ) -> Trade {
        let exitPrice: Decimal? = closedAt == nil ? nil : Decimal(110)
        return Trade(
            key: key,
            accountId: accountId,
            symbol: "P5TEST",
            direction: .long,
            status: status,
            openedAt: openedAt,
            closedAt: closedAt,
            quantity: 1,
            openQuantity: 0,
            avgEntry: 100,
            avgExit: exitPrice,
            grossPnl: netPnl,
            fees: 0,
            netPnl: netPnl,
            executionCount: 2,
            executionIds: [],
            mae: mae,
            mfe: mfe,
            maePoints: maePoints,
            mfePoints: mfePoints
        )
    }

    private func decodeObject(_ result: AIToolResult) -> [String: Any] {
        guard let data = result.outputJson.data(using: .utf8) else { return [:] }
        guard let raw = try? JSONSerialization.jsonObject(with: data),
              let object = raw as? [String: Any] else {
            return [:]
        }
        return object
    }

    @MainActor
    private func executeWithTestTrades(
        _ trades: [Trade],
        tool: AIToolName,
        argumentsJson: String
    ) async -> AIToolResult {
        let store = TradeDataStore.shared
        await store.ensureHydrated()
        let originalTrades = store.trades
        let originalSelectedAccountId = store.selectedAccountId
        let accountId = trades.first?.accountId ?? "phase5-empty-\(UUID().uuidString)"

        store.selectedAccountId = accountId
        store.trades = trades
        defer {
            store.selectedAccountId = originalSelectedAccountId
            store.trades = originalTrades
        }

        let call = AIToolCall(name: tool, argumentsJson: argumentsJson)
        return await AIToolDispatcher.execute(call: call)
    }

    // MARK: - Tool dispatcher regressions

    @MainActor
    func testQueryTradesHonorsLimit() async {
        let accountId = "phase5-limit-\(UUID().uuidString)"
        let openedAt = Date(timeIntervalSince1970: 1_600_000_000)
        let trades = [
            makeTrade(key: "l1", accountId: accountId, status: .win, netPnl: 100, openedAt: openedAt, closedAt: openedAt.addingTimeInterval(60)),
            makeTrade(key: "l2", accountId: accountId, status: .win, netPnl: 200, openedAt: openedAt, closedAt: openedAt.addingTimeInterval(60)),
            makeTrade(key: "l3", accountId: accountId, status: .win, netPnl: 300, openedAt: openedAt, closedAt: openedAt.addingTimeInterval(60)),
            makeTrade(key: "l4", accountId: accountId, status: .win, netPnl: 400, openedAt: openedAt, closedAt: openedAt.addingTimeInterval(60))
        ]

        let result = await executeWithTestTrades(trades, tool: .queryTrades, argumentsJson: "{\"limit\":2}")
        XCTAssertTrue(result.isSuccess)

        let payload = decodeObject(result)
        XCTAssertEqual(payload["totalCount"] as? Int, 2)
        XCTAssertEqual(payload["wins"] as? Int, 2)
        XCTAssertEqual(payload["winRate"] as? String, "100.0%")
    }

    @MainActor
    func testQueryTradesWinRateExcludesOpenAndBreakevenTrades() async {
        let accountId = "phase5-winrate-\(UUID().uuidString)"
        let openedAt = Date(timeIntervalSince1970: 1_600_000_000)
        let closedAt = openedAt.addingTimeInterval(120)
        let trades = [
            makeTrade(key: "w1", accountId: accountId, status: .win, netPnl: 100, openedAt: openedAt, closedAt: closedAt),
            makeTrade(key: "w2", accountId: accountId, status: .win, netPnl: 200, openedAt: openedAt, closedAt: closedAt),
            makeTrade(key: "lo", accountId: accountId, status: .loss, netPnl: -50, openedAt: openedAt, closedAt: closedAt),
            makeTrade(key: "op", accountId: accountId, status: .open, netPnl: 300, openedAt: openedAt, closedAt: nil),
            makeTrade(key: "be", accountId: accountId, status: .breakeven, netPnl: 0, openedAt: openedAt, closedAt: closedAt)
        ]

        let result = await executeWithTestTrades(trades, tool: .queryTrades, argumentsJson: "{}")
        XCTAssertTrue(result.isSuccess)

        let payload = decodeObject(result)
        XCTAssertEqual(payload["totalCount"] as? Int, 5)
        XCTAssertEqual(payload["wins"] as? Int, 2)
        XCTAssertEqual(payload["losses"] as? Int, 1)
        // 2 wins / (2 wins + 1 loss) = 66.7%, excluding the open and breakeven trades.
        XCTAssertEqual(payload["winRate"] as? String, "66.7%")
    }

    @MainActor
    func testQueryTradeExcursionsIncludesMAEAndMFEValues() async {
        let accountId = "phase5-excursion-\(UUID().uuidString)"
        let openedAt = Date(timeIntervalSince1970: 1_600_000_000)
        let closedAt = openedAt.addingTimeInterval(180)
        let trade = makeTrade(
            key: "exc-\(UUID().uuidString)",
            accountId: accountId,
            status: .win,
            netPnl: 120,
            openedAt: openedAt,
            closedAt: closedAt,
            mae: Decimal(string: "-12.5"),
            mfe: Decimal(string: "30.25"),
            maePoints: Decimal(string: "-125"),
            mfePoints: Decimal(string: "302.5")
        )

        let result = await executeWithTestTrades(
            [trade],
            tool: .queryTradeExcursions,
            argumentsJson: "{\"tradeId\":\"\(trade.key)\"}"
        )
        XCTAssertTrue(result.isSuccess)

        let payload = decodeObject(result)
        XCTAssertEqual((payload["mae"] as? NSNumber)?.doubleValue ?? .nan, -12.5, accuracy: 0.0001)
        XCTAssertEqual((payload["mfe"] as? NSNumber)?.doubleValue ?? .nan, 30.25, accuracy: 0.0001)
        XCTAssertEqual((payload["maePoints"] as? NSNumber)?.doubleValue ?? .nan, -125.0, accuracy: 0.0001)
        XCTAssertEqual((payload["mfePoints"] as? NSNumber)?.doubleValue ?? .nan, 302.5, accuracy: 0.0001)
        XCTAssertTrue(result.formattedMarkdown.contains("MAE"))
        XCTAssertTrue(result.formattedMarkdown.contains("MFE"))
    }

    // MARK: - Lesson & memory dedup regressions

    func testDeterministicLessonIdUpsertsSingleLessonAndMirroredMemory() {
        let engine = AIAdvisorMemoryEngine.shared
        let tradeKey = "phase5-trade-\(UUID().uuidString)"
        let lessonId = TraderAILesson.deterministicId(tradeKey: tradeKey)
        XCTAssertEqual(lessonId, TraderAILesson.deterministicId(tradeKey: tradeKey))
        XCTAssertNotEqual(lessonId, TraderAILesson.deterministicId(tradeKey: tradeKey, scope: "another_prompt"))
        XCTAssertEqual(engine.allMemories.filter { $0.id == lessonId }.count, 0)

        let symbol = "P5\(UUID().uuidString.prefix(4))"
        let first = TraderAILesson(
            id: lessonId,
            symbol: symbol,
            timestamp: Date().addingTimeInterval(-10),
            setupType: "BUY \(symbol)",
            mistakeTag: "FOMO",
            lesson: "First lesson",
            context: "First context"
        )
        engine.saveLesson(first)

        let second = TraderAILesson(
            id: lessonId,
            symbol: symbol,
            timestamp: Date(),
            setupType: "BUY \(symbol)",
            mistakeTag: "FOMO",
            lesson: "Updated lesson",
            context: "Updated context"
        )
        engine.saveLesson(second)

        let matchingLessons = engine.getRelevantLessons(for: symbol, limit: 20).filter { $0.id == lessonId }
        XCTAssertEqual(matchingLessons.count, 1)
        XCTAssertEqual(matchingLessons.first?.lesson, "Updated lesson")

        let matchingMemories = engine.allMemories.filter { $0.id == lessonId }
        XCTAssertEqual(matchingMemories.count, 1)
        XCTAssertEqual(matchingMemories.first?.content, "Updated lesson")

        engine.deleteMemory(id: lessonId)
        XCTAssertNil(engine.getMemory(id: lessonId))
    }

    func testDeleteMemoryTombstonePersistsUntilExplicitResave() {
        let engine = AIAdvisorMemoryEngine.shared
        let id = "phase5-memory-\(UUID().uuidString)"
        let record = AIMemoryRecord(
            id: id,
            category: .preference,
            symbol: "P5TEST",
            title: "Tombstone regression",
            content: "Delete should persist a local tombstone",
            status: .active,
            sourceType: .manual
        )

        engine.saveMemory(record)
        XCTAssertNotNil(engine.getMemory(id: id))

        engine.deleteMemory(id: id)
        XCTAssertNil(engine.getMemory(id: id))
        let tombstoneKey = "ai_advisor_deleted_memory_ids_v1"
        let storedAfterDelete = Set(UserDefaults.standard.stringArray(forKey: tombstoneKey) ?? [])
        XCTAssertTrue(storedAfterDelete.contains(id))

        // An explicit local save is a new user action and clears the tombstone.
        engine.saveMemory(record)
        XCTAssertNotNil(engine.getMemory(id: id))
        XCTAssertEqual(engine.allMemories.filter { $0.id == id }.count, 1)
        let storedAfterResave = Set(UserDefaults.standard.stringArray(forKey: tombstoneKey) ?? [])
        XCTAssertFalse(storedAfterResave.contains(id))

        engine.deleteMemory(id: id)
        XCTAssertNil(engine.getMemory(id: id))
    }
}
