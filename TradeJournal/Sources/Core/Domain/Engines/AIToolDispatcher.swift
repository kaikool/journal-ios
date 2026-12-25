import Foundation

// MARK: - Deterministic AI Tool Dispatcher (Module F)
/// Dispatches tool calls initiated by AI to verified local calculation engines and data stores.
/// Zero hallucinations: all statistics, win rates, MAE/MFE excursions, and news are calculated mathematically.
public enum AIToolDispatcher {
    
    // MARK: - Main Dispatch Entry Point
    public static func execute(call: AIToolCall) async -> AIToolResult {
        switch call.name {
        case .queryTrades:
            return await executeQueryTrades(call: call)
        case .queryMemories:
            return executeQueryMemories(call: call)
        case .queryResearchProjects:
            return executeQueryResearchProjects(call: call)
        case .queryEconomicCalendar:
            return await executeQueryEconomicCalendar(call: call)
        case .queryTradeExcursions:
            return await executeQueryTradeExcursions(call: call)
        case .queryMarketStructure:
            return await executeQueryMarketStructure(call: call)
        }
    }
    
    // MARK: - 1. Query Trades Tool
    private static func executeQueryTrades(call: AIToolCall) async -> AIToolResult {
        struct Args: Codable {
            let symbol: String?
            let direction: String?
            let outcome: String?
            let limit: Int?
        }
        
        let args = (try? JSONDecoder().decode(Args.self, from: call.argumentsJson.data(using: .utf8) ?? Data()))
        let trades = await MainActor.run { TradeDataStore.shared.filteredTrades }
        
        var filtered = trades
        if let s = args?.symbol?.uppercased(), !s.isEmpty {
            filtered = filtered.filter { $0.symbol.uppercased() == s }
        }
        if let d = args?.direction?.lowercased() {
            if d.contains("long") || d.contains("buy") {
                filtered = filtered.filter { $0.direction == .long }
            } else if d.contains("short") || d.contains("sell") {
                filtered = filtered.filter { $0.direction == .short }
            }
        }
        if let out = args?.outcome?.lowercased() {
            if out.contains("win") {
                filtered = filtered.filter { $0.status.isClosed && $0.netPnl > 0 }
            } else if out.contains("loss") {
                filtered = filtered.filter { $0.status.isClosed && $0.netPnl < 0 }
            } else if out.contains("break") || out.contains("be") {
                filtered = filtered.filter { $0.status.isClosed && $0.netPnl == 0 }
            }
        }
        
        if let limit = args?.limit {
            if limit <= 0 {
                filtered = []
            } else {
                filtered = Array(filtered.prefix(limit))
            }
        }
        
        let totalCount = filtered.count
        let closedTrades = filtered.filter { $0.status.isClosed }
        let wins = closedTrades.filter { $0.netPnl > 0 }.count
        let losses = closedTrades.filter { $0.netPnl < 0 }.count
        let decidedCount = wins + losses
        let winRate = decidedCount > 0 ? (Double(wins) / Double(decidedCount)) * 100.0 : 0.0
        let totalPnl = filtered.reduce(Decimal.zero) { $0 + $1.netPnl }
        
        let summaryDict: [String: Any] = [
            "totalCount": totalCount,
            "wins": wins,
            "losses": losses,
            "winRate": String(format: "%.1f%%", winRate),
            "netPnl": NSDecimalNumber(decimal: totalPnl).doubleValue
        ]
        let outJson = (try? String(data: JSONSerialization.data(withJSONObject: summaryDict), encoding: .utf8)) ?? "{}"
        
        var md = """
        | Tổng số lệnh | Lệnh Thắng | Lệnh Thua | Tỷ lệ thắng (Win Rate) | Lợi nhuận ròng |
        | :--- | :--- | :--- | :--- | :--- |
        | \(totalCount) | \(wins) | \(losses) | \(String(format: "%.1f%%", winRate)) | \(Formatters.currency(totalPnl)) |
        """
        
        return AIToolResult(
            callId: call.id,
            toolName: .queryTrades,
            isSuccess: true,
            outputJson: outJson,
            formattedMarkdown: md
        )
    }
    
    // MARK: - 2. Query Memories Tool
    private static func executeQueryMemories(call: AIToolCall) -> AIToolResult {
        struct Args: Codable {
            let symbol: String?
            let category: String?
            let maxItems: Int?
        }
        let args = (try? JSONDecoder().decode(Args.self, from: call.argumentsJson.data(using: .utf8) ?? Data()))
        let maxItems = max(0, args?.maxItems ?? 5)
        let normalizedCategory = args?.category?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let mems: [AIMemoryRecord]
        if let categoryRaw = normalizedCategory, !categoryRaw.isEmpty,
           let category = AIMemoryCategory(rawValue: categoryRaw) {
            let eligible = AIAdvisorMemoryEngine.shared.getMemories(
                category: category,
                status: nil,
                symbol: args?.symbol,
                limit: 500
            ).filter { $0.status == .active || $0.status == .verified }
            mems = Array(eligible.prefix(maxItems))
        } else {
            mems = AIAdvisorMemoryEngine.shared.getSelectiveMemoriesForPrompt(
                symbol: args?.symbol,
                maxItems: maxItems
            )
        }
        
        var items: [[String: String]] = []
        var mdLines: [String] = ["| Loại | Cặp | Tiêu đề | Nội dung | Trạng thái |", "| :--- | :--- | :--- | :--- | :--- |"]
        
        for m in mems {
            items.append([
                "category": m.category.rawValue,
                "symbol": m.symbol ?? "All",
                "title": m.title,
                "content": m.content,
                "status": m.status.rawValue
            ])
            mdLines.append("| \(m.category.rawValue) | \(m.symbol ?? "All") | \(m.title) | \(m.content) | \(m.status.rawValue) |")
        }
        
        let outJson = (try? String(data: JSONSerialization.data(withJSONObject: items), encoding: .utf8)) ?? "[]"
        return AIToolResult(
            callId: call.id,
            toolName: .queryMemories,
            isSuccess: true,
            outputJson: outJson,
            formattedMarkdown: mdLines.joined(separator: "\n")
        )
    }
    
    // MARK: - 3. Query Research Projects Tool (retired)
    private static func executeQueryResearchProjects(call: AIToolCall) -> AIToolResult {
        return AIToolResult(
            callId: call.id,
            toolName: .queryResearchProjects,
            isSuccess: true,
            outputJson: "[]",
            formattedMarkdown: "No active research projects."
        )
    }
    
    // MARK: - 4. Query Economic Calendar Tool
    private static func executeQueryEconomicCalendar(call: AIToolCall) async -> AIToolResult {
        struct Args: Codable {
            let symbol: String?
            let maxHours: Int?
        }
        let args = (try? JSONDecoder().decode(Args.self, from: call.argumentsJson.data(using: .utf8) ?? Data()))
        let maxSec = Double((args?.maxHours ?? 24) * 3600)
        let now = Date()
        
        let rawEvents = await MainActor.run { ForexFactoryService.shared.usdEvents }
        let events = rawEvents.filter { ev in
            guard let d = ev.date else { return false }
            let diff = d.timeIntervalSince(now)
            return abs(diff) <= maxSec
        }
        
        var items: [[String: String]] = []
        var mdLines: [String] = ["| Quốc gia | Sự kiện | Tác động | Thời gian | Dự báo | Trước đó |", "| :--- | :--- | :--- | :--- | :--- | :--- |"]
        
        let df = DateFormatter()
        df.dateFormat = "yyyy-MM-dd HH:mm"
        
        for e in events {
            let timeStr = e.date.map { df.string(from: $0) } ?? "N/A"
            items.append([
                "country": e.country,
                "title": e.title,
                "impact": e.impact.rawValue,
                "time": timeStr,
                "forecast": e.forecast ?? "",
                "previous": e.previous ?? ""
            ])
            mdLines.append("| \(e.country) | \(e.title) | \(e.impact.rawValue) | \(timeStr) | \(e.forecast ?? "-") | \(e.previous ?? "-") |")
        }
        
        let outJson = (try? String(data: JSONSerialization.data(withJSONObject: items), encoding: .utf8)) ?? "[]"
        return AIToolResult(
            callId: call.id,
            toolName: .queryEconomicCalendar,
            isSuccess: true,
            outputJson: outJson,
            formattedMarkdown: mdLines.joined(separator: "\n")
        )
    }
    
    // MARK: - 5. Query Trade Excursions Tool
    private static func executeQueryTradeExcursions(call: AIToolCall) async -> AIToolResult {
        struct Args: Codable {
            let tradeId: String
        }
        let args = (try? JSONDecoder().decode(Args.self, from: call.argumentsJson.data(using: .utf8) ?? Data()))
        let trades = await MainActor.run { TradeDataStore.shared.filteredTrades }
        guard let tid = args?.tradeId,
              let trade = trades.first(where: { $0.id == tid || $0.key == tid }) else {
            return AIToolResult(
                callId: call.id,
                toolName: .queryTradeExcursions,
                isSuccess: false,
                outputJson: "{\"error\":\"Trade not found\"}",
                formattedMarkdown: "Không tìm thấy dữ liệu giao dịch."
            )
        }
        
        let pnlVal = NSDecimalNumber(decimal: trade.netPnl).doubleValue
        func excursionValue(_ value: Decimal?) -> Any {
            guard let value else { return NSNull() }
            return NSDecimalNumber(decimal: value).doubleValue
        }
        
        let payload: [String: Any] = [
            "tradeId": trade.id,
            "symbol": trade.symbol,
            "direction": trade.direction.rawValue,
            "pnl": pnlVal,
            "mae": excursionValue(trade.mae),
            "mfe": excursionValue(trade.mfe),
            "maePoints": excursionValue(trade.maePoints),
            "mfePoints": excursionValue(trade.mfePoints)
        ]
        let outJson = (try? String(data: JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys]), encoding: .utf8)) ?? "{}"
        
        let maeText = trade.mae.map { Formatters.currency($0) } ?? "N/A"
        let mfeText = trade.mfe.map { Formatters.currency($0) } ?? "N/A"
        let maePointsText = trade.maePoints.map { Formatters.points($0) } ?? "N/A"
        let mfePointsText = trade.mfePoints.map { Formatters.points($0) } ?? "N/A"
        let md = "Giao dịch \(trade.symbol) (\(trade.direction.rawValue.uppercased())): Lợi nhuận ròng = \(Formatters.currency(trade.netPnl)) | MAE = \(maeText) (\(maePointsText)) | MFE = \(mfeText) (\(mfePointsText))"
        return AIToolResult(
            callId: call.id,
            toolName: .queryTradeExcursions,
            isSuccess: true,
            outputJson: outJson,
            formattedMarkdown: md
        )
    }
    
    // MARK: - 6. Query Market Structure Tool
    private static func executeQueryMarketStructure(call: AIToolCall) async -> AIToolResult {
        struct Args: Codable {
            let symbol: String
            let timeframe: String?
        }
        let args = (try? JSONDecoder().decode(Args.self, from: call.argumentsJson.data(using: .utf8) ?? Data()))
        let sym = args?.symbol.uppercased() ?? "XAUUSD"

        let jsonStr = "{\"symbol\":\"\(sym)\",\"keyLevelsCount\":0,\"profilesCount\":0}"

        return AIToolResult(
            callId: call.id,
            toolName: .queryMarketStructure,
            isSuccess: true,
            outputJson: jsonStr,
            formattedMarkdown: "Session footprint module disabled."
        )
    }
}
