import Foundation
import Combine

final class SupabaseSyncRunTracker: @unchecked Sendable {
    static let shared = SupabaseSyncRunTracker()
    private let lock = NSLock()
    private var currentRunID: UUID?

    func begin() -> UUID {
        lock.lock()
        defer { lock.unlock() }
        let id = UUID()
        currentRunID = id
        return id
    }

    /// Returns true while this run is still the active one.
    func isCurrent(_ id: UUID) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return currentRunID == id
    }

    /// Returns true when this run is still the active one and should clear shared task state.
    func finish(_ id: UUID) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard currentRunID == id else { return false }
        currentRunID = nil
        return true
    }

    func reset() {
        lock.lock()
        defer { lock.unlock() }
        currentRunID = nil
    }
}

// MARK: - Remote Synchronization Extension
extension TradeDataStore {
    
    nonisolated public static func isCancellation(_ error: Error) -> Bool {
        if error is CancellationError { return true }
        let ns = error as NSError
        if ns.domain == NSURLErrorDomain && ns.code == NSURLErrorCancelled { return true }
        let desc = error.localizedDescription.lowercased()
        if desc.contains("cancelled") || desc.contains("canceled") { return true }
        return false
    }
    
    nonisolated public static func isSameAccountId(_ a: String, _ b: String) -> Bool {
        a.isEquivalentAccountId(to: b)
    }
    
    // MARK: - Supabase Synchronization
    
    public func syncWithSupabase(isBackground: Bool = false) async {
        guard SupabaseService.shared.isConfigured else {
            AppLogger.info("Supabase credentials not configured in settings, running in local-first mode.")
            return
        }
        guard SupabaseService.shared.hasAuthenticatedSession else {
            AppLogger.info("Supabase configured but no authenticated session; skipping remote sync.")
            if !isBackground {
                await MainActor.run {
                    self.lastSyncError = "Sign in to your Supabase account to sync data."
                }
            }
            return
        }
        guard !persistenceRecoveryFailed else {
            AppLogger.warning("Skipping Supabase sync because local persistence recovery failed.")
            return
        }

        if let active = activeSupabaseSyncTask {
            if !isBackground {
                isSyncing = true
                await active.value
                if activeSupabaseSyncTask == nil {
                    isSyncing = false
                }
            } else {
                await active.value
            }
            return
        }

        let runID = SupabaseSyncRunTracker.shared.begin()
        let task = Task<Void, Never> { @MainActor [weak self] in
            guard let self else { return }
            await self.performSupabaseSync(isBackground: isBackground, runID: runID)
        }
        activeSupabaseSyncTask = task
        await task.value
        if SupabaseSyncRunTracker.shared.finish(runID) {
            activeSupabaseSyncTask = nil
        }
    }

    private func performSupabaseSync(isBackground: Bool, runID: UUID) async {
        if !isBackground {
            await MainActor.run {
                self.isSyncing = true
                self.lastSyncError = nil
            }
        }
        defer {
            if !isBackground && SupabaseSyncRunTracker.shared.isCurrent(runID) {
                self.isSyncing = false
            }
        }
        
        var ctx = SupabaseSyncContext()

        await flushPendingRemoteDeletions()
        guard await syncSupabaseAccounts(&ctx), !Task.isCancelled else { return }
        guard await syncSupabaseTrades(&ctx), !Task.isCancelled else { return }
        guard await syncSupabaseExecutions(&ctx), !Task.isCancelled else { return }
        guard await syncSupabasePlaybooks(&ctx), !Task.isCancelled else { return }
        guard await syncSupabaseJournalDays(&ctx), !Task.isCancelled else { return }
        guard await syncSupabasePropAccounts(&ctx), !Task.isCancelled else { return }
        guard await syncSupabasePropEntries(&ctx), !Task.isCancelled else { return }
        guard await syncSupabasePropReceipts(&ctx), !Task.isCancelled else { return }
        guard await syncSupabasePropAudits(&ctx), !Task.isCancelled else { return }
        guard await syncSupabaseAttachmentsSettingsAndNotebook(&ctx), !Task.isCancelled else { return }
        guard await syncSupabaseProgressRoutines(&ctx), !Task.isCancelled else { return }
        guard await syncSupabaseMissedTrades(&ctx), !Task.isCancelled else { return }

        // 10. Synchronize Economic Calendar Archive with Supabase asynchronously without blocking trade store
        Task.detached(priority: .utility) {
            await ForexFactoryService.shared.syncWithSupabase()
        }

        // 11. Synchronize AI Long-Term Memories with Supabase asynchronously
        Task.detached(priority: .utility) {
            await AIAdvisorMemoryEngine.shared.syncWithRemote()
        }

        if Task.isCancelled || !SupabaseSyncRunTracker.shared.isCurrent(runID) {
            if !isBackground {
                await MainActor.run {
                    if SupabaseSyncRunTracker.shared.isCurrent(runID) {
                        self.isSyncing = false
                    }
                }
            }
            return
        }

        let totalRecords = ctx.accountsCount + ctx.tradesCount + ctx.executionsCount + ctx.propCount
        deduplicateAndCleanAccounts()
        if isBackground {
            performSaveToDiskAsync()
        } else {
            saveToDisk(immediate: true)
        }

        // A finished cloud sync counts as a sync even when it runs outside SyncManager (background
        // backup, a connection test, restore), so "Last sync" reflects it too.
        await MainActor.run {
            guard SupabaseSyncRunTracker.shared.isCurrent(runID) else { return }
            self.lastSyncDate = Date()
        }
        
        if !isBackground {
            await MainActor.run {
                guard SupabaseSyncRunTracker.shared.isCurrent(runID) else { return }
                if totalRecords > 0 {
                    var summary = "Supabase sync successful: Downloaded \(ctx.accountsCount) accounts, \(ctx.tradesCount) trades, \(ctx.executionsCount) executions, \(ctx.propCount) prop accounts."
                    if !ctx.warnings.isEmpty {
                        summary += " (Warnings: \(ctx.warnings.joined(separator: "; ")))"
                    }
                    self.lastSyncSummary = summary
                    self.lastSyncError = nil
                } else if !ctx.warnings.isEmpty {
                    self.lastSyncError = ctx.warnings.joined(separator: "\n")
                } else {
                    self.lastSyncSummary = "Supabase connection successful. Local and cloud data are synchronized (0 new records)."
                    self.lastSyncError = nil
                }
                self.isSyncing = false
            }
        }
        AppLogger.info("Supabase sync completed (isBackground=\(isBackground)): Accounts=\(ctx.accountsCount), Trades=\(ctx.tradesCount), Executions=\(ctx.executionsCount)")
    }
}
