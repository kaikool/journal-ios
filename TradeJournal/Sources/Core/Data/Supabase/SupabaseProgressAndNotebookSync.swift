import Foundation

// MARK: - Supabase Two-Way Sync for Notebook (Folders & Notes), Progress Routines & Missed Trades
extension SupabaseService {
    
    // MARK: - Notebook Folders
    
    public func fetchFolders() async throws -> [NotebookFolder] {
        guard isConfigured else { return [] }
        let records = try await fetchPaginated(SupabaseFolderRecord.self, baseEndpoint: "folders", order: "id.asc")
        return records.map { $0.toFolder() }
    }
    
    public func upsertFolders(_ items: [NotebookFolder]) async throws {
        guard isConfigured, !items.isEmpty else { return }
        let dtos = items.map { SupabaseFolderRecord(folder: $0) }
        try await upsertBatches(endpoint: "folders", items: dtos)
    }
    
    public func deleteFolder(id: String) async throws {
        guard isConfigured else { return }
        try await deleteRows(endpoint: "folders?\(eqFilter("id", id))")
    }
    
    // MARK: - Notebook Notes
    
    public func fetchNotes() async throws -> [NotebookNote] {
        guard isConfigured else { return [] }
        let records = try await fetchPaginated(SupabaseNoteRecord.self, baseEndpoint: "notes", order: "id.asc")
        return records.map { $0.toNote() }
    }
    
    public func upsertNotes(_ items: [NotebookNote]) async throws {
        guard isConfigured, !items.isEmpty else { return }
        let dtos = items.map { SupabaseNoteRecord(note: $0) }
        try await upsertBatches(endpoint: "notes", items: dtos)
    }
    
    public func deleteNote(id: String) async throws {
        guard isConfigured else { return }
        try await deleteRows(endpoint: "notes?\(eqFilter("id", id))")
    }
    
    // MARK: - Progress Rules (Routines)
    
    public func fetchProgressRules() async throws -> [ProgressRule] {
        guard isConfigured else { return [] }
        let records = try await fetchPaginated(SupabaseProgressRuleRecord.self, baseEndpoint: "progress_rules", order: "id.asc")
        return records.map { $0.toRule() }
    }
    
    public func upsertProgressRules(_ items: [ProgressRule]) async throws {
        guard isConfigured, !items.isEmpty else { return }
        let dtos = items.map { SupabaseProgressRuleRecord(rule: $0) }
        try await upsertBatches(endpoint: "progress_rules", items: dtos)
    }
    
    // MARK: - Progress Checks
    
    public func fetchProgressChecks() async throws -> [ProgressCheck] {
        guard isConfigured else { return [] }
        let records = try await fetchPaginated(SupabaseProgressCheckRecord.self, baseEndpoint: "progress_checks", order: "id.asc")
        return records.map { $0.toCheck() }
    }
    
    public func upsertProgressChecks(_ items: [ProgressCheck]) async throws {
        guard isConfigured, !items.isEmpty else { return }
        let dtos = items.map { SupabaseProgressCheckRecord(check: $0) }
        try await upsertBatches(endpoint: "progress_checks", items: dtos)
    }
    
    public func deleteProgressCheck(id: String) async throws {
        guard isConfigured else { return }
        try await deleteRows(endpoint: "progress_checks?\(eqFilter("id", id))")
    }
    
    // MARK: - Missed Trades
    
    public func fetchMissedTrades() async throws -> [MissedTrade] {
        guard isConfigured else { return [] }
        let records = try await fetchPaginated(SupabaseMissedTradeRecord.self, baseEndpoint: "missed_trades", order: "id.asc")
        return records.map { $0.toTrade() }
    }
    
    public func upsertMissedTrades(_ items: [MissedTrade]) async throws {
        guard isConfigured, !items.isEmpty else { return }
        let dtos = items.map { SupabaseMissedTradeRecord(trade: $0) }
        try await upsertBatches(endpoint: "missed_trades", items: dtos)
    }
    
    public func deleteMissedTrade(id: String) async throws {
        guard isConfigured else { return }
        try await deleteRows(endpoint: "missed_trades?\(eqFilter("id", id))")
    }
}
