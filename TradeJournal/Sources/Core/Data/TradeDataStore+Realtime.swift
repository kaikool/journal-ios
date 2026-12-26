import Foundation

// MARK: - Supabase Realtime Incremental Merge
extension TradeDataStore {

    /// Applies an incoming Realtime INSERT/UPDATE for an account without forcing a full sync.
    func applyRealtimeAccount(_ remote: Account) {
        guard !remote.name.hasPrefix("Account ") else { return }
        guard !pendingDeletedAccountIds.contains(where: { $0 == remote.id || $0.isEquivalentAccountId(to: remote.id) }) else { return }
        if let idx = accounts.firstIndex(where: { $0.id == remote.id || $0.id.isEquivalentAccountId(to: remote.id) }) {
            let local = accounts[idx]
            guard local != remote else { return }
            if let localTs = local.updatedAt, let remoteTs = remote.updatedAt, remoteTs < localTs {
                return
            }
            if local.updatedAt != nil && remote.updatedAt == nil {
                return
            }
            let merged = Account(
                id: local.id,
                name: remote.name,
                broker: remote.broker,
                kind: remote.kind,
                currency: remote.currency,
                initialBalance: remote.initialBalance,
                profitCalcMethod: remote.profitCalcMethod,
                autoSync: remote.autoSync,
                lastSyncAt: remote.lastSyncAt,
                archivedAt: remote.archivedAt,
                visibleInJournal: remote.visibleInJournal ?? local.visibleInJournal,
                propProgram: remote.propProgram,
                createdAt: local.createdAt,
                updatedAt: remote.updatedAt
            )
            accounts[idx] = merged
        } else {
            accounts.append(remote)
        }
        invalidatePerformanceCaches()
        lastSyncDate = Date()
        performSaveToDiskAsync()
        AppLogger.info("SupabaseRealtime: Upserted account '\(remote.name)' (\(remote.id)).")
    }

    /// Applies an incoming Realtime DELETE for an account.
    func applyRealtimeAccountDelete(id: String) {
        let target = resolvedAccountId(for: id)
        guard accounts.contains(where: { $0.id == target }) || id == target else { return }
        AppLogger.info("SupabaseRealtime: Cascading delete for account '\(id)'.")
        deleteAccount(id: target)
    }

    /// Applies an incoming Realtime INSERT/UPDATE for an atomic execution fill.
    func applyRealtimeExecution(_ remote: Execution) {
        guard !pendingDeletedExecutionIds.contains(remote.id) else { return }
        let matchedAccount = accounts.first(where: { $0.id == remote.accountId || $0.id.isEquivalentAccountId(to: remote.accountId) })
        guard let matchedAccount else {
            AppLogger.warning("SupabaseRealtime: Ignored execution '\(remote.id)' for unknown account '\(remote.accountId)'.")
            return
        }
        guard !pendingDeletedAccountIds.contains(matchedAccount.id) else { return }
        let normalized: Execution
        if matchedAccount.id == remote.accountId {
            normalized = remote
        } else {
            normalized = Execution(
                id: remote.id,
                accountId: matchedAccount.id,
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
            (!normalized.contentHash.isEmpty && $0.dedupKey == normalized.dedupKey)
        }) {
            guard executions[idx] != normalized else { return }
            if !executions[idx].contentHash.isEmpty {
                executionHashes.remove(executions[idx].dedupKey)
            }
            executions[idx] = normalized
        } else {
            executions.append(normalized)
        }

        if !normalized.contentHash.isEmpty {
            executionHashes.insert(normalized.dedupKey)
        }
        if !isMT5BackedAccount(normalized.accountId) {
            rebuildAccount(accountId: normalized.accountId)
        }
        invalidatePerformanceCaches()
        lastSyncDate = Date()
        performSaveToDiskAsync()
        AppLogger.info("SupabaseRealtime: Upserted execution '\(normalized.symbol)' (\(normalized.id)).")
    }

    /// Applies an incoming Realtime DELETE for an execution fill.
    func applyRealtimeExecutionDelete(id: String) {
        guard !pendingDeletedExecutionIds.contains(id) else { return }
        guard let removed = executions.first(where: { $0.id == id }) else { return }
        let accountId = removed.accountId
        if !removed.contentHash.isEmpty {
            executionHashes.remove(removed.dedupKey)
        }
        executions.removeAll { $0.id == id }
        if !isMT5BackedAccount(accountId) {
            rebuildAccount(accountId: accountId)
        }
        invalidatePerformanceCaches()
        lastSyncDate = Date()
        performSaveToDiskAsync()
        AppLogger.info("SupabaseRealtime: Deleted execution '\(id)'.")
    }

    /// Applies an incoming Realtime INSERT/UPDATE for a trade while preserving local closed safeguards.
    func applyRealtimeTrade(_ remote: Trade) {
        guard !pendingDeletedTradeKeys.contains(remote.key) else { return }
        guard let matched = accounts.first(where: { $0.id == remote.accountId || $0.id.isEquivalentAccountId(to: remote.accountId) }) else {
            AppLogger.warning("SupabaseRealtime: Ignored trade '\(remote.key)' for unknown account '\(remote.accountId)'.")
            return
        }
        guard !pendingDeletedAccountIds.contains(matched.id) else { return }
        var normalized = remote
        normalized.accountId = matched.id
        if normalized.playbookId == nil || normalized.playbookId?.isEmpty == true {
            normalized.playbookId = defaultPlaybook?.id
        }
        let isMT5Backed = isMT5BackedAccount(normalized.accountId)
        if normalized.isReconstructedMT5Ghost(onMT5BackedAccount: isMT5Backed) {
            AppLogger.warning("SupabaseRealtime: Ignored reconstructed MT5 ghost trade '\(normalized.key)'.")
            return
        }

        if let idx = trades.firstIndex(where: { $0.key == normalized.key }) {
            let local = trades[idx]
            guard local != normalized else { return }
            // Never overwrite a locally closed trade with a stale open status from cloud
            if local.status.isClosed && normalized.status == .open {
                return
            }
            if let localTs = local.updatedAt, let remoteTs = normalized.updatedAt, remoteTs < localTs {
                return
            }
            if local.updatedAt != nil && normalized.updatedAt == nil {
                return
            }
            if normalized.playbookId == nil || normalized.playbookId?.isEmpty == true {
                normalized.playbookId = local.playbookId
            }
            trades[idx] = normalized
        } else {
            trades.append(normalized)
        }

        invalidatePerformanceCaches()
        lastSyncDate = Date()
        performSaveToDiskAsync()
        AppLogger.info("SupabaseRealtime: Upserted trade '\(normalized.symbol)' (\(normalized.status.rawValue), \(normalized.key)).")
    }

    /// Applies an incoming Realtime DELETE for a trade.
    func applyRealtimeTradeDelete(key: String) {
        guard !pendingDeletedTradeKeys.contains(key) else { return }
        guard let trade = trades.first(where: { $0.key == key }) else {
            pendingDeletedTradeKeys.insert(key)
            return
        }
        let otherReferencedIds = Set(trades.filter { $0.key != key }.flatMap(\.executionIds))
        let fillIdsToDelete = Set(trade.executionIds).subtracting(otherReferencedIds)
        let deletedFills = executions.filter { fillIdsToDelete.contains($0.id) }
        for fill in deletedFills where !fill.contentHash.isEmpty {
            executionHashes.remove(fill.dedupKey)
        }
        executions.removeAll { fillIdsToDelete.contains($0.id) }
        trades.removeAll { $0.key == key }
        deleteLocalAttachments(forTradeKeys: [key])
        pendingDeletedTradeKeys.insert(key)
        pendingDeletedExecutionIds.formUnion(fillIdsToDelete)
        if !isMT5BackedAccount(trade.accountId) {
            rebuildAccount(accountId: trade.accountId)
        }
        MarketDataCacheStore.shared.invalidateTrade(tradeId: key)
        AICoachSessionStore.shared.clear(key: key)
        TradeReplayCacheStore.shared.invalidateTrade(tradeId: key)
        invalidatePerformanceCaches()
        lastSyncDate = Date()
        performSaveToDiskAsync()
        AppLogger.info("SupabaseRealtime: Deleted trade '\(key)' and \(fillIdsToDelete.count) unreferenced fill(s).")
    }
}
