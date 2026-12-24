import Foundation

// MARK: - Supabase Realtime Incremental Merge
extension TradeDataStore {

    /// Applies an incoming Realtime INSERT/UPDATE for an account without forcing a full sync.
    func applyRealtimeAccount(_ remote: Account) {
        guard !remote.name.hasPrefix("Account ") else { return }
        if let idx = accounts.firstIndex(where: { $0.id == remote.id || $0.id.isEquivalentAccountId(to: remote.id) }) {
            guard accounts[idx] != remote else { return }
            accounts[idx] = remote
        } else {
            accounts.append(remote)
        }
        lastSyncDate = Date()
        performSaveToDiskAsync()
        AppLogger.info("SupabaseRealtime: Upserted account '\(remote.name)' (\(remote.id)).")
    }

    /// Applies an incoming Realtime DELETE for an account.
    func applyRealtimeAccountDelete(id: String) {
        let before = accounts.count
        accounts.removeAll { $0.id == id }
        guard accounts.count != before else { return }
        lastSyncDate = Date()
        performSaveToDiskAsync()
        AppLogger.info("SupabaseRealtime: Deleted account '\(id)'.")
    }

    /// Applies an incoming Realtime INSERT/UPDATE for an atomic execution fill.
    func applyRealtimeExecution(_ remote: Execution) {
        let resolvedAccountId: String = accounts.first(where: { $0.id.isEquivalentAccountId(to: remote.accountId) })?.id ?? remote.accountId
        let normalized: Execution
        if resolvedAccountId == remote.accountId {
            normalized = remote
        } else {
            normalized = Execution(
                id: remote.id,
                accountId: resolvedAccountId,
                symbol: remote.symbol,
                side: remote.side,
                quantity: remote.quantity,
                price: remote.price,
                fee: remote.fee,
                swap: remote.swap,
                executedAt: remote.executedAt,
                assetClass: remote.assetClass,
                source: remote.source,
                contentHash: remote.contentHash,
                importMetadataJson: remote.importMetadataJson
            )
        }

        if let idx = executions.firstIndex(where: {
            $0.id == normalized.id ||
            (!normalized.contentHash.isEmpty && $0.contentHash == normalized.contentHash && $0.accountId == normalized.accountId)
        }) {
            guard executions[idx] != normalized else { return }
            executions[idx] = normalized
        } else {
            executions.append(normalized)
        }

        if !normalized.contentHash.isEmpty {
            executionHashes.insert(normalized.contentHash)
        }
        lastSyncDate = Date()
        performSaveToDiskAsync()
        AppLogger.info("SupabaseRealtime: Upserted execution '\(normalized.symbol)' (\(normalized.id)).")
    }

    /// Applies an incoming Realtime DELETE for an execution fill.
    func applyRealtimeExecutionDelete(id: String) {
        let before = executions.count
        executions.removeAll { $0.id == id }
        guard executions.count != before else { return }
        lastSyncDate = Date()
        performSaveToDiskAsync()
        AppLogger.info("SupabaseRealtime: Deleted execution '\(id)'.")
    }

    /// Applies an incoming Realtime INSERT/UPDATE for a trade while preserving local closed safeguards.
    func applyRealtimeTrade(_ remote: Trade) {
        var normalized = remote
        if let matched = accounts.first(where: { $0.id.isEquivalentAccountId(to: remote.accountId) }) {
            normalized.accountId = matched.id
        }
        if normalized.playbookId == nil || normalized.playbookId?.isEmpty == true {
            normalized.playbookId = defaultPlaybook?.id
        }

        if let idx = trades.firstIndex(where: { $0.key == normalized.key }) {
            let local = trades[idx]
            // Never overwrite a locally closed trade with a stale open status from cloud
            if local.status.isClosed && normalized.status == .open {
                return
            }
            guard local != normalized else { return }
            if normalized.playbookId == nil || normalized.playbookId?.isEmpty == true {
                normalized.playbookId = local.playbookId
            }
            trades[idx] = normalized
        } else {
            trades.append(normalized)
        }

        lastSyncDate = Date()
        performSaveToDiskAsync()
        AppLogger.info("SupabaseRealtime: Upserted trade '\(normalized.symbol)' (\(normalized.status.rawValue), \(normalized.key)).")
    }

    /// Applies an incoming Realtime DELETE for a trade.
    func applyRealtimeTradeDelete(key: String) {
        let before = trades.count
        trades.removeAll { $0.key == key }
        guard trades.count != before else { return }
        lastSyncDate = Date()
        performSaveToDiskAsync()
        AppLogger.info("SupabaseRealtime: Deleted trade '\(key)'.")
    }
}
