import Foundation

// MARK: - Persistent Session Record for AI Discussions
public struct AICoachSessionData: Codable, Sendable {
    public let result: String
    public let followUps: [AICoachMessage]
    public let updatedAt: Date
    
    public init(result: String, followUps: [AICoachMessage], updatedAt: Date = Date()) {
        self.result = result
        self.followUps = followUps
        self.updatedAt = updatedAt
    }
}

// MARK: - Thread-Safe Persistent Session Cache for Multi-Turn AI Discussions
/// Preserves active conversations, pre-trade discussions, and trade audit inquiries across sheet dismissals and app restarts.
public final class AICoachSessionStore: @unchecked Sendable {
    public static let shared = AICoachSessionStore()
    
    private var cache: [String: AICoachSessionData] = [:]
    private let lock = NSLock()
    private let diskQueue = DispatchQueue(label: "com.tradejournal.aicoach.session-store", qos: .utility)
    private let diskUrl: URL = JSONDiskStore.appSupportFileURL(filename: "ai_coach_sessions.json")
    
    private init() {
        if let decoded = JSONDiskStore.load([String: AICoachSessionData].self, from: diskUrl) {
            self.cache = decoded
        }
    }
    
    public static func planKey(account: String, symbol: String) -> String {
        "plan:\(account.utf8.count):\(account):\(symbol.uppercased())"
    }

    public func get(key: String) -> (result: String, followUps: [AICoachMessage])? {
        lock.lock()
        defer { lock.unlock() }
        guard let session = cache[key] else { return nil }
        if key.hasPrefix("plan:"), !(0..<900).contains(Date().timeIntervalSince(session.updatedAt)) { return nil }
        return (session.result, session.followUps)
    }
    
    public func save(key: String, result: String, followUps: [AICoachMessage]) {
        lock.lock()
        // A follow-up must not renew a market forecast.
        let previous = cache[key]
        let date = key.hasPrefix("plan:") && previous?.result == result ? previous?.updatedAt : nil
        cache[key] = AICoachSessionData(result: result, followUps: followUps, updatedAt: date ?? Date())
        
        // Prune older sessions if count exceeds 60 to prevent unbounded local file growth
        if cache.count > 60 {
            let sortedKeys = cache.sorted { $0.value.updatedAt < $1.value.updatedAt }.map { $0.key }
            for k in sortedKeys.prefix(cache.count - 60) {
                cache.removeValue(forKey: k)
            }
        }
        
        let snapshot = cache
        let url = diskUrl
        diskQueue.async {
            JSONDiskStore.save(snapshot, to: url)
        }
        lock.unlock()
    }
    
    public func clear(key: String) {
        lock.lock()
        cache.removeValue(forKey: key)
        let snapshot = cache
        let url = diskUrl
        diskQueue.async {
            JSONDiskStore.save(snapshot, to: url)
        }
        lock.unlock()
    }
    
    public func clearAll() {
        lock.lock()
        cache.removeAll()
        let snapshot = cache
        let url = diskUrl
        diskQueue.async {
            JSONDiskStore.save(snapshot, to: url)
        }
        lock.unlock()
    }
}

/// Input quality and forward observations are deterministic, independent of the LLM.
enum MarketEvidence {
    static func usable(_ bars: [MarketBar], interval: TimeInterval, now: Date = Date()) -> Bool {
        guard bars.count >= 2, let last = bars.last,
              (0...2 * interval).contains(now.timeIntervalSince(last.date)) else { return false }
        return zip(bars, bars.dropFirst()).allSatisfy { $0.0.timestamp < $0.1.timestamp }
            && bars.allSatisfy {
                $0.low > 0 && $0.high >= max($0.open, $0.close) && $0.low <= min($0.open, $0.close)
            }
    }

    struct Score {
        var evaluated = 0
        var correct = 0
        var up = 0
        var flat = 0
        var unchanged = 0

        func summary(vi: Bool) -> String {
            if vi {
                return "Hướng giá sau 4 nến M15 · AI đúng \(correct)/\(evaluated) · Luôn chọn tăng \(up)/\(evaluated) · Đứng ngoài \(flat) · Giá không đổi \(unchanged). Chỉ tính các khoảng đủ dữ liệu, không chồng lấn. Không đo lợi nhuận."
            }
            return "Direction over 4 M15 bars · AI correct \(correct)/\(evaluated) · Always up \(up)/\(evaluated) · Abstained \(flat) · Unchanged \(unchanged). Complete non-overlapping windows only. Not trading returns."
        }
    }

    static func score(plans: [AdvisorCommitmentRecord], account: String, symbol: String,
                      bars: [MarketBar], now: Date = Date()) -> Score {
        var result = Score()
        var next = Date.distantPast
        for plan in plans.sorted(by: { $0.timestamp < $1.timestamp }) {
            guard plan.accountId == account, plan.symbol == symbol.uppercased(),
                  plan.timestamp >= next,
                  let index = bars.firstIndex(where: { $0.date > plan.timestamp }),
                  index + 3 < bars.count else { continue }
            let first = bars[index]
            let last = bars[index + 3]
            let end = last.date.addingTimeInterval(900)
            guard first.date.timeIntervalSince(plan.timestamp) <= 900, end <= now,
                  (1...3).allSatisfy({ bars[index + $0].timestamp - first.timestamp == Int64($0 * 900_000) })
            else { continue }
            next = end
            guard plan.bias == "BUY" || plan.bias == "SELL" else { result.flat += 1; continue }
            guard last.close != first.open else { result.unchanged += 1; continue }
            let up = last.close > first.open
            result.evaluated += 1
            if up { result.up += 1 }
            if up == (plan.bias == "BUY") { result.correct += 1 }
        }
        return result
    }
}
