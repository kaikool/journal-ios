import Foundation
import Combine

// MARK: - Trades, Executions & Reconstruction Extension
extension TradeDataStore {
    
    public var filteredTrades: [Trade] {
        if let cached = _cachedFilteredTrades,
           _cachedFilteredTradesAccountId == selectedAccountId {
            return cached
        }
        let result: [Trade]
        if selectedAccountId == "all" || selectedAccountId == "default-acc" || selectedAccountId.isEmpty {
            let visibleIds = visibleAccountIds
            result = trades.filter { trade in
                if trade.symbol == "ACCOUNT" { return false }
                if visibleIds.contains(trade.accountId) { return true }
                return visibleIds.contains(resolvedAccountId(for: trade.accountId))
            }
        } else {
            let selId = selectedAccountId
            let selResolved = resolvedAccountId(for: selId)
            let selPropJournal = propAccounts.first(where: { $0.id == selId || $0.id.isEquivalentAccountId(to: selId) })?.journalAccountId
            result = trades.filter { trade in
                guard trade.symbol != "ACCOUNT" else { return false }
                if trade.accountId == selId || trade.accountId == selResolved { return true }
                if accountMatches(trade.accountId, selId) { return true }
                if let journal = selPropJournal, accountMatches(trade.accountId, journal) { return true }
                return false
            }
        }
        _cachedFilteredTrades = result
        _cachedFilteredTradesAccountId = selectedAccountId
        return result
    }
    
    public var existingHashesForSelectedAccount: Set<String> {
        Set(executions.filter { accountMatches($0.accountId, selectedAccountId) }.map { $0.contentHash })
    }

    /// Account whose trades are authoritative from the MT5 EA fills/rows and must never be rebuilt locally.
    func isMT5BackedAccount(_ accountId: String) -> Bool {
        if accountId.isMT5AccountIdentifier { return true }
        if trades.contains(where: { $0.isMT5Canonical && $0.accountId == accountId }) { return true }
        if executions.contains(where: { $0.id.hasPrefix("mt5-") && $0.accountId == accountId }) { return true }
        let resolved = resolvedAccountId(for: accountId)
        if resolved != accountId {
            if trades.contains(where: { $0.isMT5Canonical && $0.accountId == resolved }) { return true }
            if executions.contains(where: { $0.id.hasPrefix("mt5-") && $0.accountId == resolved }) { return true }
        }
        return false
    }

    /// Synced broker/EA accounts only allow annotation edits; financial fills and trade creation stay external.
    public func isSyncedAccount(_ accountId: String) -> Bool {
        let resolved = resolvedAccountId(for: accountId)
        if accountId.hasPrefix("the5ers_") || accountId.hasPrefix("ctrader_") || accountId.hasPrefix("exness_") ||
            resolved.hasPrefix("the5ers_") || resolved.hasPrefix("ctrader_") || resolved.hasPrefix("exness_") {
            return true
        }
        if accounts.first(where: { $0.id == accountId || $0.id == resolved })?.kind == .sync { return true }
        return isMT5BackedAccount(resolved)
    }

    public func isSyncedTrade(_ trade: Trade) -> Bool {
        isSyncedAccount(trade.accountId) ||
        trade.isMT5Canonical ||
        trade.key.hasPrefix("the5ers_") ||
        trade.key.hasPrefix("ctrader_") ||
        trade.key.hasPrefix("exness_")
    }
    
    /// Currency of every known account, keyed by account id.
    /// Used to convert balances into the reporting currency when accounts are aggregated.
    public var accountCurrencyMap: [String: String] {
        var map: [String: String] = [:]
        for account in accounts {
            map[account.id] = account.currency.uppercased()
        }
        return map
    }
    
    /// Applies new conversion settings and rebuilds the round trips so that the trade P&L,
    /// balances and reports all use the same currency.
    public func applyCurrencyConversion(_ conversion: CurrencyConversion) {
        guard conversion != currencyConversion else { return }
        currencyConversion = conversion
        rebuildAllAccounts(forceRebuildTrades: true)
        saveToDisk(immediate: true)
    }
    
    /// Currency the given account reports commissions and swap in.
    public func accountCurrency(for accountId: String) -> String {
        if let account = accounts.first(where: { $0.id == accountId }) {
            return account.currency.uppercased()
        }
        let resolved = resolvedAccountId(for: accountId)
        if let account = accounts.first(where: { $0.id == resolved || $0.id.isEquivalentAccountId(to: accountId) }) {
            return account.currency.uppercased()
        }
        return currencyConversion.reportingCurrency
    }
    
    /// Imports new fills for an account and triggers reconstruction
    public func importExecutions(accountId: String, newExecutions: [Execution]) {
        let targetId = resolvedAccountId(for: accountId)
        guard accounts.contains(where: { $0.id == targetId }) else {
            AppLogger.warning("Refusing import into unknown account \(accountId).")
            return
        }
        guard !isSyncedAccount(targetId) else {
            AppLogger.warning("Refusing execution import into synced account \(targetId).")
            return
        }
        let normalizedFills: [Execution] = newExecutions.map { fill in
            guard fill.accountId != targetId else { return fill }
            return Execution(
                id: fill.id,
                accountId: targetId,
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
        let existingIds = Set(executions.map { $0.id })
        let existingHashes = executionHashes.union(executions.filter { !$0.contentHash.isEmpty }.map(\.dedupKey))
        
        let uniqueNew = normalizedFills.filter { fill in
            let fillHashKey = fill.contentHash.isEmpty ? "" : fill.dedupKey
            if existingIds.contains(fill.id) || (!fillHashKey.isEmpty && existingHashes.contains(fillHashKey)) {
                return false
            }
            // Check semantic duplicate against fills in the same account
            let semantic = TradeDeduplicator.executionSemanticKey(for: fill)
            let isDuplicate = executions.contains { existing in
                accountMatches(existing.accountId, targetId) &&
                TradeDeduplicator.executionSemanticKey(for: existing) == semantic
            }
            return !isDuplicate
        }
        
        guard !uniqueNew.isEmpty else {
            AppLogger.info("No new unique executions to import.")
            if !trades.contains(where: { accountMatches($0.accountId, targetId) }) && executions.contains(where: { accountMatches($0.accountId, targetId) }) {
                rebuildAccount(accountId: targetId)
                deduplicateTrades()
                invalidatePerformanceCaches()
                saveToDisk(immediate: true)
                objectWillChange.send()
            }
            return
        }
        
        for fill in uniqueNew {
            if !fill.contentHash.isEmpty {
                executionHashes.insert(fill.dedupKey)
            }
            executions.append(fill)
        }
        
        deduplicateExecutions()
        rebuildAccount(accountId: targetId)
        deduplicateTrades()
        saveToDisk(immediate: true)
        AppLogger.info("Imported \(uniqueNew.count) executions for account \(targetId). Rebuilt \(trades.count) trades.")
    }
    
    /// Deduplicates executions by ID, contentHash, and semantic execution attributes
    public func deduplicateExecutions() {
        let cleaned = TradeDeduplicator.deduplicate(executions)
        if cleaned.count != executions.count {
            AppLogger.info("Deduplicated executions from \(executions.count) down to \(cleaned.count)")
            self.executions = cleaned
            self.executionHashes = Set(cleaned.filter { !$0.contentHash.isEmpty }.map(\.dedupKey))
        }
    }
    
    /// Deduplicates trades by key, and by semantic signature (account, symbol, direction, open time, quantity)
    public func deduplicateTrades() {
        let cleaned = TradeDeduplicator.deduplicate(trades)

        if cleaned.count != trades.count {
            AppLogger.info("Deduplicated trades from \(trades.count) down to \(cleaned.count)")
            self.trades = cleaned
            invalidatePerformanceCaches()
        }
    }

    /// Universal invariant auto-healing: aligns trade status with the stored net P&L without
    /// re-deriving financial P&L from prices (authoritative broker values must be preserved).
    public func healAndSanitizeAllTrades() {
        var mutated = false
        var healedCount = 0
        let mt5BackedAccountIds = Set(
            trades.filter { $0.isMT5Canonical }.map { $0.accountId.normalizedAccountIdentity } +
            executions.filter { $0.id.hasPrefix("mt5-") }.map { $0.accountId.normalizedAccountIdentity }
        )

        for i in 0..<trades.count {
            // Never overwrite authoritative MT5 EA-synced P&L or status
            let trade = trades[i]
            if trade.isMT5Canonical ||
               trade.usesMT5Fills ||
               trade.accountId.isMT5AccountIdentifier ||
               mt5BackedAccountIds.contains(trade.accountId.normalizedAccountIdentity) {
                continue
            }
            if trades[i].status.isClosed {
                let correctStatus: TradeStatus = trades[i].netPnl > 0 ? .win : (trades[i].netPnl < 0 ? .loss : .breakeven)
                if trades[i].status != correctStatus {
                    trades[i].status = correctStatus
                    trades[i].updatedAt = Date()
                    mutated = true
                    healedCount += 1
                }
            }
        }

        if mutated {
            AppLogger.info("Universal Auto-Healing repaired \(healedCount) trade(s).")
            invalidatePerformanceCaches()
            saveToDisk()
            SyncManager.shared.scheduleBackgroundCloudBackup(delaySeconds: 5)
        }
    }
    
    /// Reconstructs round trips from raw executions using account profit calculation method
    public func rebuildAccount(accountId: String) {
        let targetId = resolvedAccountId(for: accountId)
        guard accounts.contains(where: { $0.id == targetId }) else { return }
        
        let accountFills = executions.filter { accountMatches($0.accountId, targetId) }
        
        // Native The5ers MCP accounts store reported positions directly as round trips and do not use atomic execution reconstruction.
        // Accounts with atomic executions (such as cTrader accounts even under The5ers broker) MUST rebuild round trips!
        if targetId.hasPrefix("the5ers_") && !targetId.hasPrefix("ctrader_") {
            return
        }
        // Direct Exness or MT5 VPS EA broker-synced trades (with authoritative broker-reported profit) take precedence:
        if targetId.hasPrefix("exness_") && trades.contains(where: { accountMatches($0.accountId, targetId) && $0.key.hasPrefix("exness_") }) {
            return
        }
        if isMT5BackedAccount(targetId) {
            return
        }
        
        guard let reconstructed = reconstructedTrades(accountId: targetId, fills: accountFills) else {
            lastSyncError = "Cannot rebuild trades. Check exchange rates and execution prices."
            return
        }
        applyReconstruction(reconstructed, targetId: targetId, accountFills: accountFills)
    }

    private func reconstructedTrades(accountId: String, fills accountFills: [Execution]) -> [Trade]? {
        guard let account = accounts.first(where: { $0.id == accountId }) else { return nil }
        return TradeReconstructionEngine.checkedRoundTrips(
            executions: accountFills,
            options: .init(
                method: account.profitCalcMethod,
                multipliers: multipliers,
                context: currencyConversion.context,
                accountCurrency: account.currency.uppercased(),
                defaults: defaults
            )
        )
        
    }

    private func applyReconstruction(_ reconstructed: [Trade], targetId: String, accountFills: [Execution]) {
        // Preserve existing user annotations (notes, tags, mistakes, ratings, risk levels) across rebuilds
        var existingAnnotations: [String: (notes: String?, tags: [String], mistakes: [String], rating: Int?, stopLoss: Decimal?, profitTarget: Decimal?, reviewedAt: Date?, playbookId: String?)] = [:]
        for t in trades where accountMatches(t.accountId, targetId) {
            existingAnnotations[t.key] = (t.notes, t.tags, t.mistakes, t.rating, t.stopLoss, t.profitTarget, t.reviewedAt, t.playbookId)
        }
        
        let mergedTrades = reconstructed.compactMap { trade -> Trade? in
            if pendingDeletedTradeKeys.contains(trade.key) { return nil }
            var t = trade
            t.accountId = targetId
            if let ann = existingAnnotations[t.key] {
                t.notes = ann.notes
                t.tags = ann.tags
                t.mistakes = ann.mistakes
                t.rating = ann.rating
                t.stopLoss = ann.stopLoss
                t.profitTarget = ann.profitTarget
                t.reviewedAt = ann.reviewedAt
                t.playbookId = (ann.playbookId?.isEmpty ?? true) ? defaultPlaybook?.id : ann.playbookId
            } else {
                let defaultRisk = JournalDefaultsEngine.defaultRisk(
                    entry: t.avgEntry,
                    direction: t.direction,
                    accountId: targetId,
                    symbol: t.symbol,
                    defaults: defaults
                )
                if t.stopLoss == nil { t.stopLoss = defaultRisk.stopLoss }
                if t.profitTarget == nil { t.profitTarget = defaultRisk.profitTarget }
                if t.playbookId == nil { t.playbookId = defaultPlaybook?.id }
            }
            return t
        }
        
        // Invariant Defense: Explicitly preserve broker-synced trades for this account that are not built from atomic fills
        let fillIds = Set(accountFills.map(\.id))
        var brokerSyncedTrades = trades.filter { trade in
            guard accountMatches(trade.accountId, targetId), !pendingDeletedTradeKeys.contains(trade.key) else { return false }
            return (
                trade.key.hasPrefix("the5ers_") ||
                trade.key.hasPrefix("ctrader_") ||
                trade.key.hasPrefix("exness_") ||
                trade.key.hasPrefix("mt5_") ||
                trade.executionIds.isEmpty ||
                !trade.executionIds.contains(where: { fillIds.contains($0) })
            )
        }
        if let defPbId = defaultPlaybook?.id {
            for i in 0..<brokerSyncedTrades.count {
                if brokerSyncedTrades[i].playbookId == nil || brokerSyncedTrades[i].playbookId?.isEmpty == true {
                    brokerSyncedTrades[i].playbookId = defPbId
                }
            }
        }
        let otherTrades = trades.filter { !accountMatches($0.accountId, targetId) }
        trades = otherTrades + brokerSyncedTrades + mergedTrades
        invalidatePerformanceCaches()
    }
    
    public func rebuildAllAccounts(forceRebuildTrades: Bool = false) {
        deduplicateAndCleanAccounts()
        deduplicateExecutions()
        deduplicateTrades()
        var localAccounts = accounts
        var accountsModified = false
        for i in 0..<localAccounts.count {
            let cleaned = Formatters.cleanAccountName(localAccounts[i].name, balance: localAccounts[i].initialBalance)
            if localAccounts[i].name != cleaned {
                localAccounts[i].name = cleaned
                accountsModified = true
            }
        }
        if accountsModified {
            accounts = localAccounts
        }
        var localPropAccounts = propAccounts
        var propAccountsModified = false
        for i in 0..<localPropAccounts.count {
            let sizeBal = localPropAccounts[i].sizeMinor.map { Decimal($0) / 100 }
            let cleaned = Formatters.cleanAccountName(localPropAccounts[i].name, balance: sizeBal)
            if localPropAccounts[i].name != cleaned {
                localPropAccounts[i].name = cleaned
                propAccountsModified = true
            }
        }
        if propAccountsModified {
            propAccounts = localPropAccounts
        }
        let needsTradeRebuild = forceRebuildTrades || (trades.isEmpty && !executions.isEmpty) || accounts.contains(where: { acc in
            !trades.contains(where: { accountMatches($0.accountId, acc.id) }) && executions.contains(where: { accountMatches($0.accountId, acc.id) })
        })
        if needsTradeRebuild {
            for acc in accounts {
                rebuildAccount(accountId: acc.id)
            }
        }
        deduplicateTrades()
        invalidatePerformanceCaches()
        saveToDisk()
        objectWillChange.send()
    }
    
    public func updateTradeAnnotations(
        key: String,
        notes: String?,
        tags: [String],
        mistakes: [String] = [],
        stopLoss: Decimal?,
        profitTarget: Decimal? = nil,
        rating: Int?,
        playbookId: String? = nil,
        reviewedAt: Date? = nil
    ) {
        guard let index = trades.firstIndex(where: { $0.key == key }) else { return }
        trades[index].notes = notes
        trades[index].tags = tags
        trades[index].mistakes = mistakes
        trades[index].stopLoss = stopLoss
        trades[index].profitTarget = profitTarget
        trades[index].rating = rating
        trades[index].playbookId = playbookId
        trades[index].reviewedAt = reviewedAt
        trades[index].updatedAt = Date()
        saveToDisk()
        AppLogger.info("Updated trade annotations for key: \(key)")
        SyncManager.shared.scheduleBackgroundCloudBackup(delaySeconds: 5)
    }
    
    public func updateTradeExcursions(
        key: String,
        mae: Decimal?,
        mfe: Decimal?,
        maePoints: Decimal? = nil,
        mfePoints: Decimal? = nil
    ) {
        guard let index = trades.firstIndex(where: { $0.key == key }) else { return }
        if trades[index].mae == mae && trades[index].mfe == mfe && trades[index].maePoints == maePoints && trades[index].mfePoints == mfePoints {
            return
        }
        trades[index].mae = mae
        trades[index].mfe = mfe
        trades[index].maePoints = maePoints
        trades[index].mfePoints = mfePoints
        trades[index].updatedAt = Date()
        saveToDisk()
        SyncManager.shared.scheduleBackgroundCloudBackup(delaySeconds: 5)
        AppLogger.info("Updated trade excursions for \(key): MAE=\(mae ?? 0), MFE=\(mfe ?? 0)")
    }
    
    public func addManualTrade(
        accountId: String,
        symbol: String,
        direction: TradeDirection,
        quantity: Decimal,
        entryPrice: Decimal,
        exitPrice: Decimal?,
        openedAt: Date,
        closedAt: Date?,
        fee: Decimal = 0,
        notes: String? = nil,
        tags: [String] = [],
        mistakes: [String] = [],
        rating: Int? = nil,
        stopLoss: Decimal? = nil,
        profitTarget: Decimal? = nil,
        playbookId: String? = nil,
        ruleAssessments: [String: Bool] = [:],
        onConversionFailure: () -> Void = {}
    ) {
        let targetId = resolvedAccountId(for: accountId)
        guard accounts.contains(where: { $0.id == targetId }) else {
            AppLogger.warning("Refusing manual trade creation for unknown account \(accountId).")
            return
        }
        guard !isSyncedAccount(targetId) else {
            AppLogger.warning("Refusing manual trade creation on synced account \(targetId).")
            return
        }
        let cleanSymbol = symbol.uppercased().trimmingCharacters(in: .whitespaces)
        let entrySide: ExecutionSide = (direction == .long) ? .buy : .sell
        let halfFee = (exitPrice != nil) ? (fee / 2) : fee
        
        let entryFill = Execution(
            accountId: targetId,
            symbol: cleanSymbol,
            side: entrySide,
            quantity: quantity,
            price: entryPrice,
            fee: halfFee,
            executedAt: openedAt,
            source: "manual"
        )
        
        var newExecutions = [entryFill]
        
        if let exitP = exitPrice {
            let exitSide: ExecutionSide = (direction == .long) ? .sell : .buy
            let exitTime = closedAt ?? openedAt.addingTimeInterval(3600)
            let exitFill = Execution(
                accountId: targetId,
                symbol: cleanSymbol,
                side: exitSide,
                quantity: quantity,
                price: exitP,
                fee: halfFee,
                executedAt: exitTime,
                source: "manual"
            )
            newExecutions.append(exitFill)
        }
        
        let candidate = executions.filter { accountMatches($0.accountId, targetId) } + newExecutions
        guard let rebuilt = reconstructedTrades(accountId: targetId, fills: candidate) else {
            onConversionFailure()
            return
        }
        for fill in newExecutions {
            if !fill.contentHash.isEmpty {
                executionHashes.insert(fill.dedupKey)
            }
            executions.append(fill)
        }
        
        applyReconstruction(rebuilt, targetId: targetId, accountFills: candidate)
        
        if let idx = trades.firstIndex(where: { t in
            t.accountId == targetId &&
            t.symbol == cleanSymbol &&
            abs(t.openedAt.timeIntervalSince(openedAt)) < 2
        }) {
            trades[idx].notes = notes
            trades[idx].tags = tags
            trades[idx].mistakes = mistakes
            trades[idx].rating = rating
            trades[idx].stopLoss = stopLoss
            trades[idx].profitTarget = profitTarget
            let effectivePlaybookId = (playbookId?.isEmpty ?? true) ? defaultPlaybook?.id : playbookId
            trades[idx].playbookId = effectivePlaybookId
            trades[idx].updatedAt = Date()
            
            if let pbId = effectivePlaybookId, !ruleAssessments.isEmpty {
                let tradeKey = trades[idx].key
                for (rule, followed) in ruleAssessments {
                    let assessment = PlaybookRuleAssessment(
                        tradeKey: tradeKey,
                        playbookId: pbId,
                        rule: rule,
                        followed: followed
                    )
                    if let aIdx = playbookAssessments.firstIndex(where: { $0.id == assessment.id }) {
                        playbookAssessments[aIdx] = assessment
                    } else {
                        playbookAssessments.append(assessment)
                    }
                }
            }
        }
        
        saveToDisk(immediate: true)
        AppLogger.info("Added manual trade for \(cleanSymbol). Total trades now: \(trades.count)")
        SyncManager.shared.scheduleBackgroundCloudBackup(delaySeconds: 5)
    }
    
    public func deleteTrade(key: String) {
        guard let trade = trades.first(where: { $0.key == key }) else { return }
        guard !isSyncedTrade(trade) else {
            AppLogger.warning("Refusing local delete of synced/broker trade \(key).")
            return
        }
        let otherReferencedIds = Set(trades.filter { $0.key != key }.flatMap(\.executionIds))
        let allTradeIds = Set(trade.executionIds)
        let idsToDelete = allTradeIds.subtracting(otherReferencedIds)
        
        let deletedFills = executions.filter { idsToDelete.contains($0.id) }
        for fill in deletedFills where !fill.contentHash.isEmpty {
            executionHashes.remove(fill.dedupKey)
        }
        executions.removeAll { idsToDelete.contains($0.id) }
        
        // Invariant: Explicitly purge the trade from in-memory collection regardless of account type
        trades.removeAll { $0.key == key }
        deleteLocalAttachments(forTradeKeys: [key])
        pendingDeletedTradeKeys.insert(key)
        pendingDeletedExecutionIds.formUnion(idsToDelete)
        
        if !isMT5BackedAccount(trade.accountId) {
            rebuildAccount(accountId: trade.accountId)
        }
        MarketDataCacheStore.shared.invalidateTrade(tradeId: key)
        AICoachSessionStore.shared.clear(key: key)
        TradeReplayCacheStore.shared.invalidateTrade(tradeId: key)
        saveToDisk(immediate: true)
        AppLogger.info("Deleted trade \(key), remaining trades: \(trades.count)")
        Task {
            guard SupabaseService.shared.isConfigured else { return }
            do {
                try await SupabaseService.shared.deleteTrade(key: key)
                if !idsToDelete.isEmpty {
                    try await SupabaseService.shared.deleteExecutions(ids: Array(idsToDelete))
                }
                self.pendingDeletedTradeKeys.remove(key)
                self.pendingDeletedExecutionIds.subtract(idsToDelete)
                self.saveToDisk()
            } catch {
                // Tombstones stay persisted so the next sync retries the remote delete and filters these rows out.
                AppLogger.warning("Remote delete deferred for trade \(key): \(error.localizedDescription)")
            }
        }
    }

    @discardableResult
    public func updateManualTrade(
        key: String,
        symbol: String,
        direction: TradeDirection,
        quantity: Decimal,
        entryPrice: Decimal,
        exitPrice: Decimal?,
        openedAt: Date,
        closedAt: Date?,
        fee: Decimal = 0,
        notes: String? = nil,
        tags: [String] = [],
        mistakes: [String] = [],
        rating: Int? = nil,
        stopLoss: Decimal? = nil,
        profitTarget: Decimal? = nil,
        playbookId: String? = nil,
        onConversionFailure: () -> Void = {}
    ) -> String {
        guard let trade = trades.first(where: { $0.key == key }) else { return key }
        let accId = trade.accountId

        // Critical Defense: If this trade belongs to a synced broker account (such as The5ers or cTrader sync),
        // NEVER synthesize manual execution fills or trigger account rebuild!
        // Instead, update the trade annotations in-place.
        if isSyncedTrade(trade) {
            updateTradeAnnotations(
                key: key,
                notes: notes,
                tags: tags,
                mistakes: mistakes,
                stopLoss: stopLoss,
                profitTarget: profitTarget,
                rating: rating,
                playbookId: playbookId,
                reviewedAt: Date()
            )
            return key
        }
        
        let otherReferencedIds = Set(trades.filter { $0.key != key }.flatMap(\.executionIds))
        let oldIds = Set(trade.executionIds).subtracting(otherReferencedIds)
        let oldFills = executions.filter { oldIds.contains($0.id) }
        let cleanSymbol = symbol.uppercased().trimmingCharacters(in: .whitespaces)
        let entrySide: ExecutionSide = (direction == .long) ? .buy : .sell
        let halfFee = (exitPrice != nil) ? (fee / 2) : fee
        
        let entryFill = Execution(
            accountId: accId,
            symbol: cleanSymbol,
            side: entrySide,
            quantity: quantity,
            price: entryPrice,
            fee: halfFee,
            executedAt: openedAt,
            source: "manual"
        )
        var newExecutions = [entryFill]
        
        if let exitP = exitPrice {
            let exitSide: ExecutionSide = (direction == .long) ? .sell : .buy
            let exitTime = closedAt ?? openedAt.addingTimeInterval(3600)
            let exitFill = Execution(
                accountId: accId,
                symbol: cleanSymbol,
                side: exitSide,
                quantity: quantity,
                price: exitP,
                fee: halfFee,
                executedAt: exitTime,
                source: "manual"
            )
            newExecutions.append(exitFill)
        }
        
        let candidate = executions.filter { accountMatches($0.accountId, accId) && !oldIds.contains($0.id) } + newExecutions
        guard let rebuilt = reconstructedTrades(accountId: accId, fills: candidate) else {
            onConversionFailure()
            return key
        }
        for fill in oldFills where !fill.contentHash.isEmpty {
            executionHashes.remove(fill.dedupKey)
        }
        executions.removeAll { oldIds.contains($0.id) }
        pendingDeletedExecutionIds.formUnion(oldIds)

        for fill in newExecutions {
            if !fill.contentHash.isEmpty {
                executionHashes.insert(fill.dedupKey)
            }
            executions.append(fill)
        }
        
        // Remove the stale row before rebuild so it cannot be preserved as a broker-synced trade.
        trades.removeAll { $0.key == key }
        applyReconstruction(rebuilt, targetId: accId, accountFills: candidate)
        
        var updatedKey = key
        if let idx = trades.firstIndex(where: { t in
            t.accountId == accId &&
            t.symbol == cleanSymbol &&
            abs(t.openedAt.timeIntervalSince(openedAt)) < 2
        }) {
            trades[idx].notes = notes
            trades[idx].tags = tags
            trades[idx].mistakes = mistakes
            trades[idx].rating = rating
            trades[idx].stopLoss = stopLoss
            trades[idx].profitTarget = profitTarget
            trades[idx].playbookId = playbookId
            trades[idx].updatedAt = Date()
            updatedKey = trades[idx].key
        }
        
        if updatedKey != key {
            // Move rule assessments, attachment ownership, notebook links and pending tombstones to the rebuilt trade identity.
            let oldAssessments = playbookAssessments.filter { $0.tradeKey == key }
            playbookAssessments.removeAll { $0.tradeKey == key }
            for old in oldAssessments {
                let moved = PlaybookRuleAssessment(
                    tradeKey: updatedKey,
                    playbookId: old.playbookId,
                    rule: old.rule,
                    followed: old.followed
                )
                if let existing = playbookAssessments.firstIndex(where: { $0.id == moved.id }) {
                    playbookAssessments[existing] = moved
                } else {
                    playbookAssessments.append(moved)
                }
            }
            for idx in attachments.indices where attachments[idx].ownerType == "trade" && attachments[idx].ownerId == key {
                let att = attachments[idx]
                attachments[idx] = Attachment(
                    id: att.id,
                    ownerType: att.ownerType,
                    ownerId: updatedKey,
                    name: att.name,
                    mime: att.mime,
                    size: att.size,
                    storagePath: att.storagePath,
                    status: att.status,
                    createdAt: att.createdAt
                )
            }
            for idx in notebookNotes.indices where notebookNotes[idx].tradeKey == key {
                notebookNotes[idx].tradeKey = updatedKey
                notebookNotes[idx].updatedAt = JournalIds.nowIso()
            }
            pendingDeletedTradeKeys.insert(key)
        }
        saveToDisk(immediate: true)
        MarketDataCacheStore.shared.invalidateTrade(tradeId: key)
        AICoachSessionStore.shared.clear(key: key)
        TradeReplayCacheStore.shared.invalidateTrade(tradeId: key)
        if updatedKey != key {
            MarketDataCacheStore.shared.invalidateTrade(tradeId: updatedKey)
            AICoachSessionStore.shared.clear(key: updatedKey)
            TradeReplayCacheStore.shared.invalidateTrade(tradeId: updatedKey)
        }
        AppLogger.info("Updated manual trade for \(cleanSymbol). Total trades now: \(trades.count)")
        if updatedKey != key {
            Task {
                guard SupabaseService.shared.isConfigured else { return }
                do {
                    try await SupabaseService.shared.deleteTrade(key: key)
                    self.pendingDeletedTradeKeys.remove(key)
                    self.saveToDisk()
                } catch {
                    AppLogger.warning("Remote delete of old trade key \(key) deferred: \(error.localizedDescription)")
                }
            }
        }
        if !oldIds.isEmpty {
            Task {
                guard SupabaseService.shared.isConfigured else { return }
                do {
                    try await SupabaseService.shared.deleteExecutions(ids: Array(oldIds))
                    self.pendingDeletedExecutionIds.subtract(oldIds)
                    self.saveToDisk()
                } catch {
                    AppLogger.warning("Remote delete of old executions deferred: \(error.localizedDescription)")
                }
            }
        }
        SyncManager.shared.scheduleBackgroundCloudBackup(delaySeconds: 5)
        return updatedKey
    }
}
