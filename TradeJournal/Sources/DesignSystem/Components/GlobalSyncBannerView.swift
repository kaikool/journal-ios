import SwiftUI

/// Global status notification banner for foreground and background synchronization.
/// Displays live progress (with cancel), errors (with link to Settings), informational notices, and success confirmations.
public struct GlobalSyncBannerView: View {
    @ObservedObject private var dataStore = TradeDataStore.shared
    @ObservedObject private var syncManager = SyncManager.shared
    @EnvironmentObject private var env: AppEnvironment
    @State private var dismissTimer: Task<Void, Never>? = nil
    @State private var isDismissed: Bool = false
    @State private var isSpinnerActive: Bool = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init() {}

    /// What the banner shows right now. Dismissing hides every banner except an in-flight sync,
    /// which always reports its progress.
    private enum BannerState {
        case hidden
        case syncing
        case error(String)
        case info(String)
        case success(String)
    }

    private var bannerState: BannerState {
        if dataStore.isSyncing {
            return .syncing
        }
        if isDismissed {
            return .hidden
        }
        if let error = dataStore.lastSyncError, !isCancellationNotice(error) {
            return .error(error)
        }
        if let summary = dataStore.lastSyncSummary, !isCancellationNotice(summary) {
            return isSuccessSummary(summary) ? .success(summary) : .info(summary)
        }
        return .hidden
    }

    public var body: some View {
        Group {
            switch bannerState {
            case .hidden:
                EmptyView()
            case .syncing:
                syncingBanner
            case .error(let message):
                errorBanner(message)
            case .info(let message):
                infoBanner(message)
            case .success(let message):
                successBanner(message)
            }
        }
        .onChange(of: dataStore.isSyncing) { _, syncing in
            if syncing {
                dismissTimer?.cancel()
                isDismissed = false
            }
        }
        .onChange(of: dataStore.lastSyncSummary) { _, _ in
            isDismissed = false
            if !dataStore.isSyncing && isSuccessSummary(dataStore.lastSyncSummary ?? "") {
                scheduleAutoDismiss()
            }
        }
        .onChange(of: dataStore.lastSyncError) { _, _ in
            isDismissed = false
            if dataStore.lastSyncError != nil {
                dismissTimer?.cancel()
            }
        }
        .onDisappear {
            dismissTimer?.cancel()
        }
        .animation(AppAnimations.springStandard, value: dataStore.isSyncing)
    }

    /// Live progress from the sync pipeline. The store's summary is deliberately not reused here:
    /// while a sync runs it still holds the previous run's result.
    private var progressText: String {
        if let progress = syncManager.currentProgress?.trimmingCharacters(in: .whitespacesAndNewlines), !progress.isEmpty {
            return progress
        }
        return "Syncing..."
    }

    private var syncingBanner: some View {
        HStack(spacing: 8) {
            Image(systemName: "arrow.triangle.2.circlepath")
                .font(AppTypography.captionBold)
                .foregroundColor(AppColors.brand)
                .rotationEffect(.degrees(isSpinnerActive ? 360 : 0))
            Text(progressText)
                .font(AppTypography.caption)
                .foregroundColor(AppColors.primaryText)
                .lineLimit(1)
            Spacer(minLength: 6)
            AppActionPill("Cancel", icon: "xmark") {
                dataStore.cancelSync()
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(AppColors.brand.opacity(0.10))
        .overlay(
            Divider().background(AppColors.brand.opacity(0.25)),
            alignment: .bottom
        )
        .transition(.move(edge: .top).combined(with: .opacity))
        .onAppear {
            // Reduce Motion: the icon stays still and only the text reports progress.
            if reduceMotion { return }
            // This view only exists while a sync runs, so `isSyncing` is already true when it is
            // built and never changes under it: an `.animation(_:value:)` keyed on it never fires
            // and the icon stays still. The rotation is started here instead (AppSkeleton idiom).
            withAnimation(.linear(duration: 1).repeatForever(autoreverses: false)) {
                isSpinnerActive = true
            }
        }
    }

    private func errorBanner(_ error: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(AppTypography.captionBold)
                .foregroundColor(AppColors.loss)
            Text(error)
                .font(AppTypography.caption)
                .foregroundColor(AppColors.loss)
                .lineLimit(2)
            Spacer(minLength: 6)
            AppActionPill("Settings", icon: "gearshape") {
                env.selectedTab = .settings
            }
            ModalDismissButton {
                withAnimation { isDismissed = true }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(AppColors.loss.opacity(0.12))
        .overlay(
            Divider().background(AppColors.loss.opacity(0.3)),
            alignment: .bottom
        )
        .transition(.move(edge: .top).combined(with: .opacity))
    }

    /// A sync outcome that is neither a success nor a failure, e.g. "No connections configured.
    /// Configure in Settings -> Connections." It is the only feedback a pull-to-refresh gets when
    /// nothing is connected, so it stays visible instead of being dropped as a non-success summary.
    private func infoBanner(_ message: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "info.circle.fill")
                .font(AppTypography.captionBold)
                .foregroundColor(AppColors.secondaryText)
            Text(message)
                .font(AppTypography.caption)
                .foregroundColor(AppColors.primaryText)
                .lineLimit(2)
            Spacer(minLength: 6)
            AppActionPill("Settings", icon: "gearshape") {
                env.settingsActiveSection = .connections
                env.selectedTab = .settings
            }
            ModalDismissButton {
                withAnimation { isDismissed = true }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(AppColors.secondaryBackground.opacity(0.75))
        .overlay(
            Divider().background(AppColors.border.opacity(0.55)),
            alignment: .bottom
        )
        .transition(.move(edge: .top).combined(with: .opacity))
        .onAppear {
            scheduleAutoDismiss()
        }
    }

    private func successBanner(_ summary: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "checkmark.circle.fill")
                .font(AppTypography.captionBold)
                .foregroundColor(AppColors.profit)
            Text(summary)
                .font(AppTypography.caption)
                .foregroundColor(AppColors.primaryText)
                .lineLimit(1)
            Spacer(minLength: 6)
            ModalDismissButton {
                withAnimation { isDismissed = true }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(AppColors.profit.opacity(0.12))
        .overlay(
            Divider().background(AppColors.profit.opacity(0.3)),
            alignment: .bottom
        )
        .transition(.move(edge: .top).combined(with: .opacity))
        .onAppear {
            scheduleAutoDismiss()
        }
    }

    /// A cancelled run ("Synchronization cancelled.") is not a result and never gets a banner.
    private func isCancellationNotice(_ text: String) -> Bool {
        text.lowercased().contains("cancel")
    }

    private func isSuccessSummary(_ summary: String) -> Bool {
        let lower = summary.lowercased()
        return lower.contains("completed") ||
            lower.contains("successful") ||
            lower.contains("synchronized") ||
            lower.contains("last sync")
    }

    private func scheduleAutoDismiss() {
        dismissTimer?.cancel()
        dismissTimer = Task {
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                withAnimation { isDismissed = true }
            }
        }
    }
}
