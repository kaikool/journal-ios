import Foundation
import Combine

/// Standard 27: Unified Alerting & Notification Architecture Coordinator
/// Single source of truth for scheduling, evaluating, and managing all institutional notifications.
/// Strictly enforces: Zero Icons, 100% Institutional Professional English, Centralized Deep Linking.
@MainActor
public final class AppNotificationCoordinator: ObservableObject {
    public static let shared = AppNotificationCoordinator()
    
    // MARK: - Published State
    
    @Published public private(set) var recentNotifications: [NotificationItem] = []
    @Published public private(set) var unreadCount: Int = 0
    
    // MARK: - Internal Storage & Cooldown Tracking
    
    private let kNotificationHistoryKey = "app_notification_history_v1"
    private var scheduledEventKeys: Set<String> = []
    
    private init() {
        loadHistory()
    }
    
    public func cancelNewsAlerts(prefix: String = "news_") {
        scheduledEventKeys = scheduledEventKeys.filter { !$0.hasPrefix(prefix) }
        AppNotificationManager.shared.removeNotifications(withPrefix: prefix)
    }
    
    // MARK: - 1. Pillar 3: Economic News Radar (Forex Factory)
    
    /// Evaluates upcoming high-impact economic news and schedules 15-minute and 5-minute pre-release alerts.
    /// Strictly filters by currencies involved in active open trades or user watchlist.
    public func evaluateNewsRadar(
        events: [ForexFactoryEvent],
        activeTrades: [Trade],
        watchlist: [String],
        timeZone: TimeZone
    ) {
        guard AppSettingsStore.shared.notifyHighImpactNews else {
            cancelNewsAlerts()
            return
        }
        
        if !AppSettingsStore.shared.notifyNews15m {
            cancelNewsAlerts(prefix: "news_15m_")
        }
        if !AppSettingsStore.shared.notifyNews5m {
            cancelNewsAlerts(prefix: "news_5m_")
        }
        
        // 1. Always monitor currencies from open positions and watchlist (defaulting to USD)
        var monitoredCurrencies = Set<String>()
        for t in activeTrades where t.status == .open {
            monitoredCurrencies.formUnion(Self.relatedCurrencies(for: t.symbol))
        }
        for s in watchlist {
            monitoredCurrencies.formUnion(Self.relatedCurrencies(for: s))
        }
        if monitoredCurrencies.isEmpty {
            monitoredCurrencies.insert("USD")
        }
        
        let now = Date()
        
        // 2. Filter for high-impact events matching monitored currencies
        let highImpactEvents = events.filter { event in
            guard event.impact == .high else { return false }
            let countryUpper = event.country.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
            guard monitoredCurrencies.contains(countryUpper) else { return false }
            guard let eventDate = event.date, eventDate > now else { return false }
            return true
        }
        
        var formatter = DateFormatter()
        formatter.dateFormat = "HH:mm"
        formatter.timeZone = timeZone
        
        for event in highImpactEvents {
            guard let eventDate = event.date else { continue }
            let country = event.country.uppercased()
            let timeStr = formatter.string(from: eventDate)
            
            // 15-Minute Alert
            if AppSettingsStore.shared.notifyNews15m {
                let alert15Date = eventDate.addingTimeInterval(-15 * 60)
                let key15 = "news_15m_\(event.id)"
                if alert15Date > now && !scheduledEventKeys.contains(key15) {
                    scheduledEventKeys.insert(key15)
                    let title = "[HIGH IMPACT EVENT - \(country)]"
                    let subtitle = "Scheduled at \(timeStr)"
                    let body = "\(event.title) release in 15 minutes (\(timeStr)). Assess open exposure, trailing stop losses, or reduce position sizing."
                    
                    scheduleTrackedNotification(
                        id: key15,
                        category: .economicNews,
                        title: title,
                        subtitle: subtitle,
                        body: body,
                        date: alert15Date,
                        userInfo: ["country": country, "eventTitle": event.title]
                    )
                }
            }
            
            // 5-Minute Alert
            if AppSettingsStore.shared.notifyNews5m {
                let alert5Date = eventDate.addingTimeInterval(-5 * 60)
                let key5 = "news_5m_\(event.id)"
                if alert5Date > now && !scheduledEventKeys.contains(key5) {
                    scheduledEventKeys.insert(key5)
                    let title = "[IMMINENT VOLATILITY - \(country)]"
                    let subtitle = "Scheduled in 5 Minutes"
                    let body = "\(event.title) release in 5 minutes. Expect severe slippage and spread expansion. Protect capital."
                    
                    scheduleTrackedNotification(
                        id: key5,
                        category: .economicNews,
                        title: title,
                        subtitle: subtitle,
                        body: body,
                        date: alert5Date,
                        userInfo: ["country": country, "eventTitle": event.title]
                    )
                }
            }
        }
        
        // Schedule a concise morning summary at 08:15 when today has High-Impact events
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        let todayHighImpact = highImpactEvents
            .filter { event in
                guard let d = event.date else { return false }
                return cal.isDate(d, inSameDayAs: now)
            }
            .sorted { ($0.date ?? now) < ($1.date ?? now) }
        
        if !todayHighImpact.isEmpty {
            var comps = cal.dateComponents([.year, .month, .day], from: now)
            comps.hour = 8
            comps.minute = 15
            comps.second = 0
            if let briefDate = cal.date(from: comps), briefDate > now {
                let listStr = todayHighImpact.prefix(4).map { ev -> String in
                    let t = ev.date.map { formatter.string(from: $0) } ?? "--:--"
                    return "\(ev.title) (\(t) \(ev.country.uppercased()))"
                }.joined(separator: ", ")
                let extra = todayHighImpact.count > 4 ? " +\(todayHighImpact.count - 4) more" : ""
                scheduleTrackedNotification(
                    id: "news_daily_brief_today",
                    category: .economicNews,
                    title: "[HIGH IMPACT NEWS BRIEF]",
                    subtitle: "\(todayHighImpact.count) Major Release(s) Today",
                    body: "\(listStr)\(extra).",
                    date: briefDate,
                    userInfo: ["type": "news_daily_brief"]
                )
            }
        } else {
            AppNotificationManager.shared.removeNotification(identifier: "news_daily_brief_today")
        }
    }
    
    // MARK: - 2. Routines (Pre-Session & Daily Journal Review)
    
    /// Schedules repeating daily routine reminders for morning preparation, London session, and New York session.
    /// Removes any reminder whose toggle is disabled in Settings.
    public func schedulePreSessionRoutines(timeZone: TimeZone) {
        // Morning Routine Checklist (08:00)
        if AppSettingsStore.shared.notifyMorningRoutine {
            scheduleDailyRoutine(
                id: "morning_routine_check",
                hour: 8,
                minute: 0,
                title: "[MORNING ROUTINE CHECKLIST]",
                subtitle: "Daily Trading Preparation",
                body: "Review daily economic calendar, account risk limits, and define key technical watchlist zones before session opening.",
                category: .preSessionRoutine,
                timeZone: timeZone,
                userInfo: ["type": "morning_routine"]
            )
        } else {
            AppNotificationManager.shared.removeNotification(identifier: "morning_routine_check")
        }
        
        // London Session Reminder (13:45)
        if AppSettingsStore.shared.notifyPreSessionLondon {
            scheduleDailyRoutine(
                id: "pre_session_london",
                hour: 13,
                minute: 45,
                title: "[LONDON SESSION OPEN]",
                subtitle: "Opening in 15 Minutes",
                body: "London session opens in 15 minutes. Review key footprint POC levels, macroeconomic calendar, and pre-trade rules before placing opening orders.",
                category: .preSessionRoutine,
                timeZone: timeZone,
                userInfo: ["type": "pre_session_london"]
            )
        } else {
            AppNotificationManager.shared.removeNotification(identifier: "pre_session_london")
        }
        
        // New York Session Reminder (19:15)
        if AppSettingsStore.shared.notifyPreSessionNewYork {
            scheduleDailyRoutine(
                id: "pre_session_newyork",
                hour: 19,
                minute: 15,
                title: "[NEW YORK SESSION OPEN]",
                subtitle: "Opening in 15 Minutes",
                body: "New York session opens in 15 minutes. Review key footprint POC levels, macroeconomic calendar, and pre-trade rules before placing opening orders.",
                category: .preSessionRoutine,
                timeZone: timeZone,
                userInfo: ["type": "pre_session_newyork"]
            )
        } else {
            AppNotificationManager.shared.removeNotification(identifier: "pre_session_newyork")
        }
    }
    
    /// Schedules the 22:30 Daily Journal Review reminder ONLY if trades were executed today.
    public func scheduleDailyJournalReview(trades: [Trade], timeZone: TimeZone) {
        guard AppSettingsStore.shared.notifyDailyJournalReview else {
            AppNotificationManager.shared.removeNotification(identifier: "daily_journal_review_today")
            return
        }
        
        let now = Date()
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        
        let todayTrades = trades.filter { t in
            guard let date = t.closedAt ?? (t.status.isClosed ? t.openedAt : nil) else { return false }
            return cal.isDateInToday(date)
        }
        
        if todayTrades.isEmpty {
            AppNotificationManager.shared.removeNotification(identifier: "daily_journal_review_today")
            return
        }
        
        var comps = cal.dateComponents([.year, .month, .day], from: now)
        comps.hour = 22
        comps.minute = 30
        comps.second = 0
        guard let targetDate = cal.date(from: comps), targetDate > now else { return }
        
        let winCount = todayTrades.filter { $0.status == .win }.count
        let winRate = (Double(winCount) / Double(todayTrades.count)) * 100.0
        let netPnl = todayTrades.reduce(Decimal(0)) { $0 + $1.netPnl }
        let currency = AppEnvironment.shared.currentCurrency
        let netPnlStr = Formatters.formatPnL(netPnl, currency: currency)
        
        let title = "[END OF DAY JOURNAL REVIEW]"
        let subtitle = "Daily Performance Summary"
        let body = "\(todayTrades.count) closed trades recorded today (Win Rate: \(Formatters.formatPercent(winRate)) • Net: \(netPnlStr)). Complete your post-market journal entry to document execution quality and lessons."
        
        scheduleTrackedNotification(
            id: "daily_journal_review_today",
            category: .dailyJournalReview,
            title: title,
            subtitle: subtitle,
            body: body,
            date: targetDate,
            userInfo: ["type": "daily_journal_review"]
        )
    }
    
    // MARK: - 3. System Test Notification Dispatcher
    
    /// Dispatches a sample notification to verify permissions, sound, and banner presentation.
    public func sendTestNotification() {
        dispatchNotificationNow(
            id: "test_\(Int(Date().timeIntervalSince1970))",
            category: .marketStructure,
            title: "[SYSTEM NOTIFICATION TEST]",
            subtitle: "Alert Delivery Operational",
            body: "Standard 27 notification dispatch verified. Alerts, sound, and deep linking are functioning normally.",
            userInfo: ["type": "test_notification"]
        )
    }
    
    // MARK: - Helper Methods
    
    private func scheduleDailyRoutine(
        id: String,
        hour: Int,
        minute: Int,
        title: String,
        subtitle: String,
        body: String,
        category: NotificationCategory,
        timeZone: TimeZone,
        userInfo: [String: String] = [:]
    ) {
        AppNotificationManager.shared.scheduleDailyNotification(
            id: id,
            title: title,
            subtitle: subtitle,
            body: body,
            categoryIdentifier: category.rawValue,
            hour: hour,
            minute: minute,
            timeZone: timeZone,
            userInfo: userInfo
        )
        recordScheduledNotification(
            id: id,
            categoryIdentifier: category.rawValue,
            title: title,
            subtitle: subtitle,
            body: body,
            userInfo: userInfo
        )
    }
    
    private func scheduleTrackedNotification(
        id: String,
        category: NotificationCategory,
        title: String,
        subtitle: String?,
        body: String,
        date: Date,
        userInfo: [String: String] = [:]
    ) {
        AppNotificationManager.shared.scheduleNotification(
            id: id,
            title: title,
            subtitle: subtitle,
            body: body,
            categoryIdentifier: category.rawValue,
            date: date,
            userInfo: userInfo
        )
        recordScheduledNotification(
            id: id,
            categoryIdentifier: category.rawValue,
            title: title,
            subtitle: subtitle,
            body: body,
            userInfo: userInfo
        )
    }
    
    private func dispatchNotificationNow(
        id: String,
        category: NotificationCategory,
        title: String,
        subtitle: String?,
        body: String,
        userInfo: [String: String]
    ) {
        AppNotificationManager.shared.dispatchNotification(
            id: id,
            title: title,
            subtitle: subtitle,
            body: body,
            categoryIdentifier: category.rawValue,
            userInfo: userInfo
        )
        
        let item = NotificationItem(
            id: id,
            category: category,
            title: title,
            subtitle: subtitle,
            body: body,
            timestamp: Date(),
            isRead: false,
            userInfo: userInfo
        )
        addNotificationToHistory(item)
    }
    
    // MARK: - In-App History & Feed Management
    
    /// Records a scheduled notification in the in-app feed (deduplicated by identifier).
    /// Called from coordinator scheduling helpers and from AppNotificationManager for all
    /// scheduled local notification paths so real alerts populate history/unread counts.
    public func recordScheduledNotification(
        id: String,
        categoryIdentifier: String?,
        title: String,
        subtitle: String? = nil,
        body: String,
        userInfo: [String: String] = [:]
    ) {
        guard !recentNotifications.contains(where: { $0.id == id }) else { return }
        let item = NotificationItem(
            id: id,
            category: Self.notificationCategory(from: categoryIdentifier),
            title: title,
            subtitle: subtitle,
            body: body,
            timestamp: Date(),
            isRead: false,
            userInfo: userInfo
        )
        upsertNotificationItem(item, preserveRead: true)
    }
    
    /// Records an actually delivered notification, ensuring it exists in history and is unread.
    public func recordDeliveredNotification(
        id: String,
        categoryIdentifier: String?,
        title: String,
        subtitle: String? = nil,
        body: String,
        userInfo: [String: String] = [:]
    ) {
        let item = NotificationItem(
            id: id,
            category: Self.notificationCategory(from: categoryIdentifier),
            title: title,
            subtitle: subtitle,
            body: body,
            timestamp: Date(),
            isRead: false,
            userInfo: userInfo
        )
        upsertNotificationItem(item, preserveRead: false)
    }
    
    /// Marks a delivered/interacted notification as read, creating its history entry if missing.
    public func markNotificationRead(
        id: String,
        categoryIdentifier: String? = nil,
        title: String = "",
        subtitle: String? = nil,
        body: String = "",
        userInfo: [String: String] = [:]
    ) {
        if recentNotifications.contains(where: { $0.id == id }) {
            markAsRead(id: id)
            return
        }
        guard !title.isEmpty || !body.isEmpty else { return }
        let item = NotificationItem(
            id: id,
            category: Self.notificationCategory(from: categoryIdentifier),
            title: title,
            subtitle: subtitle,
            body: body,
            timestamp: Date(),
            isRead: true,
            userInfo: userInfo
        )
        upsertNotificationItem(item, preserveRead: false)
    }
    
    public func markAsRead(id: String) {
        guard let idx = recentNotifications.firstIndex(where: { $0.id == id }) else { return }
        guard !recentNotifications[idx].isRead else { return }
        recentNotifications[idx].isRead = true
        unreadCount = recentNotifications.filter { !$0.isRead }.count
        saveHistory()
    }
    
    private static func notificationCategory(from identifier: String?) -> NotificationCategory {
        guard let id = identifier, !id.isEmpty else { return .marketStructure }
        if let exact = NotificationCategory(rawValue: id) {
            return exact
        }
        return .marketStructure
    }
    
    private func upsertNotificationItem(_ item: NotificationItem, preserveRead: Bool) {
        if let idx = recentNotifications.firstIndex(where: { $0.id == item.id }) {
            let existing = recentNotifications[idx]
            let resolvedRead = preserveRead ? existing.isRead : item.isRead
            let updated = NotificationItem(
                id: item.id,
                category: item.category,
                title: item.title,
                subtitle: item.subtitle,
                body: item.body,
                timestamp: item.timestamp,
                isRead: resolvedRead,
                userInfo: item.userInfo
            )
            recentNotifications.remove(at: idx)
            recentNotifications.insert(updated, at: 0)
        } else {
            recentNotifications.insert(item, at: 0)
        }
        if recentNotifications.count > 50 {
            recentNotifications = Array(recentNotifications.prefix(50))
        }
        unreadCount = recentNotifications.filter { !$0.isRead }.count
        saveHistory()
    }
    
    private func addNotificationToHistory(_ item: NotificationItem) {
        upsertNotificationItem(item, preserveRead: true)
    }
    
    public func markAllAsRead() {
        for idx in recentNotifications.indices {
            recentNotifications[idx].isRead = true
        }
        unreadCount = 0
        saveHistory()
    }
    
    public func clearAll() {
        recentNotifications.removeAll()
        unreadCount = 0
        saveHistory()
    }
    
    private func loadHistory() {
        guard let data = UserDefaults.standard.data(forKey: kNotificationHistoryKey),
              let list = try? JSONDecoder().decode([NotificationItem].self, from: data) else {
            return
        }
        self.recentNotifications = list
        self.unreadCount = list.filter { !$0.isRead }.count
    }
    
    private func saveHistory() {
        if let data = try? JSONEncoder().encode(recentNotifications) {
            UserDefaults.standard.set(data, forKey: kNotificationHistoryKey)
        }
    }
    
    // MARK: - Static Currency Mapping Helper
    
    public static func relatedCurrencies(for symbol: String) -> Set<String> {
        let sym = symbol.uppercased().replacingOccurrences(of: "[/_\\-\\.]", with: "", options: .regularExpression)
        var result = Set<String>()
        let major = ["USD", "EUR", "GBP", "JPY", "CAD", "AUD", "NZD", "CHF"]
        for c in major {
            if sym.contains(c) {
                result.insert(c)
            }
        }
        if sym.contains("XAU") || sym.contains("GOLD") || sym.contains("OIL") ||
           sym.contains("US30") || sym.contains("NAS100") || sym.contains("SPX") ||
           sym.contains("BTC") || sym.contains("ETH") || sym.contains("SOL") {
            result.insert("USD")
        }
        if sym.contains("GER") || sym.contains("DAX") || sym.contains("DE30") || sym.contains("DE40") {
            result.insert("EUR")
        }
        if sym.contains("UK100") || sym.contains("FTSE") {
            result.insert("GBP")
        }
        if result.isEmpty {
            result.insert("USD")
        }
        return result
    }
}
