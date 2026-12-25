import Foundation

// MARK: - Supabase Trade, Execution, Account & Playbook Sync
extension SupabaseService {
    
    public func fetchAccounts() async throws -> [Account] {
        guard isConfigured else { return [] }
        let records = try await fetchPaginated(SupabaseAccountRecord.self, baseEndpoint: "accounts", order: "id.asc")
        return records.map { $0.toAccount() }
    }
    
    public func upsertAccounts(_ items: [Account]) async throws {
        guard isConfigured, !items.isEmpty else { return }
        let dtos = items.map { SupabaseAccountRecord(account: $0) }
        try await upsertBatches(endpoint: "accounts", items: dtos)
    }

    public func deleteAccount(id: String) async throws {
        guard isConfigured else { return }
        // Delete dependent rows before the account; propagate every child error so no orphans remain.
        try await deleteRows(endpoint: "prop_entries?\(eqFilter("account_id", id))")
        try await deleteRows(endpoint: "prop_accounts?\(eqFilter("journal_account_id", id))")
        try await deleteOptionalAuditRows(endpoint: "prop_audit?\(eqFilter("entity_id", id))")
        try await deleteRows(endpoint: "trade_rule_checks?\(eqFilter("account_id", id))")
        try await deleteRows(endpoint: "trade_excursions?\(eqFilter("account_id", id))")
        try await deleteRows(endpoint: "trades?\(eqFilter("account_id", id))")
        try await deleteRows(endpoint: "executions?\(eqFilter("account_id", id))")
        try await deleteRows(endpoint: "accounts?\(eqFilter("id", id))")
    }
    
    public func fetchExecutions(accountId: String? = nil) async throws -> [Execution] {
        guard isConfigured else { return [] }
        let base: String
        if let accountId, !accountId.isEmpty {
            base = "executions?\(eqFilter("account_id", accountId))"
        } else {
            base = "executions"
        }
        let records = try await fetchPaginated(SupabaseExecutionRecord.self, baseEndpoint: base, order: "executed_at.asc,id.asc")
        return records.map { $0.toExecution() }
    }
    
    public func upsertExecutions(_ items: [Execution]) async throws {
        guard isConfigured, !items.isEmpty else { return }
        let dtos = items.map { SupabaseExecutionRecord(execution: $0) }
        try await upsertBatches(endpoint: "executions", items: dtos)
    }
    
    public func fetchTrades(accountId: String? = nil) async throws -> [Trade] {
        guard isConfigured else { return [] }
        let base: String
        if let accountId, !accountId.isEmpty {
            base = "trades?\(eqFilter("account_id", accountId))"
        } else {
            base = "trades"
        }
        let records = try await fetchPaginated(SupabaseTradeRecord.self, baseEndpoint: base, order: "opened_at.asc,key.asc")
        return records.map { $0.toTrade() }
    }

    public func upsertTrades(_ items: [Trade]) async throws {
        guard isConfigured, !items.isEmpty else { return }
        let dtos = items.map { SupabaseTradeRecord(trade: $0) }
        try await upsertBatches(endpoint: "trades", items: dtos)
    }

    public func deleteExecutions(ids: [String]) async throws {
        guard isConfigured, !ids.isEmpty else { return }
        let batchSize = 200
        for start in stride(from: 0, to: ids.count, by: batchSize) {
            let chunk = Array(ids[start..<min(start + batchSize, ids.count)])
            let endpoint = "executions?\(inFilter("id", chunk))"
            try await deleteRows(endpoint: endpoint)
        }
    }

    public func deleteTrade(key: String, executionIds: [String] = []) async throws {
        guard isConfigured else { return }
        try await deleteRows(endpoint: "trade_rule_checks?\(eqFilter("trade_key", key))")
        try await deleteRows(endpoint: "trade_excursions?\(eqFilter("trade_key", key))")
        try await deleteExecutions(ids: executionIds)
        try await deleteRows(endpoint: "trades?\(eqFilter("key", key))")
    }

    public func fetchPlaybooks() async throws -> [Playbook] {
        guard isConfigured else { return [] }
        let records = try await fetchPaginated(SupabasePlaybookRecord.self, baseEndpoint: "playbooks", order: "id.asc")
        return records.map { $0.toPlaybook() }
    }

    public func upsertPlaybooks(_ items: [Playbook]) async throws {
        guard isConfigured, !items.isEmpty else { return }
        let dtos = items.map { SupabasePlaybookRecord(playbook: $0) }
        try await upsertBatches(endpoint: "playbooks", items: dtos)
    }

    public func deletePlaybook(id: String) async throws {
        guard isConfigured else { return }
        // 1. Delete associated trade rule checks first to prevent foreign key errors
        try await deleteRows(endpoint: "trade_rule_checks?\(eqFilter("playbook_id", id))")
        // 2. Clear playbook_id in trades so foreign key constraint is satisfied
        let trEndpoint = "trades?\(eqFilter("playbook_id", id))"
        let patchData = "{\"playbook_id\":null}".data(using: .utf8)
        let patchRequest = try makeRequest(endpoint: trEndpoint, method: "PATCH", body: patchData)
        let (patchResponseData, patchResponse) = try await performRequest(patchRequest)
        try validateResponse(patchResponse, data: patchResponseData, endpoint: trEndpoint)
        // 3. Delete playbook record
        try await deleteRows(endpoint: "playbooks?\(eqFilter("id", id))")
    }
}
