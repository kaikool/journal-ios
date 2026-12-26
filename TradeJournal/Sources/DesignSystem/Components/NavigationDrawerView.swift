import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

/// Side panel for every page that is not on the bottom dock.
/// - Glass material rounded on its trailing edge, kept light so the rows read clearly
/// - Brand mark with the last sync time, then the account scope the pages are viewed in
/// - Three groups (Journal, Trading, Workspace); the five dock tabs are not repeated here
/// - Rows of at least 46pt with a plain symbol; the open page is marked by colour and weight
/// - Footer: one glass capsule with sync, privacy and theme; an active control opens up to show its state
public struct NavigationDrawerView: View {
    @EnvironmentObject private var env: AppEnvironment
    @ObservedObject private var dataStore = TradeDataStore.shared
    @ObservedObject private var syncManager = SyncManager.shared
    @Environment(\.colorScheme) private var colorScheme
    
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
    
    // MARK: - Header: brand mark, sync status, close
    
    /// The line under the name reports the data, not the realtime socket: a sync in progress, a sync
    /// that failed, or the time of the last finished one.
    private var syncLine: (text: String, color: Color) {
        if dataStore.isSyncing || syncManager.isSyncing {
            return ("Syncing…", AppColors.brand)
        }
        if let error = dataStore.lastSyncError, !error.lowercased().contains("cancel") {
            return ("Sync failed · tap Sync to retry", AppColors.loss)
        }
        if dataStore.lastSyncDate != nil || syncManager.lastSyncDate != nil {
            return (syncManager.formattedLastSyncTime, AppColors.profit)
        }
        if let summary = dataStore.lastSyncSummary, summary.lowercased().contains("no connections") {
            return ("Sync not set up · open Settings", AppColors.secondaryText)
        }
        return ("Not synced yet", AppColors.secondaryText)
    }
    
    private var headerView: some View {
        let line = syncLine
        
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
                    .foregroundColor(AppColors.secondaryText)
                    .frame(width: 32, height: 32)
                    .background(Circle().fill(AppColors.secondaryBackground.opacity(0.85)))
                    .overlay(Circle().stroke(AppColors.border.opacity(0.55), lineWidth: 0.6))
                    .padding(6)
                    .contentShape(Rectangle())
            }
            .buttonStyle(ApplePressableButtonStyle())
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
    
    /// The pages are viewed either in one account or in all of them. "all", the default id and an id
    /// that matches no visible account all mean every visible account, as in the trade list.
    private var onlyVisibleAccount: Account? {
        dataStore.visibleAccounts.count == 1 ? dataStore.visibleAccounts.first : nil
    }

    private var scopedAccount: Account? {
        let id = dataStore.selectedAccountId
        guard !id.isEmpty, id != "all", id != "default-acc" else {
            return onlyVisibleAccount
        }
        // A hidden or archived account can still be the scope, so all accounts are searched.
        if let match = dataStore.accounts.first(where: { $0.id.isEquivalentAccountId(to: id) }) {
            return match
        }
        return onlyVisibleAccount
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
    
    /// One account shows its balance; the combined scope shows how many accounts it covers, because
    /// the accounts may be in different currencies.
    private var scopeDetail: String {
        if let account = scopedAccount {
            let currency = account.currency.isEmpty ? "USD" : account.currency
            return Formatters.formatCurrency(account.initialBalance, currency: currency, isPrivate: env.isPrivacyModeEnabled)
        }
        let count = dataStore.visibleAccounts.count
        return count == 1 ? "1 account" : "\(count) accounts"
    }
    
    private func selectScope(_ id: String) {
        triggerHaptic()
        dataStore.selectAccount(id: id)
    }
    
    private var accountCard: some View {
        Menu {
            if dataStore.visibleAccounts.count > 1 {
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
                ForEach(dataStore.visibleAccounts) { acc in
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
                
                Text(scopedAccount.map { shortName($0.name) } ?? "All Accounts")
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
        .glassEffect(.regular, in: .rect(cornerRadius: 14))
        .accessibilityLabel("Viewing \(scopedAccount.map { shortName($0.name) } ?? "All Accounts"), \(scopeDetail)")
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
        dataStore.isSyncing || syncManager.isSyncing
    }
    
    private var themeTitle: String {
        switch env.appTheme {
        case .system: return ""
        case .dark: return "Dark"
        case .light: return "Light"
        }
    }
    
    /// One glass capsule centred at the bottom. An active control opens up to show its state as a word
    /// next to the filled symbol ("Hidden", "Dark", "Syncing"), so the change is visible without a
    /// background behind the symbol.
    private var footerBar: some View {
        HStack(spacing: 2) {
            footerControl(
                symbol: "arrow.triangle.2.circlepath",
                title: "Syncing",
                isOn: isSyncRunning,
                spins: isSyncRunning,
                label: "Sync now",
                value: syncManager.formattedLastSyncTime
            ) {
                Task {
                    await dataStore.performGlobalSync()
                }
            }
            
            footerControl(
                symbol: env.isPrivacyModeEnabled ? "lock.fill" : "lock.open",
                title: "Hidden",
                isOn: env.isPrivacyModeEnabled,
                spins: false,
                label: env.isPrivacyModeEnabled ? "Privacy mode on" : "Privacy mode off",
                value: nil
            ) {
                env.togglePrivacyMode()
            }
            
            footerControl(
                symbol: themeIcon,
                title: themeTitle,
                isOn: env.appTheme != .system,
                spins: false,
                label: "Theme: \(env.appTheme.rawValue)",
                value: nil
            ) {
                env.toggleTheme()
            }
        }
        .padding(.horizontal, 6)
        .glassEffect(.regular, in: .capsule)
        .frame(maxWidth: .infinity)
        .padding(.top, 10)
        .padding(.bottom, max(AppSafeArea.bottomInset, 10))
    }
    
    private func footerControl(
        symbol: String,
        title: String,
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
            HStack(spacing: 6) {
                Image(systemName: symbol)
                    .font(AppTypography.iconMedium)
                    .fontWeight(isOn ? .semibold : .regular)
                    .symbolEffect(.bounce, value: isOn)
                    .foregroundColor(isOn ? AppColors.brand : AppColors.secondaryText)
                    .rotationEffect(spins ? .degrees(360) : .zero)
                    .animation(spins ? Animation.linear(duration: 1).repeatForever(autoreverses: false) : .default, value: spins)
                    .padding(spins ? 0 : 1)
                
                if isOn && !title.isEmpty {
                    Text(title)
                        .font(AppTypography.captionMicro.weight(.semibold))
                        .foregroundColor(AppColors.brand)
                        .fixedSize()
                        .transition(.scale(scale: 0.8).combined(with: .opacity))
                }
            }
            .foregroundColor(isOn ? AppColors.brand : AppColors.secondaryText)
            .padding(.horizontal, isOn && !title.isEmpty ? 12 : 0)
            .frame(minWidth: 44, minHeight: 40)
            // Same selected look as the dock: a tinted capsule opens up around the symbol and its state.
            .background {
                if isOn && !title.isEmpty {
                    Capsule()
                        .fill(AppColors.brand.opacity(colorScheme == .dark ? 0.32 : 0.18))
                }
            }
            .contentShape(Rectangle())
            .animation(AppAnimations.springStandard, value: isOn)
        }
        .buttonStyle(ApplePressableButtonStyle())
        .disabled(spins)
        .accessibilityLabel(label)
        .accessibilityValue(value ?? (isOn ? "On" : "Off"))
    }
    
    private var themeIcon: String {
        switch env.appTheme {
        case .system: return "circle.lefthalf.filled"
        case .dark: return "moon.fill"
        case .light: return "sun.max.fill"
        }
    }
    
    private func triggerHaptic() {
        NativeHaptics.lightImpact()
    }
}
