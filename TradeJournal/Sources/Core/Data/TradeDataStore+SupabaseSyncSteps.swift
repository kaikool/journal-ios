import Foundation
import Combine

// MARK: - Supabase Sync Pipeline Steps

/// Mutable state threaded through the individual Supabase sync steps.
struct SupabaseSyncContext {
    var accountsCount = 0
    var tradesCount = 0
    var executionsCount = 0
    var propCount = 0
    var accountsSynced = false
    var warnings: [String] = []
}

extension TradeDataStore {
    /// Retries remote deletes for tombstones recorded while offline / after a failed delete.
    func flushPendingRemoteDeletions() async {
        guard SupabaseService.shared.isConfigured else { return }
        if !pendingDeletedAccountIds.isEmpty {
            let ids = Array(pendingDeletedAccountIds)
            for id in ids {
                do {
                    try await SupabaseService.shared.deleteAccount(id: id)
                    pendingDeletedAccountIds.remove(id)
                } catch {
                    AppLogger.warning("Flush pending account deletion failed for \(id): \(error.localizedDescription)")
                    break
                }
            }
            saveToDisk()
        }
        if !pendingDeletedExecutionIds.isEmpty {
            let ids = Array(pendingDeletedExecutionIds)
            do {
                try await SupabaseService.shared.deleteExecutions(ids: ids)
                pendingDeletedExecutionIds.subtract(ids)
                saveToDisk()
            } catch {
                AppLogger.warning("Flush pending execution deletions failed: \(error.localizedDescription)")
            }
        }
        if !pendingDeletedTradeKeys.isEmpty {
            let keys = Array(pendingDeletedTradeKeys)
            for key in keys {
                do {
                    try await SupabaseService.shared.deleteTrade(key: key)
                    pendingDeletedTradeKeys.remove(key)
                } catch {
                    AppLogger.warning("Flush pending trade deletion failed for \(key): \(error.localizedDescription)")
                    break
                }
            }
            if !keys.isEmpty { saveToDisk() }
        }
        if !deletedPlaybookIds.isEmpty {
            for id in Array(deletedPlaybookIds) {
                do {
                    try await SupabaseService.shared.deletePlaybook(id: id)
                    deletedPlaybookIds.remove(id)
                } catch {
                    AppLogger.warning("Flush pending playbook deletion failed for \(id): \(error.localizedDescription)")
                }
            }
            saveToDisk()
        }
        if !pendingDeletedJournalDates.isEmpty {
            for date in Array(pendingDeletedJournalDates) {
                do {
                    try await SupabaseService.shared.deleteJournalDay(date: date)
                    pendingDeletedJournalDates.remove(date)
                } catch {
                    AppLogger.warning("Flush pending journal day deletion failed for \(date): \(error.localizedDescription)")
                }
            }
            saveToDisk()
        }
        if !pendingDeletedNoteIds.isEmpty {
            for id in Array(pendingDeletedNoteIds) {
                do {
                    try await SupabaseService.shared.deleteNote(id: id)
                    pendingDeletedNoteIds.remove(id)
                } catch {
                    AppLogger.warning("Flush pending note deletion failed for \(id): \(error.localizedDescription)")
                }
            }
            saveToDisk()
        }
        if !pendingDeletedMissedTradeIds.isEmpty {
            for id in Array(pendingDeletedMissedTradeIds) {
                do {
                    try await SupabaseService.shared.deleteMissedTrade(id: id)
                    pendingDeletedMissedTradeIds.remove(id)
                } catch {
                    AppLogger.warning("Flush pending missed trade deletion failed for \(id): \(error.localizedDescription)")
                }
            }
            saveToDisk()
        }
        if !pendingDeletedAttachmentIds.isEmpty {
            for id in Array(pendingDeletedAttachmentIds) {
                do {
                    if let path = pendingDeletedAttachmentPaths[id], !path.isEmpty {
                        try await SupabaseService.shared.deleteAttachmentFile(storagePath: path)
                    }
                    try await SupabaseService.shared.deleteAttachmentRecord(id: id)
                    pendingDeletedAttachmentIds.remove(id)
                    pendingDeletedAttachmentPaths.removeValue(forKey: id)
                } catch {
                    AppLogger.warning("Flush pending attachment deletion failed for \(id): \(error.localizedDescription)")
                }
            }
            saveToDisk()
        }
        if !pendingDeletedPropEntryIds.isEmpty {
            for id in Array(pendingDeletedPropEntryIds) {
                do {
                    try await SupabaseService.shared.deletePropEntry(id: id)
                    pendingDeletedPropEntryIds.remove(id)
                } catch {
                    AppLogger.warning("Flush pending prop entry deletion failed for \(id): \(error.localizedDescription)")
                }
            }
            saveToDisk()
        }
        if !pendingDeletedPropAccountIds.isEmpty {
            for id in Array(pendingDeletedPropAccountIds) {
                do {
                    try await SupabaseService.shared.deletePropAccount(id: id)
                    pendingDeletedPropAccountIds.remove(id)
                } catch {
                    AppLogger.warning("Flush pending prop account deletion failed for \(id): \(error.localizedDescription)")
                }
            }
            saveToDisk()
        }
    }

    /// Supabase sync step: Accounts. Returns False when the sync was cancelled.
    func syncSupabaseAccounts(_ ctx: inout SupabaseSyncContext) async -> Bool {
        // 1. Synchronize Accounts
        do {
            let remoteAccounts = (try await SupabaseService.shared.fetchAccounts()).filter {
                !$0.name.hasPrefix("Account ") && !Self.isDemoAccountRecord($0)
            }
            ctx.accountsSynced = true
            ctx.accountsCount = remoteAccounts.count
            mergeRemoteAccounts(remoteAccounts)
            
            if !accounts.isEmpty {
                do {
                    let accountsToUpload = accounts.filter { acc in
                        guard !Self.isDemoAccountRecord(acc) else { return false }
                        return !pendingDeletedAccountIds.contains(acc.id) &&
                            !pendingDeletedAccountIds.contains(where: { $0.isEquivalentAccountId(to: acc.id) })
                    }
                    if !accountsToUpload.isEmpty {
                        try await SupabaseService.shared.upsertAccounts(accountsToUpload)
                    }
                } catch {
                    if Self.isCancellation(error) { return false }
                    AppLogger.error("Supabase accounts upsert warning: \(error.localizedDescription)")
                    ctx.warnings.append("Accounts upload: \(error.localizedDescription)")
                }
            }
        } catch {
            if Self.isCancellation(error) { return false }
            AppLogger.error("Supabase accounts sync warning: \(error.localizedDescription)")
            ctx.warnings.append("Accounts: \(error.localizedDescription)")
        }
        return true
    }

    /// Supabase sync step: Trades. Returns false when the sync was cancelled.
    func syncSupabaseTrades(_ ctx: inout SupabaseSyncContext) async -> Bool {
        // 2. Synchronize Trades
        do {
            let fetchedRemoteTrades = try await SupabaseService.shared.fetchTrades(accountId: nil)
            let remoteCanonicalTrades = fetchedRemoteTrades.filter { $0.isMT5Canonical }
            var authoritativeMT5AccountIds = Set(remoteCanonicalTrades.map { $0.accountId.normalizedAccountIdentity })
            for rTrade in remoteCanonicalTrades {
                if let matched = accounts.first(where: { $0.id == rTrade.accountId || $0.id.isEquivalentAccountId(to: rTrade.accountId) }) {
                    authoritativeMT5AccountIds.insert(matched.id.normalizedAccountIdentity)
                }
            }
            for trade in trades where trade.isMT5Canonical {
                authoritativeMT5AccountIds.insert(trade.accountId.normalizedAccountIdentity)
            }
            let isAuthoritativeMT5Account: (String) -> Bool = { accountId in
                if accountId.isMT5AccountIdentifier { return true }
                if authoritativeMT5AccountIds.contains(accountId.normalizedAccountIdentity) { return true }
                if let matched = self.accounts.first(where: { $0.id == accountId || $0.id.isEquivalentAccountId(to: accountId) }) {
                    return authoritativeMT5AccountIds.contains(matched.id.normalizedAccountIdentity)
                }
                return false
            }
            let knownRemoteAccount: (String) -> Account? = { accountId in
                if self.pendingDeletedAccountIds.contains(accountId) || self.pendingDeletedAccountIds.contains(where: { $0.isEquivalentAccountId(to: accountId) }) {
                    return nil
                }
                guard let matched = self.accounts.first(where: { $0.id == accountId || $0.id.isEquivalentAccountId(to: accountId) }) else { return nil }
                if Self.isDemoAccountRecord(matched) { return nil }
                return matched
            }

            // Non-canonical reconstructed rows built from MT5 fills are never authoritative.
            // Delete them from cloud as well so a historical ghost can never be re-downloaded.
            let remoteGhostTrades = fetchedRemoteTrades.filter { trade in
                trade.isReconstructedMT5Ghost(onMT5BackedAccount: isAuthoritativeMT5Account(trade.accountId))
            }
            for ghost in remoteGhostTrades {
                do {
                    try await SupabaseService.shared.deleteTrade(key: ghost.key)
                    pendingDeletedTradeKeys.remove(ghost.key)
                    AppLogger.info("Deleted reconstructed MT5 ghost trade from cloud: \(ghost.key)")
                } catch {
                    if Self.isCancellation(error) { return false }
                    pendingDeletedTradeKeys.insert(ghost.key)
                    ctx.warnings.append("Ghost trade delete deferred (\(ghost.key)): \(error.localizedDescription)")
                    AppLogger.warning("Deferred ghost trade delete for \(ghost.key): \(error.localizedDescription)")
                    saveToDisk()
                }
            }
            let remoteGhostKeys = Set(remoteGhostTrades.map(\.key))
            let remoteTrades = fetchedRemoteTrades.filter { trade in
                guard !pendingDeletedTradeKeys.contains(trade.key), !remoteGhostKeys.contains(trade.key) else { return false }
                return knownRemoteAccount(trade.accountId) != nil
            }
            ctx.tradesCount = remoteTrades.count
            let remoteKeys = Set(remoteTrades.map(\.key))
            var localTrades = self.trades
            var tradesModified = false
            var dirtyTradesToUpload: [Trade] = []
            for rawRemoteTrade in remoteTrades {
                var rTrade = rawRemoteTrade
                if let matched = accounts.first(where: { $0.id == rTrade.accountId || $0.id.isEquivalentAccountId(to: rTrade.accountId) }) {
                    rTrade.accountId = matched.id
                }
                if let idx = localTrades.firstIndex(where: { $0.key == rTrade.key }) {
                    var local = localTrades[idx]

                    let isBrokerSynced = local.key.hasPrefix("the5ers_") || local.key.hasPrefix("ctrader_") || local.key.hasPrefix("exness_") || local.key.hasPrefix("mt5_")
                    let preserveLocalClosed = local.status.isClosed && rTrade.status == .open
                    if isBrokerSynced {
                        var mutated = false
                        // If remote trade is closed with valid exit/P&L while local is still open or missing exit/P&L, adopt remote closed execution data
                        if rTrade.status.isClosed && (local.status == .open || (local.netPnl == 0 && rTrade.netPnl != 0) || (local.avgExit == nil && rTrade.avgExit != nil)) {
                            local.status = rTrade.status
                            local.closedAt = rTrade.closedAt ?? local.closedAt
                            local.openQuantity = rTrade.openQuantity
                            local.avgExit = rTrade.avgExit ?? local.avgExit
                            local.grossPnl = rTrade.grossPnl
                            local.netPnl = rTrade.netPnl
                            local.fees = rTrade.fees
                            local.swap = rTrade.swap ?? local.swap
                            if !rTrade.executionIds.isEmpty {
                                local.executionIds = rTrade.executionIds
                                local.executionCount = rTrade.executionCount
                            }
                            if !rTrade.exits.isEmpty {
                                local.exits = rTrade.exits
                            }
                            if let dur = rTrade.durationMs {
                                local.durationMs = dur
                            }
                            mutated = true
                        }
                        // Preserve authoritative local broker P&L, fees, swap, and status; merge user annotations from cloud if local is empty
                        if (local.notes == nil || local.notes?.isEmpty == true), let rNotes = rTrade.notes, !rNotes.isEmpty {
                            local.notes = rNotes
                            mutated = true
                        }
                        if local.tags.isEmpty && !rTrade.tags.isEmpty {
                            local.tags = rTrade.tags
                            mutated = true
                        }
                        if local.mistakes.isEmpty && !rTrade.mistakes.isEmpty {
                            local.mistakes = rTrade.mistakes
                            mutated = true
                        }
                        if local.rating == nil && rTrade.rating != nil { local.rating = rTrade.rating; mutated = true }
                        if local.stopLoss == nil && rTrade.stopLoss != nil { local.stopLoss = rTrade.stopLoss; mutated = true }
                        if local.profitTarget == nil && rTrade.profitTarget != nil { local.profitTarget = rTrade.profitTarget; mutated = true }
                        if (local.playbookId == nil || local.playbookId?.isEmpty == true) {
                            if let rPb = rTrade.playbookId, !rPb.isEmpty {
                                local.playbookId = rPb
                                mutated = true
                            } else if let defPb = defaultPlaybook?.id {
                                local.playbookId = defPb
                                mutated = true
                            }
                        }
                        if local.reviewedAt == nil && rTrade.reviewedAt != nil { local.reviewedAt = rTrade.reviewedAt; mutated = true }
                        if local.mae == nil && rTrade.mae != nil { local.mae = rTrade.mae; mutated = true }
                        if local.mfe == nil && rTrade.mfe != nil { local.mfe = rTrade.mfe; mutated = true }
                        if local.maePoints == nil && rTrade.maePoints != nil { local.maePoints = rTrade.maePoints; mutated = true }
                        if local.mfePoints == nil && rTrade.mfePoints != nil { local.mfePoints = rTrade.mfePoints; mutated = true }
                        let localStamp = local.updatedAt ?? .distantPast
                        let remoteStamp = rTrade.updatedAt ?? .distantPast

                        // Remote wins only when it is newer and actually carries a value;
                        // empty remote annotation fields must never wipe offline local edits.
                        var finalNotes = local.notes
                        var finalTags = local.tags
                        var finalMistakes = local.mistakes
                        var finalRating = local.rating
                        var finalStopLoss = local.stopLoss
                        var finalProfitTarget = local.profitTarget
                        var finalPlaybookId = local.playbookId
                        var finalReviewedAt = local.reviewedAt
                        if remoteStamp > localStamp {
                            if let rNotes = rTrade.notes, !rNotes.isEmpty { finalNotes = rNotes }
                            if !rTrade.tags.isEmpty { finalTags = rTrade.tags }
                            if !rTrade.mistakes.isEmpty { finalMistakes = rTrade.mistakes }
                            if let rRating = rTrade.rating { finalRating = rRating }
                            if let rStopLoss = rTrade.stopLoss { finalStopLoss = rStopLoss }
                            if let rTarget = rTrade.profitTarget { finalProfitTarget = rTarget }
                            if let rPlaybook = rTrade.playbookId, !rPlaybook.isEmpty { finalPlaybookId = rPlaybook }
                            if let rReviewed = rTrade.reviewedAt { finalReviewedAt = rReviewed }
                        }
                        if finalPlaybookId == nil || finalPlaybookId?.isEmpty == true {
                            finalPlaybookId = defaultPlaybook?.id
                        }
                        if local.notes != finalNotes { local.notes = finalNotes; mutated = true }
                        if local.tags != finalTags { local.tags = finalTags; mutated = true }
                        if local.mistakes != finalMistakes { local.mistakes = finalMistakes; mutated = true }
                        if local.rating != finalRating { local.rating = finalRating; mutated = true }
                        if local.stopLoss != finalStopLoss { local.stopLoss = finalStopLoss; mutated = true }
                        if local.profitTarget != finalProfitTarget { local.profitTarget = finalProfitTarget; mutated = true }
                        if local.playbookId != finalPlaybookId { local.playbookId = finalPlaybookId; mutated = true }
                        if local.reviewedAt != finalReviewedAt { local.reviewedAt = finalReviewedAt; mutated = true }
                        if remoteStamp > localStamp && local.updatedAt != rTrade.updatedAt {
                            local.updatedAt = rTrade.updatedAt
                            mutated = true
                        }

                        // Build the uploaded row from remote broker figures, then overlay resolved
                        // annotations (and local closed state when the remote row is stale-open).
                        var merged = rTrade
                        merged.notes = finalNotes
                        merged.tags = finalTags
                        merged.mistakes = finalMistakes
                        merged.rating = finalRating
                        merged.stopLoss = finalStopLoss
                        merged.profitTarget = finalProfitTarget
                        merged.playbookId = finalPlaybookId
                        merged.reviewedAt = finalReviewedAt
                        merged.mae = local.mae ?? rTrade.mae
                        merged.mfe = local.mfe ?? rTrade.mfe
                        merged.maePoints = local.maePoints ?? rTrade.maePoints
                        merged.mfePoints = local.mfePoints ?? rTrade.mfePoints
                        if preserveLocalClosed {
                            merged.status = local.status
                            merged.closedAt = local.closedAt ?? rTrade.closedAt
                            merged.openQuantity = local.openQuantity
                            merged.avgExit = local.avgExit ?? rTrade.avgExit
                            merged.grossPnl = local.grossPnl
                            merged.netPnl = local.netPnl
                            merged.fees = local.fees
                            merged.swap = local.swap ?? rTrade.swap
                            if !local.executionIds.isEmpty {
                                merged.executionIds = local.executionIds
                                merged.executionCount = local.executionCount
                            }
                            if !local.exits.isEmpty {
                                merged.exits = local.exits
                            }
                            if let localDuration = local.durationMs {
                                merged.durationMs = localDuration
                            }
                        }
                        if localStamp >= remoteStamp, let localUpdated = local.updatedAt {
                            merged.updatedAt = localUpdated
                        }
                        if merged != rTrade || localStamp > remoteStamp || preserveLocalClosed {
                            dirtyTradesToUpload.append(merged)
                        }
                        if mutated {
                            localTrades[idx] = local
                            tradesModified = true
                        }
                    } else if preserveLocalClosed {
                        // Local non-broker trade is already closed; never let a stale-open remote copy reopen it.
                        dirtyTradesToUpload.append(local)
                    } else {
                        let localStamp = local.updatedAt ?? .distantPast
                        let remoteStamp = rTrade.updatedAt ?? .distantPast
                        if localStamp > remoteStamp {
                            // Local is newer: keep local annotations and push them to cloud.
                            dirtyTradesToUpload.append(local)
                        } else if (local.netPnl != 0 || local.grossPnl != 0) && (rTrade.netPnl == 0 && rTrade.grossPnl == 0) {
                            // Keep local non-zero PnL if remote has zero PnL
                        } else if local != rTrade {
                            var updated = rTrade
                            if updated.playbookId == nil || updated.playbookId?.isEmpty == true {
                                updated.playbookId = local.playbookId ?? defaultPlaybook?.id
                            }
                            if remoteStamp >= localStamp {
                                // Preserve local annotations the remote copy lacks (legacy rows without updated_at)
                                if (updated.notes == nil || updated.notes?.isEmpty == true) { updated.notes = local.notes }
                                if updated.tags.isEmpty && !local.tags.isEmpty { updated.tags = local.tags }
                                if updated.mistakes.isEmpty && !local.mistakes.isEmpty { updated.mistakes = local.mistakes }
                                if updated.rating == nil { updated.rating = local.rating }
                                if updated.stopLoss == nil { updated.stopLoss = local.stopLoss }
                                if updated.profitTarget == nil { updated.profitTarget = local.profitTarget }
                                if updated.reviewedAt == nil { updated.reviewedAt = local.reviewedAt }
                            }
                            localTrades[idx] = updated
                            tradesModified = true
                            if updated != rTrade { dirtyTradesToUpload.append(updated) }
                        }
                    }
                } else {
                    var newTrade = rTrade
                    if newTrade.playbookId == nil || newTrade.playbookId?.isEmpty == true {
                        newTrade.playbookId = defaultPlaybook?.id
                    }
                    localTrades.append(newTrade)
                    tradesModified = true
                }
            }
            // Remove only reconstructed non-canonical MT5 ghosts; authoritative canonical open rows
            // are never pruned from a cloud snapshot because the EA may have written newer state concurrently.
            let localCountBeforePrune = localTrades.count
            localTrades.removeAll { trade in
                guard isAuthoritativeMT5Account(trade.accountId) else { return false }
                return trade.isReconstructedMT5Ghost(onMT5BackedAccount: true)
            }
            if localTrades.count != localCountBeforePrune {
                AppLogger.info("Removed \(localCountBeforePrune - localTrades.count) reconstructed MT5 ghost trade(s) locally.")
                tradesModified = true
            }
            if tradesModified || localTrades.count != self.trades.count {
                self.trades = localTrades
                cleanupLegacyThe5ersCorruptions()
                deduplicateTrades()
            }
            if selectedAccountId != "all" && (selectedAccountId.isEmpty || !accounts.contains(where: { $0.id == selectedAccountId || $0.id.isEquivalentAccountId(to: selectedAccountId) })) {
                selectedAccountId = mostRecentActiveAccount?.id ?? visibleAccounts.first?.id ?? accounts.first?.id ?? "all"
            }
            // Upload dirty local edits plus local non-MT5 trades missing on Supabase;
            // MT5 rows are only uploaded as merged annotation updates built from the remote authoritative row.
            let dirtyKeys = Set(dirtyTradesToUpload.map(\.key))
            let missingLocalTrades = trades.filter { trade in
                guard !remoteKeys.contains(trade.key), !dirtyKeys.contains(trade.key) else { return false }
                guard !pendingDeletedTradeKeys.contains(trade.key) else { return false }
                guard knownRemoteAccount(trade.accountId) != nil else { return false }
                if trade.isMT5Canonical { return false }
                return !trade.isReconstructedMT5Ghost(onMT5BackedAccount: isAuthoritativeMT5Account(trade.accountId))
            }
            let tradesToUpload = (dirtyTradesToUpload + missingLocalTrades).filter { trade in
                !pendingDeletedTradeKeys.contains(trade.key) && knownRemoteAccount(trade.accountId) != nil
            }
            if !tradesToUpload.isEmpty {
                do {
                    try await SupabaseService.shared.upsertTrades(tradesToUpload)
                } catch {
                    if Self.isCancellation(error) { return false }
                    AppLogger.error("Supabase trades upsert warning: \(error.localizedDescription)")
                    ctx.warnings.append("Trades upload: \(error.localizedDescription)")
                }
            }
        } catch {
            if Self.isCancellation(error) { return false }
            AppLogger.error("Supabase trades sync warning: \(error.localizedDescription)")
            ctx.warnings.append("Trades: \(error.localizedDescription)")
        }
        return true
    }

    /// Supabase sync step: Executions. Returns false when the sync was cancelled.
    func syncSupabaseExecutions(_ ctx: inout SupabaseSyncContext) async -> Bool {
        // 3. Synchronize Executions
        do {
            let fetchedRemoteExecutions = try await SupabaseService.shared.fetchExecutions(accountId: nil)
                .filter { !pendingDeletedExecutionIds.contains($0.id) }
            let remoteExecutions: [Execution] = fetchedRemoteExecutions.compactMap { fill in
                if pendingDeletedAccountIds.contains(fill.accountId) || pendingDeletedAccountIds.contains(where: { $0.isEquivalentAccountId(to: fill.accountId) }) {
                    return nil
                }
                guard let matched = accounts.first(where: { $0.id == fill.accountId || $0.id.isEquivalentAccountId(to: fill.accountId) }) else {
                    return nil
                }
                if Self.isDemoAccountRecord(matched) { return nil }
                if matched.id == fill.accountId { return fill }
                return Execution(
                    id: fill.id,
                    accountId: matched.id,
                    symbol: fill.symbol,
                    side: fill.side,
                    quantity: fill.quantity,
                    price: fill.price,
                    fee: fill.fee,
                    swap: fill.swap,
                    executedAt: fill.executedAt,
                    assetClass: fill.assetClass,
                    source: fill.source,
                    contentHash: fill.contentHash,
                    importMetadataJson: fill.importMetadataJson
                )
            }
            ctx.executionsCount = remoteExecutions.count
            if !remoteExecutions.isEmpty {
                let existingIds = Set(self.executions.map(\.id))
                let uniqueNew = remoteExecutions.filter {
                    !existingIds.contains($0.id) &&
                    ($0.contentHash.isEmpty || !executionHashes.contains($0.dedupKey))
                }
                if !uniqueNew.isEmpty {
                    var localExecutions = self.executions
                    var affectedAccountIds = Set<String>()
                    for fill in uniqueNew {
                        localExecutions.append(fill)
                        affectedAccountIds.insert(fill.accountId)
                    }
                    let cleaned = TradeDeduplicator.deduplicate(localExecutions)
                    self.executions = cleaned
                    self.executionHashes = Set(cleaned.filter { !$0.contentHash.isEmpty }.map(\.dedupKey))
                    for accId in affectedAccountIds where !isMT5BackedAccount(accId) {
                        rebuildAccount(accountId: accId)
                    }
                }
            }
            // Only upload local non-MT5 executions missing on Supabase
            let remoteExecIds = Set(remoteExecutions.map(\.id))
            let remoteExecDedupKeys = Set(remoteExecutions.filter { !$0.contentHash.isEmpty }.map(\.dedupKey))
            let execsToUpload: [Execution] = executions.compactMap { fill in
                guard !fill.id.hasPrefix("mt5-"), !pendingDeletedExecutionIds.contains(fill.id), !remoteExecIds.contains(fill.id) else { return nil }
                if pendingDeletedAccountIds.contains(fill.accountId) || pendingDeletedAccountIds.contains(where: { $0.isEquivalentAccountId(to: fill.accountId) }) {
                    return nil
                }
                guard let matched = accounts.first(where: { $0.id == fill.accountId || $0.id.isEquivalentAccountId(to: fill.accountId) }) else {
                    return nil
                }
                if Self.isDemoAccountRecord(matched) { return nil }
                let normalized: Execution
                if matched.id == fill.accountId {
                    normalized = fill
                } else {
                    normalized = Execution(
                        id: fill.id,
                        accountId: matched.id,
                        symbol: fill.symbol,
                        side: fill.side,
                        quantity: fill.quantity,
                        price: fill.price,
                        fee: fill.fee,
                        swap: fill.swap,
                        executedAt: fill.executedAt,
                        assetClass: fill.assetClass,
                        source: fill.source,
                        contentHash: fill.contentHash,
                        importMetadataJson: fill.importMetadataJson
                    )
                }
                if !normalized.contentHash.isEmpty && remoteExecDedupKeys.contains(normalized.dedupKey) {
                    return nil
                }
                return normalized
            }
            if !execsToUpload.isEmpty {
                do {
                    try await SupabaseService.shared.upsertExecutions(execsToUpload)
                } catch {
                    if Self.isCancellation(error) { return false }
                    AppLogger.error("Supabase executions upsert warning: \(error.localizedDescription)")
                    ctx.warnings.append("Executions upload: \(error.localizedDescription)")
                }
            }
        } catch {
            if Self.isCancellation(error) { return false }
            AppLogger.error("Supabase executions sync warning: \(error.localizedDescription)")
            ctx.warnings.append("Executions: \(error.localizedDescription)")
        }
        return true
    }

    /// Supabase sync step: Playbooks. Returns false when the sync was cancelled.
    func syncSupabasePlaybooks(_ ctx: inout SupabaseSyncContext) async -> Bool {
        // Supabase playbooks sync
        do {
            let remotePlaybooks = try await SupabaseService.shared.fetchPlaybooks()
            var localPlaybooks = self.playbooks
            var playbooksModified = false
            var playbooksToUpload: [Playbook] = []
            var tombstoneChanged = false
            var failedPlaybookDeletes = Set<String>()
            
            // 1. Reconcile remote playbooks against local
            for rPb in remotePlaybooks {
                // If deleted locally, delete from Supabase and skip
                if deletedPlaybookIds.contains(rPb.id) {
                    do {
                        try await SupabaseService.shared.deletePlaybook(id: rPb.id)
                        deletedPlaybookIds.remove(rPb.id)
                        tombstoneChanged = true
                    } catch {
                        if Self.isCancellation(error) { return false }
                        failedPlaybookDeletes.insert(rPb.id)
                        AppLogger.warning("Remote playbook deletion deferred for \(rPb.id): \(error.localizedDescription)")
                    }
                    continue
                }
                
                if let idx = localPlaybooks.firstIndex(where: { $0.id == rPb.id }) {
                    let local = localPlaybooks[idx]
                    // Check if content differs
                    if local.name != rPb.name || local.description != rPb.description || local.rules != rPb.rules {
                        // Conflict resolution: newest updatedAt wins
                        if local.updatedAt >= rPb.updatedAt {
                            playbooksToUpload.append(local)
                        } else {
                            // Remote is newer: adopt remote
                            localPlaybooks[idx] = rPb
                            playbooksModified = true
                        }
                    }
                } else {
                    // New remote playbook not yet in local
                    localPlaybooks.append(rPb)
                    playbooksModified = true
                }
            }
            
            // 2. Identify local playbooks not yet on remote or edited locally
            for localPb in localPlaybooks {
                if deletedPlaybookIds.contains(localPb.id) { continue }
                if !remotePlaybooks.contains(where: { $0.id == localPb.id }) {
                    playbooksToUpload.append(localPb)
                }
            }
            
            // 3. Purge any deleted playbooks from local collection
            let countBeforePurge = localPlaybooks.count
            localPlaybooks.removeAll { deletedPlaybookIds.contains($0.id) }
            if localPlaybooks.count != countBeforePurge {
                playbooksModified = true
            }
            let remotePlaybookIds = Set(remotePlaybooks.map(\.id))
            let clearableTombstones = deletedPlaybookIds.filter { id in
                !remotePlaybookIds.contains(id) && !failedPlaybookDeletes.contains(id)
            }
            if !clearableTombstones.isEmpty {
                deletedPlaybookIds.subtract(clearableTombstones)
                tombstoneChanged = true
            }
            
            if playbooksModified || tombstoneChanged {
                self.playbooks = localPlaybooks
                saveToDisk(immediate: true)
            }
            
            // 4. Upsert pending playbooks to Supabase
            if !playbooksToUpload.isEmpty {
                do {
                    try await SupabaseService.shared.upsertPlaybooks(playbooksToUpload)
                } catch {
                    if Self.isCancellation(error) { return false }
                    AppLogger.warning("Supabase playbooks upsert warning: \(error.localizedDescription)")
                }
            }
        } catch {
            if Self.isCancellation(error) { return false }
            AppLogger.warning("Supabase playbooks sync warning: \(error.localizedDescription)")
        }
        return true
    }
}
