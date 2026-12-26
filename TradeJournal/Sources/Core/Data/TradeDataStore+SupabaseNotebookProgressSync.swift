import Foundation
import Combine

// MARK: - Supabase Notebook, Settings & Progress Sync Steps

extension TradeDataStore {
    /// Supabase sync step: AttachmentsSettingsAndNotebook. Returns false when the sync was cancelled.
    func syncSupabaseAttachmentsSettingsAndNotebook(_ ctx: inout SupabaseSyncContext) async -> Bool {
        // 5. Synchronize Attachments
        do {
            let pendingPaths = Set(pendingDeletedAttachmentPaths.values)
            let remoteAttachments = try await SupabaseService.shared.fetchAttachments().filter { rAtt in
                !pendingDeletedAttachmentIds.contains(rAtt.id) && !pendingPaths.contains(rAtt.storagePath)
            }
            for rAtt in remoteAttachments {
                if !attachments.contains(where: { $0.id == rAtt.id }) {
                    attachments.append(rAtt)
                }
            }

            let remoteIds = Set(remoteAttachments.map(\.id))
            let remoteById = Dictionary(remoteAttachments.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            let pendingRemoteIds = Set(pendingDeletedAttachmentIds)
            let syncableLocalAttachments = attachments.filter { local in
                !pendingRemoteIds.contains(local.id) && pendingDeletedAttachmentPaths[local.id] == nil
            }
            let newLocalAttachments = syncableLocalAttachments.filter { !remoteIds.contains($0.id) }
            let changedLocalAttachments = syncableLocalAttachments.filter { local in
                guard let remote = remoteById[local.id] else { return false }
                return remote != local
            }
            if !newLocalAttachments.isEmpty || !changedLocalAttachments.isEmpty {
                var uploadedRecords: [Attachment] = []
                for att in newLocalAttachments {
                    let fileUrl = attachmentsBaseUrl.appendingPathComponent(att.storagePath)
                    guard let data = try? Data(contentsOf: fileUrl) else {
                        AppLogger.warning("Supabase attachment file missing locally for \(att.id); skipping record upload.")
                        continue
                    }
                    do {
                        try await SupabaseService.shared.uploadAttachmentFile(
                            storagePath: att.storagePath,
                            data: data,
                            mime: att.mime
                        )
                    } catch {
                        if Self.isCancellation(error) { return false }
                        AppLogger.warning("Supabase attachment file upload failed for \(att.id): \(error.localizedDescription)")
                        continue
                    }
                    uploadedRecords.append(att)
                }
                for att in changedLocalAttachments {
                    if let remote = remoteById[att.id], remote.storagePath != att.storagePath {
                        let fileUrl = attachmentsBaseUrl.appendingPathComponent(att.storagePath)
                        guard let data = try? Data(contentsOf: fileUrl) else {
                            AppLogger.warning("Supabase moved attachment file missing locally for \(att.id); skipping record upload.")
                            continue
                        }
                        do {
                            try await SupabaseService.shared.uploadAttachmentFile(
                                storagePath: att.storagePath,
                                data: data,
                                mime: att.mime
                            )
                        } catch {
                            if Self.isCancellation(error) { return false }
                            AppLogger.warning("Supabase moved attachment file upload failed for \(att.id): \(error.localizedDescription)")
                            continue
                        }
                    }
                    uploadedRecords.append(att)
                }
                if !uploadedRecords.isEmpty {
                    do {
                        try await SupabaseService.shared.upsertAttachments(uploadedRecords)
                    } catch {
                        if Self.isCancellation(error) { return false }
                        AppLogger.warning("Supabase attachment record upload failed: \(error.localizedDescription)")
                    }
                }
            }
        } catch {
            if Self.isCancellation(error) { return false }
            AppLogger.warning("Supabase attachments warning: \(error.localizedDescription)")
        }

        // 6. Synchronize Settings (AI Configuration)
        do {
            let remoteSettings = try await SupabaseService.shared.fetchSettings()
            let remoteAiValue = remoteSettings.first(where: { $0.key == "ai_reflection" })?.value
            let remoteStampRaw = remoteSettings.first(where: { $0.key == "ai_reflection_updated_at" })?.value
            let remoteStamp: Date? = remoteStampRaw.flatMap { Double($0) }.map { Date(timeIntervalSince1970: $0) }

            let localNonDefault = aiSettings != AiSettingsConfig.default

            var decodedRemote: AiSettingsConfig?
            if let remoteAiValue, !remoteAiValue.isEmpty, let data = remoteAiValue.data(using: .utf8) {
                decodedRemote = try? JSONDecoder().decode(AiSettingsConfig.self, from: data)
            }

            var adoptRemote = false
            var uploadLocal = false
            if let decodedRemote {
                let remoteNonDefault = decodedRemote != AiSettingsConfig.default
                if let localStamp = aiSettingsUpdatedAt, let remoteStamp {
                    if localStamp > remoteStamp {
                        uploadLocal = true
                    } else if remoteStamp > localStamp {
                        adoptRemote = true
                    } else if aiSettings != decodedRemote {
                        uploadLocal = true
                    }
                } else if let localStamp = aiSettingsUpdatedAt {
                    _ = localStamp
                    uploadLocal = true
                } else if remoteStamp != nil {
                    adoptRemote = true
                } else if !localNonDefault && remoteNonDefault {
                    adoptRemote = true
                } else if localNonDefault && !remoteNonDefault {
                    uploadLocal = true
                } else if localNonDefault && remoteNonDefault && aiSettings != decodedRemote {
                    uploadLocal = true
                }
            } else if localNonDefault || aiSettingsUpdatedAt != nil {
                uploadLocal = true
            }

            if adoptRemote, let decodedRemote {
                let merged = mergeRemoteAiSettings(decodedRemote, local: aiSettings)
                if merged != aiSettings {
                    isApplyingLoadedSettings = true
                    aiSettings = merged
                    isApplyingLoadedSettings = false
                    saveToDisk()
                }
                if aiSettingsUpdatedAt != remoteStamp {
                    aiSettingsUpdatedAt = remoteStamp
                    saveToDisk()
                }
            } else if uploadLocal {
                var stamp = aiSettingsUpdatedAt
                if stamp == nil {
                    stamp = Date()
                    aiSettingsUpdatedAt = stamp
                    saveToDisk()
                }
                guard let stamp else { return true }
                if let data = try? JSONEncoder().encode(aiSettings),
                   let jsonStr = String(data: data, encoding: .utf8) {
                    let records = [
                        JournalSettingRecord(key: "ai_reflection", value: jsonStr),
                        JournalSettingRecord(key: "ai_reflection_updated_at", value: String(stamp.timeIntervalSince1970))
                    ]
                    do {
                        try await SupabaseService.shared.upsertSettings(records)
                    } catch {
                        if Self.isCancellation(error) { return false }
                        AppLogger.warning("Supabase AI settings upload failed: \(error.localizedDescription)")
                    }
                }
            }
        } catch {
            if Self.isCancellation(error) { return false }
            AppLogger.warning("Supabase settings sync warning: \(error.localizedDescription)")
        }

        // 7. Synchronize Notebook Folders & Notes
        do {
            let remoteFolders = try await SupabaseService.shared.fetchFolders()
            for rF in remoteFolders {
                if let idx = folders.firstIndex(where: { $0.id == rF.id }) {
                    if rF.deletedAt != nil && folders[idx].deletedAt == nil {
                        folders[idx] = rF
                    }
                } else {
                    folders.append(rF)
                }
            }
            let foldersToUpload = folders.filter { local in
                guard let remote = remoteFolders.first(where: { $0.id == local.id }) else { return true }
                if remote == local { return false }
                if remote.deletedAt != nil && local.deletedAt == nil { return false }
                return true
            }
            if !foldersToUpload.isEmpty {
                do {
                    try await SupabaseService.shared.upsertFolders(foldersToUpload)
                } catch {
                    if Self.isCancellation(error) { return false }
                    AppLogger.warning("Supabase folder upload failed: \(error.localizedDescription)")
                }
            }

            let remoteNotes = try await SupabaseService.shared.fetchNotes().filter { rN in
                !pendingDeletedNoteIds.contains(rN.id)
            }
            for rN in remoteNotes {
                if let idx = notebookNotes.firstIndex(where: { $0.id == rN.id }) {
                    if rN.updatedAt >= notebookNotes[idx].updatedAt {
                        notebookNotes[idx] = rN
                    }
                } else {
                    notebookNotes.append(rN)
                }
            }
            let notesToUpload = notebookNotes.filter { local in
                if pendingDeletedNoteIds.contains(local.id) { return false }
                return !remoteNotes.contains(where: { $0.id == local.id && $0.updatedAt >= local.updatedAt })
            }
            if !notesToUpload.isEmpty {
                do {
                    try await SupabaseService.shared.upsertNotes(notesToUpload)
                } catch {
                    if Self.isCancellation(error) { return false }
                    AppLogger.warning("Supabase note upload failed: \(error.localizedDescription)")
                }
            }
        } catch {
            if Self.isCancellation(error) { return false }
            AppLogger.warning("Supabase notebook sync warning: \(error.localizedDescription)")
        }
        return true
    }

    /// Supabase sync step: ProgressRoutines. Returns false when the sync was cancelled.
    func syncSupabaseProgressRoutines(_ ctx: inout SupabaseSyncContext) async -> Bool {
        // 8. Synchronize Progress Rules (Routines) & Checks
        do {
            let remoteRules = try await SupabaseService.shared.fetchProgressRules()
            var localRules = self.progressRules
            var rulesModified = false
            var rulesToUpload: [ProgressRule] = []
            var rulesDeletedOK = Set<String>()
            var failedRuleDeletes = Set<String>()

            for rRule in remoteRules {
                // If permanently deleted locally, enforce deletion on Supabase and skip
                if deletedProgressRuleIds.contains(rRule.id) {
                    do {
                        try await SupabaseService.shared.deleteProgressRule(id: rRule.id)
                        rulesDeletedOK.insert(rRule.id)
                    } catch {
                        if Self.isCancellation(error) { return false }
                        failedRuleDeletes.insert(rRule.id)
                        AppLogger.warning("Remote progress rule deletion deferred for \(rRule.id): \(error.localizedDescription)")
                    }
                    continue
                }

                if let idx = localRules.firstIndex(where: { $0.id == rRule.id }) {
                    let local = localRules[idx]
                    if local.title != rRule.title || local.stage != rRule.stage || local.weekdaysJson != rRule.weekdaysJson || local.archivedAt != rRule.archivedAt {
                        let localStamp = FlexibleDateParser.parse(local.updatedAt) ?? FlexibleDateParser.parse(local.createdAt) ?? .distantPast
                        let remoteStamp = FlexibleDateParser.parse(rRule.updatedAt) ?? FlexibleDateParser.parse(rRule.createdAt) ?? .distantPast
                        if localStamp > remoteStamp || (local.updatedAt == nil && local.archivedAt != nil && rRule.archivedAt == nil) {
                            rulesToUpload.append(local)
                        } else {
                            localRules[idx] = rRule
                            rulesModified = true
                        }
                    }
                } else {
                    localRules.append(rRule)
                    rulesModified = true
                }
            }

            for localRule in localRules {
                if deletedProgressRuleIds.contains(localRule.id) { continue }
                if !remoteRules.contains(where: { $0.id == localRule.id }) {
                    rulesToUpload.append(localRule)
                }
            }

            let countBefore = localRules.count
            localRules.removeAll { deletedProgressRuleIds.contains($0.id) }
            if localRules.count != countBefore {
                rulesModified = true
            }

            if rulesModified {
                await MainActor.run {
                    self.progressRules = localRules
                    self.saveToDisk(immediate: true)
                    self.objectWillChange.send()
                }
            }

            if !rulesToUpload.isEmpty {
                do {
                    try await SupabaseService.shared.upsertProgressRules(rulesToUpload)
                    AppLogger.info("Supabase sync uploaded \(rulesToUpload.count) progress rules")
                } catch {
                    AppLogger.warning("Supabase upsertProgressRules failed: \(error.localizedDescription)")
                }
            }

            let remoteChecks = try await SupabaseService.shared.fetchProgressChecks()
            var localChecks = self.progressChecks
            var checksModified = false
            var checksToUpload: [ProgressCheck] = []
            var failedCheckDeletes = Set<String>()

            for rCheck in remoteChecks {
                if deletedProgressRuleIds.contains(rCheck.ruleId) {
                    do {
                        try await SupabaseService.shared.deleteProgressCheck(id: rCheck.id)
                    } catch {
                        if Self.isCancellation(error) { return false }
                        failedCheckDeletes.insert(rCheck.ruleId)
                        AppLogger.warning("Remote progress check deletion deferred for \(rCheck.id): \(error.localizedDescription)")
                    }
                    continue
                }
                if let idx = localChecks.firstIndex(where: { ($0.ruleId == rCheck.ruleId && $0.date == rCheck.date) || $0.id == rCheck.id }) {
                    if localChecks[idx].done != rCheck.done {
                        let localStamp = FlexibleDateParser.parse(localChecks[idx].updatedAt) ?? .distantPast
                        let remoteStamp = FlexibleDateParser.parse(rCheck.updatedAt) ?? .distantPast
                        if localStamp > remoteStamp {
                            checksToUpload.append(localChecks[idx])
                        } else {
                            localChecks[idx].done = rCheck.done
                            localChecks[idx].updatedAt = rCheck.updatedAt
                            checksModified = true
                        }
                    }
                } else {
                    localChecks.append(rCheck)
                    checksModified = true
                }
            }

            for localCheck in localChecks {
                if deletedProgressRuleIds.contains(localCheck.ruleId) { continue }
                if !remoteChecks.contains(where: { ($0.ruleId == localCheck.ruleId && $0.date == localCheck.date) || $0.id == localCheck.id }) {
                    checksToUpload.append(localCheck)
                }
            }

            let checkCountBefore = localChecks.count
            localChecks.removeAll { deletedProgressRuleIds.contains($0.ruleId) }
            if localChecks.count != checkCountBefore {
                checksModified = true
            }

            if checksModified {
                await MainActor.run {
                    self.progressChecks = localChecks
                    self.saveToDisk(immediate: true)
                    self.objectWillChange.send()
                }
            }

            if !checksToUpload.isEmpty {
                do {
                    try await SupabaseService.shared.upsertProgressChecks(checksToUpload)
                    AppLogger.info("Supabase sync uploaded \(checksToUpload.count) progress checks")
                } catch {
                    AppLogger.warning("Supabase upsertProgressChecks failed: \(error.localizedDescription)")
                }
            }

            let remoteRuleIds = Set(remoteRules.map(\.id))
            let clearableTombstones = deletedProgressRuleIds.filter { id in
                let ruleGone = !remoteRuleIds.contains(id) || rulesDeletedOK.contains(id)
                return ruleGone && !failedRuleDeletes.contains(id) && !failedCheckDeletes.contains(id)
            }
            if !clearableTombstones.isEmpty {
                await MainActor.run {
                    self.deletedProgressRuleIds.subtract(clearableTombstones)
                    self.saveToDisk()
                    self.objectWillChange.send()
                }
            }
        } catch {
            if Self.isCancellation(error) { return false }
            AppLogger.warning("Supabase progress rules/checks sync warning: \(error.localizedDescription)")
        }
        return true
    }

    /// Keeps locally bundled/hardcoded AI keys when a synced remote config has empty key fields.
    private func mergeRemoteAiSettings(_ remote: AiSettingsConfig, local: AiSettingsConfig) -> AiSettingsConfig {
        var merged = remote
        if merged.githubKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { merged.githubKey = local.githubKey }
        if merged.geminiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { merged.geminiKey = local.geminiKey }
        if merged.groqKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { merged.groqKey = local.groqKey }
        if merged.groqBackupKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { merged.groqBackupKey = local.groqBackupKey }
        if merged.openrouterKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { merged.openrouterKey = local.openrouterKey }
        if merged.openaiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { merged.openaiKey = local.openaiKey }
        if merged.anthropicKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { merged.anthropicKey = local.anthropicKey }
        if merged.customKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { merged.customKey = local.customKey }
        if merged.customEndpoint.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { merged.customEndpoint = local.customEndpoint }
        return merged
    }
}
