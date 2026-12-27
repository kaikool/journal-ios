import Foundation

#if canImport(UIKit)
import UIKit
#endif

/// Serializes disk writes so an older snapshot can never overwrite a newer one.
/// Generation tracking is scoped per store instance so independent stores never skip each other's saves.
private actor StoreDiskWriter {
    static let shared = StoreDiskWriter()
    private var latestGenerationByStore: [UUID: UInt64] = [:]

    func enqueue(
        storeId: UUID,
        generation: UInt64,
        store: TradeDataStore.PersistedStore,
        primaryUrl: URL,
        backupUrl: URL,
        onFinish: @escaping @Sendable () -> Void
    ) {
        let latestGeneration = latestGenerationByStore[storeId] ?? 0
        guard generation >= latestGeneration else {
            onFinish()
            return
        }
        latestGenerationByStore[storeId] = generation
        TradeDataStore.writeStoreToDisk(store, primaryUrl: primaryUrl, backupUrl: backupUrl)
        onFinish()
    }
}

#if os(iOS)
/// Thread-safe holder for a UIKit background task identifier. It can be captured immutably by
/// detached save closures while guaranteeing `endBackgroundTask` runs on the main actor.
private final class BackgroundSaveTaskHandle: @unchecked Sendable {
    private let lock = NSLock()
    private var taskId: UIBackgroundTaskIdentifier = .invalid
    private var didEnd = false

    private func finish(_ id: UIBackgroundTaskIdentifier) {
        guard id != .invalid else { return }
        Task { @MainActor in
            UIApplication.shared.endBackgroundTask(id)
        }
    }

    func set(_ id: UIBackgroundTaskIdentifier) {
        lock.lock()
        if didEnd {
            lock.unlock()
            finish(id)
            return
        }
        taskId = id
        lock.unlock()
    }

    func end() {
        lock.lock()
        guard !didEnd else {
            lock.unlock()
            return
        }
        didEnd = true
        let id = taskId
        taskId = .invalid
        lock.unlock()
        finish(id)
    }

    /// Ends the background task from UIKit's expiration handler, hopping the UIKit call to the main actor.
    func endFromExpirationHandler() {
        end()
    }
}
#endif

extension TradeDataStore {
    // MARK: - Local Persistence
    
    internal struct PersistedStore: Codable, Sendable {
        static let currentSchemaVersion = 2
        let schemaVersion: Int?
        let accounts: [Account]
        let executions: [Execution]
        let trades: [Trade]
        let selectedAccountId: String
        let defaults: JournalDefaults
        let multipliers: [String: Decimal]?
        let folders: [NotebookFolder]?
        let notebookNotes: [NotebookNote]?
        let journalDays: [String: String]?
        let propAccounts: [PropAccountItem]?
        let propEntries: [PropEntryItem]?
        let propReceipts: [PropReceiptItem]?
        let propAudits: [PropAuditItem]?
        let attachments: [Attachment]?
        let playbooks: [Playbook]?
        let playbookAssessments: [PlaybookRuleAssessment]?
        let calendarNotes: [String: JournalNote]?
        let missedTrades: [MissedTrade]?
        let progressRules: [ProgressRule]?
        let progressChecks: [ProgressCheck]?
        let generalSettings: GeneralSettingsConfig?
        let currencyConversion: CurrencyConversion?
        let marketConnections: MarketConnectionConfig?
        let aiSettings: AiSettingsConfig?
        let deletedPlaybookIds: [String]?
        let deletedProgressRuleIds: [String]?
        let pendingDeletedTradeKeys: [String]?
        let pendingDeletedExecutionIds: [String]?
        let pendingDeletedAccountIds: [String]?
        var aiSettingsUpdatedAt: Date? = nil
        var pendingDeletedNoteIds: [String]? = nil
        var pendingDeletedJournalDates: [String]? = nil
        var pendingDeletedAttachmentIds: [String]? = nil
        var pendingDeletedAttachmentPaths: [String: String]? = nil
        var pendingDeletedMissedTradeIds: [String]? = nil
        var pendingDeletedPropAccountIds: [String]? = nil
        var pendingDeletedPropEntryIds: [String]? = nil
    }
    
    /// Snapshots in-memory state into an immutable value-type instantly on the main actor (< 1ms).
    private func snapshotStore() -> PersistedStore {
        PersistedStore(
            schemaVersion: PersistedStore.currentSchemaVersion,
            accounts: accounts,
            executions: executions,
            trades: trades,
            selectedAccountId: selectedAccountId,
            defaults: defaults,
            multipliers: multipliers,
            folders: folders,
            notebookNotes: notebookNotes,
            journalDays: journalDays,
            propAccounts: propAccounts,
            propEntries: propEntries,
            propReceipts: propReceipts,
            propAudits: propAudits,
            attachments: attachments,
            playbooks: playbooks,
            playbookAssessments: playbookAssessments,
            calendarNotes: calendarNotes,
            missedTrades: missedTrades,
            progressRules: progressRules,
            progressChecks: progressChecks,
            generalSettings: generalSettings,
            currencyConversion: currencyConversion,
            marketConnections: marketConnections,
            aiSettings: aiSettings,
            deletedPlaybookIds: Array(deletedPlaybookIds),
            deletedProgressRuleIds: Array(deletedProgressRuleIds),
            pendingDeletedTradeKeys: Array(pendingDeletedTradeKeys),
            pendingDeletedExecutionIds: Array(pendingDeletedExecutionIds),
            pendingDeletedAccountIds: Array(pendingDeletedAccountIds),
            aiSettingsUpdatedAt: aiSettingsUpdatedAt,
            pendingDeletedNoteIds: Array(pendingDeletedNoteIds),
            pendingDeletedJournalDates: Array(pendingDeletedJournalDates),
            pendingDeletedAttachmentIds: Array(pendingDeletedAttachmentIds),
            pendingDeletedAttachmentPaths: pendingDeletedAttachmentPaths,
            pendingDeletedMissedTradeIds: Array(pendingDeletedMissedTradeIds),
            pendingDeletedPropAccountIds: Array(pendingDeletedPropAccountIds),
            pendingDeletedPropEntryIds: Array(pendingDeletedPropEntryIds)
        )
    }
    
    /// High-performance asynchronous persistence.
    /// NEVER blocks the main runloop with synchronous JSON serialization or disk writes.
    public func saveToDisk(immediate: Bool = false) {
        guard persistenceEnabled else { return }
        guard isLoaded else {
            AppLogger.warning("Skipping saveToDisk because store is not yet loaded.")
            return
        }
        guard !persistenceRecoveryFailed else {
            AppLogger.warning("Skipping saveToDisk because prior persisted state could not be recovered.")
            return
        }
        
        saveDebounceTask?.cancel()
        saveDebounceTask = nil
        
        if immediate {
            performSaveToDiskAsync(isBackgroundTrigger: false)
        } else {
            saveDebounceTask = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 350_000_000)
                guard !Task.isCancelled, let self = self else { return }
                self.performSaveToDiskAsync(isBackgroundTrigger: false)
            }
        }
    }
    
    /// Snapshots in-memory state and offloads JSON encoding and atomic disk I/O to a background thread.
    /// Uses iOS background task protection when triggered during app suspension.
    public func performSaveToDiskAsync(isBackgroundTrigger: Bool = false) {
        guard persistenceEnabled, isLoaded, !persistenceRecoveryFailed else { return }
        let store = snapshotStore()
        let primaryUrl = persistenceUrl
        let backupUrl = backupPersistenceUrl
        
        #if os(iOS)
        let backgroundTaskHandle = BackgroundSaveTaskHandle()
        if isBackgroundTrigger || UIApplication.shared.applicationState == .background {
            let taskId = UIApplication.shared.beginBackgroundTask(withName: "SaveTradeJournalStore") {
                backgroundTaskHandle.endFromExpirationHandler()
            }
            backgroundTaskHandle.set(taskId)
        }
        #endif
        
        saveGeneration &+= 1
        let generation = saveGeneration
        let storeId = self.storeId

        Task.detached(priority: .utility) {
            await StoreDiskWriter.shared.enqueue(
                storeId: storeId,
                generation: generation,
                store: store,
                primaryUrl: primaryUrl,
                backupUrl: backupUrl
            ) {
                #if os(iOS)
                backgroundTaskHandle.end()
                #endif
            }
        }
    }
    
    /// How long a backup stays valid before the next save rotates it.
    fileprivate static let backupRotationInterval: TimeInterval = 3600

    nonisolated static func writeStoreToDisk(_ store: PersistedStore, primaryUrl: URL, backupUrl: URL) {
        do {
            let data = try JSONEncoder().encode(store)
            
            // The backup is rotated at most once an hour. Decoding the previous file on every save doubled
            // the disk work of each realtime update.
            let fileManager = FileManager.default
            var backupIsFresh = false
            if let attributes = try? fileManager.attributesOfItem(atPath: backupUrl.path),
               let modified = attributes[.modificationDate] as? Date {
                backupIsFresh = Date().timeIntervalSince(modified) < Self.backupRotationInterval
            }
            if !backupIsFresh,
               fileManager.fileExists(atPath: primaryUrl.path),
               let existing = try? Data(contentsOf: primaryUrl),
               (try? JSONDecoder().decode(PersistedStore.self, from: existing)) != nil {
                do {
                    try existing.write(to: backupUrl, options: .atomic)
                } catch {
                    AppLogger.error("Backup refresh failed: \(error.localizedDescription)")
                }
            }
            
            try data.write(to: primaryUrl, options: .atomic)
        } catch {
            AppLogger.error("Failed to save store to disk: \(error.localizedDescription)")
        }
    }
    
    nonisolated internal static func decodeStoreFromDisk(primaryUrl: URL, backupUrl: URL) -> (store: PersistedStore, hashes: Set<String>)? {
        // 1. Try decoding primary file
        if FileManager.default.fileExists(atPath: primaryUrl.path) {
            do {
                let data = try Data(contentsOf: primaryUrl)
                let store = try JSONDecoder().decode(PersistedStore.self, from: data)
                let hashes = Set(store.executions.filter { !$0.contentHash.isEmpty }.map(\.dedupKey))
                return (store, hashes)
            } catch {
                AppLogger.error("Failed to decode primary store at \(primaryUrl.path): \(error.localizedDescription)")
                
                // Quarantine corrupted file to avoid permanent loss
                let corruptPath = primaryUrl.deletingLastPathComponent().appendingPathComponent("trade_journal_corrupt_\(Int(Date().timeIntervalSince1970)).json")
                try? FileManager.default.copyItem(at: primaryUrl, to: corruptPath)
                AppLogger.warning("Quarantined corrupted primary store to \(corruptPath.lastPathComponent)")
            }
        }
        
        // 2. Try decoding backup file (.bak)
        if FileManager.default.fileExists(atPath: backupUrl.path) {
            do {
                let data = try Data(contentsOf: backupUrl)
                let store = try JSONDecoder().decode(PersistedStore.self, from: data)
                let hashes = Set(store.executions.filter { !$0.contentHash.isEmpty }.map(\.dedupKey))
                AppLogger.info("Successfully recovered store from backup file (.bak).")
                return (store, hashes)
            } catch {
                AppLogger.error("Backup file also failed to decode: \(error.localizedDescription)")
            }
        }
        
        return nil
    }
    
    /// Asynchronously hydrates the store from disk on a background thread without freezing the main runloop
    public func loadFromDiskAsync() {
        guard persistenceEnabled else {
            isLoaded = true
            return
        }
        guard !isLoaded, hydrationTask == nil else { return }
        
        let url = persistenceUrl
        let bakUrl = backupPersistenceUrl
        hydrationTask = Task { @MainActor [weak self] in
            guard let self = self else { return }
            
            let decoded = await Task.detached(priority: .userInitiated) { () -> (store: PersistedStore, hashes: Set<String>)? in
                Self.decodeStoreFromDisk(primaryUrl: url, backupUrl: bakUrl)
            }.value
            
            if let result = decoded {
                self.applyLoadedStore(result.store, executionHashes: result.hashes)
            } else if FileManager.default.fileExists(atPath: url.path) || FileManager.default.fileExists(atPath: bakUrl.path) {
                self.persistenceRecoveryFailed = true
                AppLogger.error("No recoverable persisted store found; preserving existing files and skipping mutations.")
            }
            self.isLoaded = true
            self.postHydrationSetup()
        }
    }
    
    public func loadFromDisk() {
        loadFromDiskAsync()
    }
    
    public func loadFromDiskSync() {
        guard persistenceEnabled else {
            isLoaded = true
            return
        }
        if let result = Self.decodeStoreFromDisk(primaryUrl: persistenceUrl, backupUrl: backupPersistenceUrl) {
            applyLoadedStore(result.store, executionHashes: result.hashes)
        } else if FileManager.default.fileExists(atPath: persistenceUrl.path) || FileManager.default.fileExists(atPath: backupPersistenceUrl.path) {
            persistenceRecoveryFailed = true
            AppLogger.error("No recoverable persisted store found; preserving existing files and skipping mutations.")
        }
        isLoaded = true
        postHydrationSetup()
    }
    
    private func applyLoadedStore(_ store: PersistedStore, executionHashes: Set<String>) {
        self.accounts = store.accounts
        self.executions = store.executions
        self.trades = store.trades
        self.selectedAccountId = store.selectedAccountId
        self.defaults = store.defaults
        self.multipliers = store.multipliers ?? [:]
        self.folders = store.folders ?? NotebookEngine.defaultSystemFolders
        self.notebookNotes = store.notebookNotes ?? []
        self.journalDays = store.journalDays ?? [:]
        self.propAccounts = store.propAccounts ?? []
        self.propEntries = store.propEntries ?? []
        self.propReceipts = store.propReceipts ?? []
        self.propAudits = store.propAudits ?? []
        self.attachments = store.attachments ?? []
        self.playbooks = store.playbooks ?? []
        self.playbookAssessments = store.playbookAssessments ?? []
        self.deletedPlaybookIds = Set(store.deletedPlaybookIds ?? [])
        self.deletedProgressRuleIds = Set(store.deletedProgressRuleIds ?? [])
        self.pendingDeletedTradeKeys = Set(store.pendingDeletedTradeKeys ?? [])
        self.pendingDeletedExecutionIds = Set(store.pendingDeletedExecutionIds ?? [])
        self.pendingDeletedAccountIds = Set(store.pendingDeletedAccountIds ?? [])
        self.pendingDeletedNoteIds = Set(store.pendingDeletedNoteIds ?? [])
        self.pendingDeletedJournalDates = Set(store.pendingDeletedJournalDates ?? [])
        self.pendingDeletedAttachmentIds = Set(store.pendingDeletedAttachmentIds ?? [])
        self.pendingDeletedAttachmentPaths = store.pendingDeletedAttachmentPaths ?? [:]
        self.pendingDeletedMissedTradeIds = Set(store.pendingDeletedMissedTradeIds ?? [])
        self.pendingDeletedPropAccountIds = Set(store.pendingDeletedPropAccountIds ?? [])
        self.pendingDeletedPropEntryIds = Set(store.pendingDeletedPropEntryIds ?? [])
        self.calendarNotes = store.calendarNotes ?? [:]
        self.missedTrades = store.missedTrades ?? []
        let rawRules = store.progressRules ?? Self.defaultProgressRules
        self.progressRules = rawRules.filter { !self.deletedProgressRuleIds.contains($0.id) }
        let rawChecks = store.progressChecks ?? []
        self.progressChecks = rawChecks.filter { !self.deletedProgressRuleIds.contains($0.ruleId) }
        self.generalSettings = store.generalSettings ?? .default
        self.currencyConversion = store.currencyConversion ?? .default
        self.marketConnections = store.marketConnections ?? .default
        self.isApplyingLoadedSettings = true
        self.aiSettings = store.aiSettings ?? .default
        self.isApplyingLoadedSettings = false
        self.aiSettingsUpdatedAt = store.aiSettingsUpdatedAt
        self.executionHashes = executionHashes
        invalidatePerformanceCaches()
        
        AppLogger.info("Loaded \(store.accounts.count) accounts, \(store.executions.count) executions, \(self.notebookNotes.count) notes, \(self.propAccounts.count) prop accounts, \(self.attachments.count) attachments from persistent disk.")
    }
    
    private func postHydrationSetup() {
        if persistenceRecoveryFailed {
            AppLogger.warning("Skipping post-hydration mutations; awaiting explicit recovery/reset.")
            return
        }
        if accounts.isEmpty {
            createInitialDefaultAccount()
        } else {
            let defaultReferenced = trades.contains { $0.accountId == "default-acc" } ||
                executions.contains { $0.accountId == "default-acc" } ||
                propAccounts.contains { $0.journalAccountId == "default-acc" || $0.id == "default-acc" } ||
                selectedAccountId == "default-acc"
            if !defaultReferenced && accounts.contains(where: { $0.id != "default-acc" }) {
                accounts.removeAll(where: { $0.id == "default-acc" })
            }
        }
        
        if folders.isEmpty {
            folders = NotebookEngine.defaultSystemFolders
        }
        if selectedAccountId != "all" && (selectedAccountId.isEmpty || !accounts.contains(where: { $0.id == selectedAccountId || TradeDataStore.isSameAccountId($0.id, selectedAccountId) })) {
            selectedAccountId = mostRecentActiveAccount?.id ?? visibleAccounts.first?.id ?? accounts.first?.id ?? "all"
        }
        
        deduplicateAndCleanAccounts()
        // Rebuild trades for non-MT5 accounts that have imported executions but no reconstructed trades.
        for acc in accounts where !isMT5BackedAccount(acc.id) {
            let hasTrades = trades.contains { accountMatches($0.accountId, acc.id) }
            let hasExecutions = executions.contains { accountMatches($0.accountId, acc.id) }
            if !hasTrades && hasExecutions {
                rebuildAccount(accountId: acc.id)
            }
        }
        
        let tradeCountBeforeDedup = trades.count
        deduplicateTrades()
        if trades.count != tradeCountBeforeDedup {
            saveToDisk()
        }
        refreshActiveAccountCache()
        if selectedAccountId != "all" && (selectedAccountId.isEmpty || !accounts.contains(where: { $0.id == selectedAccountId || TradeDataStore.isSameAccountId($0.id, selectedAccountId) })) {
            selectedAccountId = mostRecentActiveAccount?.id ?? visibleAccounts.first?.id ?? accounts.first?.id ?? "all"
        }
        // Automatically mine behavioral leaks across all trade history in the backend and sync into TraderProfile
        // The passes over the whole history run after the first frame, so the launch screen is not
        // held back by work that grows with the number of trades.
        Task { @MainActor [weak self] in
            await Task.yield()
            guard let self else { return }
            TraderBehaviorMiningEngine.mineAndSyncToProfile(dataStore: self)
            self.healAndSanitizeAllTrades()
        }
        invalidatePerformanceCaches()
        if SupabaseService.shared.isConfigured {
            Task { [weak self] in
                await self?.syncWithSupabase(isBackground: true)
            }
        }
    }
}