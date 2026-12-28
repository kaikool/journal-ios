import Combine
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

/// Side panel for every page that is not on the bottom dock.
/// - Glass material rounded on its trailing edge, kept light so the rows read clearly
/// - Brand mark with a status line that matches the header pill, then the account scope the pages are
///   viewed in
/// - Three groups (Journal, Trading, Workspace); the five dock tabs are not repeated here
/// - Rows of at least 46pt with a plain symbol; the open page is marked by colour and weight
/// - Footer: one glass capsule with three symbols that show their state by changing shape
///   (sync turns while it runs, privacy is an open or closed lock, theme is a sun or a moon)
public struct NavigationDrawerView: View {
    @Environment(\.appGlass) private var appGlass
    @EnvironmentObject private var env: AppEnvironment
    @ObservedObject private var dataStore = TradeDataStore.shared
    @ObservedObject private var syncManager = SyncManager.shared
    @ObservedObject private var realtime = SupabaseRealtimeService.shared
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var localSyncing = false
    @State private var accountsLoaded = false
    @State private var scopeAccounts: [Account] = []
    @State private var scopedAccount: Account?
    @State private var syncStatus = (text: "", color: Color.clear)

    private let refreshTick = Timer.publish(every: 15, on: .main, in: .common).autoconnect()
    
    public init() {}
    
    private struct DrawerSection {
        let title: String
        let tabs: [AppTab]
    }

    /// The dock already carries Dashboard, Calendar, Journal, Trades and Analytics.
    private let sections: [DrawerSection] = [
        DrawerSection(title: "Journal", tabs: [.notebook, .progress]),
        DrawerSection(title: "Trading", tabs: [.propFirms, .playbooks, .missed, .importTrades]),
        DrawerSection(title: "Workspace", tabs: [.accounts, .settings])
    ]
    
    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            headerView
            
            accountCard
                .padding(.horizontal, 12)
                .padding(.bottom, 6)
            
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(sections, id: \.title) { section in
                        Text(section.title)
                            .font(AppTypography.cardHeaderUppercase)
                            .tracking(1.0)
                            .foregroundColor(AppColors.mutedText)
                            .padding(.horizontal, 10)
                            .padding(.top, 14)
                            .padding(.bottom, 4)
                        
                        ForEach(section.tabs) { tab in
                            navRow(for: tab)
                        }
                    }
                }
                .padding(.horizontal, 10)
                .padding(.bottom, 8)
            }
            
            footerBar
        }
        .onChange(of: env.isDrawerOpen, initial: true) { _, _ in
            refreshDrawer()
        }
        .onReceive(Publishers.Merge3(dataStore.objectWillChange, syncManager.objectWillChange, realtime.objectWillChange)
            .receive(on: DispatchQueue.main)) { _ in
            // Read after @Published writes and account cache invalidation complete.
            refreshDrawer()
        }
        .onReceive(refreshTick) { _ in
            if env.isDrawerOpen { syncStatus = syncLine }
        }
        .frame(width: 300)
        // The page shows through only faintly: the panel stays a light surface, with the glass tiles
        // and the footer capsule carrying the glass look.
        .background(.ultraThinMaterial)
        .background(AppColors.cardBackground.opacity(colorScheme == .dark ? 0.78 : 0.92).ignoresSafeArea())
        .clipShape(
            UnevenRoundedRectangle(
                topLeadingRadius: 0,
                bottomLeadingRadius: 0,
                bottomTrailingRadius: 28,
                topTrailingRadius: 28,
                style: .continuous
            )
        )
        .overlay(
            UnevenRoundedRectangle(
                topLeadingRadius: 0,
                bottomLeadingRadius: 0,
                bottomTrailingRadius: 28,
                topTrailingRadius: 28,
                style: .continuous
            )
            .stroke(AppColors.border.opacity(0.5), lineWidth: 0.8)
        )
    }
    
    // MARK: - Header: brand mark, status line, close
    
    /// The same connection the header pill reports, followed by the time remote data last arrived.
    private var syncLine: (text: String, color: Color) {
        if isSyncRunning {
            return ("Syncing…", AppColors.brand)
        }
        if let error = dataStore.lastSyncError, !error.lowercased().contains("cancel") {
            return ("Sync failed · tap Sync to retry", AppColors.loss)
        }
        let updated = relativeTime(since: latestOf(syncManager.lastSyncDate, dataStore.lastSyncDate, realtime.lastEventDate))
        switch realtime.state {
        case .connected:
            return (updated.map { "Live · Last sync: \($0)" } ?? "Live", AppColors.profit)
        case .connecting, .reconnecting:
            return ("Connecting…", AppColors.brand)
        case .disconnected:
            return (updated.map { "Last sync: \($0)" } ?? "Offline", AppColors.secondaryText)
        }
    }
    
    private func latestOf(_ dates: Date?...) -> Date? {
        dates.compactMap { $0 }.max()
    }
    
    private func relativeTime(since date: Date?) -> String? {
        guard let date else { return nil }
        let seconds = Int(Date().timeIntervalSince(date))
        if seconds < 60 { return "just now" }
        if seconds < 3600 { return "\(max(1, seconds / 60))m ago" }
        if seconds < 86400 { return "\(seconds / 3600)h ago" }
        let days = seconds / 86400
        return days == 1 ? "yesterday" : "\(days)d ago"
    }
    
    private var headerView: some View {
        let line = syncStatus
        
        return HStack(spacing: 10) {
            LogoMarkView(size: 30)
            
            VStack(alignment: .leading, spacing: 2) {
                Text("Trade Journal")
                    .font(AppTypography.pageHeroTitle)
                    .foregroundColor(AppColors.primaryText)
                
                HStack(spacing: 5) {
                    Circle()
                        .fill(line.color)
                        .frame(width: 6, height: 6)
                    Text(line.text)
                        .font(AppTypography.captionMicro)
                        .foregroundColor(AppColors.secondaryText)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                }
            }
            
            Spacer()
            
            Button {
                triggerHaptic()
                withAnimation(AppAnimations.springStandard) {
                    env.isDrawerOpen = false
                }
            } label: {
                Image(systemName: "xmark")
                    .font(AppTypography.actionButtonCompact)
            }
            .buttonStyle(.glass(appGlass))
            .tint(AppColors.secondaryText)
            .accessibilityLabel("Close navigation drawer")
        }
        .padding(.horizontal, 16)
        #if canImport(UIKit)
        .padding(.top, max(AppSafeArea.topInset + 4, 48))
        #else
        .padding(.top, 48)
        #endif
        .padding(.bottom, 12)
    }
    
    // MARK: - Account Scope
    
    private func refreshDrawer() {
        let visible = dataStore.visibleAccounts
        let accounts = visible.isEmpty ? dataStore.accounts : visible
        accountsLoaded = dataStore.isLoaded
        scopeAccounts = accounts
        let id = dataStore.selectedAccountId
        if !id.isEmpty, id != "all", id != "default-acc",
           let match = dataStore.accounts.first(where: { $0.id.isEquivalentAccountId(to: id) }) {
            scopedAccount = match
        } else {
            scopedAccount = accounts.count == 1 ? accounts.first : nil
        }
        syncStatus = syncLine
    }

    private func shortName(_ raw: String) -> String {
        var clean = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let replacements: [(String, String)] = [
            ("The 5%ers", "5%ers"),
            ("the5ers_", "5%ers "),
            ("The5ers", "5%ers"),
            ("High Stakes", "HighStakes"),
            ("Hyper Growth", "Growth"),
            ("Challenge", ""),
            ("Evaluation", ""),
            ("Account", ""),
            ("MetaTrader 5", "MT5"),
            ("MetaTrader 4", "MT4"),
            ("MetaTrader", "MT")
        ]
        for (pattern, replacement) in replacements {
            clean = clean.replacingOccurrences(of: pattern, with: replacement, options: .caseInsensitive)
        }
        clean = clean.replacingOccurrences(of: " - ", with: " ")
            .replacingOccurrences(of: "  ", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if clean.isEmpty { clean = raw }
        return clean.count > 24 ? String(clean.prefix(23)) + "…" : clean
    }
    
    private var scopeTitle: String {
        if !accountsLoaded && scopeAccounts.isEmpty { return "Loading accounts…" }
        return scopedAccount.map { shortName($0.name) } ?? "All Accounts"
    }
    
    /// One account shows its balance; the combined scope shows how many accounts it covers, because
    /// the accounts may be in different currencies.
    private var scopeDetail: String {
        if let account = scopedAccount {
            let currency = account.currency.isEmpty ? "USD" : account.currency
            return Formatters.formatCurrency(account.initialBalance, currency: currency, isPrivate: env.isPrivacyModeEnabled)
        }
        if !accountsLoaded && scopeAccounts.isEmpty { return "" }
        let count = scopeAccounts.count
        return count == 1 ? "1 account" : "\(count) accounts"
    }
    
    private func selectScope(_ id: String) {
        triggerHaptic()
        dataStore.selectAccount(id: id)
    }
    
    private var accountCard: some View {
        Menu {
            if scopeAccounts.count > 1 {
                Section {
                    Button {
                        selectScope("all")
                    } label: {
                        HStack {
                            Text("All Accounts")
                            if scopedAccount == nil {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                }
            }
            
            Section("Switch Account") {
                ForEach(scopeAccounts) { acc in
                    Button {
                        selectScope(acc.id)
                    } label: {
                        HStack {
                            Text(shortName(acc.name))
                            if scopedAccount?.id == acc.id {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                }
            }
            
            Section {
                Button {
                    triggerHaptic()
                    env.selectedTab = .accounts
                    withAnimation(AppAnimations.springStandard) {
                        env.isDrawerOpen = false
                    }
                } label: {
                    Label("Manage Accounts...", systemImage: "creditcard")
                }
            }
        } label: {
            HStack(spacing: 10) {
                Image(systemName: scopedAccount == nil ? "square.stack.3d.up" : "creditcard")
                    .font(AppTypography.iconSmall)
                    .foregroundColor(AppColors.secondaryText)
                
                Text(scopeTitle)
                    .font(AppTypography.rowTitle)
                    .foregroundColor(AppColors.primaryText)
                    .lineLimit(1)
                
                Spacer(minLength: 6)
                
                Text(scopeDetail)
                    .font(AppTypography.rowTitle)
                    .foregroundColor(AppColors.secondaryText)
                    .lineLimit(1)
                
                Image(systemName: "chevron.up.chevron.down")
                    .font(AppTypography.captionMicro)
                    .foregroundColor(AppColors.secondaryText)
            }
            .padding(.horizontal, 12)
            .frame(minHeight: 46)
            .contentShape(Rectangle())
        }
        .buttonStyle(ApplePressableButtonStyle())
        // The account row is a glass tile, like the footer capsule below it.
        .glassEffect(appGlass, in: .rect(cornerRadius: 14))
        .accessibilityLabel("Viewing \(scopeTitle), \(scopeDetail)")
        .accessibilityHint("Opens the account switcher")
    }
    
    // MARK: - Navigation Row
    
    private func navRow(for tab: AppTab) -> some View {
        let isActive = env.selectedTab == tab
        
        return Button {
            triggerHaptic()
            // The route changes at once; the panel slides away over it.
            env.selectedTab = tab
            withAnimation(AppAnimations.springStandard) {
                env.isDrawerOpen = false
            }
        } label: {
            HStack(spacing: 14) {
                // A plain symbol, as in the system sidebars: the open page is marked by colour and weight.
                Image(systemName: tab.iconName)
                    .font(AppTypography.iconMedium)
                    .fontWeight(isActive ? .semibold : .medium)
                    .foregroundColor(isActive ? AppColors.brand : AppColors.secondaryText)
                    .frame(width: 24, height: 24)
                
                Text(tab.rawValue)
                    .font(isActive ? AppTypography.rowPrimary : AppTypography.rowTitle)
                    .foregroundColor(isActive ? AppColors.primaryText : AppColors.secondaryText)
                    .lineLimit(1)
                
                Spacer(minLength: 4)
                
                if isActive {
                    Image(systemName: "chevron.right")
                        .font(AppTypography.captionMicro)
                        .foregroundColor(AppColors.brand)
                        .accessibilityHidden(true)
                }
            }
            .padding(.horizontal, 10)
            .frame(minHeight: 46)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(isActive ? AppColors.brand.opacity(0.10) : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(ApplePressableButtonStyle())
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isActive ? [.isButton, .isSelected] : .isButton)
    }
    
    // MARK: - Footer: Sync, Privacy, Theme
    
    private var isSyncRunning: Bool {
        localSyncing || dataStore.isSyncing || syncManager.isSyncing
    }
    
    private func syncNow() {
        guard !isSyncRunning else { return }
        localSyncing = true
        syncStatus = syncLine
        Task {
            await dataStore.performGlobalSync()
            localSyncing = false
            refreshDrawer()
        }
    }

    private var effectiveScheme: ColorScheme { env.colorScheme ?? colorScheme }

    /// The symbol shows the appearance in use, not the preference: a sun in light mode, a moon in
    /// dark mode, whichever way the mode was chosen.
    private var themeIcon: String {
        effectiveScheme == .dark ? "moon.fill" : "sun.max.fill"
    }
    
    /// One glass capsule centred at the bottom. Each symbol shows its state by its shape: sync turns
    /// while it runs, privacy is an open lock when amounts are shown and a closed one when they are
    /// hidden, theme is a sun or a moon. An active symbol takes the brand colour.
    private var footerBar: some View {
        HStack(spacing: 2) {
            footerSymbolButton(
                symbol: "arrow.triangle.2.circlepath",
                isOn: isSyncRunning,
                spins: isSyncRunning,
                label: "Sync now",
                value: syncManager.formattedLastSyncTime
            ) {
                syncNow()
            }
            
            footerSymbolButton(
                symbol: env.isPrivacyModeEnabled ? "lock.fill" : "lock.open",
                isOn: env.isPrivacyModeEnabled,
                spins: false,
                label: env.isPrivacyModeEnabled ? "Privacy mode on" : "Privacy mode off",
                value: nil
            ) {
                env.togglePrivacyMode()
            }
            
            footerSymbolButton(
                symbol: themeIcon,
                isOn: env.appTheme != .system,
                spins: false,
                label: "Theme: \(env.appTheme.rawValue), \(effectiveScheme == .dark ? "dark" : "light")",
                value: nil
            ) {
                // A quick switch between light and dark only; the system option lives in Settings.
                env.setAppTheme(effectiveScheme == .dark ? .light : .dark)
            }
        }
        .padding(.horizontal, 6)
        .glassEffect(appGlass, in: .capsule)
        .frame(maxWidth: .infinity)
        .padding(.top, 10)
        .padding(.bottom, max(AppSafeArea.bottomInset, 10))
    }
    
    private func footerSymbolButton(
        symbol: String,
        isOn: Bool,
        spins: Bool,
        label: String,
        value: String?,
        action: @escaping () -> Void
    ) -> some View {
        Button {
            triggerHaptic()
            action()
        } label: {
            Image(systemName: symbol)
                .font(AppTypography.iconMedium)
                .fontWeight(isOn ? .semibold : .regular)
                .contentTransition(.symbolEffect(.replace))
                .symbolEffect(.rotate, isActive: spins && !reduceMotion)
                .animation(reduceMotion ? nil : AppAnimations.springQuick, value: symbol)
                .foregroundColor(isOn ? AppColors.brand : AppColors.secondaryText)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(FooterPressStyle(reduceMotion: reduceMotion))
        .disabled(spins)
        .accessibilityLabel(label)
        .accessibilityValue(value ?? (isOn ? "On" : "Off"))
    }
    
    private struct FooterPressStyle: ButtonStyle {
        let reduceMotion: Bool

        func makeBody(configuration: Configuration) -> some View {
            configuration.label
                .background(Circle().fill(AppColors.brand.opacity(configuration.isPressed ? 0.18 : 0)))
                .scaleEffect(configuration.isPressed && !reduceMotion ? 0.84 : 1)
                .animation(reduceMotion ? nil : AppAnimations.springQuick, value: configuration.isPressed)
        }
    }

    private func triggerHaptic() {
        NativeHaptics.lightImpact()
    }
}
