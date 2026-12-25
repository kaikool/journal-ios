import Foundation
import Combine

// MARK: - Provider Synchronization (Global / Supabase)
extension TradeDataStore {
    // MARK: - Sync Cancellation
    
    @MainActor
    public func cancelSync() {
        SyncManager.shared.cancelSync()
        self.isSyncing = false
        self.lastSyncSummary = "Synchronization cancelled."
        self.lastSyncError = nil
        self.objectWillChange.send()
    }
    
    // MARK: - Unified Global Synchronization
    
    public func performGlobalSync() async {
        await SyncManager.shared.performQuickSync()
    }
}
