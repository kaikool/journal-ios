import Foundation
import Combine

/// Central reactive data store managing accounts, trades, executions, notes, playbooks, and prop accounts.
@MainActor
public final class TradeDataStore: ObservableObject {
    public static let shared = TradeDataStore()
    
    @Published public var accounts: [Account] = [] {
        didSet { invalidatePerformanceCaches() }
    }
    @Published public var executions: [Execution] = [] {
        didSet { invalidatePerformanceCaches() }
    }
    @Published public var trades: [Trade] = [] {
        didSet {
            invalidatePerformanceCaches()
            // Schedule daily journal review only when trades actually change
            AppNotificationCoordinator.shared.scheduleDailyJournalReview(
                trades: trades,
                timeZone: AppEnvironment.shared.currentTimeZone
            )
        }
    }
    @Published public var selectedAccountId: String = "default-acc" {
        didSet { invalidatePerformanceCaches() }
    }
    @Published public var selectedTimeRange: JournalTimeRange = .all {
        didSet { invalidatePerformanceCaches() }
    }
    public private(set) var cacheVersion: Int = 0
    @Published public var defaults: JournalDefaults = .empty
    @Published public var multipliers: [String: Decimal] = [:]
    @Published public var folders: [NotebookFolder] = []
    @Published public var notebookNotes: [NotebookNote] = []
    @Published public var journalDays: [String: String] = [:]
    @Published public var propAccounts: [PropAccountItem] = []
    @Published public var propEntries: [PropEntryItem] = []
    @Published public var propReceipts: [PropReceiptItem] = []
    @Published public var propAudits: [PropAuditItem] = []
    @Published public var attachments: [Attachment] = []
    @Published public var playbooks: [Playbook] = []
    @Published public var playbookAssessments: [PlaybookRuleAssessment] = []
    public var deletedPlaybookIds: Set<String> = []
    public var deletedProgressRuleIds: Set<String> = []
    @Published public var calendarNotes: [String: JournalNote] = [:]
    @Published public var missedTrades: [MissedTrade] = []
    @Published public var progressRules: [ProgressRule] = []
    @Published public var progressChecks: [ProgressCheck] = []
    @Published public var generalSettings: GeneralSettingsConfig = .default
    @Published public var currencyConversion: CurrencyConversion = .default
    @Published public var marketConnections: MarketConnectionConfig = .default
    @Published public var aiSettings: AiSettingsConfig = .default {
        didSet {
            if !isApplyingLoadedSettings {
                aiSettingsUpdatedAt = Date()
            }
        }
    }
    public var aiSettingsUpdatedAt: Date? = nil
    @Published public var isSyncing: Bool = false
    @Published public var lastSyncError: String? = nil
    @Published public var lastSyncSummary: String? = nil
    /// Kept across launches, so the side panel can still say when the data was last synced after a
    /// restart in which no sync has run yet.
    @Published public var lastSyncDate: Date? = UserDefaults.standard.object(forKey: "tradejournal.lastSyncDate") as? Date {
        didSet {
            if let lastSyncDate {
                UserDefaults.standard.set(lastSyncDate, forKey: "tradejournal.lastSyncDate")
            } else {
                UserDefaults.standard.removeObject(forKey: "tradejournal.lastSyncDate")
            }
        }
    }
    @Published public internal(set) var isLoaded: Bool = false
    
    internal var executionHashes: Set<String> = []
    internal var hydrationTask: Task<Void, Never>? = nil
    internal var saveDebounceTask: Task<Void, Never>? = nil
    internal var saveGeneration: UInt64 = 0

    /// Local tombstones for entities deleted while offline or before remote deletion succeeded.
    /// Prevents the next sync from re-importing deleted rows and retries the remote delete.
    public var pendingDeletedTradeKeys: Set<String> = []
    public var pendingDeletedExecutionIds: Set<String> = []
    public var pendingDeletedAccountIds: Set<String> = []
    public var pendingDeletedNoteIds: Set<String> = []
    public var pendingDeletedJournalDates: Set<String> = []
    public var pendingDeletedAttachmentIds: Set<String> = []
    public var pendingDeletedAttachmentPaths: [String: String] = [:]
    public var pendingDeletedMissedTradeIds: Set<String> = []
    public var pendingDeletedPropAccountIds: Set<String> = []
    public var pendingDeletedPropEntryIds: Set<String> = []

    internal var isApplyingLoadedSettings = false
    internal var persistenceRecoveryFailed = false
    internal var activeSupabaseSyncTask: Task<Void, Never>? = nil
    internal let persistenceEnabled: Bool
    internal let storeId = UUID()
    
    // MARK: - Performance Caching
    internal var _cachedFilteredTrades: [Trade]? = nil
    internal var _cachedFilteredTradesAccountId: String? = nil
    internal var _cachedVisibleAccounts: [Account]? = nil
    internal var _cachedVisibleAccountIds: Set<String>? = nil
    internal var _cachedActiveAccounts: [Account]? = nil
    internal var _cachedMostRecentActiveAccount: Account? = nil
    internal var _cachedMostRecentActiveAccountValid: Bool = false
    internal var activePropAccountIdsCache: Set<String>? = nil
    internal var inactivePropAccountIdsCache: Set<String>? = nil
    
    public func invalidatePerformanceCaches() {
        _cachedFilteredTrades = nil
        _cachedFilteredTradesAccountId = nil
        _cachedVisibleAccounts = nil
        _cachedVisibleAccountIds = nil
        _cachedActiveAccounts = nil
        _cachedMostRecentActiveAccount = nil
        _cachedMostRecentActiveAccountValid = false
        activePropAccountIdsCache = nil
        inactivePropAccountIdsCache = nil
        cacheVersion &+= 1
    }
    
    internal var persistenceUrl: URL {
        guard persistenceEnabled else {
            return FileManager.default.temporaryDirectory
                .appendingPathComponent("trade_journal_disabled_\(storeId.uuidString).json")
        }
        let baseDir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first ?? FileManager.default.temporaryDirectory
        return baseDir.appendingPathComponent("trade_journal_store_v1.json")
    }
    
    internal var backupPersistenceUrl: URL {
        guard persistenceEnabled else {
            return FileManager.default.temporaryDirectory
                .appendingPathComponent("trade_journal_disabled_\(storeId.uuidString).json.bak")
        }
        let baseDir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first ?? FileManager.default.temporaryDirectory
        return baseDir.appendingPathComponent("trade_journal_store_v1.json.bak")
    }
    
    /// Creates a store instance.
    /// - Parameters:
    ///   - loadFromDisk: When false the store starts empty and never touches the persistence
    ///     layer. Used by tests that need an isolated store.
    ///   - loadSynchronously: When true the persisted state is loaded synchronously instead of
    ///     hydrating in the background.
    public init(loadFromDisk: Bool = true, loadSynchronously: Bool = false) {
        self.persistenceEnabled = loadFromDisk
        self.folders = NotebookEngine.defaultSystemFolders
        if !loadFromDisk {
            isLoaded = true
        } else if loadSynchronously {
            loadFromDiskSync()
        } else {
            loadFromDiskAsync()
        }
    }
    
    /// Asynchronously awaits completion of the background disk hydration
    public func ensureHydrated() async {
        if isLoaded { return }
        if let task = hydrationTask {
            _ = await task.value
        } else {
            loadFromDiskAsync()
            _ = await hydrationTask?.value
        }
    }
    
}