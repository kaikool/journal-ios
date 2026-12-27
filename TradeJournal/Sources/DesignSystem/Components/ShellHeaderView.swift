import SwiftUI

/// Unified Modern Top Navigation Bar conforming to Apple Human Interface Guidelines:
/// - Brand logo emblem button as the primary drawer navigation trigger
/// - Clean, confident page identity title (18pt bold rounded typography)
/// - Quick AI Scanner action button for instant pre-trade analysis from any screen
/// - Transparent: no band behind the title; the controls alone carry glass
public struct ShellHeaderView: View {
    @Environment(\.appGlass) private var appGlass
    @EnvironmentObject private var env: AppEnvironment
    @ObservedObject private var dataStore = TradeDataStore.shared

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
            headerRow
            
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
                // The search field is a glass capsule, like the buttons around it.
                .glassEffect(appGlass, in: Capsule())
                .padding(.horizontal, 16)
                .padding(.bottom, 8)
                .transition(.move(edge: .top).combined(with: .opacity))
            }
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
    
    // MARK: - Title Row
    private var headerRow: some View {
        HStack(spacing: 10) {
            
// The brand mark and the page title share one glass pill; tapping it opens the navigation panel.
            
Button {
            
    NativeHaptics.lightImpact()
            
    withAnimation(AppAnimations.springStandard) {
            
        env.isDrawerOpen.toggle()
            
    }
            
} label: {
            
    HStack(spacing: 8) {
            
        LogoMarkView(size: 24)
            
        // The title shrinks a little before it truncates.
            
        Text(currentTabTitle)
            
            .font(AppTypography.pageHeroTitle)
            
            .foregroundColor(AppColors.primaryText)
            
            .lineLimit(1)
            
            .minimumScaleFactor(0.85)
            
            .truncationMode(.tail)
            
    }
            
    .padding(.horizontal, 12)
            
    .padding(.vertical, 6)
            
    .contentShape(Capsule())
            
    .glassEffect(appGlass.interactive(), in: Capsule())
            
}
            
.buttonStyle(ApplePressableButtonStyle())
            
.accessibilityLabel("Open navigation menu")
            
            Spacer(minLength: 6)
            
            // Dynamic Trailing Actions by Page Purpose
            trailingActionSlot
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 4)
        .frame(minHeight: 50)
    }
    
    // MARK: - Trailing Action Slot by Page Context
    
    private var hasSearchCapability: Bool {
        env.selectedTab == .trades || env.selectedTab == .notebook || env.selectedTab == .missed || env.selectedTab == .journal
    }
    
    private var trailingActionSlot: some View {
        HStack(spacing: 8) {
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
            Image(systemName: env.isSearchActive ? "xmark" : "magnifyingglass")
                .font(AppTypography.actionButtonCompact)
        }
        .buttonStyle(.glass(appGlass))
        .tint(env.isSearchActive ? AppColors.brand : AppColors.secondaryText)
    }
    
    // MARK: - Trailing Action Buttons
    
    private var notificationBellButton: some View {
        Button {
            NativeHaptics.lightImpact()
            showNotificationCenter = true
        } label: {
            Image(systemName: "bell.fill")
                .font(AppTypography.actionButtonCompact)
                .overlay(alignment: .topTrailing) {
                    // The unread mark sits on the corner of the bell.
                    if AppNotificationCoordinator.shared.unreadCount > 0 {
                        Circle()
                            .fill(AppColors.loss)
                            .frame(width: 8, height: 8)
                            .offset(x: 3, y: -3)
                    }
                }
        }
        .buttonStyle(.glass(appGlass))
        .tint(AppColors.secondaryText)
        .accessibilityLabel("Open notifications")
    }
    
    private var aiScannerButton: some View {
        Button {
            NativeHaptics.mediumImpact()
            showPreTradeAnalysis = true
        } label: {
            Image(systemName: "sparkles")
                .font(AppTypography.actionButtonCompact)
        }
        .buttonStyle(.glass(appGlass))
        .tint(AppColors.brand)
        .accessibilityLabel("Open AI Pre-Trade Analysis")
    }
}
