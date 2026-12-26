import Foundation
import Combine
#if canImport(UIKit)
import UIKit
#endif

// MARK: - Serialized Remote Write Coordinator
/// Chains fire-and-forget remote writes per logical entity so an in-flight upsert can never
/// execute after a subsequent delete and resurrect the deleted row.
@MainActor
internal enum RemoteWriteCoordinator {
    private static var tails: [String: Task<Void, Never>] = [:]
    private static var tokens: [String: UUID] = [:]

    static func enqueue(
        key: String,
        operation: @escaping @MainActor @Sendable () async -> Void
    ) {
        let previous = tails[key]
        let token = UUID()
        tokens[key] = token
        let task = Task { @MainActor in
            if let previous {
                _ = await previous.value
            }
            await operation()
        }
        tails[key] = task
        Task { @MainActor in
            _ = await task.value
            if tokens[key] == token {
                tokens.removeValue(forKey: key)
                tails.removeValue(forKey: key)
            }
        }
    }
}

// MARK: - Notebook, Calendar Notes & Attachments Extension
extension TradeDataStore {
    
    // MARK: - Notebook & Folders
    
    public func createFolder(name: String) throws -> NotebookFolder {
        let (folder, updated) = try NotebookEngine.createFolder(name: name, existingFolders: folders)
        self.folders = updated
        saveToDisk()
        Task {
            if SupabaseService.shared.isConfigured {
                do {
                    try await SupabaseService.shared.upsertFolders([folder])
                } catch {
                    AppLogger.warning("Supabase folder creation upload deferred for \(folder.id): \(error.localizedDescription)")
                }
            }
        }
        return folder
    }

    public func renameFolder(id: String, name: String) throws {
        let updated = try NotebookEngine.renameFolder(id: id, name: name, existingFolders: folders)
        self.folders = updated
        saveToDisk()
        if let f = folders.first(where: { $0.id == id }) {
            Task {
                if SupabaseService.shared.isConfigured {
                    do {
                        try await SupabaseService.shared.upsertFolders([f])
                    } catch {
                        AppLogger.warning("Supabase folder rename upload deferred for \(id): \(error.localizedDescription)")
                    }
                }
            }
        }
    }
    
    public func deleteFolder(id: String) throws {
        let affectedNoteIds = Set(notebookNotes.filter { $0.folderId == id }.map(\.id))
        let (updatedFolders, updatedNotes) = try NotebookEngine.deleteFolder(id: id, folders: folders, notes: notebookNotes)
        self.folders = updatedFolders
        self.notebookNotes = updatedNotes
        saveToDisk(immediate: true)
        let deletedFolder = updatedFolders.first(where: { $0.id == id })
        let movedNotes = updatedNotes.filter { affectedNoteIds.contains($0.id) }
        Task {
            if SupabaseService.shared.isConfigured {
                if let deletedFolder {
                    do {
                        try await SupabaseService.shared.upsertFolders([deletedFolder])
                    } catch {
                        AppLogger.warning("Supabase folder delete upload deferred for \(id): \(error.localizedDescription)")
                    }
                }
                if !movedNotes.isEmpty {
                    do {
                        try await SupabaseService.shared.upsertNotes(movedNotes)
                    } catch {
                        AppLogger.warning("Supabase moved note upload deferred: \(error.localizedDescription)")
                    }
                }
            }
        }
    }
    
    public func createNote(
        folderId: String? = nil,
        title: String = "",
        content: String = "",
        tags: [String] = [],
        tradeKey: String? = nil,
        dayDate: String? = nil
    ) throws -> NotebookNote {
        let (note, updated) = try NotebookEngine.createNote(
            folderId: folderId,
            title: title,
            content: content,
            tags: tags,
            tradeKey: tradeKey,
            dayDate: dayDate,
            folders: folders,
            existingNotes: notebookNotes
        )
        self.notebookNotes = updated
        saveToDisk()
        if SupabaseService.shared.isConfigured {
            RemoteWriteCoordinator.enqueue(key: "note:\(note.id)") {
                do {
                    try await SupabaseService.shared.upsertNotes([note])
                } catch {
                    AppLogger.warning("Supabase note creation upload deferred for \(note.id): \(error.localizedDescription)")
                }
            }
        }
        return note
    }
    
    public func patchNote(
        id: String,
        title: String? = nil,
        content: String? = nil,
        tags: [String]? = nil,
        folderId: String? = nil,
        tradeKey: String?? = nil
    ) throws -> NotebookNote {
        let (note, updated) = try NotebookEngine.patchNote(
            id: id,
            title: title,
            content: content,
            tags: tags,
            folderId: folderId,
            tradeKey: tradeKey,
            folders: folders,
            notes: notebookNotes
        )
        self.notebookNotes = updated
        saveToDisk()
        if SupabaseService.shared.isConfigured {
            RemoteWriteCoordinator.enqueue(key: "note:\(note.id)") {
                do {
                    try await SupabaseService.shared.upsertNotes([note])
                } catch {
                    AppLogger.warning("Supabase note update upload deferred for \(note.id): \(error.localizedDescription)")
                }
            }
        }
        return note
    }
    
    public func deleteNote(id: String) {
        self.notebookNotes = NotebookEngine.deleteNote(id: id, notes: notebookNotes)
        pendingDeletedNoteIds.insert(id)
        deleteAttachments(ownerType: "note", ownerIds: [id])
        saveToDisk(immediate: true)

        let service = SupabaseService.shared
        if !service.isConfigured {
            pendingDeletedNoteIds.remove(id)
            saveToDisk()
            return
        }
        guard service.hasAuthenticatedSession else {
            AppLogger.info("Remote note deletion queued until Supabase sign-in for \(id).")
            return
        }
        RemoteWriteCoordinator.enqueue(key: "note:\(id)") { [weak self] in
            guard let self else { return }
            do {
                try await SupabaseService.shared.deleteNote(id: id)
                self.pendingDeletedNoteIds.remove(id)
                self.saveToDisk()
            } catch {
                AppLogger.warning("Remote note deletion deferred for \(id): \(error.localizedDescription)")
            }
        }
    }
    
    public func saveJournalDayNote(date: String, note: String) {
        let trimmed = note.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            deleteCalendarNote(for: date)
            return
        }
        pendingDeletedJournalDates.remove(date)
        self.journalDays[date] = note
        let jNote = JournalNote(date: date, content: note, updatedAt: Date())
        self.calendarNotes[date] = jNote
        saveToDisk()
        if SupabaseService.shared.isConfigured {
            RemoteWriteCoordinator.enqueue(key: "journal:\(date)") {
                do {
                    try await SupabaseService.shared.upsertJournalDay(jNote)
                } catch {
                    AppLogger.warning("Journal day note upload deferred for \(date): \(error.localizedDescription)")
                }
            }
        }
    }
    
    public func getJournalDayNote(date: String) -> String {
        self.journalDays[date] ?? ""
    }
    
    public func filteredNotes(
        folderId: String? = nil,
        searchQuery: String? = nil,
        tag: String? = nil,
        sort: NoteSortOrder = .updated
    ) -> (notes: [NotebookNote], folders: [NotebookFolder]) {
        NotebookEngine.filterNotes(
            notes: notebookNotes,
            folders: folders,
            folderId: folderId,
            searchQuery: searchQuery,
            tag: tag,
            sort: sort
        )
    }
    
    // MARK: - Calendar Notes
    
    public func saveCalendarNote(_ note: JournalNote) {
        let trimmed = note.content.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty && (note.rating == nil || note.rating == 0) {
            deleteCalendarNote(for: note.date)
            return
        }
        pendingDeletedJournalDates.remove(note.date)
        calendarNotes[note.date] = note
        journalDays[note.date] = note.content
        saveToDisk()
        if SupabaseService.shared.isConfigured {
            RemoteWriteCoordinator.enqueue(key: "journal:\(note.date)") {
                do {
                    try await SupabaseService.shared.upsertJournalDay(note)
                } catch {
                    AppLogger.warning("Calendar note upload deferred for \(note.date): \(error.localizedDescription)")
                }
            }
        }
    }
    
    public func deleteCalendarNote(for date: String) {
        calendarNotes.removeValue(forKey: date)
        journalDays.removeValue(forKey: date)
        pendingDeletedJournalDates.insert(date)
        deleteAttachments(ownerType: "day", ownerIds: [date])
        saveToDisk(immediate: true)

        let service = SupabaseService.shared
        if !service.isConfigured {
            pendingDeletedJournalDates.remove(date)
            saveToDisk()
            return
        }
        guard service.hasAuthenticatedSession else {
            AppLogger.info("Remote calendar note deletion queued until Supabase sign-in for \(date).")
            return
        }
        RemoteWriteCoordinator.enqueue(key: "journal:\(date)") { [weak self] in
            guard let self else { return }
            do {
                try await SupabaseService.shared.deleteJournalDay(date: date)
                self.pendingDeletedJournalDates.remove(date)
                self.saveToDisk()
            } catch {
                AppLogger.warning("Remote calendar note deletion deferred for \(date): \(error.localizedDescription)")
            }
        }
    }
    
    // MARK: - Attachments Management
    
    public var attachmentsBaseUrl: URL {
        let baseDir: URL
        if persistenceEnabled {
            baseDir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first ?? FileManager.default.temporaryDirectory
        } else {
            baseDir = FileManager.default.temporaryDirectory
                .appendingPathComponent("trade_journal_disabled_attachments_\(storeId.uuidString)")
        }
        let dir = baseDir.appendingPathComponent("attachments")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }
    
    public func attachmentsFor(ownerType: String, ownerId: String) -> [Attachment] {
        attachments.filter { $0.ownerType == ownerType && $0.ownerId == ownerId }
    }
    
    public func addAttachment(
        ownerType: String,
        ownerId: String,
        name: String,
        data: Data
    ) throws -> Attachment {
        let validation = try AttachmentEngine.validateAttachment(data: data, declaredName: name)
        let attId = JournalIds.newId()
        let relativePath = AttachmentEngine.storagePath(
            ownerType: ownerType,
            ownerId: ownerId,
            id: attId,
            name: validation.cleanName
        )
        
        let fileUrl = attachmentsBaseUrl.appendingPathComponent(relativePath)
        try FileManager.default.createDirectory(
            at: fileUrl.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try data.write(to: fileUrl, options: .atomic)
        
        let attachment = Attachment(
            id: attId,
            ownerType: ownerType,
            ownerId: ownerId,
            name: validation.cleanName,
            mime: validation.mime,
            size: data.count,
            storagePath: relativePath,
            status: "ready"
        )
        
        attachments.append(attachment)
        saveToDisk(immediate: true)
        
        if SupabaseService.shared.isConfigured {
            RemoteWriteCoordinator.enqueue(key: "attachment:\(attId)") {
                do {
                    try await SupabaseService.shared.uploadAttachmentFile(
                        storagePath: relativePath,
                        data: data,
                        mime: validation.mime
                    )
                    try await SupabaseService.shared.upsertAttachments([attachment])
                } catch {
                    AppLogger.warning("Supabase attachment upload deferred for \(attId): \(error.localizedDescription)")
                }
            }
        }
        
        return attachment
    }
    
    public func saveChartScreenshot(
        tradeKey: String,
        symbol: String,
        dataUrl: String
    ) throws -> Attachment {
        let data = try AttachmentEngine.validateChartScreenshotPng(dataUrl: dataUrl)
        let safeSymbol = symbol
            .replacingOccurrences(of: #"[^a-zA-Z0-9._-]+"#, with: "-", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        let filename = "chart-\(safeSymbol.isEmpty ? "trade" : safeSymbol).png"
        return try addAttachment(
            ownerType: "trade",
            ownerId: tradeKey,
            name: filename,
            data: data
        )
    }
    
    public func deleteAttachment(id: String) throws {
        guard let att = attachments.first(where: { $0.id == id }) else { return }
        removeAttachmentsAndScheduleRemoteDeletion([att])
    }

    /// Deletes every local attachment for the given owner type/ids and queues remote cleanup.
    /// Used when non-trade owners (notes, days, missed trades, prop accounts/entries) are removed.
    func deleteAttachments(ownerType: String, ownerIds: Set<String>) {
        guard !ownerIds.isEmpty else { return }
        let matching = attachments.filter { $0.ownerType == ownerType && ownerIds.contains($0.ownerId) }
        removeAttachmentsAndScheduleRemoteDeletion(matching)
    }

    private func removeAttachmentsAndScheduleRemoteDeletion(_ items: [Attachment]) {
        guard !items.isEmpty else { return }
        let removedIds = Set(items.map { $0.id })
        attachments.removeAll { removedIds.contains($0.id) }
        for att in items {
            if !att.storagePath.isEmpty {
                let fileUrl = attachmentsBaseUrl.appendingPathComponent(att.storagePath)
                try? FileManager.default.removeItem(at: fileUrl)
            }
            pendingDeletedAttachmentIds.insert(att.id)
            pendingDeletedAttachmentPaths[att.id] = att.storagePath
        }
        saveToDisk(immediate: true)

        let service = SupabaseService.shared
        if !service.isConfigured {
            for att in items {
                pendingDeletedAttachmentIds.remove(att.id)
                pendingDeletedAttachmentPaths.removeValue(forKey: att.id)
            }
            saveToDisk()
            return
        }
        guard service.hasAuthenticatedSession else {
            AppLogger.info("Remote attachment deletion queued until Supabase sign-in for \(items.map(\.id).joined(separator: ",")).")
            return
        }
        for att in items {
            RemoteWriteCoordinator.enqueue(key: "attachment:\(att.id)") { [weak self] in
                guard let self else { return }
                do {
                    if !att.storagePath.isEmpty {
                        try await SupabaseService.shared.deleteAttachmentFile(storagePath: att.storagePath)
                    }
                    try await SupabaseService.shared.deleteAttachmentRecord(id: att.id)
                    // Keep both tombstones until the storage object and row delete both succeed.
                    self.pendingDeletedAttachmentIds.remove(att.id)
                    self.pendingDeletedAttachmentPaths.removeValue(forKey: att.id)
                    self.saveToDisk()
                } catch {
                    AppLogger.warning("Remote attachment deletion deferred for \(att.id): \(error.localizedDescription)")
                }
            }
        }
    }
    
    public func attachmentFileData(storagePath: String) -> Data? {
        let fileUrl = attachmentsBaseUrl.appendingPathComponent(storagePath)
        return try? Data(contentsOf: fileUrl)
    }

    // MARK: - Unified AI & Document Notebook Saving & Clipboard Helper

    @discardableResult
    public func upsertNotebookNoteInFolder(
        folderName: String,
        existingNoteId: String?,
        title: String,
        content: String,
        tags: [String],
        tradeKey: String? = nil,
        dayDate: String? = JournalIds.todayDateString()
    ) -> NotebookNote? {
        guard !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        let folder: NotebookFolder
        if let existing = folders.first(where: { $0.name.lowercased() == folderName.lowercased() }) {
            folder = existing
        } else {
            do {
                folder = try createFolder(name: folderName)
            } catch {
                AppLogger.warning("Failed to create folder '\(folderName)': \(error.localizedDescription)")
                return nil
            }
        }

        do {
            let note: NotebookNote
            if let existingId = existingNoteId {
                note = try patchNote(
                    id: existingId,
                    title: title,
                    content: content,
                    tags: tags,
                    folderId: folder.id
                )
            } else {
                note = try createNote(
                    folderId: folder.id,
                    title: title,
                    content: content,
                    tags: tags,
                    tradeKey: tradeKey,
                    dayDate: dayDate
                )
            }
            NativeHaptics.success()
            return note
        } catch {
            AppLogger.warning("Failed to save note to '\(folderName)': \(error.localizedDescription)")
            return nil
        }
    }

    public static func copyToClipboard(_ text: String, onStateChanged: @escaping (Bool) -> Void) {
        UIPasteboard.general.string = text
        onStateChanged(true)
        NativeHaptics.lightImpact()
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
            onStateChanged(false)
        }
    }
}
