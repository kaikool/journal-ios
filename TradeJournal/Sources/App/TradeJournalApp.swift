import SwiftUI

public struct RootTabView: View {
    @Environment(\.appGlass) private var appGlass
    @EnvironmentObject private var env: AppEnvironment
    @Environment(\.colorScheme) private var systemColorScheme
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var dockNamespace

    /// The five tabs on the dock. Each has one symbol: it is filled in place when selected, never swapped for a different glyph.
    private struct DockTab {
        let tab: AppTab
        let title: String
        let symbol: String
    }

    private let dockTabs: [DockTab] = [
        DockTab(tab: .dashboard, title: "Dashboard", symbol: "square.grid.2x2"),
        DockTab(tab: .calendar, title: "Calendar", symbol: "calendar"),
        DockTab(tab: .journal, title: "Journal", symbol: "book.closed"),
        DockTab(tab: .trades, title: "Trades", symbol: "list.bullet.rectangle"),
        DockTab(tab: .reports, title: "Analytics", symbol: "chart.bar")
    ]

    private var isDark: Bool {
        (env.colorScheme ?? systemColorScheme) == .dark
    }
    
    public init() {}
    
    public var body: some View {
        ZStack(alignment: .leading) {
            // Main Application Content Canvas with Layered Parallax Scale
            ZStack(alignment: .bottom) {
                // Layer 1: Edge-to-edge Content Canvas with translucent scroll-through header
                ZStack {
                    switch env.selectedTab {
                    case .dashboard:
                        DashboardView()
                    case .calendar:
                        JournalCalendarView()
                    case .journal:
                        DailyJournalListView()
                    case .trades:
                        TradesListView()
                    case .reports:
                        ReportsView()
                    case .propFirms:
                        PropFirmTrackerView()
                    case .notebook:
                        NotebookView()
                    case .playbooks:
                        PlaybooksView()
                    case .progress:
                        ProgressRoutinesView()
                    case .missed:
                        MissedTradesView()
                    case .importTrades:
                        ImportStatementView()
                    case .accounts:
                        AccountsManagerView()
                    case .settings:
                        SettingsView()
                    }
                }
                // iPad: the content stays a readable centred column instead of a phone layout stretched edge to edge.
                .frame(maxWidth: horizontalSizeClass == .regular ? 760 : .infinity)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .transaction { transaction in
                    transaction.animation = nil
                }
                // Keep the initial content clear of the controls, but let it scroll
                // behind the entire header and status bar without an edge blur.
                .scrollEdgeEffectHidden(true, for: .top)
                .safeAreaInset(edge: .top, spacing: 0) {
                    VStack(spacing: 0) {
                        ShellHeaderView()
                        // Unified sync progress / success / error feedback
                        GlobalSyncBannerView()
                        ShellSubBarView()
                            .frame(maxWidth: horizontalSizeClass == .regular ? 760 : .infinity)
                    }
                }
                
                // Layer 2: Quick Bottom Bar floating with translucent glassmorphism (content glides underneath)
                bottomNavigationBar
            }
            .background(AppColors.background.ignoresSafeArea())
            
            // Isolated Interactive Drawer & Scrim Overlay Component (Handles Real-time edge drag to open & drag to close)
            InteractiveDrawerOverlay()
        }
        .preferredColorScheme(env.colorScheme)
        // Text follows the user's size setting up to the largest non-accessibility step: many rows and
        // controls have fixed heights, and the accessibility steps would truncate their labels.
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .onAppear {
            env.applyReportingCurrency(TradeDataStore.shared.currencyConversion.reportingCurrency)
        }
        .onReceive(TradeDataStore.shared.$currencyConversion) { conversion in
            env.applyReportingCurrency(conversion.reportingCurrency)
        }
    }
    
    /// Floating glass dock. The selected tab opens into a tinted capsule that carries its title; the
    /// other tabs stay as symbols, and one indicator slides between them instead of each item scaling
    /// on its own. When there is no room for the title (narrow device, large text) every tab is a symbol.
    private var bottomNavigationBar: some View {
        ViewThatFits(in: .horizontal) {
            dockContent(showsSelectedTitle: true)
            dockContent(showsSelectedTitle: false)
        }
        // Tab labels keep their designed size so the dock layout never depends on the text-size setting.
        .dynamicTypeSize(...DynamicTypeSize.large)
        .padding(.horizontal, 8)
        .padding(.vertical, 7)
        // Native Liquid Glass: the page glides under the dock and is refracted by it.
        .glassEffect(appGlass, in: .capsule)
        .shadow(color: Color.black.opacity(isDark ? 0.35 : 0.10), radius: isDark ? 12 : 8, x: 0, y: isDark ? 5 : 3)
        .padding(.horizontal, 12)
        .padding(.bottom, 6)
        .frame(maxWidth: 560)
        .frame(maxWidth: .infinity)
    }
    
    private func dockContent(showsSelectedTitle: Bool) -> some View {
        HStack(spacing: 2) {
            ForEach(dockTabs, id: \.tab) { item in
                dockTab(item, showsSelectedTitle: showsSelectedTitle)
            }
            
            Rectangle()
                .fill(AppColors.border.opacity(0.7))
                .frame(width: 1, height: 18)
                .padding(.horizontal, 4)
                .accessibilityHidden(true)
            
            dockMenuButton
        }
    }
    
    private func dockTab(_ item: DockTab, showsSelectedTitle: Bool) -> some View {
        let isSelected = env.selectedTab == item.tab
        
        return Button {
            if isSelected {
                NativeHaptics.lightImpact()
                NotificationCenter.default.post(name: .appScrollToTop, object: item.tab)
            } else {
                NativeHaptics.selection()
                if reduceMotion {
                    env.selectedTab = item.tab
                } else {
                    withAnimation(AppAnimations.springStandard) {
                        env.selectedTab = item.tab
                    }
                }
            }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: item.symbol)
                    .font(AppTypography.iconMedium)
                    .symbolVariant(isSelected ? .fill : .none)
                    .symbolEffect(.bounce, value: isSelected)
                if isSelected && showsSelectedTitle {
                    Text(item.title)
                        .font(AppTypography.actionPill)
                        .lineLimit(1)
                        .fixedSize()
                        .transition(.scale(scale: 0.85).combined(with: .opacity))
                }
            }
            .foregroundColor(isSelected ? AppColors.brand : AppColors.secondaryText)
            .padding(.horizontal, isSelected && showsSelectedTitle ? 10 : 0)
            .frame(minWidth: 44, minHeight: 44)
            .background {
                if isSelected {
                    Capsule()
                        .fill(AppColors.brand.opacity(isDark ? 0.32 : 0.18))
                        .matchedGeometryEffect(id: "dockSelection", in: dockNamespace)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(ApplePressableButtonStyle())
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(item.title) tab")
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }
    
    private var dockMenuButton: some View {
        Button {
            NativeHaptics.lightImpact()
            if reduceMotion {
                env.isDrawerOpen.toggle()
            } else {
                withAnimation(AppAnimations.springStandard) {
                    env.isDrawerOpen.toggle()
                }
            }
        } label: {
            Image(systemName: env.isDrawerOpen ? "xmark" : "line.3.horizontal")
                .font(AppTypography.iconMedium)
                .symbolEffect(.bounce, value: env.isDrawerOpen)
                .foregroundColor(env.isDrawerOpen ? AppColors.brand : AppColors.secondaryText)
                .frame(minWidth: 44, minHeight: 44)
                .background(
                    Capsule()
                        .fill(env.isDrawerOpen ? AppColors.brand.opacity(isDark ? 0.26 : 0.14) : Color.clear)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(ApplePressableButtonStyle())
        .accessibilityLabel(env.isDrawerOpen ? "Close navigation menu" : "Open navigation menu")
        .accessibilityHint("Opens side drawer with all application routes")
    }
    
}

/// Isolated Interactive Drawer & Scrim Overlay with Glitch-Free Edge-Drag Tracking.
private struct InteractiveDrawerOverlay: View {
    @EnvironmentObject private var env: AppEnvironment
    @EnvironmentObject private var dataStore: TradeDataStore
    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject private var syncManager = SyncManager.shared
    @ObservedObject private var realtime = SupabaseRealtimeService.shared
    @State private var dragOffset: CGFloat = 0
    
    private let drawerWidth: CGFloat = 300
    
    // Use one value for the panel and both shadows across the drag-to-spring handoff.
    private var visibleWidth: CGFloat {
        let restingWidth = env.isDrawerOpen ? drawerWidth : 0
        return min(drawerWidth, max(0, restingWidth + dragOffset))
    }

    private var progress: Double { Double(visibleWidth / drawerWidth) }

    var body: some View {
        if dataStore.isLoaded {
            panel.transition(.identity)
        }
    }

    private var panel: some View {
        ZStack(alignment: .leading) {
            // Scrim backdrop
            Color.black
                .opacity(progress * 0.45)
                .ignoresSafeArea()
                .contentShape(Rectangle())
                .allowsHitTesting(env.isDrawerOpen || dragOffset > 0)
                .onTapGesture {
                    NativeHaptics.lightImpact()
                    withAnimation(AppAnimations.springQuick) {
                        env.isDrawerOpen = false
                        dragOffset = 0
                    }
                }
            
            // Preserve the material, scroll position and sync state when the drag ends.
            NavigationDrawerView(
                env: env, store: dataStore, sync: syncManager,
                realtime: realtime, systemScheme: colorScheme
            )
                .frame(width: drawerWidth)
                .background(alignment: .trailing) {
                    // Keep the shadow on a separate layer from the live controls.
                    LinearGradient(colors: [.black.opacity(progress * 0.18), .clear],
                                   startPoint: .leading, endPoint: .trailing)
                        .frame(width: 16)
                        .padding(.vertical, 28)
                        .offset(x: 16)
                        .allowsHitTesting(false)
                }
                .offset(x: visibleWidth - drawerWidth)
                .accessibilityHidden(!env.isDrawerOpen)
                .ignoresSafeArea(.container, edges: .vertical)
            
            // Left Edge Swipe Sensing Strip (Only active when Drawer is closed)
            if !env.isDrawerOpen {
                Color.clear
                    .frame(width: 24)
                    .contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 12, coordinateSpace: .local)
                            .onChanged { value in
                                let h = value.translation.width
                                let v = value.translation.height
                                guard h > 0, abs(h) > abs(v) * 1.15 else { return }
                                dragOffset = min(drawerWidth, max(0, h))
                            }
                            .onEnded { value in
                                let h = value.translation.width
                                let velocity = value.predictedEndTranslation.width - value.translation.width
                                let shouldOpen = h > drawerWidth * 0.25 || velocity > 180
                                if shouldOpen {
                                    NativeHaptics.lightImpact()
                                }
                                withAnimation(AppAnimations.springQuick) {
                                    env.isDrawerOpen = shouldOpen
                                    dragOffset = 0
                                }
                            }
                    )
                    .ignoresSafeArea()
            }
        }
        // Swipe to Close gesture when drawer is open
        .gesture(
            env.isDrawerOpen ?
            DragGesture(minimumDistance: 10, coordinateSpace: .local)
                .onChanged { value in
                    let h = value.translation.width
                    let v = value.translation.height
                    guard abs(h) > abs(v) * 1.1 else { return }
                    dragOffset = min(0, max(-drawerWidth, h))
                }
                .onEnded { value in
                    let h = value.translation.width
                    let velocity = value.predictedEndTranslation.width - value.translation.width
                    let shouldClose = h < -drawerWidth * 0.22 || velocity < -160
                    if shouldClose {
                        NativeHaptics.lightImpact()
                    }
                    withAnimation(AppAnimations.springQuick) {
                        env.isDrawerOpen = !shouldClose
                        dragOffset = 0
                    }
                } : nil
        )
        // Keep hit-testing enabled while closed so the 24pt left-edge strip can detect swipe-to-open gestures;
        // the scrim itself disables hit-testing when closed.
    }
}
