import Foundation

// MARK: - AI Advisor Memory Engine
/// Thread-safe central engine managing AI long-term memory across 5 knowledge categories,
/// advisor commitments, cross-session continuity, trade linking (PreTrade -> InTrade),
/// and adaptive lesson learning.
public final class AIAdvisorMemoryEngine: @unchecked Sendable {
    public static let shared = AIAdvisorMemoryEngine()
    
    private var memories: [AIMemoryRecord] = []
    private var commitments: [AdvisorCommitmentRecord] = []
    private var lessons: [TraderAILesson] = []
    private var deletedMemoryIds: Set<String> = []
    private let lock = NSLock()
    
    private let persistenceUrl: URL? = JSONDiskStore.appSupportFileURL(filename: "ai_advisor_memory.json")
    private static let deletedMemoryDefaultsKey = "ai_advisor_deleted_memory_ids_v1"
    
    private init() {
        if let stored = UserDefaults.standard.stringArray(forKey: Self.deletedMemoryDefaultsKey) {
            deletedMemoryIds = Set(stored)
        }
        loadFromDisk()
    }
    
    // MARK: - Tombstones & Eviction Helpers
    private func markDeletedLocked(_ ids: [String]) {
        var changed = false
        for id in ids where !id.isEmpty {
            if deletedMemoryIds.insert(id).inserted {
                changed = true
            }
        }
        if changed {
            persistTombstonesLocked()
        }
    }
    
    private func clearDeletedLocked(_ id: String) {
        if deletedMemoryIds.remove(id) != nil {
            persistTombstonesLocked()
        }
    }
    
    private func persistTombstonesLocked() {
        UserDefaults.standard.set(Array(deletedMemoryIds), forKey: Self.deletedMemoryDefaultsKey)
    }
    
    /// Evicts the oldest memories beyond the 300-record cap. Evicted ids are tombstoned so
    /// remote sync cannot resurrect them, and returned so callers can purge them remotely.
    private func enforceMemoryCapLocked() -> [String] {
        guard memories.count > 300 else { return [] }
        memories.sort { $0.createdAt < $1.createdAt }
        let overflow = memories.prefix(memories.count - 300)
        let evictedIds = overflow.map { $0.id }
        memories.removeFirst(memories.count - 300)
        let evictedSet = Set(evictedIds)
        commitments.removeAll(where: { evictedSet.contains($0.id) })
        lessons.removeAll(where: { evictedSet.contains($0.id) })
        markDeletedLocked(evictedIds)
        return evictedIds
    }
    
    /// Evicts the oldest legacy lessons beyond the 100-record cap, mirroring the removal
    /// in the unified memories list and tombstoning the ids to prevent resurrection.
    private func enforceLessonCapLocked() -> [String] {
        guard lessons.count > 100 else { return [] }
        let overflow = lessons.prefix(lessons.count - 100)
        let evictedIds = overflow.map { $0.id }
        lessons.removeFirst(lessons.count - 100)
        let evictedSet = Set(evictedIds)
        memories.removeAll(where: { evictedSet.contains($0.id) })
        markDeletedLocked(evictedIds)
        return evictedIds
    }
    
    /// Evicts the oldest legacy commitments beyond the 100-record cap, mirroring the
    /// removal in the unified memories list and tombstoning the ids to prevent resurrection.
    private func enforceCommitmentCapLocked() -> [String] {
        guard commitments.count > 100 else { return [] }
        let overflow = commitments.prefix(commitments.count - 100)
        let evictedIds = overflow.map { $0.id }
        commitments.removeFirst(commitments.count - 100)
        let evictedSet = Set(evictedIds)
        memories.removeAll(where: { evictedSet.contains($0.id) })
        markDeletedLocked(evictedIds)
        return evictedIds
    }
    
    // MARK: - 1. Unified AI Long-Term Memory Management (Module A)
    
    /// Returns all persisted memories across all 5 categories, sorted newest first
    public var allMemories: [AIMemoryRecord] {
        lock.lock()
        defer { lock.unlock() }
        return memories.sorted { $0.createdAt > $1.createdAt }
    }
    
    /// Saves or updates a memory record
    /// Saves or updates a memory record.
    /// Strictly enforces that only 1 latest Decision & Commitment (.decision) is retained per unique symbol.
    public func saveMemory(_ record: AIMemoryRecord) {
        lock.lock()
        defer {
            lock.unlock()
            saveToDisk()
        }
        
        clearDeletedLocked(record.id)
        var supersededIds: [String] = []
        if record.category == .decision {
            let targetSym = record.symbol?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
                .replacingOccurrences(of: "/", with: "")
                .replacingOccurrences(of: "_", with: "") ?? ""
            
            supersededIds = memories.filter { mem in
                guard mem.category == .decision, mem.id != record.id else { return false }
                let memSym = mem.symbol?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
                    .replacingOccurrences(of: "/", with: "")
                    .replacingOccurrences(of: "_", with: "") ?? ""
                return memSym == targetSym
            }.map { $0.id }
            
            if !supersededIds.isEmpty {
                memories.removeAll(where: { supersededIds.contains($0.id) })
                commitments.removeAll(where: { supersededIds.contains($0.id) })
                markDeletedLocked(supersededIds)
            }
        }
        
        memories.removeAll(where: { $0.id == record.id })
        memories.append(record)
        
        var remoteDeletedIds = supersededIds
        
        // Sync to backward-compatible lists if applicable
        if record.category == .decision, let commitment = record.toAdvisorCommitmentRecord() {
            commitments.removeAll(where: { $0.id == commitment.id })
            commitments.append(commitment)
            remoteDeletedIds.append(contentsOf: enforceCommitmentCapLocked())
        } else if record.category == .failure {
            let lesson = record.toTraderAILesson()
            lessons.removeAll(where: { $0.id == lesson.id })
            lessons.append(lesson)
            remoteDeletedIds.append(contentsOf: enforceLessonCapLocked())
        }
        
        // Cap overall memory count to prevent unbounded local file growth (keep 300 newest).
        // Evicted records are tombstoned so remote sync cannot resurrect them.
        remoteDeletedIds.append(contentsOf: enforceMemoryCapLocked())
        remoteDeletedIds = Array(Set(remoteDeletedIds))
        
        // Instant async cloud sync (upsert new record & purge superseded/evicted records)
        Task.detached(priority: .utility) {
            try? await SupabaseService.shared.upsertAIMemories([record])
            for oldId in remoteDeletedIds {
                try? await SupabaseService.shared.deleteAIMemory(id: oldId)
            }
        }
    }
    
    /// Retrieves memories filtered by category, status, and symbol
    public func getMemories(
        category: AIMemoryCategory? = nil,
        status: AIMemoryStatus? = .active,
        symbol: String? = nil,
        limit: Int = 100
    ) -> [AIMemoryRecord] {
        lock.lock()
        defer { lock.unlock() }
        
        let cleanSym = symbol?.uppercased()
            .replacingOccurrences(of: "/", with: "")
            .replacingOccurrences(of: "_", with: "")
        
        return memories.filter { record in
            if let cat = category, record.category != cat { return false }
            if let st = status, record.status != st { return false }
            if let targetSym = cleanSym, !targetSym.isEmpty {
                guard let recSym = record.symbol?
                    .replacingOccurrences(of: "/", with: "")
                    .replacingOccurrences(of: "_", with: "") else {
                    return true // General memory applies to all symbols
                }
                return recSym == targetSym || targetSym.hasPrefix(recSym) || recSym.hasPrefix(targetSym)
            }
            return true
        }
        .sorted { $0.createdAt > $1.createdAt }
        .prefix(limit)
        .map { $0 }
    }
    
    /// Finds memory by ID
    public func getMemory(id: String) -> AIMemoryRecord? {
        lock.lock()
        defer { lock.unlock() }
        return memories.first(where: { $0.id == id })
    }
    
    /// Supersedes an old memory with a newer one, marking old as deprecated and linking supersededBy
    public func supersedeMemory(oldId: String, newRecord: AIMemoryRecord) {
        lock.lock()
        defer {
            lock.unlock()
            saveToDisk()
        }
        clearDeletedLocked(newRecord.id)
        var recordsToUpload: [AIMemoryRecord] = [newRecord]
        if let idx = memories.firstIndex(where: { $0.id == oldId }) {
            var old = memories[idx]
            old.status = .deprecated
            old.supersededBy = newRecord.id
            old.updatedAt = Date()
            memories[idx] = old
            recordsToUpload.append(old)
        }
        memories.removeAll(where: { $0.id == newRecord.id })
        memories.append(newRecord)

        Task.detached(priority: .utility) {
            try? await SupabaseService.shared.upsertAIMemories(recordsToUpload)
        }
    }
    
    /// Updates memory status (e.g. .verified or .refuted)
    public func updateMemoryStatus(id: String, status: AIMemoryStatus) {
        lock.lock()
        defer {
            lock.unlock()
            saveToDisk()
        }
        var updatedRecord: AIMemoryRecord?
        if let idx = memories.firstIndex(where: { $0.id == id }) {
            var updated = memories[idx]
            updated.status = status
            updated.updatedAt = Date()
            memories[idx] = updated
            updatedRecord = updated
        }
        if let updatedRecord {
            Task.detached(priority: .utility) {
                try? await SupabaseService.shared.upsertAIMemories([updatedRecord])
            }
        }
    }
    
    /// Deletes a memory by ID
    public func deleteMemory(id: String) {
        lock.lock()
        defer {
            lock.unlock()
            saveToDisk()
        }
        memories.removeAll(where: { $0.id == id })
        commitments.removeAll(where: { $0.id == id })
        lessons.removeAll(where: { $0.id == id })
        markDeletedLocked([id])
        
        Task.detached(priority: .utility) {
            try? await SupabaseService.shared.deleteAIMemory(id: id)
        }
    }
    
    // MARK: - 1b. Cloud Synchronization (Two-Way Background Sync)
    
    /// Synchronizes local memory store with Supabase ai_memories table
    public func syncWithRemote() async {
        guard SupabaseService.shared.isConfigured else { return }
        
        do {
            let remoteMemories = try await SupabaseService.shared.fetchAIMemories()
            var modified = false
            var memoriesToUpload: [AIMemoryRecord] = []
            var remoteTombstonedIds: [String] = []
            
            lock.lock()
            // Drop any tombstoned records that may still linger in local lists.
            let localTombstonedIds = memories.filter { deletedMemoryIds.contains($0.id) }.map { $0.id }
            if !localTombstonedIds.isEmpty {
                let tombstoned = Set(localTombstonedIds)
                memories.removeAll(where: { tombstoned.contains($0.id) })
                commitments.removeAll(where: { tombstoned.contains($0.id) })
                lessons.removeAll(where: { tombstoned.contains($0.id) })
                modified = true
            }
            
            for remote in remoteMemories {
                // Never resurrect memories that were deleted locally or evicted by caps.
                if deletedMemoryIds.contains(remote.id) {
                    remoteTombstonedIds.append(remote.id)
                    continue
                }
                if let idx = memories.firstIndex(where: { $0.id == remote.id }) {
                    // Conflict resolution: latest updatedAt wins
                    if remote.updatedAt > memories[idx].updatedAt {
                        memories[idx] = remote
                        modified = true
                    }
                } else {
                    memories.append(remote)
                    modified = true
                }
            }
            
            // Reconcile backward-compatible commitments & lessons and prune duplicate decisions
            if modified {
                pruneDuplicateDecisionsLocked()
                commitments = memories.compactMap { $0.toAdvisorCommitmentRecord() }
                lessons = memories.filter { $0.category == .failure }.map { $0.toTraderAILesson() }
            }
            
            // Find local memories that need uploading to Supabase
            for local in memories where !deletedMemoryIds.contains(local.id) {
                if !remoteMemories.contains(where: { $0.id == local.id && $0.updatedAt >= local.updatedAt }) {
                    memoriesToUpload.append(local)
                }
            }
            lock.unlock()
            
            if modified {
                saveToDisk()
            }
            
            if !memoriesToUpload.isEmpty {
                try? await SupabaseService.shared.upsertAIMemories(memoriesToUpload)
            }
            for oldId in remoteTombstonedIds {
                try? await SupabaseService.shared.deleteAIMemory(id: oldId)
            }
        } catch {
            AppLogger.warning("AIAdvisorMemoryEngine sync notice: \(error.localizedDescription)")
        }
    }
    
    // MARK: - 1c. Selective Memory Retrieval for AI Context (Module A & Module F)
    
    /// Retrieves top 3-5 most pertinent active memories across categories for a given symbol or context
    public func getSelectiveMemoriesForPrompt(symbol: String?, maxItems: Int = 4) -> [AIMemoryRecord] {
        lock.lock()
        defer { lock.unlock() }
        
        let cleanSym = symbol?.uppercased()
            .replacingOccurrences(of: "/", with: "")
            .replacingOccurrences(of: "_", with: "")
        
        // Exclude deprecated or refuted memories
        let eligible = memories.filter { $0.status == .active || $0.status == .verified }
        
        // 1. Symbol-specific failures & lessons (up to 2)
        var selected: [AIMemoryRecord] = []
        let symbolFailures = eligible.filter { record in
            guard let clean = cleanSym, record.category == .failure, let recSym = record.symbol?.replacingOccurrences(of: "/", with: "").replacingOccurrences(of: "_", with: "") else {
                return false
            }
            return recSym == clean || clean.hasPrefix(recSym) || recSym.hasPrefix(clean)
        }.sorted { ($0.confidence, $0.createdAt) > ($1.confidence, $1.createdAt) }
        
        selected.append(contentsOf: symbolFailures.prefix(2))
        
        // 2. High-priority Preferences & Discipline Rules (up to 2)
        let preferences = eligible.filter { $0.category == .preference }
            .sorted { ($0.confidence, $0.createdAt) > ($1.confidence, $1.createdAt) }
        selected.append(contentsOf: preferences.prefix(2))
        
        // 3. Relevant Decisions or Active Context (up to 1)
        if selected.count < maxItems {
            let contextOrDecisions = eligible.filter { rec in
                rec.category == .context || (rec.category == .decision && (cleanSym.map { clean in rec.symbol?.contains(clean) == true } ?? false))
            }.sorted { $0.createdAt > $1.createdAt }
            selected.append(contentsOf: contextOrDecisions.prefix(maxItems - selected.count))
        }
        
        // 4. Fallback to general lessons if still under maxItems
        if selected.count < maxItems {
            let generalLessons = eligible.filter { rec in
                rec.category == .failure && !selected.contains(where: { $0.id == rec.id })
            }.sorted { $0.createdAt > $1.createdAt }
            selected.append(contentsOf: generalLessons.prefix(maxItems - selected.count))
        }
        
        return Array(selected.prefix(maxItems))
    }
    
    /// Formats selected memories into clean markdown for prompt injection
    public func formatMemoriesForPrompt(symbol: String?, isVi: Bool, maxItems: Int = 4) -> String {
        let items = getSelectiveMemoriesForPrompt(symbol: symbol, maxItems: maxItems)
        guard !items.isEmpty else { return "" }
        
        if isVi {
            var lines = ["[TRÍ NHỚ DÀI HẠN & BÀI HỌC KINH NGHIỆM ĐÃ LƯU]:"]
            for item in items {
                let symTag = item.symbol.map { " (\($0))" } ?? ""
                lines.append("• [\(item.category.localizedTitle)]\(symTag): \(item.content)")
            }
            lines.append("⚠️ YÊU CẦU: Đối chiếu nghiêm ngặt với các bài học và nguyên tắc đã lưu ở trên để giữ vững kỷ luật và phòng thủ rủi ro.")
            return "\n\n" + lines.joined(separator: "\n")
        } else {
            var lines = ["[LONG-TERM MEMORY & HISTORICAL LESSONS]:"]
            for item in items {
                let symTag = item.symbol.map { " (\($0))" } ?? ""
                lines.append("• [\(item.category.rawValue.capitalized)]\(symTag): \(item.content)")
            }
            lines.append("⚠️ REQUIREMENT: Strictly align recommendations with the above verified principles and past lessons.")
            return "\n\n" + lines.joined(separator: "\n")
        }
    }
    
    // MARK: - 2. Commitment Management (100% Backward Compatible)
    
    public var activeCommitments: [AdvisorCommitmentRecord] {
        lock.lock()
        defer { lock.unlock() }
        return commitments
    }
    
    public func saveCommitment(_ record: AdvisorCommitmentRecord) {
        lock.lock()
        defer {
            lock.unlock()
            saveToDisk()
        }
        clearDeletedLocked(record.id)
        let targetSym = record.symbol.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
            .replacingOccurrences(of: "/", with: "")
            .replacingOccurrences(of: "_", with: "")
        
        let supersededCommitmentIds = commitments.filter { c in
            guard c.id != record.id else { return false }
            let cSym = c.symbol.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
                .replacingOccurrences(of: "/", with: "")
                .replacingOccurrences(of: "_", with: "")
            return cSym == targetSym
        }.map { $0.id }
        
        markDeletedLocked(supersededCommitmentIds)
        commitments.removeAll(where: { supersededCommitmentIds.contains($0.id) || $0.id == record.id })
        commitments.append(record)
        
        // Also synchronize to unified memories list and prune older decision memories
        let memory = AIMemoryRecord.from(commitment: record)
        memories.removeAll(where: { supersededCommitmentIds.contains($0.id) || $0.id == memory.id })
        memories.append(memory)
        let evictedIds = enforceCommitmentCapLocked()
        
        let uploadedMemory = memory
        let supersededIds = supersededCommitmentIds + evictedIds
        Task.detached(priority: .utility) {
            try? await SupabaseService.shared.upsertAIMemories([uploadedMemory])
            for oldId in supersededIds {
                try? await SupabaseService.shared.deleteAIMemory(id: oldId)
            }
        }
    }
    
    /// Ensures that only ONE latest Decision & Commitment (.decision) is retained per unique symbol.
    public func pruneDuplicateDecisions() {
        lock.lock()
        pruneDuplicateDecisionsLocked()
        lock.unlock()
        saveToDisk()
    }

    private func pruneDuplicateDecisionsLocked() {
        var seenDecisionSymbols = Set<String>()
        var deduplicated: [AIMemoryRecord] = []
        var supersededIds: [String] = []
        
        let sorted = memories.sorted { $0.createdAt > $1.createdAt }
        for mem in sorted {
            if mem.category == .decision {
                let symKey = mem.symbol?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
                    .replacingOccurrences(of: "/", with: "")
                    .replacingOccurrences(of: "_", with: "") ?? "__GENERAL__"
                if seenDecisionSymbols.contains(symKey) {
                    supersededIds.append(mem.id)
                    continue
                }
                seenDecisionSymbols.insert(symKey)
                deduplicated.append(mem)
            } else {
                deduplicated.append(mem)
            }
        }
        self.memories = deduplicated
        if !supersededIds.isEmpty {
            self.commitments.removeAll(where: { supersededIds.contains($0.id) })
            self.lessons.removeAll(where: { supersededIds.contains($0.id) })
            markDeletedLocked(supersededIds)
            Task.detached(priority: .utility) {
                for oldId in supersededIds {
                    try? await SupabaseService.shared.deleteAIMemory(id: oldId)
                }
            }
        }
    }
    
    /// Finds the latest Pre-Trade commitment given to the trader for a given symbol,
    /// within a specified lookback window (default 24 hours).
    public func getLatestCommitment(
        for symbol: String,
        beforeOrNear date: Date? = nil,
        maxLookbackHours: Double = 24.0
    ) -> AdvisorCommitmentRecord? {
        lock.lock()
        defer { lock.unlock() }
        
        let targetSymbol = symbol.uppercased()
            .replacingOccurrences(of: "/", with: "")
            .replacingOccurrences(of: "_", with: "")
        let refDate = date ?? Date()
        let maxLookbackSec = maxLookbackHours * 3600.0
        
        return commitments
            .filter { record in
                let recSym = record.symbol
                    .replacingOccurrences(of: "/", with: "")
                    .replacingOccurrences(of: "_", with: "")
                guard recSym == targetSymbol || targetSymbol.hasPrefix(recSym) || recSym.hasPrefix(targetSymbol) else {
                    return false
                }
                let diff = refDate.timeIntervalSince(record.timestamp)
                return diff >= -1800.0 && diff <= maxLookbackSec
            }
            .sorted(by: { $0.timestamp > $1.timestamp })
            .first
    }
    
    /// Explicitly binds an AdvisorCommitmentRecord with an executed Trade and Order Ticket.
    public func linkCommitment(commitmentId: String, tradeKey: String, orderTicket: String?) {
        lock.lock()
        defer {
            lock.unlock()
            saveToDisk()
        }
        if let idx = commitments.firstIndex(where: { $0.id == commitmentId }) {
            var updated = commitments[idx]
            updated.linkedTradeKey = tradeKey
            if let t = orderTicket, !t.isEmpty {
                updated.linkedOrderTicket = t
            }
            commitments[idx] = updated
            
            // Also update in unified memories
            if let mIdx = memories.firstIndex(where: { $0.id == commitmentId }) {
                var updatedMem = AIMemoryRecord.from(commitment: updated)
                updatedMem.updatedAt = Date()
                memories[mIdx] = updatedMem
                Task.detached(priority: .utility) {
                    try? await SupabaseService.shared.upsertAIMemories([updatedMem])
                }
            }
        }
    }
    
    /// Retrieves all historical commitments for a given symbol, sorted newest first.
    public func getCommitments(for symbol: String) -> [AdvisorCommitmentRecord] {
        lock.lock()
        defer { lock.unlock() }
        let targetSymbol = symbol.uppercased()
            .replacingOccurrences(of: "/", with: "")
            .replacingOccurrences(of: "_", with: "")
        return commitments.filter { record in
            let recSym = record.symbol
                .replacingOccurrences(of: "/", with: "")
                .replacingOccurrences(of: "_", with: "")
            return recSym == targetSymbol || targetSymbol.hasPrefix(recSym) || recSym.hasPrefix(targetSymbol)
        }.sorted(by: { $0.timestamp > $1.timestamp })
    }
    
    /// Finds commitment by Trade Key
    public func getCommitment(byTradeKey tradeKey: String) -> AdvisorCommitmentRecord? {
        lock.lock()
        defer { lock.unlock() }
        return commitments.first(where: { $0.linkedTradeKey == tradeKey })
    }
    
    /// Finds commitment by Order Ticket
    public func getCommitment(byOrderTicket ticket: String) -> AdvisorCommitmentRecord? {
        lock.lock()
        defer { lock.unlock() }
        let cleanTicket = ticket.replacingOccurrences(of: "#", with: "").trimmingCharacters(in: .whitespaces)
        return commitments.first(where: {
            if let l = $0.linkedOrderTicket?.replacingOccurrences(of: "#", with: "").trimmingCharacters(in: .whitespaces) {
                return l == cleanTicket
            }
            return false
        })
    }
    
    /// Retrieves the commitment associated with a trade (either explicitly linked or matching ticket)
    public func getCommitmentForTrade(tradeKey: String, executionIds: [String]) -> AdvisorCommitmentRecord? {
        lock.lock()
        defer { lock.unlock() }
        if let match = commitments.first(where: { $0.linkedTradeKey == tradeKey }) {
            return match
        }
        for execId in executionIds {
            let clean = execId.replacingOccurrences(of: "#", with: "").trimmingCharacters(in: .whitespaces)
            if let match = commitments.first(where: {
                if let l = $0.linkedOrderTicket?.replacingOccurrences(of: "#", with: "").trimmingCharacters(in: .whitespaces) {
                    return l == clean
                }
                return false
            }) {
                return match
            }
        }
        return nil
    }
    
    /// Convenience helper for Trade model
    public func getCommitmentForTrade(_ trade: Trade) -> AdvisorCommitmentRecord? {
        return getCommitmentForTrade(tradeKey: trade.key, executionIds: trade.executionIds)
    }
    
    // MARK: - 3. Lesson & Mistake Memory Management (100% Backward Compatible)
    
    public func saveLesson(_ lesson: TraderAILesson) {
        lock.lock()
        defer {
            lock.unlock()
            saveToDisk()
        }
        clearDeletedLocked(lesson.id)
        lessons.removeAll(where: { $0.id == lesson.id })
        lessons.append(lesson)
        var remoteDeletedIds = enforceLessonCapLocked()
        
        // Also synchronize to unified memories list
        let memory = AIMemoryRecord.from(lesson: lesson)
        memories.removeAll(where: { $0.id == memory.id })
        memories.append(memory)
        remoteDeletedIds.append(contentsOf: enforceMemoryCapLocked())
        remoteDeletedIds = Array(Set(remoteDeletedIds))
        Task.detached(priority: .utility) {
            try? await SupabaseService.shared.upsertAIMemories([memory])
            for oldId in remoteDeletedIds {
                try? await SupabaseService.shared.deleteAIMemory(id: oldId)
            }
        }
    }
    
    public func getRelevantLessons(for symbol: String?, limit: Int = 3) -> [TraderAILesson] {
        lock.lock()
        defer { lock.unlock() }
        
        let cleanSym = symbol?.uppercased()
            .replacingOccurrences(of: "/", with: "")
            .replacingOccurrences(of: "_", with: "")
        
        let symbolMatched = lessons.filter { l in
            guard let clean = cleanSym, let lSym = l.symbol else { return false }
            let c = lSym.replacingOccurrences(of: "/", with: "").replacingOccurrences(of: "_", with: "")
            return c == clean || clean.hasPrefix(c) || c.hasPrefix(clean)
        }
        
        if !symbolMatched.isEmpty {
            return Array(symbolMatched.suffix(limit))
        }
        
        // Fallback to recent general lessons
        return Array(lessons.suffix(limit))
    }
    
    // MARK: - 3b. Lesson Evaluation & Compliance Tracking (Module D)
    
    /// Records an evaluated trade failure/lesson with full taxonomy and tracking metadata
    public func saveLessonEvaluation(_ evaluation: TradeLessonEvaluation) {
        lock.lock()
        let mem = AIMemoryRecord.from(evaluation: evaluation)
        clearDeletedLocked(mem.id)
        memories.removeAll(where: { $0.id == mem.id })
        memories.append(mem)
        
        // Also keep legacy lessons list in sync
        let legacyLesson = mem.toTraderAILesson()
        lessons.removeAll(where: { $0.id == legacyLesson.id })
        lessons.append(legacyLesson)
        _ = enforceLessonCapLocked()
        _ = enforceMemoryCapLocked()
        lock.unlock()
        
        saveToDisk()
        Task {
            await syncWithRemote()
        }
    }
    
    /// Retrieves all recorded lesson evaluations, optionally filtered by symbol
    public func getLessonEvaluations(for symbol: String? = nil) -> [TradeLessonEvaluation] {
        lock.lock()
        defer { lock.unlock() }
        
        let evals = memories
            .filter { $0.category == .failure }
            .map { $0.toTradeLessonEvaluation() }
        
        guard let s = symbol?.uppercased().replacingOccurrences(of: "/", with: "").replacingOccurrences(of: "_", with: ""), !s.isEmpty else {
            return evals
        }
        
        return evals.filter { e in
            let clean = e.symbol.replacingOccurrences(of: "/", with: "").replacingOccurrences(of: "_", with: "")
            return clean == s || s.hasPrefix(clean) || clean.hasPrefix(s)
        }
    }
    
    /// Records whether a subsequent trade complied with or repeated a past lesson
    public func recordLessonAdherence(evaluationId: String, complied: Bool) {
        lock.lock()
        guard let idx = memories.firstIndex(where: { $0.id == evaluationId }) else {
            lock.unlock()
            return
        }
        var evaluation = memories[idx].toTradeLessonEvaluation()
        if complied {
            evaluation.verifiedCount += 1
        } else {
            evaluation.violatedCount += 1
        }
        evaluation.updatedAt = Date()
        
        let updatedMem = AIMemoryRecord.from(evaluation: evaluation)
        memories[idx] = updatedMem
        lock.unlock()
        
        saveToDisk()
        Task {
            await syncWithRemote()
        }
    }
    
    /// Computes summary of compliance & recurrence for a given symbol or globally
    public func getComplianceSummary(symbol: String? = nil) -> AIComplianceTracker.ComplianceSummary {
        let evals = getLessonEvaluations(for: symbol)
        return AIComplianceTracker.computeSummary(evaluations: evals)
    }
    
    /// Formats compliance statistics for prompt inclusion (Zero hardcoding)
    public func formatComplianceBlock(symbol: String? = nil, isVi: Bool = true) -> String {
        let summary = getComplianceSummary(symbol: symbol)
        return AIComplianceTracker.formatComplianceForPrompt(summary, isVi: isVi)
    }
    
    // MARK: - 5. Persistence & Automatic Migration
    private struct PersistedMemoryV2: Codable {
        let memories: [AIMemoryRecord]?
        let commitments: [AdvisorCommitmentRecord]?
        let lessons: [TraderAILesson]?
    }
    
    private struct PersistedMemoryLegacy: Codable {
        let commitments: [AdvisorCommitmentRecord]
        let lessons: [TraderAILesson]
    }
    
    private func saveToDisk() {
        lock.lock()
        let payload = PersistedMemoryV2(memories: memories, commitments: commitments, lessons: lessons)
        JSONDiskStore.save(payload, to: persistenceUrl)
        lock.unlock()
    }
    
    private func loadFromDisk() {
        // 1. Attempt V2 Decode
        if let decodedV2 = JSONDiskStore.load(PersistedMemoryV2.self, from: persistenceUrl) {
            self.memories = (decodedV2.memories ?? []).filter { !deletedMemoryIds.contains($0.id) }
            self.commitments = (decodedV2.commitments ?? []).filter { !deletedMemoryIds.contains($0.id) }
            self.lessons = (decodedV2.lessons ?? []).filter { !deletedMemoryIds.contains($0.id) }
            
            // If memories is empty but legacy lists exist, migrate them to memories
            if self.memories.isEmpty {
                for c in self.commitments {
                    self.memories.append(AIMemoryRecord.from(commitment: c))
                }
                for l in self.lessons {
                    self.memories.append(AIMemoryRecord.from(lesson: l))
                }
            }
            pruneDuplicateDecisionsLocked()
            saveToDisk()
            return
        }
        
        // 2. Fallback to Legacy Decode
        if let decodedLegacy = JSONDiskStore.load(PersistedMemoryLegacy.self, from: persistenceUrl) {
            self.commitments = decodedLegacy.commitments.filter { !deletedMemoryIds.contains($0.id) }
            self.lessons = decodedLegacy.lessons.filter { !deletedMemoryIds.contains($0.id) }
            self.memories = []
            for c in self.commitments {
                self.memories.append(AIMemoryRecord.from(commitment: c))
            }
            for l in self.lessons {
                self.memories.append(AIMemoryRecord.from(lesson: l))
            }
            saveToDisk()
        }
    }
}
