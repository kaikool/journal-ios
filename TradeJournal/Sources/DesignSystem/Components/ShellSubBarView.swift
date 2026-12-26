import SwiftUI

/// Page-level tab and range controls: settings sections, report modes, account filters, prop ledger
/// tabs, notebook folders and the calendar month. They are part of the page body and sit below the
/// shell header, so the header stays a title bar with page actions.
public struct ShellSubBarView: View {
    @EnvironmentObject private var env: AppEnvironment
    @ObservedObject private var dataStore = TradeDataStore.shared
    
    public init() {}
    
    public var body: some View {
        VStack(spacing: 0) {
            subBarSlot
        }
        .padding(.top, 6)
        .frame(maxWidth: .infinity)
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
            AppIconPodButton(icon: "chevron.left", color: AppColors.primaryText, label: "Previous month") {
                env.changeCalendarMonth(by: -1)
            }
            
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
            
            AppIconPodButton(icon: "chevron.right", color: AppColors.primaryText, label: "Next month") {
                env.changeCalendarMonth(by: 1)
            }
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
}
