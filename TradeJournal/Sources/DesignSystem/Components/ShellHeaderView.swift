import SwiftUI

/// Unified Modern Top Navigation Bar conforming to Apple Human Interface Guidelines:
/// - Brand logo emblem button as the primary drawer navigation trigger
/// - Clean, confident page identity title (18pt bold rounded typography)
/// - Quick AI Scanner action button for instant pre-trade analysis from any screen
/// - Sleek, understated Apple background with hairline bottom separator
public struct ShellHeaderView: View {
    @EnvironmentObject private var env: AppEnvironment
    @ObservedObject private var dataStore = TradeDataStore.shared
    @ObservedObject private var realtime = SupabaseRealtimeService.shared
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    @State private var showPreTradeAnalysis: Bool = false
    @State private var showAiReflection: Bool = false
    @State private var showNotificationCenter: Bool = false
    
    public init() {}
    
    private var currentTabTitle: String {
        switch env.selectedTab {
        case .dashboard: return "Dashboard"
        case .calendar: return "Calendar"
        case .journal: return "Daily Journal"
        case .trades: return "Trades"
        case .reports: return "Analytics"
        case .propFirms: return "Prop Firms"
        case .notebook: return "Notebook"
        case .playbooks: return "Playbooks"
        case .progress: return "Progress"
        case .missed: return "Missed Trades"
        case .importTrades: return "Import Trades"
        case .accounts: return "Accounts"
        case .settings: return "Settings"
        }
    }
    
    public var body: some View {
        VStack(spacing: 0) {
            // The status word ("Live", "Linking") is never squeezed into "L...": the row is first tried
            // with the full status pill and, when the page actions leave no room for it, with the
            // status dot alone. The page title then yields its width.
            ViewThatFits(in: .horizontal) {
                headerRow(compactRealtime: false)
                headerRow(compactRealtime: true)
            }
            
            // Row 2: Dynamic Sub-Bar Slot (Seamlessly inside the same frosted glass container)
            if hasSubBar {
                subBarSlot
            }
            
            // Row 3: Collapsible In-Header Search Bar (Expands smoothly on demand)
            if env.isSearchActive && hasSearchCapability {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .font(AppTypography.captionBold)
                        .foregroundColor(AppColors.secondaryText)
                    TextField("Search...", text: $env.searchQuery)
                        .font(AppTypography.formInput)
                        .foregroundColor(AppColors.primaryText)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                    if !env.searchQuery.isEmpty {
                        Button {
                            env.searchQuery = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(AppTypography.caption)
                                .foregroundColor(AppColors.secondaryText)
                        }
                    }
                }
                .padding(.horizontal, 12)
                .frame(height: 36)
                .background(AppColors.secondaryBackground.opacity(0.85))
                .clipShape(Capsule())
                .overlay(
                    Capsule().stroke(AppColors.border.opacity(0.9), lineWidth: 1.0)
                )
                .padding(.horizontal, 16)
                .padding(.bottom, 8)
                .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .background(headerGlass)
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(AppColors.border.opacity(0.55))
                .frame(height: 0.5)
        }
        .sheet(isPresented: $showPreTradeAnalysis) {
            PreTradeAnalysisSheet(initialSymbol: "XAUUSD")
        }
        .sheet(isPresented: $showAiReflection) {
            AIReflectionView()
                .presentationDetents([.large])
                .presentationDragIndicator(.visible)
                .presentationCornerRadius(28)
        }
        .sheet(isPresented: $showNotificationCenter) {
            NotificationCenterSheet()
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
    }
    
    // MARK: - Glass
    /// The page scrolls under the header and shows through the blur. Reduce Transparency, or a device
    /// where blur is switched off, gets the solid page colour instead.
    private var headerGlass: some View {
        Group {
            if reduceTransparency {
                AppColors.background
            } else {
                Rectangle()
                    .fill(.ultraThinMaterial)
                    .overlay(AppColors.background.opacity(0.22))
            }
        }
        .ignoresSafeArea(edges: .top)
    }
    
    // MARK: - Title Row
    // The same row layout serves both fits; only the status pill differs between them.
    private func headerRow(compactRealtime: Bool) -> some View {
        HStack(spacing: 10) {
            // Leading: App Brand Logo Button as Drawer Menu Trigger
            Button {
                NativeHaptics.lightImpact()
                withAnimation(AppAnimations.springStandard) {
                    env.isDrawerOpen.toggle()
                }
            } label: {
                LogoMarkView(size: 26)
                    .frame(width: 36, height: 36)
                    .contentShape(Rectangle())
            }
            .buttonStyle(ApplePressableButtonStyle())
            .accessibilityLabel("Open navigation menu")
            
            // Current Page Title: Clean rounded typography. It shrinks a little before it truncates.
            Text(currentTabTitle)
                .font(AppTypography.pageHeroTitle)
                .foregroundColor(AppColors.primaryText)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
                .truncationMode(.tail)
            
            Spacer(minLength: 6)
            
            // Dynamic Trailing Actions by Page Purpose
            trailingActionSlot(compactRealtime: compactRealtime)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 4)
        .frame(minHeight: 50)
    }
    
    private var hasSubBar: Bool {
        switch env.selectedTab {
        case .settings, .reports, .propFirms, .notebook, .calendar, .accounts:
            return true
        default:
            return false
        }
    }
    
    // MARK: - Sub-Bar Slots (100% Unified Translucency)
    
    @ViewBuilder
    private var subBarSlot: some View {
        switch env.selectedTab {
        case .calendar:
            calendarMonthSubBar
        case .settings:
            settingsSegmentedSubBar
        case .reports:
            reportsSegmentedSubBar
        case .accounts:
            accountsSegmentedSubBar
        case .propFirms:
            propFirmsSegmentedSubBar
        case .notebook:
            notebookFoldersSubBar
        default:
            EmptyView()
        }
    }
    
    private var calendarMonthSubBar: some View {
        HStack {
            Button {
                NativeHaptics.lightImpact()
                env.changeCalendarMonth(by: -1)
            } label: {
                Image(systemName: "chevron.left")
                    .font(AppTypography.actionButtonCompact)
                    .foregroundColor(AppColors.primaryText)
                    .frame(width: 32, height: 32)
                    .background(AppColors.secondaryBackground.opacity(0.75))
                    .clipShape(Circle())
                    .overlay(Circle().stroke(AppColors.border.opacity(0.6), lineWidth: 0.5))
            }
            .buttonStyle(ApplePressableButtonStyle())
            .accessibilityLabel("Previous month")
            
            Spacer()
            
            HStack(spacing: 6) {
                Image(systemName: "calendar")
                    .font(AppTypography.actionButtonCompact)
                    .foregroundColor(AppColors.brand)
                Text(Formatters.formatMonthYear(env.calendarCurrentMonth, timeZone: env.currentTimeZone))
                    .font(AppTypography.cardHeaderLarge)
                    .foregroundColor(AppColors.primaryText)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
            .background(AppColors.secondaryBackground.opacity(0.75))
            .clipShape(Capsule())
            .overlay(
                Capsule().stroke(AppColors.border.opacity(0.6), lineWidth: 0.6)
            )
            
            Spacer()
            
            Button {
                NativeHaptics.lightImpact()
                env.changeCalendarMonth(by: 1)
            } label: {
                Image(systemName: "chevron.right")
                    .font(AppTypography.actionButtonCompact)
                    .foregroundColor(AppColors.primaryText)
                    .frame(width: 32, height: 32)
                    .background(AppColors.secondaryBackground.opacity(0.75))
                    .clipShape(Circle())
                    .overlay(Circle().stroke(AppColors.border.opacity(0.6), lineWidth: 0.5))
            }
            .buttonStyle(ApplePressableButtonStyle())
            .accessibilityLabel("Next month")
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 8)
    }
    
    private var settingsSegmentedSubBar: some View {
        AppleSlidingSegmentedBar(
            selection: $env.settingsActiveSection,
            items: SettingsSection.allCases,
            titleFor: { $0.label },
            iconFor: { $0.iconName },
            isScrollable: true
        )
        .padding(.horizontal, 14)
        .padding(.bottom, 8)
    }
    
    private var reportsSegmentedSubBar: some View {
        AppleSlidingSegmentedBar(
            selection: $env.reportsActiveMode,
            items: ReportMode.allCases,
            titleFor: { $0.rawValue },
            iconFor: { $0.iconName },
            isScrollable: true
        )
        .padding(.horizontal, 14)
        .padding(.bottom, 8)
    }
    
    private var accountsSegmentedSubBar: some View {
        AppleSlidingSegmentedBar(
            selection: $env.accountFilterTab,
            items: AccountFilterTab.allCases,
            titleFor: { $0.rawValue },
            badgeCountFor: { (tab: AccountFilterTab) -> Int in
                switch tab {
                case .default: return dataStore.accounts.filter { dataStore.isAccountVisible($0) }.count
                case .active: return dataStore.accounts.filter { dataStore.isAccountActive($0) }.count
                case .visible: return dataStore.accounts.filter { dataStore.isAccountVisible($0) }.count
                case .all: return dataStore.accounts.count
                }
            }
        )
        .padding(.horizontal, 14)
        .padding(.bottom, 8)
    }
    
    private var propFirmsSegmentedSubBar: some View {
        AppleSlidingSegmentedBar(
            selection: $env.propLedgerTab,
            items: PropLedgerTab.allCases,
            titleFor: { $0.rawValue }
        )
        .padding(.horizontal, 14)
        .padding(.bottom, 8)
    }
    
    private var notebookFoldersSubBar: some View {
        let activeFolders = dataStore.folders.filter { $0.deletedAt == nil }
        let selectedFolder = activeFolders.first(where: { $0.id == (env.notebookFolderId ?? NotebookEngine.systemFolderAll) })
            ?? activeFolders.first
            ?? NotebookFolder(id: NotebookEngine.systemFolderAll, name: "All notes")
        
        return AppleSlidingSegmentedBar(
            selection: Binding<NotebookFolder>(
                get: { selectedFolder },
                set: { env.notebookFolderId = ($0.id == NotebookEngine.systemFolderAll) ? nil : $0.id }
            ),
            items: activeFolders,
            titleFor: { $0.name },
            iconFor: { folder in
                folder.id == NotebookEngine.systemFolderAll ? "tray.full" : "folder"
            },
            badgeCountFor: { folder in
                dataStore.notebookNotes.filter {
                    folder.id == NotebookEngine.systemFolderAll ? true : $0.folderId == folder.id
                }.count
            },
            isScrollable: true
        )
        .padding(.horizontal, 14)
        .padding(.bottom, 8)
    }
    
    // MARK: - Trailing Action Slot by Page Context
    
    private var hasSearchCapability: Bool {
        env.selectedTab == .trades || env.selectedTab == .notebook || env.selectedTab == .missed || env.selectedTab == .journal
    }
    
    private func trailingActionSlot(compactRealtime: Bool) -> some View {
        HStack(spacing: 8) {
            // Compact realtime connection status pill (tap to open Connections)
            realtimeStatusPill(compact: compactRealtime)
            
            // Optional Search Toggle Button for Searchable Screens
            if hasSearchCapability {
                searchToggleButton
            }
            
            switch env.selectedTab {
            case .dashboard:
                notificationBellButton
                aiScannerButton
                
            case .trades:
                EmptyView()
                
            case .journal:
                primaryActionButton(title: "Today", icon: "sun.max.fill") {
                    env.requestOpenTodayJournal = true
                }
                
            case .playbooks:
                primaryActionButton(title: "Playbook", icon: "plus") {
                    env.requestNewPlaybook = true
                }
                
            case .notebook:
                primaryActionButton(title: "Note", icon: "plus") {
                    env.requestNewNote = true
                }
                
            case .missed:
                primaryActionButton(title: "Missed", icon: "plus") {
                    env.requestNewMissedTrade = true
                }
                
            case .accounts:
                primaryActionButton(title: "Account", icon: "plus") {
                    env.requestNewAccount = true
                }
                
            case .progress:
                primaryActionButton(title: "Routine", icon: "plus") {
                    env.requestNewRoutine = true
                }
                
            case .reports:
                primaryActionButton(title: "Ask AI", icon: "sparkles") {
                    showAiReflection = true
                }
                
            case .propFirms:
                EmptyView()
                
            default:
                aiScannerButton
            }
        }
    }
    
    // MARK: - Reusable Standardized Buttons
    
    private func primaryActionButton(title: String, icon: String = "plus", action: @escaping () -> Void) -> some View {
        AppActionPill(title, icon: icon, action: action)
    }
    
    private var searchToggleButton: some View {
        Button {
            NativeHaptics.lightImpact()
            withAnimation(AppAnimations.springQuick) {
                env.isSearchActive.toggle()
                if !env.isSearchActive {
                    env.searchQuery = ""
                }
            }
        } label: {
            ZStack {
                Circle()
                    .fill(env.isSearchActive ? AppColors.brand.opacity(0.18) : AppColors.cardBackground)
                    .frame(width: 32, height: 32)
                    .overlay(
                        Circle()
                            .stroke(env.isSearchActive ? AppColors.brand : AppColors.border.opacity(0.55), lineWidth: 0.6)
                    )
                Image(systemName: env.isSearchActive ? "xmark" : "magnifyingglass")
                    .font(AppTypography.actionButtonCompact)
                    .foregroundColor(env.isSearchActive ? AppColors.brand : AppColors.secondaryText)
            }
            .contentShape(Circle())
        }
        .buttonStyle(ApplePressableButtonStyle())
    }
    
    // MARK: - Trailing Action Buttons
    
    /// `compact` keeps only the status dot for rows whose page actions leave no room for the word.
    private func realtimeStatusPill(compact: Bool) -> some View {
        let pillColor: Color = {
            switch realtime.state {
            case .connected: return AppColors.profit
            case .connecting, .reconnecting: return AppColors.brand
            case .disconnected: return AppColors.secondaryText
            }
        }()
        let pillLabel: String = {
            switch realtime.state {
            case .connected: return "Live"
            case .connecting, .reconnecting: return "Linking"
            case .disconnected: return "Offline"
            }
        }()
        return Button {
            NativeHaptics.lightImpact()
            env.settingsActiveSection = .connections
            env.selectedTab = .settings
        } label: {
            HStack(spacing: 5) {
                Circle()
                    .fill(pillColor)
                    .frame(width: 7, height: 7)
                if !compact {
                    // The word keeps its full width: the row switches to the dot instead of truncating it.
                    Text(pillLabel)
                        .font(AppTypography.captionMicro.weight(.semibold))
                        .foregroundColor(pillColor)
                        .lineLimit(1)
                        .fixedSize()
                }
            }
            .padding(.horizontal, compact ? 10 : 8)
            .frame(height: 28)
            .background(pillColor.opacity(0.12))
            .clipShape(Capsule())
            .overlay(
                Capsule().stroke(pillColor.opacity(0.28), lineWidth: 0.5)
            )
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(ApplePressableButtonStyle())
        .accessibilityLabel("Realtime status: \(pillLabel)")
        .accessibilityHint("Opens Connection settings")
    }
    
    private var notificationBellButton: some View {
        Button {
            NativeHaptics.lightImpact()
            showNotificationCenter = true
        } label: {
            ZStack(alignment: .topTrailing) {
                Circle()
                    .fill(AppColors.cardBackground)
                    .frame(width: 32, height: 32)
                    .overlay(
                        Circle()
                            .stroke(AppColors.border.opacity(0.55), lineWidth: 0.6)
                    )
                Image(systemName: "bell.fill")
                    .font(AppTypography.actionButtonCompact)
                    .foregroundColor(AppColors.secondaryText)
                    .frame(width: 32, height: 32)
                
                if AppNotificationCoordinator.shared.unreadCount > 0 {
                    Circle()
                        .fill(AppColors.loss)
                        .frame(width: 8, height: 8)
                        .offset(x: 1, y: 1)
                }
            }
            .contentShape(Circle())
        }
        .buttonStyle(ApplePressableButtonStyle())
        .accessibilityLabel("Open notifications")
    }
    
    private var aiScannerButton: some View {
        Button {
            NativeHaptics.mediumImpact()
            showPreTradeAnalysis = true
        } label: {
            ZStack {
                Circle()
                    .fill(AppColors.secondaryBackground.opacity(0.85))
                    .frame(width: 32, height: 32)
                    .overlay(
                        Circle()
                            .stroke(AppColors.border.opacity(0.55), lineWidth: 0.6)
                    )
                
                Image(systemName: "sparkles")
                    .font(AppTypography.actionButtonCompact)
                    .foregroundColor(AppColors.brand)
            }
            .contentShape(Circle())
        }
        .buttonStyle(ApplePressableButtonStyle())
        .accessibilityLabel("Open AI Pre-Trade Analysis")
    }
}
