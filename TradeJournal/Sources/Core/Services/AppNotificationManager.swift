import Foundation
import Combine
#if canImport(UserNotifications)
import UserNotifications
#endif

/// Unified Push & Local Notification Management Service (Standard 25)
/// Serves as the Single Source of Truth for all system notification dispatches,
/// permission request lifecycles, and foreground presentation behaviors.
public final class AppNotificationManager: NSObject, ObservableObject, @unchecked Sendable {
    public static let shared = AppNotificationManager()
    
    @Published public private(set) var isAuthorized: Bool = false
    #if canImport(UserNotifications)
    @Published public private(set) var authorizationStatus: UNAuthorizationStatus = .notDetermined
    #endif
    
    private override init() {
        super.init()
    }
    
    /// Initializes and configures notification categories and delegates on application launch
    public func configure() {
        #if canImport(UserNotifications)
        UNUserNotificationCenter.current().delegate = self
        registerNotificationCategories()
        Task {
            await refreshAuthorizationStatus()
        }
        #endif
    }
    
    // MARK: - Permission Lifecycle
    
    /// Requests notification permissions for alerts, sounds, and badges asynchronously
    @discardableResult
    public func requestAuthorization() async -> Bool {
        #if canImport(UserNotifications)
        do {
            let center = UNUserNotificationCenter.current()
            let granted = try await center.requestAuthorization(options: [.alert, .sound, .badge])
            await MainActor.run {
                self.isAuthorized = granted
                self.authorizationStatus = granted ? .authorized : .denied
            }
            return granted
        } catch {
            await MainActor.run {
                self.isAuthorized = false
                self.authorizationStatus = .denied
            }
            return false
        }
        #else
        return false
        #endif
    }
    
    /// Queries the current authorization status without prompting the user
    public func refreshAuthorizationStatus() async {
        #if canImport(UserNotifications)
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        await MainActor.run {
            self.authorizationStatus = settings.authorizationStatus
            self.isAuthorized = (settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional)
        }
        #endif
    }
    
    // MARK: - Dispatching & Scheduling
    
    /// Schedules a repeating daily local notification at a specific hour/minute in the given time zone.
    public func scheduleDailyNotification(
        id: String,
        title: String,
        subtitle: String? = nil,
        body: String,
        categoryIdentifier: String? = nil,
        badge: NSNumber? = nil,
        hour: Int,
        minute: Int,
        timeZone: TimeZone,
        userInfo: [AnyHashable: Any] = [:]
    ) {
        #if canImport(UserNotifications)
        let content = UNMutableNotificationContent()
        content.title = title
        if let sub = subtitle, !sub.isEmpty {
            content.subtitle = sub
        }
        content.body = body
        content.sound = .default
        if let b = badge {
            content.badge = b
        }
        content.userInfo = userInfo
        if let cat = categoryIdentifier {
            content.categoryIdentifier = cat
        }
        
        var comps = DateComponents()
        comps.timeZone = timeZone
        comps.hour = hour
        comps.minute = minute
        comps.second = 0
        
        let trigger = UNCalendarNotificationTrigger(dateMatching: comps, repeats: true)
        let request = UNNotificationRequest(
            identifier: id,
            content: content,
            trigger: trigger
        )
        
        UNUserNotificationCenter.current().add(request) { error in
            if let err = error {
                AppLogger.warning("Failed to schedule daily notification (\(id)): \(err.localizedDescription)")
            }
        }
        recordScheduledHistory(
            id: id,
            title: title,
            subtitle: subtitle,
            body: body,
            categoryIdentifier: categoryIdentifier,
            userInfo: userInfo
        )
        #endif
    }
    
    /// Schedules a local notification to fire at a specific Date in the future
    public func scheduleNotification(
        id: String = UUID().uuidString,
        title: String,
        subtitle: String? = nil,
        body: String,
        categoryIdentifier: String? = nil,
        badge: NSNumber? = nil,
        date: Date,
        userInfo: [AnyHashable: Any] = [:]
    ) {
        #if canImport(UserNotifications)
        let interval = date.timeIntervalSinceNow
        guard interval > 0 else { return }
        
        let content = UNMutableNotificationContent()
        content.title = title
        if let sub = subtitle, !sub.isEmpty {
            content.subtitle = sub
        }
        content.body = body
        content.sound = .default
        if let b = badge {
            content.badge = b
        }
        content.userInfo = userInfo
        if let cat = categoryIdentifier {
            content.categoryIdentifier = cat
        }
        
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: interval, repeats: false)
        let request = UNNotificationRequest(
            identifier: id,
            content: content,
            trigger: trigger
        )
        
        UNUserNotificationCenter.current().add(request) { error in
            if let err = error {
                AppLogger.warning("Failed to schedule notification (\(id)): \(err.localizedDescription)")
            }
        }
        recordScheduledHistory(
            id: id,
            title: title,
            subtitle: subtitle,
            body: body,
            categoryIdentifier: categoryIdentifier,
            userInfo: userInfo
        )
        #endif
    }
    
    /// Dispatches a structured local notification with sound, badge, and optional payload
    public func dispatchNotification(
        id: String = UUID().uuidString,
        title: String,
        subtitle: String? = nil,
        body: String,
        categoryIdentifier: String? = nil,
        badge: NSNumber? = nil,
        userInfo: [AnyHashable: Any] = [:],
        timeInterval: TimeInterval? = nil
    ) {
        #if canImport(UserNotifications)
        let content = UNMutableNotificationContent()
        content.title = title
        if let sub = subtitle, !sub.isEmpty {
            content.subtitle = sub
        }
        content.body = body
        content.sound = .default
        if let b = badge {
            content.badge = b
        }
        content.userInfo = userInfo
        if let cat = categoryIdentifier {
            content.categoryIdentifier = cat
        }
        
        let trigger: UNNotificationTrigger? = {
            if let interval = timeInterval, interval > 0 {
                return UNTimeIntervalNotificationTrigger(timeInterval: interval, repeats: false)
            }
            return nil
        }()
        
        let request = UNNotificationRequest(
            identifier: id,
            content: content,
            trigger: trigger
        )
        
        UNUserNotificationCenter.current().add(request) { error in
            if let err = error {
                AppLogger.warning("Failed to schedule notification (\(id)): \(err.localizedDescription)")
            }
        }
        recordScheduledHistory(
            id: id,
            title: title,
            subtitle: subtitle,
            body: body,
            categoryIdentifier: categoryIdentifier,
            userInfo: userInfo
        )
        #endif
    }
    
    // MARK: - Coordinator History Hooks
    
    fileprivate static func flattenUserInfo(_ raw: [AnyHashable: Any]) -> [String: String] {
        var result: [String: String] = [:]
        for (key, value) in raw {
            let keyString = String(describing: key)
            if let stringValue = value as? String {
                result[keyString] = stringValue
            } else if let numberValue = value as? NSNumber {
                result[keyString] = numberValue.stringValue
            } else {
                result[keyString] = String(describing: value)
            }
        }
        return result
    }
    
    private func recordScheduledHistory(
        id: String,
        title: String,
        subtitle: String?,
        body: String,
        categoryIdentifier: String?,
        userInfo: [AnyHashable: Any]
    ) {
        let flatUserInfo = Self.flattenUserInfo(userInfo)
        let categoryId = categoryIdentifier
        Task { @MainActor in
            AppNotificationCoordinator.shared.recordScheduledNotification(
                id: id,
                categoryIdentifier: categoryId,
                title: title,
                subtitle: subtitle,
                body: body,
                userInfo: flatUserInfo
            )
        }
    }
    
    private func recordDeliveredHistory(
        id: String,
        title: String,
        subtitle: String?,
        body: String,
        categoryIdentifier: String?,
        userInfo: [AnyHashable: Any]
    ) {
        let flatUserInfo = Self.flattenUserInfo(userInfo)
        let categoryId = categoryIdentifier
        Task { @MainActor in
            AppNotificationCoordinator.shared.recordDeliveredNotification(
                id: id,
                categoryIdentifier: categoryId,
                title: title,
                subtitle: subtitle,
                body: body,
                userInfo: flatUserInfo
            )
        }
    }
    
    // MARK: - Maintenance & Badge Controls
    
    public func clearBadgeCount() {
        #if canImport(UserNotifications)
        if #available(iOS 16.0, *) {
            UNUserNotificationCenter.current().setBadgeCount(0) { _ in }
        }
        #endif
    }
    
    public func removeNotification(identifier: String) {
        #if canImport(UserNotifications)
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: [identifier])
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [identifier])
        #endif
    }
    
    public func removeNotifications(withPrefix prefix: String) {
        #if canImport(UserNotifications)
        let center = UNUserNotificationCenter.current()
        center.getPendingNotificationRequests { requests in
            let matching = requests.map(\.identifier).filter { $0.hasPrefix(prefix) }
            if !matching.isEmpty {
                center.removePendingNotificationRequests(withIdentifiers: matching)
            }
        }
        #endif
    }
    
    public func removeAllNotifications() {
        #if canImport(UserNotifications)
        UNUserNotificationCenter.current().removeAllPendingNotificationRequests()
        UNUserNotificationCenter.current().removeAllDeliveredNotifications()
        #endif
    }
    
    // MARK: - Categories
    
    private func registerNotificationCategories() {
        #if canImport(UserNotifications)
        let categories = [
            "ECONOMIC_NEWS",
            "PRE_SESSION_ROUTINE",
            "DAILY_JOURNAL_REVIEW",
            "MARKET_STRUCTURE",
            "MARKET_ALERT",
            "TRADE_ALERT"
        ].map { id in
            UNNotificationCategory(
                identifier: id,
                actions: [],
                intentIdentifiers: [],
                options: [.customDismissAction]
            )
        }
        
        UNUserNotificationCenter.current().setNotificationCategories(Set(categories))
        #endif
    }
}

// MARK: - UNUserNotificationCenterDelegate
#if canImport(UserNotifications)
extension AppNotificationManager: UNUserNotificationCenterDelegate {
    /// Allows foreground banner display when application is actively open
    public func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        let request = notification.request
        let content = request.content
        recordDeliveredHistory(
            id: request.identifier,
            title: content.title,
            subtitle: content.subtitle,
            body: content.body,
            categoryIdentifier: content.categoryIdentifier.isEmpty ? nil : content.categoryIdentifier,
            userInfo: content.userInfo
        )
        completionHandler([.banner, .sound, .badge, .list])
    }
    
    /// Handles user interaction when tapping a banner or notification action with centralized Deep Linking
    public func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let request = response.notification.request
        let content = request.content
        let category = content.categoryIdentifier
        let notificationId = request.identifier
        let title = content.title
        let subtitle = content.subtitle
        let body = content.body
        let flattenedUserInfo = Self.flattenUserInfo(content.userInfo)
        let routineType = content.userInfo["type"] as? String
        Task { @MainActor in
            AppNotificationCoordinator.shared.markNotificationRead(
                id: notificationId,
                categoryIdentifier: category.isEmpty ? nil : category,
                title: title,
                subtitle: subtitle,
                body: body,
                userInfo: flattenedUserInfo
            )
            switch category {
            case "ECONOMIC_NEWS":
                AppEnvironment.shared.selectedTab = .calendar
            case "DAILY_JOURNAL_REVIEW":
                AppEnvironment.shared.selectedTab = .journal
                AppEnvironment.shared.requestOpenTodayJournal = true
            case "PRE_SESSION_ROUTINE":
                if routineType == "morning_routine" {
                    AppEnvironment.shared.selectedTab = .progress
                } else {
                    AppEnvironment.shared.selectedTab = .calendar
                }
            case "MARKET_STRUCTURE", "MARKET_ALERT":
                AppEnvironment.shared.selectedTab = .trades
            default:
                break
            }
        }
        completionHandler()
    }
}
#endif
