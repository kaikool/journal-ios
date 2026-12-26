import Foundation
import Combine

// MARK: - Supabase Prop Firm & Journal Sync Steps

extension TradeDataStore {
    /// Supabase sync step: JournalDays. Returns false when the sync was cancelled.
    func syncSupabaseJournalDays(_ ctx: inout SupabaseSyncContext) async -> Bool {
        // Supabase journal_days (calendar notes) sync
        do {
            let allRemoteNotes = try await SupabaseService.shared.fetchJournalDays()
            let remoteNotes = allRemoteNotes.filter { !pendingDeletedJournalDates.contains($0.date) }
            for rNote in remoteNotes {
                if let local = calendarNotes[rNote.date] {
                    if rNote.updatedAt >= local.updatedAt {
                        calendarNotes[rNote.date] = rNote
                        journalDays[rNote.date] = rNote.content
                    }
                } else {
                    calendarNotes[rNote.date] = rNote
                    journalDays[rNote.date] = rNote.content
                }
            }
            let localNotesToUpload = calendarNotes.values.filter { local in
                !pendingDeletedJournalDates.contains(local.date) &&
                !allRemoteNotes.contains(where: { $0.date == local.date && $0.updatedAt >= local.updatedAt })
            }
            if !localNotesToUpload.isEmpty {
                do {
                    try await SupabaseService.shared.upsertJournalDays(Array(localNotesToUpload))
                } catch {
                    if Self.isCancellation(error) { return false }
                    AppLogger.warning("Supabase journal_days upsert warning: \(error.localizedDescription)")
                }
            }
        } catch {
            if Self.isCancellation(error) { return false }
            AppLogger.warning("Supabase journal_days sync warning: \(error.localizedDescription)")
        }
        return true
    }

    /// Supabase sync step: PropAccounts. Returns false when the sync was cancelled.
    func syncSupabasePropAccounts(_ ctx: inout SupabaseSyncContext) async -> Bool {
        // 4. Synchronize Prop Accounts
        do {
            let remotePropAccounts = try await SupabaseService.shared.fetchPropAccounts()
            ctx.propCount = remotePropAccounts.count
            for rAcc in remotePropAccounts {
                if pendingDeletedPropAccountIds.contains(rAcc.id) || pendingDeletedPropAccountIds.contains(where: { $0.isEquivalentAccountId(to: rAcc.id) }) {
                    continue
                }
                if let jId = rAcc.journalAccountId,
                   pendingDeletedAccountIds.contains(jId) || pendingDeletedAccountIds.contains(where: { $0.isEquivalentAccountId(to: jId) }) {
                    continue
                }
                if let idx = propAccounts.firstIndex(where: { $0.id == rAcc.id || $0.id.isEquivalentAccountId(to: rAcc.id) }) {
                    let local = propAccounts[idx]
                    if rAcc.revision > local.revision {
                        var merged = rAcc
                        if merged.journalAccountId == nil || merged.journalAccountId?.isEmpty == true {
                            merged.journalAccountId = local.journalAccountId
                        }
                        propAccounts[idx] = merged
                    } else if rAcc.revision == local.revision && local.firm != "The5ers" {
                        var merged = rAcc
                        if merged.journalAccountId == nil || merged.journalAccountId?.isEmpty == true {
                            merged.journalAccountId = local.journalAccountId
                        }
                        propAccounts[idx] = merged
                    }
                } else {
                    propAccounts.append(rAcc)
                }
            }
            cleanupLegacyThe5ersCorruptions()
            let validAccIds = Set(accounts.map { $0.id })
            let validPropIds = Set(propAccounts.map { $0.id })
            for idx in 0..<propAccounts.count {
                if let jId = propAccounts[idx].journalAccountId, !jId.isEmpty {
                    if !validAccIds.contains(jId) {
                        if let matched = accounts.first(where: { $0.id.isEquivalentAccountId(to: jId) }) {
                            propAccounts[idx].journalAccountId = matched.id
                        } else if ctx.accountsSynced && (pendingDeletedAccountIds.contains(jId) || pendingDeletedAccountIds.contains(where: { $0.isEquivalentAccountId(to: jId) })) {
                            propAccounts[idx].journalAccountId = nil
                        }
                    }
                }
                if let pId = propAccounts[idx].parentId, !pId.isEmpty {
                    if !validPropIds.contains(pId) {
                        propAccounts[idx].parentId = nil
                    }
                }
            }
            
            let propAccountsToUpload = propAccounts.filter { p in
                !pendingDeletedPropAccountIds.contains(p.id) &&
                !pendingDeletedPropAccountIds.contains(where: { $0.isEquivalentAccountId(to: p.id) }) &&
                !(p.journalAccountId.map { jId in pendingDeletedAccountIds.contains(jId) || pendingDeletedAccountIds.contains(where: { d in d.isEquivalentAccountId(to: jId) }) } ?? false)
            }
            if !propAccountsToUpload.isEmpty {
                do {
                    try await SupabaseService.shared.upsertPropAccounts(propAccountsToUpload)
                } catch {
                    if Self.isCancellation(error) { return false }
                    AppLogger.warning("Supabase prop accounts upsert warning: \(error.localizedDescription)")
                    ctx.warnings.append("Prop accounts upload: \(error.localizedDescription)")
                }
            }
        } catch {
            if Self.isCancellation(error) { return false }
            AppLogger.warning("Supabase prop accounts warning: \(error.localizedDescription)")
        }
        return true
    }

    /// Supabase sync step: PropEntries. Returns false when the sync was cancelled.
    func syncSupabasePropEntries(_ ctx: inout SupabaseSyncContext) async -> Bool {
        do {
            let remotePropEntries = try await SupabaseService.shared.fetchPropEntries()
            for rEntry in remotePropEntries {
                if pendingDeletedPropEntryIds.contains(rEntry.id) { continue }
                if let aId = rEntry.accountId, pendingDeletedPropAccountIds.contains(aId) || pendingDeletedPropAccountIds.contains(where: { $0.isEquivalentAccountId(to: aId) }) {
                    continue
                }
                if let idx = propEntries.firstIndex(where: { $0.id == rEntry.id }) {
                    if rEntry.revision >= propEntries[idx].revision {
                        propEntries[idx] = rEntry
                    }
                } else {
                    propEntries.append(rEntry)
                }
            }
            cleanupLegacyThe5ersCorruptions()
            deduplicatePropEntries()
            
            let currentPropIds = Set(propAccounts.map { $0.id })
            let currentEntryIds = Set(propEntries.map { $0.id })
            for idx in 0..<propEntries.count {
                if propEntries[idx].firm == "The5ers" && propEntries[idx].kind == "expense" && propEntries[idx].id.hasPrefix("the5ers_purchase_") {
                    propEntries[idx].accountId = nil
                } else if let aId = propEntries[idx].accountId, !aId.isEmpty {
                    if !currentPropIds.contains(aId) {
                        if let matched = propAccounts.first(where: { $0.id.isEquivalentAccountId(to: aId) }) {
                            propEntries[idx].accountId = matched.id
                        } else {
                            propEntries[idx].accountId = nil
                        }
                    }
                }
                if let pId = propEntries[idx].parentId, !pId.isEmpty {
                    if !currentEntryIds.contains(pId) {
                        propEntries[idx].parentId = nil
                    }
                }
            }
            
            let propEntriesToUpload = propEntries.filter { entry in
                guard !pendingDeletedPropEntryIds.contains(entry.id) else { return false }
                if let aId = entry.accountId,
                   pendingDeletedPropAccountIds.contains(aId) || pendingDeletedPropAccountIds.contains(where: { $0.isEquivalentAccountId(to: aId) }) {
                    return false
                }
                return true
            }
            if !propEntriesToUpload.isEmpty {
                do {
                    try await SupabaseService.shared.upsertPropEntries(propEntriesToUpload)
                } catch {
                    if Self.isCancellation(error) { return false }
                    AppLogger.warning("Supabase prop entries upsert warning: \(error.localizedDescription)")
                    ctx.warnings.append("Prop entries upload: \(error.localizedDescription)")
                }
            }
        } catch {
            if Self.isCancellation(error) { return false }
            AppLogger.warning("Supabase prop entries warning: \(error.localizedDescription)")
        }
        return true
    }

    /// Supabase sync step: PropReceipts. Returns false when the sync was cancelled.
    func syncSupabasePropReceipts(_ ctx: inout SupabaseSyncContext) async -> Bool {
        do {
            let remotePropReceipts = try await SupabaseService.shared.fetchPropReceipts()
            for rRcpt in remotePropReceipts {
                if pendingDeletedPropEntryIds.contains(rRcpt.payoutId) { continue }
                if let idx = propReceipts.firstIndex(where: { $0.id == rRcpt.id }) {
                    let local = propReceipts[idx]
                    if local.voided {
                        // Local void wins until synced.
                    } else if rRcpt.voided {
                        propReceipts[idx] = rRcpt
                    } else if local != rRcpt {
                        // Receipts are immutable apart from void state; keep local edits.
                    }
                } else {
                    propReceipts.append(rRcpt)
                }
            }
            deduplicatePropReceipts()
            
            let validEntryIds = Set(propEntries.map { $0.id })
            var receiptsToUpload: [PropReceiptItem] = []
            for rcpt in propReceipts {
                if validEntryIds.contains(rcpt.payoutId) {
                    receiptsToUpload.append(rcpt)
                } else {
                    AppLogger.warning("Supabase sync: Keeping local receipt \(rcpt.id) but skipping upload because payout entry \(rcpt.payoutId) is not present locally.")
                }
            }
            
            if !receiptsToUpload.isEmpty {
                do {
                    try await SupabaseService.shared.upsertPropReceipts(receiptsToUpload)
                } catch {
                    if Self.isCancellation(error) { return false }
                    AppLogger.warning("Supabase prop receipts upsert warning: \(error.localizedDescription)")
                    ctx.warnings.append("Prop receipts upload: \(error.localizedDescription)")
                }
            }
        } catch {
            if Self.isCancellation(error) { return false }
            AppLogger.warning("Supabase prop receipts warning: \(error.localizedDescription)")
        }
        return true
    }

    /// Supabase sync step: PropAudits. Returns false when the sync was cancelled.
    func syncSupabasePropAudits(_ ctx: inout SupabaseSyncContext) async -> Bool {
        do {
            let remotePropAudits = try await SupabaseService.shared.fetchPropAudits()
            for rAudit in remotePropAudits {
                if !propAudits.contains(where: { $0.id == rAudit.id }) {
                    propAudits.append(rAudit)
                }
            }
            if !propAudits.isEmpty {
                do {
                    try await SupabaseService.shared.upsertPropAudits(propAudits)
                } catch {
                    if Self.isCancellation(error) { return false }
                    let msg = error.localizedDescription.lowercased()
                    if msg.contains("row-level security") || msg.contains("rls") {
                        AppLogger.warning("Supabase prop audits RLS: \(error.localizedDescription)")
                    } else {
                        AppLogger.warning("Supabase prop audits upsert warning: \(error.localizedDescription)")
                        ctx.warnings.append("Prop audits upload: \(error.localizedDescription)")
                    }
                }
            }
        } catch {
            if Self.isCancellation(error) { return false }
            AppLogger.warning("Supabase prop audits warning: \(error.localizedDescription)")
        }
        return true
    }

    /// Supabase sync step: MissedTrades. Returns false when the sync was cancelled.
    func syncSupabaseMissedTrades(_ ctx: inout SupabaseSyncContext) async -> Bool {
        // 9. Synchronize Missed Trades
        do {
            let fetchedMissed = try await SupabaseService.shared.fetchMissedTrades()
            let remoteMissed = fetchedMissed.filter { !pendingDeletedMissedTradeIds.contains($0.id) }
            var localMissed = self.missedTrades
            var missedModified = false
            var missedToUpload: [MissedTrade] = []
            for rMissed in remoteMissed {
                if let idx = localMissed.firstIndex(where: { $0.id == rMissed.id }) {
                    let local = localMissed[idx]
                    if local == rMissed { continue }
                    if local.archivedAt != nil && rMissed.archivedAt == nil {
                        missedToUpload.append(local)
                    } else if rMissed.archivedAt != nil {
                        localMissed[idx] = rMissed
                        missedModified = true
                    } else {
                        missedToUpload.append(local)
                    }
                } else {
                    localMissed.append(rMissed)
                    missedModified = true
                }
            }
            if missedModified {
                self.missedTrades = localMissed
                saveToDisk(immediate: true)
            }
            let remoteIds = Set(remoteMissed.map(\.id))
            let dirtyIds = Set(missedToUpload.map(\.id))
            let missingLocal = localMissed.filter { local in
                !pendingDeletedMissedTradeIds.contains(local.id) &&
                !remoteIds.contains(local.id) &&
                !dirtyIds.contains(local.id)
            }
            let uploadPayload = (missedToUpload + missingLocal).filter { !pendingDeletedMissedTradeIds.contains($0.id) }
            if !uploadPayload.isEmpty {
                do {
                    try await SupabaseService.shared.upsertMissedTrades(uploadPayload)
                } catch {
                    if Self.isCancellation(error) { return false }
                    AppLogger.warning("Supabase missed trades upsert warning: \(error.localizedDescription)")
                }
            }
        } catch {
            if Self.isCancellation(error) { return false }
            AppLogger.warning("Supabase missed trades sync warning: \(error.localizedDescription)")
        }
        return true
    }
}
