import SwiftUI
#if canImport(UIKit)
import UIKit

public enum AppSafeArea {
    /// Safe area top inset dynamically detected from active UIWindowScene, guaranteeing notch / Dynamic Island clearance.
    public static var topInset: CGFloat {
        let scenes = UIApplication.shared.connectedScenes
        let windowScene = scenes.first(where: { $0.activationState == .foregroundActive }) as? UIWindowScene
            ?? scenes.first as? UIWindowScene
        let window = windowScene?.windows.first(where: { $0.isKeyWindow })
            ?? windowScene?.windows.first
        let top = window?.safeAreaInsets.top ?? 0
        return top > 0 ? top : 47
    }
    
    /// Safe area bottom inset dynamically detected from active UIWindowScene (e.g. Home Indicator bar).
    public static var bottomInset: CGFloat {
        let scenes = UIApplication.shared.connectedScenes
        let windowScene = scenes.first(where: { $0.activationState == .foregroundActive }) as? UIWindowScene
            ?? scenes.first as? UIWindowScene
        let window = windowScene?.windows.first(where: { $0.isKeyWindow })
            ?? windowScene?.windows.first
        let bottom = window?.safeAreaInsets.bottom ?? 0
        return bottom > 0 ? bottom : 34
    }
}
#endif

public enum JournalTimeRange: String, CaseIterable, Identifiable {
    case d7 = "7D"
    case d30 = "30D"
    case d90 = "90D"
    case ytd = "YTD"
    case all = "ALL"
    
    public var id: String { rawValue }
    
    /// User selectable time ranges (excluding "ALL" per user requirements)
    public static let selectableCases: [JournalTimeRange] = [.d7, .d30, .d90, .ytd]
    
    /// Ported 1:1 from `apps/web/src/components/filter-bar.tsx` useFilters:
    /// Returns `(from: String?, to: String?)` date strings in `YYYY-MM-DD` format according to the given timezone.
    public func dayBounds(timeZone: TimeZone = .current, referenceDate: Date = Date()) -> (from: String?, to: String?) {
        guard self != .all else { return (nil, nil) }
        
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        formatter.timeZone = timeZone
        
        let today = formatter.string(from: referenceDate)
        
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        
        switch self {
        case .all:
            return (nil, nil)
        case .ytd:
            let year = String(today.prefix(4))
            return ("\(year)-01-01", today)
        case .d7:
            // Web: d.setUTCDate(d.getUTCDate() - 7 + 1) -> 7 calendar days including today (-6 days)
            let fromDate = calendar.date(byAdding: .day, value: -6, to: referenceDate) ?? referenceDate
            return (formatter.string(from: fromDate), today)
        case .d30:
            // Web: d.setUTCDate(d.getUTCDate() - 30 + 1) -> 30 calendar days including today (-29 days)
            let fromDate = calendar.date(byAdding: .day, value: -29, to: referenceDate) ?? referenceDate
            return (formatter.string(from: fromDate), today)
        case .d90:
            // Web: d.setUTCDate(d.getUTCDate() - 90 + 1) -> 90 calendar days including today (-89 days)
            let fromDate = calendar.date(byAdding: .day, value: -89, to: referenceDate) ?? referenceDate
            return (formatter.string(from: fromDate), today)
        }
    }
    
    /// High-performance filtering using numerical Date boundaries without expensive DateFormatter string allocations
    public func filterTrades(_ trades: [Trade], timeZone: TimeZone = .current, referenceDate: Date = Date()) -> [Trade] {
        guard self != .all else { return trades }
        
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let startOfToday = calendar.startOfDay(for: referenceDate)
        guard let endOfToday = calendar.date(byAdding: .day, value: 1, to: startOfToday) else { return trades }
        
        let fromDate: Date
        switch self {
        case .all:
            return trades
        case .ytd:
            let year = calendar.component(.year, from: referenceDate)
            fromDate = calendar.date(from: DateComponents(year: year, month: 1, day: 1)) ?? startOfToday
        case .d7:
            fromDate = calendar.date(byAdding: .day, value: -6, to: startOfToday) ?? startOfToday
        case .d30:
            fromDate = calendar.date(byAdding: .day, value: -29, to: startOfToday) ?? startOfToday
        case .d90:
            fromDate = calendar.date(byAdding: .day, value: -89, to: startOfToday) ?? startOfToday
        }
        
        return trades.filter { trade in
            let date = trade.closedAt ?? trade.openedAt
            return date >= fromDate && date < endOfToday
        }
    }
}

/// FilterBar component matching 100% of `source-repo/apps/web/src/components/filter-bar.tsx`:
/// - Page title (16px font-semibold)
/// - AccountSelector pill (select account or "All accounts")
/// - Time range pill strip (7D, 30D, 90D, YTD, ALL)
/// - Filters trigger button with active filter badge count
/// - Right-aligned action buttons slot
public struct FilterBarView<Actions: View>: View {
    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject private var dataStore = TradeDataStore.shared
    @Binding private var selectedRange: JournalTimeRange
    private let title: String
    private let showAccountSelector: Bool
    private let showFilters: Bool
    private let activeFilterCount: Int
    private let onOpenFilterDialog: (() -> Void)?
    private let onBack: (() -> Void)?
    private let isModal: Bool
    private let actions: Actions
    
    public init(
        title: String = "",
        selectedRange: Binding<JournalTimeRange>? = nil,
        showAccountSelector: Bool = true,
        showFilters: Bool = true,
        activeFilterCount: Int = 0,
        onOpenFilterDialog: (() -> Void)? = nil,
        onBack: (() -> Void)? = nil,
        isModal: Bool = false,
        @ViewBuilder actions: () -> Actions = { EmptyView() }
    ) {
        self.title = title
        self._selectedRange = selectedRange ?? .constant(.all)
        self.showAccountSelector = showAccountSelector
        self.showFilters = showFilters
        self.activeFilterCount = activeFilterCount
        self.onOpenFilterDialog = onOpenFilterDialog
        self.onBack = onBack
        self.isModal = isModal
        self.actions = actions()
    }
    
    private var hasHeader: Bool {
        !title.isEmpty || onBack != nil
    }
    
    public var body: some View {
        VStack(spacing: 8) {
            if hasHeader {
                headerRow
            }
            
            if showFilters {
                filterRow
            }
        }
        .padding(.horizontal, 14)
        #if canImport(UIKit)
        .padding(.top, isModal ? 10 : (hasHeader ? AppSafeArea.topInset + 6 : 6))
        #else
        .padding(.top, isModal ? 10 : (hasHeader ? 8 : 6))
        #endif
        .padding(.bottom, 8)
        .background {
            Color.clear
        }
        .enableNativePopGesture()
    }
    
    private var headerRow: some View {
        HStack(spacing: 8) {
            if let onBack = onBack {
                AppBackButton(action: onBack)
            }
            
            Text(title)
                .font(AppTypography.actionButtonCompact)
                .foregroundColor(AppColors.primaryText)
                .lineLimit(1)
                .truncationMode(.tail)
                .minimumScaleFactor(0.85)
                .padding(.horizontal, 12)
                .padding(.vertical, 5)
                .background(AppColors.cardBackground.opacity(0.85))
                .clipShape(Capsule())
                .overlay(
                    Capsule()
                        .stroke(AppColors.border.opacity(0.5), lineWidth: 0.6)
                )
            
            Spacer(minLength: 4)
            
            actions
                .fixedSize(horizontal: true, vertical: false)
        }
    }
    
    private var filterRow: some View {
        HStack(spacing: 8) {
            timeRangeSelector
            Spacer(minLength: 6)
            if let onFilter = onOpenFilterDialog {
                filterDialogButton(onFilter: onFilter)
            }
            if !hasHeader {
                actions
            }
        }
    }
    
    private var accountSelectorMenu: some View {
        Menu {
            if dataStore.visibleAccounts.count > 1 {
                Button {
                    NativeHaptics.selection()
                    dataStore.selectAccount(id: "all")
                } label: {
                    HStack {
                        Text("All accounts")
                        if !hasDedicatedAccountScope {
                            Image(systemName: "checkmark")
                        }
                    }
                }
            }
            ForEach(dataStore.visibleAccounts) { acc in
                Button {
                    NativeHaptics.selection()
                    dataStore.selectAccount(id: acc.id)
                } label: {
                    accountMenuItemLabel(acc: acc)
                }
            }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "creditcard.fill")
                    .font(AppTypography.captionBold)
                    .foregroundColor(AppColors.brand)
                
                Text(currentAccountName)
                    .font(AppTypography.captionBold)
                    .foregroundColor(AppColors.primaryText)
                    .lineLimit(1)
                
                Image(systemName: "chevron.down")
                    .font(AppTypography.captionMicro)
                    .foregroundColor(AppColors.secondaryText.opacity(0.8))
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(AppColors.cardBackground.opacity(colorScheme == .dark ? 0.65 : 0.85))
            .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .stroke(
                        LinearGradient(
                            colors: [
                                Color.white.opacity(colorScheme == .dark ? 0.16 : 0.45),
                                Color.white.opacity(colorScheme == .dark ? 0.04 : 0.12)
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: 0.6
                    )
            )
            .shadow(color: Color.black.opacity(colorScheme == .dark ? 0.2 : 0.04), radius: 4, x: 0, y: 1.5)
        }
    }
    
    private func accountMenuItemLabel(acc: Account) -> some View {
        let rawName = acc.name.isEmpty ? "\(acc.broker.isEmpty ? "Standard" : acc.broker) Account" : acc.name
        let displayName = Formatters.cleanAccountName(rawName, balance: acc.initialBalance)
        return HStack {
            Text(displayName + (acc.archivedAt != nil ? " (archived)" : ""))
            if dataStore.selectedAccountId == acc.id {
                Image(systemName: "checkmark")
            }
        }
    }
    
    private var timeRangeSelector: some View {
        HStack(spacing: 2) {
            ForEach(JournalTimeRange.selectableCases) { range in
                Button {
                    if selectedRange != range {
                        NativeHaptics.selection()
                        withAnimation(AppAnimations.springQuick) {
                            selectedRange = range
                        }
                    }
                } label: {
                    Text(range.rawValue)
                        .font(selectedRange == range ? AppTypography.captionBold : AppTypography.captionMicro)
                        .lineLimit(1)
                        .fixedSize()
                        .padding(.horizontal, 7)
                        .padding(.vertical, 4.5)
                        .background(
                            selectedRange == range ?
                            AppColors.cardBackground : Color.clear
                        )
                        .foregroundColor(selectedRange == range ? AppColors.primaryText : AppColors.secondaryText)
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .shadow(color: selectedRange == range ? Color.black.opacity(colorScheme == .dark ? 0.25 : 0.06) : Color.clear, radius: 2, x: 0, y: 1)
                }
            }
        }
        .padding(2.5)
        .background(AppColors.secondaryBackground.opacity(colorScheme == .dark ? 0.5 : 0.7))
        .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
        .fixedSize(horizontal: true, vertical: false)
        .gesture(
            DragGesture(minimumDistance: 15, coordinateSpace: .local)
                .onEnded { value in
                    let h = value.translation.width
                    let v = value.translation.height
                    guard abs(h) > abs(v) * 1.2 else { return }
                    let cases = JournalTimeRange.selectableCases
                    guard let currentIndex = cases.firstIndex(of: selectedRange) else { return }
                    
                    if h < -15 && currentIndex < cases.count - 1 {
                        NativeHaptics.selection()
                        withAnimation(AppAnimations.springQuick) {
                            selectedRange = cases[currentIndex + 1]
                        }
                    } else if h > 15 && currentIndex > 0 {
                        NativeHaptics.selection()
                        withAnimation(AppAnimations.springQuick) {
                            selectedRange = cases[currentIndex - 1]
                        }
                    }
                }
        )
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .stroke(
                    LinearGradient(
                        colors: [
                            Color.white.opacity(colorScheme == .dark ? 0.14 : 0.35),
                            Color.white.opacity(colorScheme == .dark ? 0.03 : 0.1)
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 0.6
                )
        )
    }
    
    private func filterDialogButton(onFilter: @escaping () -> Void) -> some View {
        AppFilterChip(
            "Filters",
            isSelected: activeFilterCount > 0,
            icon: "slider.horizontal.3",
            count: activeFilterCount > 0 ? activeFilterCount : nil,
            height: 32,
            action: onFilter
        )
    }
    
    @ViewBuilder
    private var filterButtonBorder: some View {
        if activeFilterCount > 0 {
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .stroke(AppColors.brand.opacity(0.4), lineWidth: 0.6)
        } else {
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .stroke(
                    LinearGradient(
                        colors: [
                            Color.white.opacity(colorScheme == .dark ? 0.16 : 0.45),
                            Color.white.opacity(colorScheme == .dark ? 0.04 : 0.12)
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 0.6
                )
        }
    }
    
    private var topSpecularHighlight: some View {
        LinearGradient(
            colors: [
                Color.white.opacity(colorScheme == .dark ? 0.08 : 0.35),
                Color.white.opacity(0.0)
            ],
            startPoint: .top,
            endPoint: .bottom
        )
        .frame(height: 1)
        .allowsHitTesting(false)
    }
    
    private var bottomBorder: some View {
        Rectangle()
            .fill(AppColors.border.opacity(colorScheme == .dark ? 0.35 : 0.25))
            .frame(height: 0.5)
    }
    
    /// True when the selected id names one account. "all", the default id and an empty id cover every
    /// visible account, exactly as the trade list filters them.
    private var hasDedicatedAccountScope: Bool {
        let id = dataStore.selectedAccountId
        return !id.isEmpty && id != "all" && id != "default-acc"
            && dataStore.accounts.contains { TradeDataStore.isSameAccountId($0.id, id) }
    }

    private func cleanName(_ acc: Account) -> String {
        let title = acc.name.isEmpty ? "\(acc.broker.isEmpty ? "Standard" : acc.broker) Account" : acc.name
        return Formatters.cleanAccountName(title, balance: acc.initialBalance)
    }

    /// The pill names what the page really shows: one account, or every visible account. Showing the
    /// first account while the page combines all of them misreported the scope.
    private var currentAccountName: String {
        let id = dataStore.selectedAccountId
        if let acc = dataStore.accounts.first(where: { TradeDataStore.isSameAccountId($0.id, id) }) {
            return cleanName(acc)
        }
        // With no account marked as displayed the page still shows every account's data.
        let scope = dataStore.visibleAccounts.isEmpty ? dataStore.accounts : dataStore.visibleAccounts
        if scope.count == 1, let only = scope.first {
            return cleanName(only)
        }
        return "All accounts"
    }
}
