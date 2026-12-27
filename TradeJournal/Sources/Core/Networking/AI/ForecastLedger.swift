import Foundation

enum ForecastLab {
    static let step: Int64 = 900_000
    static let models = ["openai/gpt-oss-120b", "qwen/qwen3.8-27b", "gemini-3.5-flash-lite"]

    struct Scope: Codable, Equatable, Sendable {
        let account: String
        let symbol: String
        let provider: String
    }

    struct Signal: Codable, Sendable {
        let direction: String
        let entry: Decimal?
        let stopLoss: Decimal?
        let takeProfit1: Decimal?

        static func parse(_ text: String) -> Signal? {
            guard let start = text.firstIndex(of: "{"), let end = text.lastIndex(of: "}"), start < end,
                  let signal = try? JSONDecoder().decode(Signal.self, from: Data(text[start...end].utf8)) else { return nil }
            if signal.direction == "FLAT" { return signal }
            guard let e = signal.entry, let s = signal.stopLoss, let t = signal.takeProfit1,
                  min(e, s, t) > 0,
                  (signal.direction == "BUY" && s < e && e < t) ||
                  (signal.direction == "SELL" && t < e && e < s) else { return nil }
            return signal
        }
    }

    enum Outcome: String, Codable, Sendable {
        case pending, missing, invalid, flat, unfilled, ambiguous, target, stop, timeout
    }

    struct Trial: Codable, Sendable {
        let scope: Scope
        let model: String
        let issued: Date
        let signal: Signal?
        let costBps: Decimal
        var outcome: Outcome = .pending
        var netR: Decimal?
        var favorableR: Decimal = 0
        var adverseR: Decimal = 0

        var firstOpen: Int64 {
            (Int64(issued.timeIntervalSince1970 * 1000) / step + 1) * step
        }

        // Require four complete consecutive candles strictly after publication.
        // Entry is a touch, never infer the order of two levels inside a bar.
        mutating func settle(_ candles: [Int64: MarketBar], now: Date) {
            guard outcome == .pending || outcome == .missing else { return }
            guard let signal else { outcome = .invalid; return }
            guard signal.direction != "FLAT" else { outcome = .flat; return }
            guard let e = signal.entry, let sl = signal.stopLoss, let tp = signal.takeProfit1,
                  abs(e - sl) > 0 else { outcome = .invalid; return }
            guard Double(firstOpen + 4 * step) <= now.timeIntervalSince1970 * 1000 else { return }
            let bars = (0..<4).compactMap { candles[firstOpen + Int64($0) * step] }
            guard bars.count == 4 else { outcome = .missing; return }
            let buy = signal.direction == "BUY"
            let risk = abs(e - sl)
            let sign: Decimal = buy ? 1 : -1
            var entered = false
            for (i, bar) in bars.enumerated() {
                let newFill = !entered
                if newFill {
                    guard bar.low <= e && e <= bar.high else { continue }
                    entered = true
                }
                let hitStop = buy ? bar.low <= sl : bar.high >= sl
                let hitTarget = buy ? bar.high >= tp : bar.low <= tp
                let gapStop = buy ? bar.open <= sl : bar.open >= sl
                let gapTarget = buy ? bar.open >= tp : bar.open <= tp
                let exit: Decimal
                if !newFill && gapStop {
                    outcome = .stop
                    exit = bar.open
                } else if !newFill && gapTarget {
                    outcome = .target
                    exit = tp
                } else if (newFill && bar.open != e && (hitStop || hitTarget)) || (hitStop && hitTarget) {
                    outcome = .ambiguous
                    return
                } else if hitStop {
                    outcome = .stop
                    exit = sl
                } else if hitTarget {
                    outcome = .target
                    exit = tp
                } else {
                    // Only full bars inside the simulated position are safe for excursions.
                    if !newFill || bar.open == e {
                        favorableR = max(favorableR, (buy ? bar.high - e : e - bar.low) / risk)
                        adverseR = max(adverseR, (buy ? e - bar.low : bar.high - e) / risk)
                    }
                    guard i == 3 else { continue }
                    outcome = .timeout
                    exit = bar.close
                }
                let gross = sign * (exit - e)
                favorableR = max(favorableR, gross / risk)
                adverseR = max(adverseR, -gross / risk)
                netR = (gross - e * costBps / 10000) / risk
                return
            }
            outcome = .unfilled
        }
    }

    struct Stats: Identifiable, Sendable {
        let model: String
        var id: String { model }
        let sample: [Trial]
        var returns: [Decimal] { sample.compactMap(\.netR) }
        func count(_ outcome: Outcome) -> Int { sample.filter { $0.outcome == outcome }.count }
        var mean: Decimal? {
            let values = returns
            return values.isEmpty ? nil : values.reduce(0, +) / Decimal(values.count)
        }
        // Prior resolved forecasts only. Shrink toward equal influence, cap outliers.
        var weight: Double {
            let values = returns
            guard values.count >= 30 else { return 1 }
            let sum = values.reduce(0.0) { $0 + min(2, max(-2, NSDecimalNumber(decimal: $1).doubleValue)) }
            return min(1.25, max(0.75, 1 + sum / Double(values.count + 30)))
        }
    }

    static func stats(_ rows: [Trial], scope: Scope, cost: Decimal) -> [Stats] {
        let matching = rows.filter { $0.scope == scope && $0.costBps == cost }
        return Dictionary(grouping: matching, by: \.model).map { model, trials in
            var next: Int64 = 0
            let sample = trials.sorted { $0.issued < $1.issued }.filter { trial in
                guard trial.firstOpen >= next else { return false }
                next = trial.firstOpen + 4 * step
                return true
            }
            return Stats(model: model, sample: sample)
        }.sorted { $0.model < $1.model }
    }

    static func abstain(vi: Bool) -> String {
        let explanation = vi
            ? "Đứng ngoài. Không xác thực được cấu trúc kế hoạch từ AI. Hãy phân tích lại."
            : "Stand aside. The model response did not contain a valid plan. Refresh the analysis."
        return explanation + "\n```json\n{\"direction\":\"FLAT\"}\n```"
    }

    static func support(_ responses: [(String, String)], weights: [String: Double]) -> String {
        var totals: [String: Double] = [:]
        for (model, text) in responses {
            guard let signal = Signal.parse(text) else { continue }
            totals[signal.direction, default: 0] += weights[model] ?? 1
        }
        let summary = ["BUY", "SELL", "FLAT"].map {
            "\($0) " + String(format: "%.2f", totals[$0] ?? 0)
        }.joined(separator: ", ")
        return "Weighted support: " + summary + ". Not probabilities. Explain competing evidence. Prefer FLAT when confirmation is missing."
    }

    struct Analogues: Sendable {
        var up = 0
        var down = 0
        var unchanged = 0
        var total: Int { up + down + unchanged }
        var prompt: String {
            "Historical M15 analogues: n=\(total), next hour up=\(up), down=\(down), unchanged=\(unchanged). Same trend, range position and last bar direction. Descriptive only, never a win probability."
        }
    }

    static func history(_ bars: [MarketBar], now: Date) -> Analogues {
        let closed = bars.filter { $0.date.addingTimeInterval(900) <= now }
        var result = Analogues()
        guard closed.count >= 20 else { return result }
        func pattern(_ end: Int) -> Int? {
            let window = closed[(end - 7)...end]
            let last = closed[end]
            guard last.timestamp - closed[end - 7].timestamp == 7 * step,
                  let h = window.map(\.high).max(), let l = window.map(\.low).min(), h > l else { return nil }
            let position = (last.close - l) / (h - l)
            let zone = position < 0.33 ? 0 : (position > 0.67 ? 2 : 1)
            return zone + (last.close > closed[end - 7].open ? 3 : 0) + (last.close > last.open ? 6 : 0)
        }
        guard let current = pattern(closed.count - 1) else { return result }
        var end = 7
        while end + 4 < closed.count - 8 {
            guard pattern(end) == current, closed[end + 4].timestamp - closed[end].timestamp == 4 * step else {
                end += 1
                continue
            }
            let change = closed[end + 4].close - closed[end + 1].open
            if change > 0 { result.up += 1 }
            else if change < 0 { result.down += 1 }
            else { result.unchanged += 1 }
            end += 12
        }
        return result
    }
}

@MainActor
final class ForecastLedger {
    static let shared = ForecastLedger()
    private let url = JSONDiskStore.appSupportFileURL(filename: "forecast_trials_v1.json")
    private var rows: [ForecastLab.Trial]
    private let queue = DispatchQueue(label: "journal.forecasts")

    private init() {
        rows = JSONDiskStore.load([ForecastLab.Trial].self, from: url) ?? []
    }

    func clear() {
        rows = []
        persist()
    }

    private func persist() {
        let snapshot = rows
        let target = url
        queue.async { JSONDiskStore.save(snapshot, to: target) }
    }

    func record(_ responses: [(String, String)], scope: ForecastLab.Scope, cost: Decimal) {
        let issued = Date()
        for (model, text) in responses {
            rows.append(.init(scope: scope, model: model, issued: issued, signal: .parse(text), costBps: cost))
        }
        rows = Array(rows.suffix(5000))
        persist()
    }

    func update(scope: ForecastLab.Scope, bars: [MarketBar], cost: Decimal) -> [ForecastLab.Stats] {
        let now = Date()
        guard !bars.isEmpty else { return ForecastLab.stats(rows, scope: scope, cost: cost) }
        let candles = Dictionary(bars.map { ($0.timestamp, $0) }, uniquingKeysWith: { _, b in b })
        var changed = false
        for i in rows.indices where rows[i].scope == scope {
            let old = rows[i].outcome
            rows[i].settle(candles, now: now)
            if rows[i].outcome != old { changed = true }
        }
        if changed { persist() }
        return ForecastLab.stats(rows, scope: scope, cost: cost)
    }
}
