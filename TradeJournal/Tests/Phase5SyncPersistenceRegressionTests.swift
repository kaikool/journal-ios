import XCTest
@testable import TradeJournal

final class Phase5SyncPersistenceRegressionTests: XCTestCase {

    @MainActor
    func testUpdateManualTradeMigratesAttachmentNotebookAndAssessmentIdentity() throws {
        let store = TradeDataStore(loadFromDisk: false)
        let account = store.addAccount(name: "Manual Test", currency: "USD", initialBalance: 1000)
        let openedAt = Date(timeIntervalSince1970: 1_775_000_000)
        store.addManualTrade(
            accountId: account.id,
            symbol: "AAPL",
            direction: .long,
            quantity: 10,
            entryPrice: 100,
            exitPrice: 110,
            openedAt: openedAt,
            closedAt: openedAt.addingTimeInterval(3600)
        )
        guard let originalKey = store.trades.first?.key else {
            XCTFail("Missing manual trade")
            return
        }

        let attachment = Attachment(
            ownerType: "trade",
            ownerId: originalKey,
            name: "chart.png",
            mime: "image/png",
            size: 4,
            storagePath: "attachments/trade/original/chart.png"
        )
        store.attachments = [attachment]
        let folderId = store.folders.first?.id ?? "all"
        let note = NotebookNote(folderId: folderId, title: "Entry note", tradeKey: originalKey)
        store.notebookNotes = [note]
        store.playbookAssessments = [
            PlaybookRuleAssessment(tradeKey: originalKey, playbookId: "pb-1", rule: "Risk", followed: true)
        ]

        let updatedKey = store.updateManualTrade(
            key: originalKey,
            symbol: "AAPL",
            direction: .long,
            quantity: 10,
            entryPrice: 101,
            exitPrice: 112,
            openedAt: openedAt.addingTimeInterval(60),
            closedAt: openedAt.addingTimeInterval(3660),
            fee: 2,
            notes: "Updated"
        )

        XCTAssertNotEqual(updatedKey, originalKey)
        XCTAssertTrue(store.trades.contains { $0.key == updatedKey })
        XCTAssertFalse(store.trades.contains { $0.key == originalKey })
        XCTAssertEqual(store.attachments.count, 1)
        XCTAssertEqual(store.attachments.first?.id, attachment.id)
        XCTAssertEqual(store.attachments.first?.ownerId, updatedKey)
        XCTAssertEqual(store.attachments.first?.storagePath, attachment.storagePath)
        XCTAssertEqual(store.notebookNotes.first?.tradeKey, updatedKey)
        XCTAssertEqual(store.playbookAssessments.count, 1)
        XCTAssertEqual(store.playbookAssessments.first?.tradeKey, updatedKey)
        XCTAssertTrue(store.pendingDeletedTradeKeys.contains(originalKey))
        XCTAssertEqual(store.notebookNotes.first?.id, note.id)
    }

    @MainActor
    func testResetAllDataClearsDomainStateAndTombstones() {
        let store = TradeDataStore(loadFromDisk: false)
        _ = store.addAccount(name: "Old", currency: "EUR", initialBalance: 100)
        store.attachments = [
            Attachment(
                ownerType: "trade",
                ownerId: "old-trade",
                name: "chart.png",
                mime: "image/png",
                size: 1,
                storagePath: "attachments/trade/old-trade/chart.png"
            )
        ]
        store.trades = [
            Trade(
                key: "old-trade",
                accountId: store.accounts[0].id,
                symbol: "EURUSD",
                direction: .long,
                status: .win,
                openedAt: Date(timeIntervalSince1970: 1_775_000_000),
                closedAt: Date(timeIntervalSince1970: 1_775_003_600),
                quantity: 1,
                openQuantity: 0,
                avgEntry: 1.1,
                avgExit: 1.2,
                grossPnl: 1000,
                fees: 2,
                netPnl: 998,
                executionCount: 2,
                executionIds: []
            )
        ]
        store.notebookNotes = [NotebookNote(folderId: "all", title: "Old note")]
        store.playbooks = [Playbook(name: "Old playbook")]
        store.missedTrades = [MissedTrade(symbol: "NQ", direction: "long", notes: "missed")]
        store.progressRules = [ProgressRule(title: "Old rule", stage: "evaluation")]
        store.progressChecks = []
        store.pendingDeletedTradeKeys.insert("deleted-trade")
        store.pendingDeletedExecutionIds.insert("deleted-fill")
        store.pendingDeletedAccountIds.insert("deleted-account")
        store.pendingDeletedNoteIds.insert("deleted-note")
        store.pendingDeletedJournalDates.insert("2026-04-01")
        store.pendingDeletedAttachmentIds.insert("deleted-attachment")
        store.pendingDeletedAttachmentPaths["deleted-attachment"] = "attachments/old/file"
        store.pendingDeletedMissedTradeIds.insert("deleted-missed")
        store.pendingDeletedPropAccountIds.insert("deleted-prop-account")
        store.pendingDeletedPropEntryIds.insert("deleted-prop-entry")
        store.deletedPlaybookIds.insert("deleted-playbook")
        store.deletedProgressRuleIds.insert("deleted-progress-rule")
        store.persistenceRecoveryFailed = true

        store.resetAllData()

        XCTAssertFalse(store.persistenceRecoveryFailed)
        XCTAssertEqual(store.accounts.map(\.id), ["default-acc"])
        XCTAssertEqual(store.selectedAccountId, "default-acc")
        XCTAssertTrue(store.trades.isEmpty)
        XCTAssertTrue(store.executions.isEmpty)
        XCTAssertTrue(store.attachments.isEmpty)
        XCTAssertTrue(store.notebookNotes.isEmpty)
        XCTAssertTrue(store.playbooks.isEmpty)
        XCTAssertTrue(store.missedTrades.isEmpty)
        XCTAssertTrue(store.progressRules.isEmpty)
        XCTAssertTrue(store.pendingDeletedTradeKeys.isEmpty)
        XCTAssertTrue(store.pendingDeletedExecutionIds.isEmpty)
        XCTAssertTrue(store.pendingDeletedAccountIds.isEmpty)
        XCTAssertTrue(store.pendingDeletedNoteIds.isEmpty)
        XCTAssertTrue(store.pendingDeletedJournalDates.isEmpty)
        XCTAssertTrue(store.pendingDeletedAttachmentIds.isEmpty)
        XCTAssertTrue(store.pendingDeletedAttachmentPaths.isEmpty)
        XCTAssertTrue(store.pendingDeletedMissedTradeIds.isEmpty)
        XCTAssertTrue(store.pendingDeletedPropAccountIds.isEmpty)
        XCTAssertTrue(store.pendingDeletedPropEntryIds.isEmpty)
        XCTAssertTrue(store.deletedPlaybookIds.isEmpty)
        XCTAssertTrue(store.deletedProgressRuleIds.isEmpty)
    }

    @MainActor
    func testExportTradesCsvNeutralizesSpreadsheetFormulas() {
        let store = TradeDataStore(loadFromDisk: false)
        let account = store.addAccount(name: "CSV Test", currency: "USD", initialBalance: 100)
        store.trades = [
            Trade(
                key: "csv-trade",
                accountId: account.id,
                symbol: "AAPL",
                direction: .long,
                status: .win,
                openedAt: Date(timeIntervalSince1970: 1_775_000_000),
                closedAt: Date(timeIntervalSince1970: 1_775_003_600),
                quantity: 1,
                openQuantity: 0,
                avgEntry: 100,
                avgExit: 110,
                grossPnl: 10,
                fees: 0,
                netPnl: 10,
                executionCount: 2,
                executionIds: [],
                notes: "=HYPERLINK(\"https://example.com\")",
                tags: ["+risk", "@target"]
            )
        ]

        let rows = CSVParser.parse(store.exportTradesCsv())
        guard rows.count == 2 else {
            XCTFail("Expected header and one trade row")
            return
        }
        XCTAssertEqual(rows[1][14], "'=HYPERLINK(\"https://example.com\")")
        XCTAssertEqual(rows[1][15], "'+risk;'@target")
    }

    @MainActor
    func testAccountNamespaceCollisionsDoNotBleedCurrenciesOrResolution() {
        let store = TradeDataStore(loadFromDisk: false)
        let the5ers = Account(id: "the5ers_123", name: "The5ers 123", broker: "The5ers", currency: "USD")
        let ctrader = Account(id: "ctrader_123", name: "cTrader 123", broker: "cTrader", currency: "EUR")
        store.accounts = [the5ers, ctrader]
        store.selectedAccountId = "all"
        store.trades = [
            Trade(
                key: "the5ers_trade",
                accountId: "the5ers_123",
                symbol: "EURUSD",
                direction: .long,
                status: .win,
                openedAt: Date(timeIntervalSince1970: 1_775_000_000),
                closedAt: Date(timeIntervalSince1970: 1_775_003_600),
                quantity: 1,
                openQuantity: 0,
                avgEntry: 1.1,
                avgExit: 1.2,
                grossPnl: 100,
                fees: 0,
                netPnl: 100,
                executionCount: 2,
                executionIds: []
            )
        ]

        XCTAssertEqual(store.availableCurrencies, ["USD"])
        XCTAssertFalse("the5ers_123".isEquivalentAccountId(to: "ctrader_123"))
        XCTAssertEqual(store.resolvedAccountId(for: "123"), "123")
        XCTAssertEqual(store.resolvedAccountId(for: "the5ers_123"), "the5ers_123")
    }
}

extension Phase5SyncPersistenceRegressionTests {
    @MainActor
    func testPartialSyncPreservesLastSuccessfulDate() {
        let store = TradeDataStore(loadFromDisk: false)
        let previous = store.lastSyncDate
        var context = SupabaseSyncContext()
        context.tradesCount = 3
        context.warnings = ["Attachments unavailable"]
        for background in [false, true] {
            store.recordSupabaseOutcome(context, isBackground: background)
            XCTAssertEqual(store.lastSyncDate, previous)
            XCTAssertEqual(store.lastSyncError, "Attachments unavailable")
            XCTAssertEqual(store.lastSyncSummary, "Supabase sync incomplete.")
        }
    }
}
