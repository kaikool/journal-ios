import Foundation

// MARK: - Supabase Journal Days (Calendar Notes) & Settings Sync
extension SupabaseService {
    
    public func fetchJournalDays() async throws -> [JournalNote] {
        guard isConfigured else { return [] }
        let records = try await fetchPaginated(SupabaseJournalDayRecord.self, baseEndpoint: "journal_days", order: "date.asc")
        return records.map { $0.toJournalNote() }
    }

    public func upsertJournalDays(_ items: [JournalNote]) async throws {
        guard isConfigured, !items.isEmpty else { return }
        let dtos = items.map { SupabaseJournalDayRecord(journalNote: $0) }
        try await upsertBatches(endpoint: "journal_days", items: dtos)
    }

    public func upsertJournalDay(_ item: JournalNote) async throws {
        guard isConfigured else { return }
        let dto = SupabaseJournalDayRecord(journalNote: item)
        try await upsertBatches(endpoint: "journal_days", items: [dto])
    }

    public func deleteJournalDay(date: String) async throws {
        guard isConfigured else { return }
        try await deleteRows(endpoint: "journal_days?\(eqFilter("date", date))")
    }
    
    public func fetchSettings() async throws -> [JournalSettingRecord] {
        guard isConfigured else { return [] }
        return try await fetchPaginated(JournalSettingRecord.self, baseEndpoint: "settings", order: "key.asc")
    }
    
    public func fetchSettings(prefix: String) async throws -> [JournalSettingRecord] {
        guard isConfigured else { return [] }
        let encodedPrefix = PostgrestEncoding.filterValue(prefix)
        return try await fetchPaginated(JournalSettingRecord.self, baseEndpoint: "settings?key=like.\(encodedPrefix)*", order: "key.asc")
    }
    
    public func upsertSettings(_ items: [JournalSettingRecord]) async throws {
        guard isConfigured, !items.isEmpty else { return }
        try await upsertBatches(endpoint: "settings", items: items)
    }
}
