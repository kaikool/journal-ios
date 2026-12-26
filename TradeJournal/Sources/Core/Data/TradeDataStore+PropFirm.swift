import Foundation
import Combine

// MARK: - Prop Firm Management Extension
extension TradeDataStore {
    
    public func savePropAccount(item: PropAccountItem, reason: String = "User update") {
        let now = JournalIds.nowIso()
        var updated = item
        updated.updatedAt = now
        if let idx = propAccounts.firstIndex(where: { $0.id == item.id }) {
            let old = propAccounts[idx]
            updated.revision = old.revision + 1
            propAccounts[idx] = updated
            let audit = PropAuditItem(
                entityType: "account",
                entityId: item.id,
                beforeJson: try? String(data: JSONEncoder().encode(old), encoding: .utf8),
                afterJson: (try? String(data: JSONEncoder().encode(updated), encoding: .utf8)) ?? "",
                reason: reason
            )
            propAudits.append(audit)
        } else {
            propAccounts.append(updated)
            let audit = PropAuditItem(
                entityType: "account",
                entityId: item.id,
                beforeJson: nil,
                afterJson: (try? String(data: JSONEncoder().encode(updated), encoding: .utf8)) ?? "",
                reason: "Created"
            )
            propAudits.append(audit)
        }
        saveToDisk()
        refreshActiveAccountCache()
        invalidatePerformanceCaches()
        SyncManager.shared.scheduleBackgroundCloudBackup(delaySeconds: 5)
    }
    
    public func archivePropAccount(id: String, archived: Bool, reason: String = "User archive") {
        guard let idx = propAccounts.firstIndex(where: { $0.id == id }) else { return }
        let old = propAccounts[idx]
        var updated = old
        updated.archived = archived
        updated.revision = old.revision + 1
        updated.updatedAt = JournalIds.nowIso()
        propAccounts[idx] = updated
        let audit = PropAuditItem(
            entityType: "account",
            entityId: id,
            beforeJson: try? String(data: JSONEncoder().encode(old), encoding: .utf8),
            afterJson: (try? String(data: JSONEncoder().encode(updated), encoding: .utf8)) ?? "",
            reason: reason
        )
        propAudits.append(audit)
        saveToDisk()
        refreshActiveAccountCache()
        invalidatePerformanceCaches()
        SyncManager.shared.scheduleBackgroundCloudBackup(delaySeconds: 5)
    }
    
    public func savePropEntry(item: PropEntryItem, reason: String = "User update") {
        let now = JournalIds.nowIso()
        var updated = item
        updated.updatedAt = now
        if let idx = propEntries.firstIndex(where: { $0.id == item.id }) {
            let old = propEntries[idx]
            updated.revision = old.revision + 1
            propEntries[idx] = updated
            let audit = PropAuditItem(
                entityType: "entry",
                entityId: item.id,
                beforeJson: try? String(data: JSONEncoder().encode(old), encoding: .utf8),
                afterJson: (try? String(data: JSONEncoder().encode(updated), encoding: .utf8)) ?? "",
                reason: reason
            )
            propAudits.append(audit)
        } else {
            propEntries.append(updated)
            let audit = PropAuditItem(
                entityType: "entry",
                entityId: item.id,
                beforeJson: nil,
                afterJson: (try? String(data: JSONEncoder().encode(updated), encoding: .utf8)) ?? "",
                reason: "Created"
            )
            propAudits.append(audit)
        }
        saveToDisk()
        SyncManager.shared.scheduleBackgroundCloudBackup(delaySeconds: 5)
    }
    
    public func deletePropAccount(id: String) {
        let matchingPropIds = Set(propAccounts.filter { $0.id == id || $0.id.isEquivalentAccountId(to: id) }.map(\.id))
        let allAccountIds = matchingPropIds.union([id])
        let entryIds = Set(propEntries.filter { entry in
            guard let accountId = entry.accountId else { return false }
            return allAccountIds.contains { $0 == accountId || $0.isEquivalentAccountId(to: accountId) }
        }.map { $0.id })
        propAccounts.removeAll { $0.id == id || $0.id.isEquivalentAccountId(to: id) }
        propEntries.removeAll { entryIds.contains($0.id) }
        propReceipts.removeAll { entryIds.contains($0.payoutId) }
        pendingDeletedPropAccountIds.formUnion(allAccountIds)
        pendingDeletedPropEntryIds.formUnion(entryIds)
        deleteAttachments(ownerType: "prop-account", ownerIds: allAccountIds)
        deleteAttachments(ownerType: "prop-entry", ownerIds: entryIds)
        saveToDisk(immediate: true)
        refreshActiveAccountCache()
        invalidatePerformanceCaches()

        let service = SupabaseService.shared
        if !service.isConfigured {
            pendingDeletedPropAccountIds.subtract(allAccountIds)
            pendingDeletedPropEntryIds.subtract(entryIds)
            saveToDisk()
            return
        }
        guard service.hasAuthenticatedSession else {
            AppLogger.info("Remote prop account deletion queued until Supabase sign-in for \(id).")
            return
        }
        for entryId in entryIds {
            RemoteWriteCoordinator.enqueue(key: "prop-entry:\(entryId)") { [weak self] in
                guard let self else { return }
                do {
                    try await SupabaseService.shared.deletePropEntry(id: entryId)
                    self.pendingDeletedPropEntryIds.remove(entryId)
                    self.saveToDisk()
                } catch {
                    AppLogger.warning("Remote prop entry deletion deferred for \(entryId): \(error.localizedDescription)")
                }
            }
        }
        for propId in allAccountIds {
            RemoteWriteCoordinator.enqueue(key: "prop-account:\(propId)") { [weak self] in
                guard let self else { return }
                do {
                    try await SupabaseService.shared.deletePropAccount(id: propId)
                    self.pendingDeletedPropAccountIds.remove(propId)
                    self.saveToDisk()
                } catch {
                    AppLogger.warning("Remote prop account deletion deferred for \(propId): \(error.localizedDescription)")
                }
            }
        }
    }

    public func deletePropEntry(id: String) {
        propEntries.removeAll { $0.id == id }
        propReceipts.removeAll { $0.payoutId == id }
        pendingDeletedPropEntryIds.insert(id)
        deleteAttachments(ownerType: "prop-entry", ownerIds: [id])
        saveToDisk(immediate: true)
        invalidatePerformanceCaches()

        let service = SupabaseService.shared
        if !service.isConfigured {
            pendingDeletedPropEntryIds.remove(id)
            saveToDisk()
            return
        }
        guard service.hasAuthenticatedSession else {
            AppLogger.info("Remote prop entry deletion queued until Supabase sign-in for \(id).")
            return
        }
        RemoteWriteCoordinator.enqueue(key: "prop-entry:\(id)") { [weak self] in
            guard let self else { return }
            do {
                try await SupabaseService.shared.deletePropEntry(id: id)
                self.pendingDeletedPropEntryIds.remove(id)
                self.saveToDisk()
            } catch {
                AppLogger.warning("Remote prop entry deletion deferred for \(id): \(error.localizedDescription)")
            }
        }
    }

    public func voidPropEntry(id: String, voided: Bool, reason: String = "User void") throws {
        guard let idx = propEntries.firstIndex(where: { $0.id == id }) else {
            throw PropFirmError.notFound("Entry not found.")
        }
        let old = propEntries[idx]
        if voided {
            let activeRefunds = propEntries.filter { $0.parentId == id && !$0.voided }
            if !activeRefunds.isEmpty {
                throw PropFirmError.validation("Void linked refunds before voiding their expense.")
            }
        }
        var updated = old
        updated.voided = voided
        updated.revision = old.revision + 1
        updated.updatedAt = JournalIds.nowIso()
        propEntries[idx] = updated
        let audit = PropAuditItem(
            entityType: "entry",
            entityId: id,
            beforeJson: try? String(data: JSONEncoder().encode(old), encoding: .utf8),
            afterJson: (try? String(data: JSONEncoder().encode(updated), encoding: .utf8)) ?? "",
            reason: reason
        )
        propAudits.append(audit)
        saveToDisk()
        SyncManager.shared.scheduleBackgroundCloudBackup(delaySeconds: 5)
    }
    
    public func addPropReceipt(item: PropReceiptItem, reason: String = "User receipt") throws {
        guard let payoutIdx = propEntries.firstIndex(where: { $0.id == item.payoutId }) else {
            throw PropFirmError.notFound("Payout not found.")
        }
        let payout = propEntries[payoutIdx]
        guard !payout.voided else {
            throw PropFirmError.validation("Cannot add receipt to voided payout.")
        }
        guard item.amountMinor > 0 else {
            throw PropFirmError.validation("Enter a positive receipt amount.")
        }
        
        let existingReceiptsForPayout = propReceipts.filter { $0.payoutId == item.payoutId && !$0.voided }
        let existingNet = existingReceiptsForPayout.reduce(Int64(0)) { sum, r in
            sum + (r.kind == "reversal" ? -r.amountMinor : r.amountMinor)
        }
        let signedNew = item.kind == "reversal" ? -item.amountMinor : item.amountMinor
        let totalNetReceived = existingNet + signedNew
        if totalNetReceived < 0 {
            throw PropFirmError.validation("A reversal cannot exceed the money received for this payout.")
        }
        propReceipts.append(item)
        var updatedPayout = payout
        updatedPayout.revision = payout.revision + 1
        updatedPayout.updatedAt = JournalIds.nowIso()
        if totalNetReceived > 0 && updatedPayout.status == .requested {
            updatedPayout.status = .approved
        }
        propEntries[payoutIdx] = updatedPayout
        
        let audit = PropAuditItem(
            entityType: "receipt",
            entityId: item.id,
            beforeJson: nil,
            afterJson: (try? String(data: JSONEncoder().encode(item), encoding: .utf8)) ?? "",
            reason: reason
        )
        propAudits.append(audit)
        saveToDisk()
        SyncManager.shared.scheduleBackgroundCloudBackup(delaySeconds: 5)
    }
    
    public func voidPropReceipt(id: String, payoutId: String, voided: Bool, reason: String = "User void receipt") throws {
        guard let rIdx = propReceipts.firstIndex(where: { $0.id == id && $0.payoutId == payoutId }) else {
            throw PropFirmError.notFound("Receipt not found.")
        }
        let old = propReceipts[rIdx]
        var updated = old
        updated.voided = voided
        propReceipts[rIdx] = updated
        
        let receiptsForPayout = propReceipts.filter { $0.payoutId == payoutId && !$0.voided }
        let totalNet = receiptsForPayout.reduce(0) { $0 + ($1.kind == "reversal" ? -$1.amountMinor : $1.amountMinor) }
        if totalNet < 0 {
            propReceipts[rIdx] = old
            throw PropFirmError.validation("A reversal cannot exceed the money received by that date.")
        }
        
        if let pIdx = propEntries.firstIndex(where: { $0.id == payoutId }) {
            var payout = propEntries[pIdx]
            payout.revision += 1
            payout.updatedAt = JournalIds.nowIso()
            if totalNet == 0 && payout.status == .completed {
                payout.status = .approved
            }
            propEntries[pIdx] = payout
        }
        
        let audit = PropAuditItem(
            entityType: "receipt",
            entityId: id,
            beforeJson: try? String(data: JSONEncoder().encode(old), encoding: .utf8),
            afterJson: (try? String(data: JSONEncoder().encode(updated), encoding: .utf8)) ?? "",
            reason: reason
        )
        propAudits.append(audit)
        saveToDisk()
        SyncManager.shared.scheduleBackgroundCloudBackup(delaySeconds: 5)
    }
    
    public func importPropCsvData(csvText: String, preview: Bool = false) throws -> PropCsvImportResult {
        let (res, newEntries, newReceipts, newAudits) = try PropFirmEngine.importPropCsv(
            csvText: csvText,
            preview: preview,
            existingAccounts: propAccounts,
            existingEntries: propEntries,
            existingReceipts: propReceipts,
            existingAudits: propAudits
        )
        if !preview {
            self.propEntries = newEntries
            self.propReceipts = newReceipts
            self.propAudits = newAudits
            saveToDisk(immediate: true)
            SyncManager.shared.scheduleBackgroundCloudBackup(delaySeconds: 5)
        }
        return res
    }
}
