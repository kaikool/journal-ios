import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

/// Side panel for every page that is not on the bottom dock.
/// - Glass panel in the same material as the dock, rounded on its trailing edge
/// - Brand mark with the live status and the last sync time, then the account switcher
/// - Three groups (Journal, Trading, Workspace); the five dock tabs are not repeated here
/// - Rows of at least 46pt with the symbol in a tinted tile
/// - Footer: Sync now, privacy mode and theme as three compact controls
public struct NavigationDrawerView: View {
    @EnvironmentObject private var env: AppEnvironment
    @ObservedObject private var dataStore = TradeDataStore.shared
    @ObservedObject private var syncManager = SyncManager.shared
    @ObservedObject private var realtime = SupabaseRealtimeService.shared
    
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
    
    private var shortAccountDisplayName: String {
        let raw = currentAccountDisplayName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty, raw != "Trading Account" else { return "Account" }
        
        var clean = raw
        let repls: [(String, String)] = [
            ("The 5%ers", "5%ers"),
            ("the5ers_", "5%ers "),
            ("account the5ers_", "5%ers "),
            ("The5ers", "5%ers"),
            ("High Stakes", "HighStakes"),
            ("HighStakes", "HighStakes"),
            ("Bootcamp", "Bootcamp"),
            ("Hyper Growth", "Growth"),
            ("Challenge", ""),
            ("Evaluation", ""),
            ("Account", ""),
            ("MetaTrader 5", "MT5"),
            ("MetaTrader 4", "MT4"),
            ("MetaTrader", "MT"),
            ("cTrader", "cTrader")
        ]
        
        for (pattern, repl) in repls {
            clean = clean.replacingOccurrences(of: pattern, with: repl, options: .caseInsensitive)
        }
        
        clean = clean.replacingOccurrences(of: " - ", with: " ")
        clean = clean.replacingOccurrences(of: "  ", with: " ")
        clean = clean.trimmingCharacters(in: .whitespacesAndNewlines)
        
        if clean.count > 18 {
            let tokens = clean.components(separatedBy: " ").filter { !$0.isEmpty }
            if tokens.count >= 2, let t0 = tokens.first, let t1 = tokens.dropFirst().first {
                let candidate = "\(t0) \(t1)"
                if candidate.count <= 18 {
                    return candidate
                }
            }
            return String(clean.prefix(16)) + "…"
        }
        return clean.isEmpty ? "Account" : clean
    }
    
    private var currentAccountDisplayName: String {
        if let acc = dataStore.selectedAccount {
            return acc.name
        }
        if let first = dataStore.visibleAccounts.first {
            return first.name
        }
        return "Trading Account"
    }
    
    private var currentAccountBalanceFormatted: String {
        guard let acc = dataStore.selectedAccount ?? dataStore.visibleAccounts.first else {
            return Formatters.formatCurrency(0, currency: AppEnvironment.shared.currentCurrency)
        }
        let curr = acc.currency.isEmpty ? "USD" : acc.currency
        return Formatters.formatCurrency(acc.initialBalance, currency: curr, isPrivate: env.isPrivacyModeEnabled)
    }
    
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
        .background(.ultraThinMaterial)
        .background(AppColors.cardBackground.opacity(0.72).ignoresSafeArea())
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
    
    // MARK: - Header: brand mark, live status, close
    
    private var realtimeLabel: String {
        switch realtime.state {
        case .connected: return "Live"
        case .connecting, .reconnecting: return "Linking"
        case .disconnected: return "Offline"
        }
    }
    
    private var realtimeColor: Color {
        switch realtime.state {
        case .connected: return AppColors.profit
        case .connecting, .reconnecting: return AppColors.brand
        case .disconnected: return AppColors.secondaryText
        }
    }
    
    private var headerView: some View {
        HStack(spacing: 10) {
            LogoMarkView(size: 30)
            
            VStack(alignment: .leading, spacing: 2) {
                Text("Trade Journal")
                    .font(AppTypography.pageHeroTitle)
                    .foregroundColor(AppColors.primaryText)
                
                HStack(spacing: 5) {
                    Circle()
                        .fill(realtimeColor)
                        .frame(width: 6, height: 6)
                    Text("\(realtimeLabel) · \(syncManager.formattedLastSyncTime)")
                        .font(AppTypography.captionMicro)
                        .foregroundColor(AppColors.secondaryText)
                        .lineLimit(1)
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
    
    // MARK: - Account Switcher & Balance
    
    private var accountCard: some View {
        Menu {
            if dataStore.visibleAccounts.count > 1 {
                Section("Switch Account") {
                    ForEach(dataStore.visibleAccounts) { acc in
                        Button {
                            triggerHaptic()
                            dataStore.selectAccount(id: acc.id)
                        } label: {
                            HStack {
                                Text(Formatters.cleanAccountName(acc.name, balance: acc.initialBalance))
                                if dataStore.selectedAccount?.id == acc.id {
                                    Image(systemName: "checkmark")
                                }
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
            HStack(spacing: 8) {
                Circle()
                    .fill(AppColors.profit)
                    .frame(width: 8, height: 8)
                
                Text(shortAccountDisplayName)
                    .font(AppTypography.rowTitle)
                    .foregroundColor(AppColors.primaryText)
                    .lineLimit(1)
                
                Spacer(minLength: 6)
                
                Text(currentAccountBalanceFormatted)
                    .font(AppTypography.statValue)
                    .foregroundColor(AppColors.profit)
                    .lineLimit(1)
                
                Image(systemName: "chevron.up.chevron.down")
                    .font(AppTypography.captionMicro)
                    .foregroundColor(AppColors.secondaryText)
            }
            .padding(.horizontal, 12)
            .frame(minHeight: 46)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(AppColors.secondaryBackground.opacity(0.75))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .stroke(AppColors.border.opacity(0.45), lineWidth: 0.8)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(ApplePressableButtonStyle())
        .accessibilityLabel("Account \(shortAccountDisplayName), balance \(currentAccountBalanceFormatted)")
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
            HStack(spacing: 12) {
                // The symbol sits in a tinted tile that turns solid brand colour for the open page.
                Image(systemName: tab.iconName)
                    .font(AppTypography.iconSmall)
                    .foregroundColor(isActive ? .white : AppColors.brand)
                    .frame(width: 28, height: 28)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(isActive ? AppColors.brand : AppColors.brand.opacity(0.14))
                    )
                
                Text(tab.rawValue)
                    .font(isActive ? AppTypography.rowPrimary : AppTypography.rowTitle)
                    .foregroundColor(AppColors.primaryText)
                    .lineLimit(1)
                
                Spacer(minLength: 4)
                
                if isActive {
                    Image(systemName: "chevron.right")
                        .font(AppTypography.captionMicro)
                        .foregroundColor(AppColors.brand)
                        .accessibilityHidden(true)
                }
            }
            .padding(.horizontal, 8)
            .frame(minHeight: 46)
            .background(
                RoundedRectangle(cornerRadius: 13, style: .continuous)
                    .fill(isActive ? AppColors.brand.opacity(0.12) : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(ApplePressableButtonStyle())
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isActive ? [.isButton, .isSelected] : .isButton)
    }
    
    // MARK: - Footer: Sync now, Privacy, Theme
    
    private var footerBar: some View {
        HStack(spacing: 8) {
            Button {
                triggerHaptic()
                Task {
                    await dataStore.performGlobalSync()
                }
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "arrow.triangle.2.circlepath")
                        .font(AppTypography.rowTitle)
                        .foregroundColor(dataStore.isSyncing ? AppColors.brand : AppColors.secondaryText)
                        .rotationEffect(dataStore.isSyncing ? .degrees(360) : .zero)
                        .animation(dataStore.isSyncing ? Animation.linear(duration: 1).repeatForever(autoreverses: false) : .default, value: dataStore.isSyncing)
                    
                    VStack(alignment: .leading, spacing: 1) {
                        Text(dataStore.isSyncing ? "Syncing..." : "Sync now")
                            .font(AppTypography.rowTitle)
                            .foregroundColor(AppColors.primaryText)
                        Text(syncManager.formattedLastSyncTime)
                            .font(AppTypography.captionMicro)
                            .foregroundColor(AppColors.secondaryText)
                            .lineLimit(1)
                    }
                    
                    Spacer(minLength: 4)
                }
                .padding(.horizontal, 12)
                .frame(minHeight: 46)
                .background(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(AppColors.secondaryBackground.opacity(0.75))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .stroke(AppColors.border.opacity(0.45), lineWidth: 0.6)
                )
                .contentShape(Rectangle())
            }
            .buttonStyle(ApplePressableButtonStyle())
            .disabled(dataStore.isSyncing)
            .accessibilityLabel("Sync now")
            .accessibilityValue(syncManager.formattedLastSyncTime)
            
            footerIconButton(
                icon: env.isPrivacyModeEnabled ? "eye.slash.fill" : "eye.fill",
                isOn: env.isPrivacyModeEnabled,
                label: env.isPrivacyModeEnabled ? "Privacy mode on" : "Privacy mode off"
            ) {
                env.togglePrivacyMode()
            }
            
            footerIconButton(
                icon: themeIcon,
                isOn: env.appTheme != .system,
                label: "Theme: \(env.appTheme.rawValue)"
            ) {
                env.toggleTheme()
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 10)
        .padding(.bottom, max(AppSafeArea.bottomInset, 14))
    }
    
    private func footerIconButton(icon: String, isOn: Bool, label: String, action: @escaping () -> Void) -> some View {
        Button {
            triggerHaptic()
            action()
        } label: {
            Image(systemName: icon)
                .font(AppTypography.actionButton)
                .foregroundColor(isOn ? AppColors.brand : AppColors.secondaryText)
                .frame(width: 46, height: 46)
                .background(Circle().fill(AppColors.secondaryBackground.opacity(0.75)))
                .overlay(Circle().stroke(isOn ? AppColors.brand.opacity(0.4) : AppColors.border.opacity(0.45), lineWidth: 0.6))
                .contentShape(Rectangle())
        }
        .buttonStyle(ApplePressableButtonStyle())
        .accessibilityLabel(label)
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
