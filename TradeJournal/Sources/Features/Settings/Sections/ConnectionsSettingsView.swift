import SwiftUI

// MARK: - Connections Settings View (Apple HIG Inset-Grouped Standard)
// Focused on Supabase Cloud & Realtime sync (MT5 VPS EA pushes straight to Supabase).
public struct ConnectionsSettingsView: View {
    @ObservedObject private var dataStore = TradeDataStore.shared
    @ObservedObject private var syncManager = SyncManager.shared
    @ObservedObject private var realtime = SupabaseRealtimeService.shared

    @State private var supabaseUrlInput: String = ""
    @State private var supabaseKeyInput: String = ""
    @State private var didLoadConfiguration: Bool = false
    @State private var configMessage: String = ""
    @State private var configIsError: Bool = false
    @State private var isSavingConfig: Bool = false

    @State private var email: String = ""
    @State private var password: String = ""
    @State private var isAuthenticating: Bool = false
    @State private var authMessage: String = ""
    @State private var authIsError: Bool = false
    @State private var isSignedIn: Bool = false

    public init() {}

    public var body: some View {
        VStack(spacing: 16) {
            SettingsCard(
                title: "Supabase Project",
                footer: "Use an HTTPS project URL and the anon/publishable key. Never use a sb_secret_ or service_role key in the app."
            ) {
                VStack(alignment: .leading, spacing: 12) {
                    AppTextField(
                        "Project URL",
                        text: $supabaseUrlInput,
                        placeholder: "https://your-project.supabase.co",
                        icon: "link"
                    )
                    AppTextField(
                        "Anon / Publishable Key",
                        text: $supabaseKeyInput,
                        placeholder: "eyJ... or sb_publishable_...",
                        icon: "key.fill",
                        isSecure: true
                    )

                    HStack(spacing: 10) {
                        AppButton(
                            "Save & Test",
                            icon: "checkmark.shield.fill",
                            style: .primary,
                            size: .compact,
                            isLoading: isSavingConfig
                        ) {
                            saveConfiguration()
                        }

                        Spacer()

                        HStack(spacing: 5) {
                            Circle()
                                .fill(SupabaseService.shared.isConfigured ? AppColors.profit : AppColors.secondaryText)
                                .frame(width: 7, height: 7)
                            Text(SupabaseService.shared.isConfigured ? "Configured" : "Not configured")
                                .font(AppTypography.caption)
                                .foregroundColor(AppColors.secondaryText)
                        }
                    }

                    if !configMessage.isEmpty {
                        Text(configMessage)
                            .font(AppTypography.caption)
                            .foregroundColor(configIsError ? AppColors.loss : AppColors.profit)
                    }
                }
            }

            SettingsCard(
                title: "Supabase Account",
                footer: "Sign in with your Supabase user account so Row Level Security sync and Realtime can run."
            ) {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 8) {
                        Circle()
                            .fill(isSignedIn ? AppColors.profit : AppColors.secondaryText)
                            .frame(width: 7, height: 7)

                        Text(isSignedIn ? "Signed in" : "Not signed in")
                            .font(AppTypography.captionBold)
                            .foregroundColor(isSignedIn ? AppColors.profit : AppColors.secondaryText)

                        Spacer()

                        if isSignedIn {
                            AppButton(
                                "Sign Out",
                                icon: "rectangle.portrait.and.arrow.right",
                                style: .destructive,
                                size: .compact,
                                isLoading: isAuthenticating
                            ) {
                                signOut()
                            }
                        }
                    }

                    if !isSignedIn {
                        AppTextField(
                            "Email",
                            text: $email,
                            placeholder: "you@example.com",
                            icon: "envelope.fill"
                        )
                        AppTextField(
                            "Password",
                            text: $password,
                            placeholder: "Password",
                            icon: "lock.fill",
                            isSecure: true
                        )

                        HStack(spacing: 10) {
                            AppButton(
                                "Sign In",
                                icon: "person.crop.circle.badge.checkmark",
                                style: .primary,
                                size: .compact,
                                fullWidth: true,
                                isLoading: isAuthenticating
                            ) {
                                signInWithEmail()
                            }

                            AppButton(
                                "Google",
                                icon: "globe",
                                style: .secondary,
                                size: .compact,
                                fullWidth: true,
                                isLoading: isAuthenticating
                            ) {
                                signInWithGoogle()
                            }
                        }
                    }

                    if !authMessage.isEmpty {
                        Text(authMessage)
                            .font(AppTypography.caption)
                            .foregroundColor(authIsError ? AppColors.loss : AppColors.profit)
                    }
                }
            }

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
        .onAppear {
            loadConfigurationIfNeeded()
        }
        .onChange(of: realtime.state) { _, _ in
            isSignedIn = SupabaseService.shared.hasAuthenticatedSession
        }
    }

    // MARK: - Configuration

    private func loadConfigurationIfNeeded() {
        let service = SupabaseService.shared
        if !didLoadConfiguration {
            didLoadConfiguration = true
            supabaseUrlInput = service.supabaseUrl
            supabaseKeyInput = service.supabaseAnonKey
            if email.isEmpty {
                email = UserDefaults.standard.string(forKey: Self.lastEmailKey) ?? ""
            }
        }
        isSignedIn = service.hasAuthenticatedSession
    }

    private func saveConfiguration() {
        if let error = SupabaseService.validateConfiguration(url: supabaseUrlInput, anonKey: supabaseKeyInput) {
            configIsError = true
            configMessage = error
            return
        }
        configIsError = false
        configMessage = ""
        isSavingConfig = true
        let url = supabaseUrlInput
        let key = supabaseKeyInput
        Task { @MainActor in
            let service = SupabaseService.shared
            service.configure(url: url, anonKey: key)
            guard service.isConfigured else {
                isSavingConfig = false
                configIsError = true
                configMessage = "Configuration was rejected."
                return
            }
            isSavingConfig = false
            isSignedIn = service.hasAuthenticatedSession
            // A failed connection test is a failure, never reported as a clean "Configuration saved."
            do {
                let result = try await service.pingConnection()
                configIsError = !result.success
                configMessage = result.success ? result.message : "Saved, but the connection test failed: \(result.message)"
            } catch {
                configIsError = true
                configMessage = "Saved, but the connection test failed: \(error.localizedDescription)"
            }
        }
    }

    // MARK: - Authentication

    private static let lastEmailKey = "supabase_last_signed_in_email"

    private func signInWithEmail() {
        let trimmedEmail = email.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedEmail.isEmpty, !password.isEmpty else {
            authIsError = true
            authMessage = "Enter your email and password."
            return
        }
        guard SupabaseService.shared.isConfigured else {
            authIsError = true
            authMessage = "Configure your Supabase project URL and anon/publishable key first."
            return
        }
        authIsError = false
        authMessage = ""
        isAuthenticating = true
        let passwordValue = password
        Task { @MainActor in
            do {
                _ = try await SupabaseService.shared.loginWithEmail(email: trimmedEmail, password: passwordValue)
                UserDefaults.standard.set(trimmedEmail, forKey: Self.lastEmailKey)
                await completeAuthenticatedSession()
            } catch {
                isAuthenticating = false
                authIsError = true
                authMessage = error.localizedDescription
            }
        }
    }

    private func signInWithGoogle() {
        guard SupabaseService.shared.isConfigured else {
            authIsError = true
            authMessage = "Configure your Supabase project URL and anon/publishable key first."
            return
        }
        authIsError = false
        authMessage = ""
        isAuthenticating = true
        Task { @MainActor in
            do {
                _ = try await SupabaseService.shared.startWebOAuthLogin(provider: "google")
                await completeAuthenticatedSession()
            } catch {
                isAuthenticating = false
                authIsError = true
                authMessage = error.localizedDescription
            }
        }
    }

    @MainActor
    private func completeAuthenticatedSession() async {
        isAuthenticating = false
        isSignedIn = SupabaseService.shared.hasAuthenticatedSession
        password = ""
        authIsError = false
        authMessage = "Signed in. Syncing with cloud..."
        SupabaseRealtimeService.shared.connect()
        await dataStore.syncWithSupabase()
        if SupabaseService.shared.hasAuthenticatedSession {
            if let err = dataStore.lastSyncError {
                authIsError = true
                authMessage = "Signed in, but sync failed: \(err)"
            } else {
                authIsError = false
                authMessage = "Signed in and synced with Supabase."
            }
        }
    }

    @MainActor
    private func signOut() {
        isAuthenticating = true
        SupabaseService.shared.logout()
        SupabaseRealtimeService.shared.disconnect()
        isSignedIn = false
        isAuthenticating = false
        authIsError = false
        authMessage = "Signed out."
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
