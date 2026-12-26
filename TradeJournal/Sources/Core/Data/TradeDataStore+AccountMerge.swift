import Foundation
import Combine

// MARK: - Remote Account Merge
extension TradeDataStore {
    /// Merges accounts fetched from Supabase into the local store, preserving local visibility flags,
    /// linking prop-firm journal accounts, deduplicating, and repairing the active account selection.
    func mergeRemoteAccounts(_ remoteAccounts: [Account]) {
        func isTombstoned(_ id: String) -> Bool {
            if pendingDeletedAccountIds.contains(id) { return true }
            return pendingDeletedAccountIds.contains { $0.isEquivalentAccountId(to: id) }
        }

        var localAccounts = self.accounts
        if !remoteAccounts.isEmpty {
            for rAcc in remoteAccounts {
                if isTombstoned(rAcc.id) { continue }
                if let idx = localAccounts.firstIndex(where: { $0.id.isEquivalentAccountId(to: rAcc.id) }) {
                    let local = localAccounts[idx]
                    let localStamp = local.updatedAt ?? .distantPast
                    let remoteStamp = rAcc.updatedAt ?? .distantPast
                    if localStamp > remoteStamp {
                        // Local edits (archive/rename/balance/visibility) are newer: keep local, sync step uploads it.
                        continue
                    }
                    if local.updatedAt != nil && rAcc.updatedAt == nil {
                        continue
                    }
                    let updated = Account(
                        id: local.id,
                        name: rAcc.name,
                        broker: rAcc.broker,
                        kind: rAcc.kind,
                        currency: rAcc.currency,
                        initialBalance: rAcc.initialBalance,
                        profitCalcMethod: rAcc.profitCalcMethod,
                        autoSync: rAcc.autoSync,
                        lastSyncAt: rAcc.lastSyncAt,
                        archivedAt: rAcc.archivedAt,
                        visibleInJournal: rAcc.visibleInJournal ?? local.visibleInJournal,
                        propProgram: rAcc.propProgram,
                        createdAt: local.createdAt,
                        updatedAt: rAcc.updatedAt
                    )
                    localAccounts[idx] = updated
                } else {
                    localAccounts.append(rAcc)
                }
            }
            if localAccounts.count > 1 {
                let referenced = Set(trades.map(\.accountId))
                    .union(executions.map(\.accountId))
                    .union(propAccounts.compactMap(\.journalAccountId))
                    .union([selectedAccountId])
                localAccounts.removeAll { $0.id == "default-acc" && !referenced.contains("default-acc") }
            }
        }
        
        var mergedAccountList = localAccounts.filter { !$0.name.hasPrefix("Account ") }
        let existingAccIds = Set(mergedAccountList.map { $0.id.normalizedAccountIdentity })
        
        for p in propAccounts {
            if let jId = p.journalAccountId, !jId.isEmpty, !isTombstoned(jId) {
                let key = jId.normalizedAccountIdentity
                if !existingAccIds.contains(key) && !mergedAccountList.contains(where: { $0.id.isEquivalentAccountId(to: jId) }) {
                    mergedAccountList.append(Account(id: jId, name: p.name, broker: p.firm, kind: .sync, currency: p.currency))
                }
            }
        }
        if self.accounts != mergedAccountList {
            self.accounts = mergedAccountList
            deduplicateAndCleanAccounts()
        }
        if selectedAccountId != "all" && (selectedAccountId.isEmpty || !accounts.contains(where: { $0.id == selectedAccountId || $0.id.isEquivalentAccountId(to: selectedAccountId) })) {
            selectedAccountId = mostRecentActiveAccount?.id ?? visibleAccounts.first?.id ?? accounts.first?.id ?? "all"
        }
    }
}
