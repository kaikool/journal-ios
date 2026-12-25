import SwiftUI

@main
public struct TradeJournalApp: App {
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var env = AppEnvironment.shared
    @StateObject private var dataStore = TradeDataStore.shared
    
    public init() {
        AppNotificationManager.shared.configure()
        Task { @MainActor in
            let purgeKey = "notifications_purged_legacy_v1"
            if !UserDefaults.standard.bool(forKey: purgeKey) {
                AppNotificationManager.shared.removeAllNotifications()
                UserDefaults.standard.set(true, forKey: purgeKey)
            }
            AppNotificationCoordinator.shared.schedulePreSessionRoutines(timeZone: AppEnvironment.shared.currentTimeZone)
        }
    }
    
    public var body: some Scene {
        WindowGroup {
            ZStack {
                RootTabView()
                    .environmentObject(env)
                    .environmentObject(dataStore)
                    .preferredColorScheme(env.colorScheme)
                
                if !dataStore.isLoaded {
                    SplashScreenView()
                        .transition(.opacity)
                        .zIndex(999)
                }
            }
            .animation(.easeInOut(duration: 0.22), value: dataStore.isLoaded)
            .task {
                await dataStore.ensureHydrated()
                await AppNotificationManager.shared.refreshAuthorizationStatus()
                if !AppNotificationManager.shared.isAuthorized {
                    _ = await AppNotificationManager.shared.requestAuthorization()
                }
                let supabase = SupabaseService.shared
                if supabase.isConfigured && supabase.hasAuthenticatedSession {
                    SupabaseRealtimeService.shared.connect()
                } else {
                    SupabaseRealtimeService.shared.disconnect()
                }
            }
            .onChange(of: scenePhase) { _, newPhase in
                if newPhase == .active {
                    let supabase = SupabaseService.shared
                    if supabase.isConfigured && supabase.hasAuthenticatedSession {
                        SupabaseRealtimeService.shared.connect()
                    } else {
                        SupabaseRealtimeService.shared.disconnect()
                    }
                    Task { @MainActor in
                        AppNotificationCoordinator.shared.schedulePreSessionRoutines(timeZone: env.currentTimeZone)
                        AppNotificationCoordinator.shared.scheduleDailyJournalReview(trades: dataStore.trades, timeZone: env.currentTimeZone)
                    }
                } else if newPhase == .background {
                    SupabaseRealtimeService.shared.disconnect()
                    // Safe non-blocking background save protected by iOS UIBackgroundTask
                    dataStore.performSaveToDiskAsync(isBackgroundTrigger: true)
                }
            }
        }
    }
}
