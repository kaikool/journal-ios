import SwiftUI

// MARK: - Connections Settings View (Apple HIG Inset-Grouped Standard)
// Focused on Supabase Cloud & Realtime sync (MT5 VPS EA pushes straight to Supabase).
public struct ConnectionsSettingsView: View {
    @ObservedObject private var dataStore = TradeDataStore.shared
    @ObservedObject private var syncManager = SyncManager.shared
    @ObservedObject private var realtime = SupabaseRealtimeService.shared

    public init() {}

    public var body: some View {
        VStack(spacing: 16) {
            SettingsCard(
                title: "Cloud & Live Sync",
                footer: "Trades pushed by your MT5 VPS EA arrive automatically over Supabase Realtime while the app is open."
            ) {
                VStack(spacing: 12) {
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("Supabase Cloud Sync")
                                .font(AppTypography.rowPrimary)
                                .foregroundColor(AppColors.primaryText)

                            Text(syncManager.isSyncing ? "Syncing..." : syncManager.formattedLastSyncTime)
                                .font(AppTypography.caption)
                                .foregroundColor(AppColors.secondaryText)
                        }

                        Spacer()

                        if syncManager.isSyncing {
                            AppButton(
                                "Stop",
                                icon: "stop.fill",
                                style: .destructive,
                                size: .compact
                            ) {
                                syncManager.cancelSync()
                            }
                        } else {
                            AppButton(
                                "Sync Now",
                                icon: "arrow.triangle.2.circlepath",
                                style: .primary,
                                size: .compact,
                                isLoading: syncManager.isSyncing
                            ) {
                                Task {
                                    await dataStore.performGlobalSync()
                                }
                            }
                        }
                    }

                    Divider()
                        .background(AppColors.border.opacity(0.4))

                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("Realtime Stream")
                                .font(AppTypography.rowPrimary)
                                .foregroundColor(AppColors.primaryText)

                            HStack(spacing: 5) {
                                Circle()
                                    .fill(realtimeColor)
                                    .frame(width: 7, height: 7)
                                Text(realtimeLabel)
                                    .font(AppTypography.caption)
                                    .foregroundColor(realtimeColor)
                            }

                            if let lastEvent = realtime.lastEventDate {
                                Text("Last event: \(Formatters.formatTime(lastEvent))")
                                    .font(AppTypography.captionMicro)
                                    .foregroundColor(AppColors.secondaryText)
                            }
                        }

                        Spacer()

                        if realtime.state != .connected {
                            AppButton("Reconnect", icon: "bolt.fill", style: .secondary, size: .compact) {
                                realtime.connect()
                            }
                        }
                    }
                }
            }
        }
    }

    private var realtimeColor: Color {
        switch realtime.state {
        case .connected: return AppColors.profit
        case .connecting, .reconnecting: return AppColors.brand
        case .disconnected: return AppColors.secondaryText
        }
    }

    private var realtimeLabel: String {
        switch realtime.state {
        case .connected: return "Live"
        case .connecting: return "Connecting..."
        case .reconnecting: return "Reconnecting..."
        case .disconnected: return "Disconnected"
        }
    }
}
