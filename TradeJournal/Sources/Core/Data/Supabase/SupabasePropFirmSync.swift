import Foundation

// MARK: - Supabase Prop Firm Accounts, Movements, Receipts & Audits Sync
extension SupabaseService {
    
    public func fetchPropAccounts() async throws -> [PropAccountItem] {
        guard isConfigured else { return [] }
        let records = try await fetchPaginated(SupabasePropAccountRecord.self, baseEndpoint: "prop_accounts", order: "id.asc")
        return records.map { $0.toItem() }
    }
    
    public func upsertPropAccounts(_ items: [PropAccountItem]) async throws {
        guard isConfigured, !items.isEmpty else { return }
        let dtos = items.map { SupabasePropAccountRecord(item: $0) }
        try await upsertBatches(endpoint: "prop_accounts", items: dtos)
    }

    public func deletePropAccount(id: String) async throws {
        guard isConfigured else { return }
        try await deleteRows(endpoint: "prop_entries?\(eqFilter("account_id", id))")
        try await deleteOptionalAuditRows(endpoint: "prop_audit?\(eqFilter("entity_id", id))")
        try await deleteRows(endpoint: "prop_accounts?\(eqFilter("id", id))")
    }
    
    public func fetchPropEntries() async throws -> [PropEntryItem] {
        guard isConfigured else { return [] }
        let records = try await fetchPaginated(SupabasePropEntryRecord.self, baseEndpoint: "prop_entries", order: "id.asc")
        return records.map { $0.toItem() }
    }
    
    public func upsertPropEntries(_ items: [PropEntryItem]) async throws {
        guard isConfigured, !items.isEmpty else { return }
        let dtos = items.map { SupabasePropEntryRecord(item: $0) }
        try await upsertBatches(endpoint: "prop_entries", items: dtos)
    }

    public func deletePropEntry(id: String) async throws {
        guard isConfigured else { return }
        try await deleteRows(endpoint: "prop_receipts?\(eqFilter("payout_id", id))")
        try await deleteOptionalAuditRows(endpoint: "prop_audit?\(eqFilter("entity_id", id))")
        try await deleteRows(endpoint: "prop_entries?\(eqFilter("id", id))")
    }
    
    public func fetchPropReceipts() async throws -> [PropReceiptItem] {
        guard isConfigured else { return [] }
        let records = try await fetchPaginated(SupabasePropReceiptRecord.self, baseEndpoint: "prop_receipts", order: "id.asc")
        return records.map { $0.toItem() }
    }
    
    public func upsertPropReceipts(_ items: [PropReceiptItem]) async throws {
        guard isConfigured, !items.isEmpty else { return }
        let dtos = items.map { SupabasePropReceiptRecord(item: $0) }
        try await upsertBatches(endpoint: "prop_receipts", items: dtos)
    }
    
    public func fetchPropAudits() async throws -> [PropAuditItem] {
        guard isConfigured else { return [] }
        let records = try await fetchPaginated(SupabasePropAuditRecord.self, baseEndpoint: "prop_audit", order: "id.asc")
        return records.map { $0.toItem() }
    }
    
    public func upsertPropAudits(_ items: [PropAuditItem]) async throws {
        guard isConfigured, !items.isEmpty else { return }
        let dtos = items.map { SupabasePropAuditRecord(item: $0) }
        try await upsertBatches(endpoint: "prop_audit", items: dtos)
    }

    public func deleteProgressRule(id: String) async throws {
        guard isConfigured else { return }
        try await deleteRows(endpoint: "progress_checks?\(eqFilter("rule_id", id))")
        try await deleteRows(endpoint: "progress_rules?\(eqFilter("id", id))")
    }
}
