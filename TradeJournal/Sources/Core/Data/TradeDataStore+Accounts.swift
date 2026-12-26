import Foundation
import Combine

// MARK: - Accounts & Multi-Account Management Extension
extension TradeDataStore {

    public var availableCurrencies: [String] {
        if selectedAccountId != "all" && !selectedAccountId.isEmpty {
            if let sel = selectedAccount {
                return [sel.currency.uppercased()]
            }
        }

        let activeAccountIdsWithTrades = Set(trades.map { resolvedAccountId(for: $0.accountId) })
        let targetAccounts = visibleAccounts.isEmpty ? accounts : visibleAccounts

        // Only include accounts that have actual trades, unless no accounts have trades yet
        let accountsWithTrades = targetAccounts.filter { acc in
            activeAccountIdsWithTrades.contains(acc.id)
        }

        let pool = accountsWithTrades.isEmpty ? targetAccounts : accountsWithTrades
        let list = pool.map { $0.currency.uppercased().trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        let unique = Array(Set(list)).sorted()
        return unique.isEmpty ? ["USD"] : unique
    }

    public func refreshActiveAccountCache() {
        var activeIds = Set<String>()
        var inactiveIds = Set<String>()
        for p in propAccounts {
            let s = p.status.rawValue.lowercased()
            let isActive = !p.archived && (s == "active" || s == "funded" || s == "open")
            let candidates = [
                p.id,
                p.journalAccountId ?? "",
                p.id.hasPrefix("the5ers_") ? String(p.id.dropFirst(8)) : "the5ers_\(p.id)"
            ].filter { !$0.isEmpty }
            for c in candidates {
                if isActive {
                    activeIds.insert(c)
                } else {
                    inactiveIds.insert(c)
                }
            }
        }
        activePropAccountIdsCache = activeIds
        inactivePropAccountIdsCache = inactiveIds
    }

    /// Resolves a raw/legacy account identifier to the local account's canonical ID.
    /// Cross-broker IDs with the same numeric suffix stay distinct; an ambiguous unprefixed
    /// legacy ID is left unresolved rather than guessed.
    public func resolvedAccountId(for rawId: String) -> String {
        if accounts.contains(where: { $0.id == rawId }) { return rawId }
        let matches = accounts.filter { $0.id.isEquivalentAccountId(to: rawId) }
        if matches.count == 1 { return matches[0].id }
        if rawId.brokerAccountPrefix == nil {
            let sameClean = accounts.filter { $0.id.cleanAccountId == rawId.cleanAccountId }
            if sameClean.count == 1 { return sameClean[0].id }
        }
        return rawId
    }

    public func accountMatches(_ lhs: String, _ rhs: String) -> Bool {
        if lhs == rhs { return true }
        let resolvedL = resolvedAccountId(for: lhs)
        let resolvedR = resolvedAccountId(for: rhs)
        if resolvedL == resolvedR { return true }
        return false
    }

    nonisolated public static func isDemoAccountRecord(_ account: Account) -> Bool {
        account.broker.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "demo"
    }

    public func isDemoAccount(_ accountId: String) -> Bool {
        let resolved = resolvedAccountId(for: accountId)
        if let acc = accounts.first(where: { $0.id == resolved }) {
            return acc.broker.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "demo"
        }
        return accounts.contains { $0.id.isEquivalentAccountId(to: accountId) && $0.broker.lowercased() == "demo" }
    }

    public func isAccountActive(_ account: Account) -> Bool {
        if account.archivedAt != nil { return false }
        if activePropAccountIdsCache == nil {
            refreshActiveAccountCache()
        }
        let accId = account.id
        if activePropAccountIdsCache?.contains(where: { $0 == accId || $0.isEquivalentAccountId(to: accId) }) == true {
            return true
        }
        if inactivePropAccountIdsCache?.contains(where: { $0 == accId || $0.isEquivalentAccountId(to: accId) }) == true {
            return false
        }
        return true
    }

    public func propAccount(for account: Account) -> PropAccountItem? {
        propAccounts.first { p in
            p.id == account.id ||
            p.id.isEquivalentAccountId(to: account.id) ||
            p.journalAccountId == account.id ||
            (p.journalAccountId.map { $0.isEquivalentAccountId(to: account.id) } ?? false) ||
            p.name == account.name
        }
    }

    public func isPropAccount(_ account: Account) -> Bool {
        account.broker.lowercased() == "the5ers" ||
        account.propProgram != nil ||
        account.id.hasPrefix("the5ers_") ||
        propAccount(for: account) != nil
    }

    public func isAccountVisible(_ account: Account) -> Bool {
        if let v = account.visibleInJournal {
            return v
        }
        return account.archivedAt == nil
    }

    public var visibleAccounts: [Account] {
        if let cached = _cachedVisibleAccounts {
            return cached
        }
        let result = accounts.filter { isAccountVisible($0) }
        _cachedVisibleAccounts = result
        return result
    }

    public var visibleAccountIds: Set<String> {
        if let cached = _cachedVisibleAccountIds {
            return cached
        }
        var ids = Set<String>()
        for acc in visibleAccounts {
            ids.insert(acc.id)
        }
        for prop in propAccounts {
            if isPropAccountVisible(prop) {
                ids.insert(prop.id)
                if let jId = prop.journalAccountId, !jId.isEmpty {
                    ids.insert(jId)
                }
            }
        }
        _cachedVisibleAccountIds = ids
        return ids
    }

    public func isPropAccountVisible(_ prop: PropAccountItem) -> Bool {
        return !prop.archived
    }

    public func isPropEntryVisible(_ entry: PropEntryItem) -> Bool {
        return !entry.voided
    }

    public var activeAccounts: [Account] {
        if let cached = _cachedActiveAccounts {
            return cached
        }
        let result = accounts.filter { isAccountActive($0) }
        _cachedActiveAccounts = result
        return result
    }

    public var mostRecentActiveAccount: Account? {
        if _cachedMostRecentActiveAccountValid {
            return _cachedMostRecentActiveAccount
        }

        let active = activeAccounts
        guard !active.isEmpty else {
            _cachedMostRecentActiveAccount = accounts.first
            _cachedMostRecentActiveAccountValid = true
            return accounts.first
        }

        var latestTradeDateByAccountId: [String: Date] = [:]
        for trade in trades {
            let id = resolvedAccountId(for: trade.accountId)
            if let existing = latestTradeDateByAccountId[id] {
                if trade.openedAt > existing {
                    latestTradeDateByAccountId[id] = trade.openedAt
                }
            } else {
                latestTradeDateByAccountId[id] = trade.openedAt
            }
        }

        var bestAccount: Account? = nil
        var bestDate: Date = .distantPast

        for acc in active {
            if let d = latestTradeDateByAccountId[acc.id], d > bestDate {
                bestDate = d
                bestAccount = acc
            }
        }

        let result = bestAccount ?? active.first ?? accounts.first
        _cachedMostRecentActiveAccount = result
        _cachedMostRecentActiveAccountValid = true
        return result
    }

    public var selectedAccount: Account? {
        if selectedAccountId == "all" {
            return mostRecentActiveAccount ?? visibleAccounts.first ?? accounts.first
        }
        let selId = selectedAccountId
        return accounts.first(where: { $0.id == selId || $0.id.isEquivalentAccountId(to: selId) }) ?? mostRecentActiveAccount ?? accounts.first
    }

    public func selectAccount(id: String) {
        guard selectedAccountId != id else { return }
        selectedAccountId = id
        invalidatePerformanceCaches()
        if trades.filter({ $0.accountId == id }).isEmpty && !executions.filter({ $0.accountId == id }).isEmpty {
            rebuildAccount(accountId: id)
            invalidatePerformanceCaches()
        }
        saveToDisk()
        objectWillChange.send()
    }

    @discardableResult
    public func addAccount(name: String, broker: String = "", currency: String = "USD", initialBalance: Decimal = 0, profitCalcMethod: ProfitCalcMethod = .fifo) -> Account {
        let newAccount = Account(
            name: name,
            broker: broker,
            currency: currency,
            initialBalance: initialBalance,
            profitCalcMethod: profitCalcMethod
        )
        accounts.append(newAccount)
        selectedAccountId = newAccount.id
        saveToDisk(immediate: true)
        AppLogger.info("Added account: \(name) (\(newAccount.id))")
        return newAccount
    }

    public func archiveAccount(id: String, archived: Bool) {
        if let idx = accounts.firstIndex(where: { $0.id == id }) {
            accounts[idx].archivedAt = archived ? Date() : nil
            accounts[idx].updatedAt = Date()
            invalidatePerformanceCaches()
            saveToDisk()
            objectWillChange.send()
            SyncManager.shared.scheduleBackgroundCloudBackup(delaySeconds: 5)
        }
    }

    public func updateAccount(
        id: String,
        name: String,
        broker: String,
        kind: AccountKind,
        currency: String,
        initialBalance: Decimal
    ) {
        guard let idx = accounts.firstIndex(where: { $0.id == id }) else { return }
        accounts[idx].name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        accounts[idx].broker = broker.trimmingCharacters(in: .whitespacesAndNewlines)
        accounts[idx].kind = kind
        accounts[idx].currency = currency
        accounts[idx].initialBalance = initialBalance
        accounts[idx].updatedAt = Date()
        rebuildAccount(accountId: id)
        invalidatePerformanceCaches()
        saveToDisk(immediate: true)
        objectWillChange.send()
        let updatedAcc = accounts[idx]
        Task {
            guard SupabaseService.shared.isConfigured,
                  !pendingDeletedAccountIds.contains(id),
                  !pendingDeletedAccountIds.contains(where: { $0.isEquivalentAccountId(to: id) }),
                  accounts.contains(where: { $0.id == id }) else { return }
            do {
                try await SupabaseService.shared.upsertAccounts([updatedAcc])
            } catch {
                AppLogger.warning("Supabase updateAccount upsert deferred for \(id): \(error.localizedDescription)")
            }
        }
    }

    func deleteLocalAttachments(forTradeKeys tradeKeys: Set<String>) {
        guard !tradeKeys.isEmpty else { return }
        let matching = attachments.filter { $0.ownerType == "trade" && tradeKeys.contains($0.ownerId) }
        for att in matching {
            let fileUrl = attachmentsBaseUrl.appendingPathComponent(att.storagePath)
            try? FileManager.default.removeItem(at: fileUrl)
            pendingDeletedAttachmentIds.insert(att.id)
            pendingDeletedAttachmentPaths[att.id] = att.storagePath
        }
        if !matching.isEmpty {
            let ids = Set(matching.map(\.id))
            attachments.removeAll { ids.contains($0.id) }
        }
        playbookAssessments.removeAll { tradeKeys.contains($0.tradeKey) }
    }

    public func deleteAccount(id: String) {
        let targetId = resolvedAccountId(for: id)
        guard accounts.contains(where: { $0.id == targetId }) else { return }
        let affectedTrades = trades.filter { accountMatches($0.accountId, targetId) }
        let tradeKeys = Set(affectedTrades.map(\.key))
        let affectedExecs = executions.filter { accountMatches($0.accountId, targetId) }
        let execIds = Set(affectedExecs.map(\.id))
        let relatedPropAccounts = propAccounts.filter {
            $0.id == targetId ||
            $0.id.isEquivalentAccountId(to: targetId) ||
            $0.journalAccountId.map { accountMatches($0, targetId) } == true
        }
        let relatedPropAccountIds = Set(relatedPropAccounts.map(\.id))
        let relatedPropEntries = propEntries.filter { entry in
            (entry.accountId.map { relatedPropAccountIds.contains($0) || accountMatches($0, targetId) } ?? false)
        }
        let relatedPropEntryIds = Set(relatedPropEntries.map(\.id))
        let relatedReceiptIds = Set(propReceipts.filter { relatedPropEntryIds.contains($0.payoutId) }.map(\.id))

        deleteLocalAttachments(forTradeKeys: tradeKeys)
        for key in tradeKeys {
            MarketDataCacheStore.shared.invalidateTrade(tradeId: key)
            AICoachSessionStore.shared.clear(key: key)
            TradeReplayCacheStore.shared.invalidateTrade(tradeId: key)
        }
        accounts.removeAll { $0.id == targetId }
        trades.removeAll { tradeKeys.contains($0.key) }
        for fill in affectedExecs where !fill.contentHash.isEmpty {
            executionHashes.remove(fill.dedupKey)
        }
        executions.removeAll { execIds.contains($0.id) }
        propAccounts.removeAll { relatedPropAccountIds.contains($0.id) }
        propEntries.removeAll { relatedPropEntryIds.contains($0.id) }
        propReceipts.removeAll { relatedReceiptIds.contains($0.id) }

        pendingDeletedAccountIds.insert(targetId)
        pendingDeletedTradeKeys.formUnion(tradeKeys)
        pendingDeletedExecutionIds.formUnion(execIds)
        pendingDeletedPropAccountIds.formUnion(relatedPropAccountIds)
        pendingDeletedPropEntryIds.formUnion(relatedPropEntryIds)
        refreshActiveAccountCache()
        if selectedAccountId == targetId || selectedAccountId == id {
            selectedAccountId = mostRecentActiveAccount?.id ?? visibleAccounts.first?.id ?? accounts.first?.id ?? "all"
        }
        invalidatePerformanceCaches()
        saveToDisk(immediate: true)
        objectWillChange.send()
        Task {
            guard SupabaseService.shared.isConfigured else { return }
            do {
                try await SupabaseService.shared.deleteAccount(id: targetId)
                pendingDeletedAccountIds.remove(targetId)
                pendingDeletedTradeKeys.subtract(tradeKeys)
                pendingDeletedExecutionIds.subtract(execIds)
                for entryId in relatedPropEntryIds {
                    do {
                        try await SupabaseService.shared.deletePropEntry(id: entryId)
                        pendingDeletedPropEntryIds.remove(entryId)
                    } catch {
                        AppLogger.warning("Remote prop entry deletion deferred for \(entryId): \(error.localizedDescription)")
                    }
                }
                for propId in relatedPropAccountIds {
                    do {
                        try await SupabaseService.shared.deletePropAccount(id: propId)
                        pendingDeletedPropAccountIds.remove(propId)
                    } catch {
                        AppLogger.warning("Remote prop account deletion deferred for \(propId): \(error.localizedDescription)")
                    }
                }
                saveToDisk()
            } catch {
                AppLogger.warning("Remote account deletion failed for \(targetId); will retry on next sync: \(error.localizedDescription)")
            }
        }
    }

    public func toggleAccountAutoSync(id: String) {
        if let idx = accounts.firstIndex(where: { $0.id == id }) {
            accounts[idx].autoSync.toggle()
            accounts[idx].updatedAt = Date()
            saveToDisk()
            SyncManager.shared.scheduleBackgroundCloudBackup(delaySeconds: 5)
        }
    }

    public func toggleAccountVisibility(id: String) {
        if let idx = accounts.firstIndex(where: { $0.id == id }) {
            let current = isAccountVisible(accounts[idx])
            accounts[idx].visibleInJournal = !current
            accounts[idx].updatedAt = Date()
            invalidatePerformanceCaches()
            saveToDisk()
            objectWillChange.send()
            SyncManager.shared.scheduleBackgroundCloudBackup(delaySeconds: 5)
        }
    }

    public func setBulkAccountVisibility(action: String) {
        for idx in accounts.indices {
            switch action {
            case "select-all":
                accounts[idx].visibleInJournal = true
            case "select-active":
                accounts[idx].visibleInJournal = (accounts[idx].archivedAt == nil)
            case "deselect-all":
                accounts[idx].visibleInJournal = false
            default:
                break
            }
            accounts[idx].updatedAt = Date()
        }
        invalidatePerformanceCaches()
        saveToDisk()
        objectWillChange.send()
        SyncManager.shared.scheduleBackgroundCloudBackup(delaySeconds: 5)
    }
}
