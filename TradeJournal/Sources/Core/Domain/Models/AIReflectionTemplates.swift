import Foundation

// MARK: - AI Reflection Categories (100% English UI)
public enum AIReflectionCategory: String, CaseIterable, Identifiable, Sendable {
    case all = "All"
    case cadence = "Session Recap"
    case execution = "Trade Audit"
    case psychology = "Leaks & Discipline"
    case risk = "Sizing"
    
    public var id: String { rawValue }
    
    public var icon: String {
        switch self {
        case .all: return "sparkles"
        case .cadence: return "calendar.badge.clock"
        case .execution: return "scope"
        case .psychology: return "brain.head.profile"
        case .risk: return "shield.checkered"
        }
    }
}

// MARK: - AI Reflection Template Definition
public struct AIReflectionTemplate: Identifiable, Sendable {
    public let id: String
    public let title: String
    public let subtitle: String
    public let icon: String
    public let category: AIReflectionCategory
    public let action: AIReflectionAction
    public let tag: String
    public let notePrefix: String
    
    public init(
        id: String,
        title: String,
        subtitle: String,
        icon: String,
        category: AIReflectionCategory,
        action: AIReflectionAction,
        tag: String,
        notePrefix: String
    ) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.icon = icon
        self.category = category
        self.action = action
        self.tag = tag
        self.notePrefix = notePrefix
    }
}

// MARK: - Specialized Coaching Templates
public struct AIReflectionTemplates {
    public static var defaultTemplate: AIReflectionTemplate {
        all.first ?? AIReflectionTemplate(
            id: "daily_recap",
            title: "Session Recap",
            subtitle: "Review execution and profit & loss",
            icon: "doc.text.magnifyingglass",
            category: .cadence,
            action: .recap,
            tag: "#ai-session-recap",
            notePrefix: "[AI Session Recap]"
        )
    }
    
    public static let all: [AIReflectionTemplate] = [
        // 1. Session Recap
        AIReflectionTemplate(
            id: "daily_recap",
            title: "Session Recap",
            subtitle: "Review execution, profit & loss, and discipline on your latest trades",
            icon: "doc.text.magnifyingglass",
            category: .cadence,
            action: .recap,
            tag: "#ai-session-recap",
            notePrefix: "[AI Session Recap]"
        ),
        // 2. Single Trade Critique
        AIReflectionTemplate(
            id: "trade_post_mortem",
            title: "Trade Post-Mortem",
            subtitle: "Deep-dive into your latest closed trade: entry quality, exit, and R:R",
            icon: "scope",
            category: .execution,
            action: .critique,
            tag: "#ai-trade-audit",
            notePrefix: "[AI Trade Post-Mortem]"
        ),
        // 2B. Pre-Trade Market Structure Bias
        AIReflectionTemplate(
            id: "pre_trade_market_bias",
            title: "Pre-Trade Market Bias",
            subtitle: "Multi-timeframe price action, key levels, and entry setup analysis (D1, H4, M15)",
            icon: "scope",
            category: .execution,
            action: .ask,
            tag: "#pre-trade-market-bias",
            notePrefix: "[Pre-Trade Market Bias]"
        ),
        // 3. Leaks & Psychology
        AIReflectionTemplate(
            id: "leak_detector",
            title: "Leaks & Psychology",
            subtitle: "Diagnose top loss drivers, tilt vulnerability, and rule breaks",
            icon: "exclamationmark.shield",
            category: .psychology,
            action: .critique,
            tag: "#ai-leaks-audit",
            notePrefix: "[AI Leak Audit]"
        ),
        // 5. Risk / Reward Optimization
        AIReflectionTemplate(
            id: "risk_reward_audit",
            title: "R:R & Expectancy",
            subtitle: "Assess payoff asymmetry: are big losses eroding consecutive winning trades?",
            icon: "chart.bar.xaxis",
            category: .execution,
            action: .critique,
            tag: "#ai-rr-audit",
            notePrefix: "[AI RR Audit]"
        ),
        // 6. Lot Size Consistency
        AIReflectionTemplate(
            id: "lot_size_consistency",
            title: "Lot Sizing Audit",
            subtitle: "Verify uniform risk sizing vs arbitrary lot spikes on losing trades",
            icon: "chart.pie.fill",
            category: .risk,
            action: .critique,
            tag: "#ai-sizing-audit",
            notePrefix: "[AI Sizing Audit]"
        )
    ]
    
    // MARK: - Format Numbers (Strictly at most 2 Decimals)
    private static func formatPnl(_ decimal: Decimal) -> String {
        let val = NSDecimalNumber(decimal: decimal).doubleValue
        return (decimal >= 0 ? "+$" : "-$") + String(format: "%.2f", abs(val))
    }
    
    private static func format2Dec(_ decimal: Decimal) -> String {
        let val = NSDecimalNumber(decimal: decimal).doubleValue
        return String(format: "%.2f", val)
    }
    
    // MARK: - Format Recent Trades for Rich Prompt Injection
    public static func buildRecentTradesSnippet(trades: [Trade], limit: Int = 10) -> String {
        let sorted = trades.filter { $0.closedAt != nil }.sorted { ($0.closedAt ?? Date.distantPast) > ($1.closedAt ?? Date.distantPast) }
        guard !sorted.isEmpty else { return "No closed trades recorded in this scope." }
        
        let slice = sorted.prefix(limit)
        var lines: [String] = []
        let f = DateFormatter()
        f.dateFormat = "MM-dd HH:mm"
        
        let dayFormatter = DateFormatter()
        dayFormatter.dateFormat = "yyyy-MM-dd"
        let todayDayStr = JournalIds.todayDateString()
        let cal = Calendar(identifier: .gregorian)
        let yesterdayDay = cal.date(byAdding: .day, value: -1, to: Date()) ?? Date()
        let yesterdayDayStr = dayFormatter.string(from: yesterdayDay)
        
        for (idx, t) in slice.enumerated() {
            let pnlStr = formatPnl(t.netPnl)
            let dateStr: String = {
                guard let close = t.closedAt else { return "N/A" }
                let dStr = dayFormatter.string(from: close)
                let timeStr = f.string(from: close)
                if dStr == todayDayStr {
                    return "TODAY \(timeStr)"
                } else if dStr == yesterdayDayStr {
                    return "YESTERDAY \(timeStr)"
                } else {
                    return "\(dStr) \(timeStr)"
                }
            }()
            let durationStr: String
            if let ms = t.durationMs {
                let mins = ms / 60000
                durationStr = mins >= 60 ? "\(mins/60)h \(mins%60)m" : "\(mins)m"
            } else {
                durationStr = "N/A"
            }
            let exitStr = t.avgExit.map { Formatters.price($0, symbol: t.symbol) } ?? "N/A"
            let slStr = t.stopLoss.map { " | SL: \(Formatters.price($0, symbol: t.symbol))" } ?? ""
            let tpStr = t.profitTarget.map { " | TP: \(Formatters.price($0, symbol: t.symbol))" } ?? ""
            let mistakesStr = t.mistakes.isEmpty ? "" : " | Mistakes: \(t.mistakes.joined(separator: ", "))"
            let notesStr = (t.notes?.isEmpty ?? true) ? "" : " | Note: \(t.notes!)"
            let volStr = format2Dec(t.quantity)
            let entryStr = Formatters.price(t.avgEntry, symbol: t.symbol)
            let sideStr = t.direction == .short ? "SELL" : "BUY"
            
            lines.append("Trade #\(idx + 1) [\(dateStr)] \(t.symbol) \(sideStr) \(volStr) lots | In: \(entryStr) -> Out: \(exitStr)\(slStr)\(tpStr) | P&L: \(pnlStr) (Hold: \(durationStr))\(mistakesStr)\(notesStr)")
        }
        return lines.joined(separator: "\n")
    }
    
    // MARK: - Smart Prompt Builder with Real Data Injection
    public static func buildTemplatePrompt(
        template: AIReflectionTemplate,
        metrics: TradeMetrics?,
        edgeScore: Double?,
        trades: [Trade],
        language: String,
        currencyContext: CurrencyContext = .default,
        multipliers: [String: Decimal] = [:],
        timeZone: TimeZone = .current
    ) -> String {
        let isVi = language == "vi"
        let langInstruction = isVi
            ? "\nLƯU Ý QUAN TRỌNG: Hãy phân tích dựa trên 100% dữ liệu thực tế ở trên. Trả lời bằng TIẾNG VIỆT, dùng các thuật ngữ trading chuẩn (Stop Loss, Take Profit, Win Rate, Risk/Reward, Drawdown, Entry, Exit). Đưa ra nhận xét cụ thể cho từng cặp tiền/mã lệnh thực tế."
            : "\nIMPORTANT: Ground all critique 100% in the real trade data above. Cite specific symbols, prices, and outcomes in professional trading terminology."
        
        let sorted = trades.filter { $0.closedAt != nil }.sorted { ($0.closedAt ?? Date.distantPast) > ($1.closedAt ?? Date.distantPast) }
        
        switch template.id {
        case "daily_recap":
            let f = DateFormatter()
            f.dateFormat = "yyyy-MM-dd"
            f.timeZone = timeZone
            let todayStr = f.string(from: Date())
            
            // Check if there are trades closed today; if not, automatically analyze the most recent session with trades
            var sessionTrades = sorted.filter { t in
                guard let close = t.closedAt else { return false }
                return f.string(from: close) == todayStr
            }
            var sessionLabel = "Today (\(todayStr))"
            
            if sessionTrades.isEmpty, let latest = sorted.first, let close = latest.closedAt {
                let latestDateStr = f.string(from: close)
                sessionTrades = sorted.filter { t in
                    guard let c = t.closedAt else { return false }
                    return f.string(from: c) == latestDateStr
                }
                sessionLabel = "Latest Active Session (\(latestDateStr))"
            }
            
            let count = sessionTrades.count
            let pnl = sessionTrades.reduce(Decimal.zero) { $0 + $1.netPnl }
            let wins = sessionTrades.filter { $0.netPnl > 0 }.count
            let losses = sessionTrades.filter { $0.netPnl < 0 }.count
            let tradeDetails = buildRecentTradesSnippet(trades: sessionTrades, limit: 10)
            
            return """
            TRADING SESSION ANALYZED: \(sessionLabel)
            - Total Closed Trades in Session: \(count) (Wins: \(wins) | Losses: \(losses))
            - Net Session P&L: \(formatPnl(pnl))
            
            SESSION TRADES BREAKDOWN:
            \(tradeDetails)
            
            TASK: SESSION RECAP & DISCIPLINE AUDIT
            1. Execution Assessment: Evaluate how well entries and exits matched discipline on the specific trades listed above.
            2. Strengths Observed: Identify 2 concrete execution or risk management actions that were executed well.
            3. Discipline Takeaway: Identify the primary leak or vulnerability and prescribe 1 non-negotiable rule for the next session.
            \(langInstruction)
            """
            
        case "trade_post_mortem":
            let lastTrade = sorted.first
            let symbol = lastTrade?.symbol ?? "N/A"
            let pnl = lastTrade?.netPnl ?? Decimal.zero
            let isShort = lastTrade?.direction == .short
            let side = isShort ? "SELL / SHORT (BÁN KHỐNG - Kỳ vọng giá GIẢM)" : "BUY / LONG (MUA - Kỳ vọng giá TĂNG)"
            let directionRule = isShort
                ? "⚠️ LƯU Ý QUAN TRỌNG: Đây là lệnh BÁN (SELL/SHORT). Trader có LÃI khi giá GIẢM (Giá thoát < Giá vào). TP nằm DƯỚI giá vào, SL nằm TRÊN giá vào. Tuyệt đối KHÔNG phân tích nhầm thành lệnh Mua."
                : "⚠️ LƯU Ý QUAN TRỌNG: Đây là lệnh MUA (BUY/LONG). Trader có LÃI khi giá TĂNG (Giá thoát > Giá vào). TP nằm TRÊN giá vào, SL nằm DƯỚI giá vào."
            let entry = lastTrade?.entryPrice ?? Decimal.zero
            let exit = lastTrade?.avgExit.map { Formatters.price($0, symbol: symbol) } ?? "N/A"
            let sl = lastTrade?.stopLoss.map { Formatters.price($0, symbol: symbol) } ?? "Not Set"
            let tp = lastTrade?.profitTarget.map { Formatters.price($0, symbol: symbol) } ?? "Not Set"
            let quantity = lastTrade?.quantity ?? Decimal.zero
            let mistakes = lastTrade?.mistakes.joined(separator: ", ") ?? ""
            let notes = lastTrade?.notes ?? ""
            let recentList = buildRecentTradesSnippet(trades: sorted, limit: 5)
            
            return """
            TARGET TRADE TO AUDIT (LATEST CLOSED POSITION):
            - Symbol: \(symbol) | Side: \(side) | Volume: \(format2Dec(quantity)) lots
            - Entry Price: \(Formatters.price(entry, symbol: symbol)) -> Exit Price: \(exit)
            - Planned Stop Loss: \(sl) | Planned Take Profit: \(tp)
            - Realized P&L: \(formatPnl(pnl))
            - Logged Mistakes: \(mistakes.isEmpty ? "None" : mistakes)
            - Trader Notes: \(notes.isEmpty ? "None" : notes)
            
            \(directionRule)
            
            PRIOR CONTEXT TRADES:
            \(recentList)
            
            TASK: CRITICAL FORENSIC POST-MORTEM & STRUCTURAL AUDIT
            1. Thesis Validation: Was entering \(side) at \(Formatters.price(entry, symbol: symbol)) technically rational, aligned with HTF market structure, or was it an emotional FOMO/chasing mistake?
            2. Multi-Timeframe Context: Did the trade fight a major support/resistance barrier, or honor market structure?
            3. Execution & Discipline Audit: Evaluate exit quality—was the trade closed according to plan (TP/SL hit) or cut early/held through unnecessary drawdown?
            4. 1 Non-Negotiable Operational Rule: State 1 sharp, uncompromising discipline rule for future setups.
            \(langInstruction)
            """
            
        case "pre_trade_market_bias":
            return """
            FORWARD-LOOKING PRE-TRADE MARKET STRUCTURE AUDIT (D1, H4, M15):
            - Horizon: Higher Timeframe Bias (D1), Institutional Order Flow (H4), Execution Trigger (M15).
            - Account Context: Ready to evaluate trade setups against risk budget and psychological discipline.
            
            TASK: PRE-TRADE MARKET BIAS & SETUP VALIDATION (NO emojis):
            
            ### 1. Higher Timeframe Market Regime & Macro Trend (D1)
            - What is the prevailing institutional trend on the Daily chart? Expansion, Retracement, or Range Consolidation?
            - Where are the Previous Day High (PDH) and Previous Day Low (PDL)?
            
            ### 2. Key Price Levels & Support/Resistance (H4)
            - Identify key swing boundaries, previous day levels (PDH/PDL), and reaction points.
            - Are candles showing rejection wicks or continuation momentum?
            
            ### 3. Actionable Setup & Entry Execution (M15)
            - Actionable verdict: [BUY / SELL / FLAT - NO EDGE].
            - If valid setup exists: What is the optimal Entry price, Structural Invalidation level (SL), and Take Profit target (TP 1, TP 2)?
            - What confirmation trigger (e.g., Market Structure Shift / displacement candle) is strictly required before pressing the trigger?
            
            ### 4. 1 Non-Negotiable Risk Directive
            - State 1 non-negotiable operational rule to protect capital on this setup.
            \(langInstruction)
            """
            
        case "leak_detector":
            let chronological = sorted.reversed()
            let afterLoss = zip(chronological, chronological.dropFirst()).filter { prior, next in
                guard prior.netPnl < 0, let closed = prior.closedAt, prior.accountId == next.accountId else { return false }
                return (0...600).contains(next.openedAt.timeIntervalSince(closed))
            }
            let allMistakes = sorted.flatMap { $0.mistakes }
            let mistakeCounts = Dictionary(grouping: allMistakes, by: { $0 }).mapValues { $0.count }
            let sortedMistakes = mistakeCounts.sorted { $0.value > $1.value }
            let mistakeSummary = sortedMistakes.isEmpty ? "No manual mistake tags logged" : sortedMistakes.map { "\($0.key): \($0.value) times" }.joined(separator: ", ")
            
            // Extract largest losing trades
            let bigLosses = sorted.filter { $0.netPnl < 0 }.sorted { $0.netPnl < $1.netPnl }.prefix(5)
            let lossSummary = bigLosses.map { "#\($0.symbol) \($0.side) \(format2Dec($0.quantity)) lots: \(formatPnl($0.netPnl)) (Mistakes: \($0.mistakes.joined(separator: ", ")))" }.joined(separator: "\n")
            
            return """
            RECORDED MISTAKE FREQUENCY:
            Among \(sorted.count) closed trades, \(afterLoss.count) opened within ten minutes after the preceding loss in close order, of which \(afterLoss.filter { $0.1.netPnl < 0 }.count) lost. Descriptive only. Do not diagnose emotions or causality.
            - Top logged mistake tags: \(mistakeSummary)
            
            BIGGEST DRAWDOWN TRADES (LARGEST LOSSES):
            \(lossSummary.isEmpty ? "No losing trades found in journal" : lossSummary)
            
            TASK: CAPITAL LEAK & BEHAVIORAL DETECTION
            1. Core Leak Identification: Pinpoint the behavioral trigger (FOMO, fear of losing, moving SL, revenge) behind the biggest losses.
            2. Expectancy Impact: Quantify how these specific errors disproportionately damage overall account expectancy.
            3. Circuit Breaker Rule: Formulate 1 strict non-negotiable rule to eliminate this leak.
            \(langInstruction)
            """
            
        case "risk_reward_audit":
            let wins = sorted.filter { $0.netPnl > 0 }
            let losses = sorted.filter { $0.netPnl < 0 }
            let avgWin = wins.isEmpty ? Decimal.zero : wins.reduce(Decimal.zero) { $0 + $1.netPnl } / Decimal(wins.count)
            let avgLoss = losses.isEmpty ? Decimal.zero : abs(losses.reduce(Decimal.zero) { $0 + $1.netPnl } / Decimal(losses.count))
            guard !sorted.isEmpty else { return "No closed trades. Do not estimate expectancy. " + langInstruction }
            let wr = Double(wins.count) / Double(sorted.count) * 100
            let mean = sorted.reduce(Decimal.zero) { $0 + $1.netPnl } / Decimal(sorted.count)
            let recentBreakdown = buildRecentTradesSnippet(trades: sorted, limit: 6)
            
            return """
            PAYOFF ASYMMETRY METRICS:
            - Closed trades: \(sorted.count), including \(sorted.count - wins.count - losses.count) break-even.
            - Observed mean net P&L per trade: \(format2Dec(mean)). Report sample size and uncertainty. Do not predict future returns.
            - Win Rate: \(String(format: "%.2f%%", wr))
            - Average Winning Trade: +$\(format2Dec(avgWin))
            - Average Losing Trade: -$\(format2Dec(avgLoss))
            - Largest Win: \(formatPnl(metrics?.largestWin ?? Decimal.zero)) | Largest Loss: \(formatPnl(metrics?.largestLoss ?? Decimal.zero))
            
            SAMPLE OF RECENT TRADES:
            \(recentBreakdown)
            
            TASK: RISK/REWARD & EXPECTANCY AUDIT
            1. Payoff Ratio Assessment: Determine if average winners sufficiently outweigh average losers.
            2. Outlier Drag: Check if rare large losses are canceling out multiple disciplined winning trades.
            3. Distinguish realized payoff from planned R:R. State N/A if a group is empty.
            \(langInstruction)
            """
            
        case "lot_size_consistency":
            let sample = sorted.prefix(20)
            let risks = sample.compactMap { t -> String? in
                guard let sl = t.stopLoss, sl > 0, t.quantity > 0,
                      t.direction == .long ? sl < t.avgEntry : sl > t.avgEntry,
                      let risk = AssetContractEngine.calculateGrossPnl(
                        symbol: t.symbol, direction: t.direction, quantity: t.quantity,
                        entryPrice: t.avgEntry, exitPrice: sl,
                        customMultiplier: AssetContractEngine.customMultiplier(for: t.symbol, multipliers: multipliers),
                        context: currencyContext
                      ) else { return nil }
                return "\(t.symbol): \(format2Dec(abs(risk)))"
            }
            return """
            POSITION SIZING SAMPLE: \(risks.count)/\(sample.count) usable closed trades.
            Estimated downside at recorded stops in \(currencyContext.reportingCurrency), current rates, excluding costs:
            \(risks.joined(separator: ", "))
            Stops may have moved. Do not infer original risk, risk percentage or intent from lot counts.
            Report insufficient evidence if fewer than two observations.
            \(langInstruction)
            """
            
            
        default:
            return template.title
        }
    }
    
    // MARK: - Standardized Note Title Generator (100% English)
    public static func generateNoteTitle(
        template: AIReflectionTemplate,
        metrics: TradeMetrics?
    ) -> String {
        let prefix = template.notePrefix
        let dateStr = JournalIds.todayDateString()
        
        let pnlStr: String
        let wrStr: String
        if let m = metrics {
            pnlStr = formatPnl(m.netPnl)
            wrStr = String(format: "%.2f%%", (m.winRate ?? 0.0) * 100)
        } else {
            pnlStr = "$0.00"
            wrStr = "0.00%"
        }
        
        switch template.id {
        case "daily_recap":
            return "\(prefix) Day \(dateStr) (PnL: \(pnlStr) | WR: \(wrStr))"
        case "trade_post_mortem":
            return "\(prefix) Latest Trade (\(dateStr))"
        case "leak_detector":
            return "\(prefix) Capital Leak Audit (\(dateStr))"
        default:
            return "\(prefix) \(template.title) (\(dateStr))"
        }
    }
}
