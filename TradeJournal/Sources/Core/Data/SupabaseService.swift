import Foundation
import CryptoKit
import Security

/// Detailed error from Supabase PostgREST API for precise diagnostics
public enum SupabaseError: LocalizedError {
    case notConfigured
    case invalidUrl
    case tableNotFound(table: String, message: String)
    case unauthorized(message: String)
    case rlsBlocked(table: String, message: String)
    case postgrestError(statusCode: Int, code: String?, message: String, hint: String?)
    case networkError(String)
    case decodingError(String)
    
    public var errorDescription: String? {
        switch self {
        case .notConfigured:
            return "Supabase Project URL and Anon Key are not configured."
        case .invalidUrl:
            return "Invalid Supabase Project URL format."
        case .tableNotFound(let table, let msg):
            return "Table '\(table)' does not exist on Supabase PostgreSQL (\(msg)). Run the migration DDL SQL in the Supabase SQL Editor."
        case .unauthorized(let msg):
            return "Authentication error (HTTP 401): \(msg). Please verify your Anon Key or JWT Access Token."
        case .rlsBlocked(let table, let msg):
            return "Blocked by Row Level Security (RLS) on table '\(table)' (HTTP 403: \(msg)). Add an RLS policy or use the Service Role Key."
        case .postgrestError(let code, let pgCode, let msg, let hint):
            var res = "Supabase HTTP error \(code)"
            if let p = pgCode, !p.isEmpty { res += " (Code: \(p))" }
            res += ": \(msg)"
            if let h = hint, !h.isEmpty { res += " • Hint: \(h)" }
            return res
        case .networkError(let msg):
            return "Network connection error: \(msg)"
        case .decodingError(let msg):
            return "Data decoding error from Supabase: \(msg)"
        }
    }
}

/// Standard error response payload from Supabase PostgREST
internal struct PostgrestErrorPayload: Decodable {
    let code: String?
    let details: String?
    let hint: String?
    let message: String?
}

/// Percent-encoding helpers for PostgREST filters and Storage paths.
internal enum PostgrestEncoding {
    /// RFC 3986 unreserved characters: ALPHA / DIGIT / "-" / "." / "_" / "~"
    private static let unreserved: CharacterSet = CharacterSet(
        charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~"
    )

    static func encodeComponent(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: unreserved) ?? value
    }

    /// Encodes a scalar value for PostgREST `column=eq.<value>`.
    static func filterValue(_ value: String) -> String {
        encodeComponent(value)
    }

    /// Encodes a PostgREST `in.(...)` list. Each item is quoted with `\` and `"` escaped
    /// before percent-encoding so PostgREST receives `("a","b")` after URL decoding.
    static func inListValues(_ values: [String]) -> String {
        values.map { value in
            var escaped = value
            escaped = escaped.replacingOccurrences(of: "\\", with: "\\\\")
            escaped = escaped.replacingOccurrences(of: "\"", with: "\\\"")
            return encodeComponent("\"\(escaped)\"")
        }.joined(separator: ",")
    }

    /// Percent-encodes a Storage object path while preserving `/` separators.
    static func encodeStoragePath(_ path: String) -> String? {
        let trimmed = path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !trimmed.isEmpty else { return nil }
        let segments = trimmed.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        var encoded: [String] = []
        encoded.reserveCapacity(segments.count)
        for segment in segments {
            if segment.isEmpty || segment == "." || segment == ".." { return nil }
            encoded.append(encodeComponent(segment))
        }
        return encoded.joined(separator: "/")
    }
}

/// Service connecting directly to Supabase PostgreSQL via PostgREST API.
/// Supports Auth, Multi-tenancy RLS, and bi-directional synchronization.
/// Acts as Facade coordinating TradeSync, PropFirmSync, JournalSync, StorageService, and MigrationHelper.
public final class SupabaseService: @unchecked Sendable, SupabaseProviding {
    public static let shared = SupabaseService()

    /// Last-resort storage for signed-in tokens when Keychain writes fail (for example resigned sideloaded IPAs).
    private enum SessionFallbackKeys {
        static let url = "fallback_supabase_url"
        static let anonKey = "fallback_supabase_anon_key"
        static let accessToken = "fallback_supabase_access_token"
        static let refreshToken = "fallback_supabase_refresh_token"
        static let expiry = "fallback_supabase_token_expires_at"
    }
    
    // Dynamic Supabase configuration loaded securely from Keychain, Environment, or Info.plist
    public static var defaultSupabaseUrl: String {
        if let envUrl = ProcessInfo.processInfo.environment["SUPABASE_URL"], !envUrl.isEmpty {
            return envUrl
        }
        if let bundleUrl = Bundle.main.infoDictionary?["SUPABASE_URL"] as? String, !bundleUrl.isEmpty {
            return bundleUrl
        }
        return ""
    }
    
    public static var defaultSupabaseAnonKey: String {
        if let envKey = ProcessInfo.processInfo.environment["SUPABASE_ANON_KEY"], !envKey.isEmpty {
            return envKey
        }
        if let bundleKey = Bundle.main.infoDictionary?["SUPABASE_ANON_KEY"] as? String, !bundleKey.isEmpty {
            return bundleKey
        }
        return ""
    }
    
    private let stateLock = NSRecursiveLock()
    private var _supabaseUrl: String = ""
    private var _supabaseAnonKey: String = ""
    private var _accessToken: String? = nil
    private var _refreshToken: String? = nil
    private var _tokenExpiresAt: Date? = nil
    /// Incremented whenever the session is replaced or cleared; stale refresh results are ignored.
    private var tokenGeneration: Int = 0
    private var activeRefreshTask: Task<Void, Never>? = nil
    private var activeRefreshID: UUID? = nil
    /// Tracks missing columns reported by PostgREST schema cache to strip them automatically in fallback retries
    internal var missingColumnsByEndpoint: [String: Set<String>] = [:]

    public var supabaseUrl: String {
        get { withStateLock { _supabaseUrl } }
        set { withStateLock { _supabaseUrl = newValue } }
    }

    public var supabaseAnonKey: String {
        get { withStateLock { _supabaseAnonKey } }
        set { withStateLock { _supabaseAnonKey = newValue } }
    }

    public var accessToken: String? {
        get { withStateLock { _accessToken } }
        set { withStateLock { _accessToken = newValue } }
    }

    public var refreshToken: String? {
        get { withStateLock { _refreshToken } }
        set { withStateLock { _refreshToken = newValue } }
    }

    /// Snapshot of the current user access token for callers that need a consistent read.
    public var currentAccessToken: String? { accessToken }

    /// JWT subject (auth.users.id) of the signed-in user, used to stamp explicit tenant ownership on writes.
    internal var authenticatedUserId: String? {
        guard let token = accessToken else { return nil }
        let parts = token.split(separator: ".")
        guard parts.count == 3,
              let payloadData = Self.base64URLDecode(String(parts[1])),
              let json = try? JSONSerialization.jsonObject(with: payloadData) as? [String: Any],
              let sub = json["sub"] as? String,
              !sub.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }
        return sub
    }

    internal let session = URLSession.shared

    internal func withStateLock<T>(_ body: () -> T) -> T {
        stateLock.lock()
        defer { stateLock.unlock() }
        return body()
    }

    public var isConfigured: Bool {
        withStateLock {
            guard !_supabaseUrl.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  !_supabaseAnonKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                return false
            }
            guard Self.normalizeAndValidateHTTPSURL(_supabaseUrl) != nil else { return false }
            return !Self.isSecretKey(_supabaseAnonKey)
        }
    }

    /// Cloud sync requires an authenticated Supabase user because RLS is per-user.
    public var hasAuthenticatedSession: Bool {
        withStateLock {
            guard let token = _accessToken?.trimmingCharacters(in: .whitespacesAndNewlines), !token.isEmpty else {
                return false
            }
            if let expiry = _tokenExpiresAt, expiry <= Date() {
                // An expired access token is still recoverable only while a refresh token exists.
                guard let refresh = _refreshToken?.trimmingCharacters(in: .whitespacesAndNewlines), !refresh.isEmpty else {
                    return false
                }
            }
            return true
        }
    }

    // MARK: - Configuration Validation

    /// Returns a normalized HTTPS project URL, or nil when the URL is missing, insecure (http),
    /// malformed, or contains credentials/query/fragment components.
    internal static func normalizeAndValidateHTTPSURL(_ raw: String) -> String? {
        var clean = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
        guard !clean.isEmpty else { return nil }
        if !clean.contains("://") {
            clean = "https://\(clean)"
        }
        guard var components = URLComponents(string: clean),
              let scheme = components.scheme?.lowercased(), scheme == "https",
              let host = components.host, !host.isEmpty,
              components.user == nil, components.password == nil,
              components.query == nil, components.fragment == nil else {
            return nil
        }
        components.scheme = "https"
        while components.path.hasSuffix("/") {
            components.path.removeLast()
        }
        return components.string
    }

    internal static func normalizeAnonKey(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "\"'\r\n "))
    }

    private static func base64URLDecode(_ value: String) -> Data? {
        var s = value.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        let remainder = s.count % 4
        if remainder > 0 {
            s += String(repeating: "=", count: 4 - remainder)
        }
        return Data(base64Encoded: s)
    }

    /// Rejects Supabase secret keys (sb_secret_...) and legacy service_role JWTs for client use.
    internal static func isSecretKey(_ rawKey: String) -> Bool {
        let key = normalizeAnonKey(rawKey)
        if key.lowercased().hasPrefix("sb_secret_") { return true }
        let parts = key.split(separator: ".")
        if parts.count == 3,
           let payloadData = base64URLDecode(String(parts[1])),
           let json = try? JSONSerialization.jsonObject(with: payloadData) as? [String: Any],
           let role = json["role"] as? String,
           role == "service_role" {
            return true
        }
        return false
    }

    /// Validates user-supplied configuration; returns an error message or nil when valid.
    public static func validateConfiguration(url: String, anonKey: String) -> String? {
        guard normalizeAndValidateHTTPSURL(url) != nil else {
            return "Supabase URL must be a valid HTTPS URL (http:// is not allowed)."
        }
        let key = normalizeAnonKey(anonKey)
        if key.isEmpty {
            return "Supabase anon/publishable key is required."
        }
        if isSecretKey(key) {
            return "Secret keys (sb_secret_ or service_role) must not be used in the app. Use the anon or publishable key."
        }
        return nil
    }

    private init() {
        // Load credentials with preference for hardware-encrypted Keychain
        let kcUrl = KeychainManager.get(forKey: "supabase_url") ?? ""
        let kcKey = KeychainManager.get(forKey: "supabase_anon_key") ?? ""
        let kcToken = KeychainManager.get(forKey: "supabase_access_token")
        let kcRefresh = KeychainManager.get(forKey: "supabase_refresh_token")
        let kcExpiry = KeychainManager.get(forKey: "supabase_token_expires_at")
        let fallbackUrl = UserDefaults.standard.string(forKey: SessionFallbackKeys.url) ?? ""
        let fallbackKey = UserDefaults.standard.string(forKey: SessionFallbackKeys.anonKey) ?? ""
        let fallbackToken = UserDefaults.standard.string(forKey: SessionFallbackKeys.accessToken)
        let fallbackRefresh = UserDefaults.standard.string(forKey: SessionFallbackKeys.refreshToken)
        let fallbackExpiry = UserDefaults.standard.string(forKey: SessionFallbackKeys.expiry)
        
        let savedUrl = kcUrl.isEmpty ? ((UserDefaults.standard.string(forKey: "supabase_url") ?? fallbackUrl)) : kcUrl
        let savedKey = kcKey.isEmpty ? ((UserDefaults.standard.string(forKey: "supabase_anon_key") ?? fallbackKey)) : kcKey
        let savedToken = kcToken ?? fallbackToken ?? UserDefaults.standard.string(forKey: "supabase_access_token")
        let savedRefresh = kcRefresh ?? fallbackRefresh
        let savedExpiry = kcExpiry ?? fallbackExpiry
        
        // Migrate legacy plain text to Keychain and remove from unencrypted UserDefaults
        if !savedUrl.isEmpty && kcUrl.isEmpty {
            if let normalizedUrl = Self.normalizeAndValidateHTTPSURL(savedUrl) {
                if !KeychainManager.set(normalizedUrl, forKey: "supabase_url") {
                    UserDefaults.standard.set(normalizedUrl, forKey: SessionFallbackKeys.url)
                }
            } else {
                AppLogger.warning("Supabase: Ignoring legacy stored URL because HTTPS is required.")
            }
            UserDefaults.standard.removeObject(forKey: "supabase_url")
        }
        if !savedKey.isEmpty && kcKey.isEmpty {
            if Self.isSecretKey(savedKey) {
                AppLogger.warning("Supabase: Refusing to migrate a secret key from legacy storage.")
            } else {
                let normalizedKey = Self.normalizeAnonKey(savedKey)
                if !KeychainManager.set(normalizedKey, forKey: "supabase_anon_key") {
                    UserDefaults.standard.set(normalizedKey, forKey: SessionFallbackKeys.anonKey)
                }
            }
            UserDefaults.standard.removeObject(forKey: "supabase_anon_key")
        }
        if let t = savedToken, kcToken == nil {
            if !KeychainManager.set(t, forKey: "supabase_access_token") {
                UserDefaults.standard.set(t, forKey: SessionFallbackKeys.accessToken)
            }
        }
        if let r = savedRefresh, kcRefresh == nil {
            if !KeychainManager.set(r, forKey: "supabase_refresh_token") {
                UserDefaults.standard.set(r, forKey: SessionFallbackKeys.refreshToken)
            }
        }
        if let e = savedExpiry, kcExpiry == nil {
            if !KeychainManager.set(e, forKey: "supabase_token_expires_at") {
                UserDefaults.standard.set(e, forKey: SessionFallbackKeys.expiry)
            }
        }
        // Legacy plaintext copies are never retained once read.
        UserDefaults.standard.removeObject(forKey: "supabase_url")
        UserDefaults.standard.removeObject(forKey: "supabase_anon_key")
        UserDefaults.standard.removeObject(forKey: "supabase_access_token")
        
        let bundledUrl = AppSecretsLoader.loadSecret(named: "SUPABASE_URL") ?? Self.defaultSupabaseUrl
        let bundledKey = AppSecretsLoader.loadSecret(named: "SUPABASE_ANON_KEY") ?? Self.defaultSupabaseAnonKey
        let candidateUrl = Self.normalizeAndValidateHTTPSURL(savedUrl) ?? bundledUrl
        let candidateKey = savedKey.isEmpty ? bundledKey : savedKey
        self._supabaseUrl = Self.normalizeAndValidateHTTPSURL(candidateUrl) ?? ""
        if !candidateKey.isEmpty && Self.isSecretKey(candidateKey) {
            AppLogger.warning("Supabase: Refusing to load a secret key into the client configuration.")
            self._supabaseAnonKey = ""
        } else {
            self._supabaseAnonKey = Self.normalizeAnonKey(candidateKey)
        }
        self._accessToken = savedToken
        self._refreshToken = savedRefresh
        if let expiryStr = savedExpiry, let ts = Double(expiryStr) {
            self._tokenExpiresAt = Date(timeIntervalSince1970: ts)
        }
    }
    
    public func configure(url: String, anonKey: String, token: String? = nil) {
        if let validationError = Self.validateConfiguration(url: url, anonKey: anonKey) {
            AppLogger.warning("Supabase configure rejected: \(validationError)")
            return
        }
        guard let cleanUrl = Self.normalizeAndValidateHTTPSURL(url) else {
            AppLogger.warning("Supabase configure rejected: invalid HTTPS URL.")
            return
        }
        let cleanKey = Self.normalizeAnonKey(anonKey)
        let tokenWasProvided = token != nil
        let trimmedToken = token?.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanToken: String? = (trimmedToken?.isEmpty ?? true) ? nil : trimmedToken

        var oldRefreshTask: Task<Void, Never>? = nil
        var shouldDisconnectRealtime = false
        withStateLock {
            let sameProject = _supabaseUrl == cleanUrl && _supabaseAnonKey == cleanKey
            if sameProject && !tokenWasProvided {
                // Saving the existing project URL/key must not sign the user out.
                persistSessionSecret(cleanUrl, keychainKey: "supabase_url", fallbackKey: SessionFallbackKeys.url)
                persistSessionSecret(cleanKey, keychainKey: "supabase_anon_key", fallbackKey: SessionFallbackKeys.anonKey)
                UserDefaults.standard.removeObject(forKey: "supabase_url")
                UserDefaults.standard.removeObject(forKey: "supabase_anon_key")
                return
            }
            shouldDisconnectRealtime = true
            tokenGeneration += 1
            activeRefreshID = nil
            oldRefreshTask = activeRefreshTask
            activeRefreshTask = nil
            _supabaseUrl = cleanUrl
            _supabaseAnonKey = cleanKey
            _accessToken = cleanToken
            _refreshToken = nil
            _tokenExpiresAt = nil

            // Persist inside the state lock so concurrent session writes cannot reorder keychain updates.
            persistSessionSecret(cleanUrl, keychainKey: "supabase_url", fallbackKey: SessionFallbackKeys.url)
            persistSessionSecret(cleanKey, keychainKey: "supabase_anon_key", fallbackKey: SessionFallbackKeys.anonKey)
            if let t = cleanToken, !t.isEmpty {
                persistSessionSecret(t, keychainKey: "supabase_access_token", fallbackKey: SessionFallbackKeys.accessToken)
            } else {
                deleteSessionSecret(keychainKey: "supabase_access_token", fallbackKey: SessionFallbackKeys.accessToken)
            }
            deleteSessionSecret(keychainKey: "supabase_refresh_token", fallbackKey: SessionFallbackKeys.refreshToken)
            deleteSessionSecret(keychainKey: "supabase_token_expires_at", fallbackKey: SessionFallbackKeys.expiry)
            UserDefaults.standard.removeObject(forKey: "supabase_url")
            UserDefaults.standard.removeObject(forKey: "supabase_anon_key")
            UserDefaults.standard.removeObject(forKey: "supabase_access_token")
        }
        oldRefreshTask?.cancel()
        if shouldDisconnectRealtime {
            Task { @MainActor in
                SupabaseRealtimeService.shared.disconnect()
            }
        }
    }
    
    internal func storeSession(accessToken: String, refreshToken: String?, expiresIn: Double?) {
        let expiry: Date? = expiresIn.flatMap { $0 > 0 ? Date().addingTimeInterval($0) : nil }
        var taskToCancel: Task<Void, Never>? = nil
        withStateLock {
            tokenGeneration += 1
            activeRefreshID = nil
            taskToCancel = activeRefreshTask
            activeRefreshTask = nil
            _accessToken = accessToken
            if let refresh = refreshToken, !refresh.isEmpty {
                _refreshToken = refresh
            } else {
                _refreshToken = nil
            }
            _tokenExpiresAt = expiry

            persistSessionSecret(accessToken, keychainKey: "supabase_access_token", fallbackKey: SessionFallbackKeys.accessToken)
            UserDefaults.standard.removeObject(forKey: "supabase_access_token")
            if let refresh = refreshToken, !refresh.isEmpty {
                persistSessionSecret(refresh, keychainKey: "supabase_refresh_token", fallbackKey: SessionFallbackKeys.refreshToken)
            } else {
                deleteSessionSecret(keychainKey: "supabase_refresh_token", fallbackKey: SessionFallbackKeys.refreshToken)
            }
            if let expiry {
                persistSessionSecret(String(expiry.timeIntervalSince1970), keychainKey: "supabase_token_expires_at", fallbackKey: SessionFallbackKeys.expiry)
            } else {
                deleteSessionSecret(keychainKey: "supabase_token_expires_at", fallbackKey: SessionFallbackKeys.expiry)
            }
        }
        taskToCancel?.cancel()
    }

    internal func parseSessionPayload(_ data: Data) -> (access: String, refresh: String?, expiresIn: Double?)? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let token = json["access_token"] as? String, !token.isEmpty else { return nil }
        let refresh = json["refresh_token"] as? String
        let expiresIn = (json["expires_in"] as? NSNumber)?.doubleValue ?? Double(json["expires_in"] as? String ?? "")
        return (token, refresh, expiresIn)
    }

    private func persistSessionSecret(_ value: String, keychainKey: String, fallbackKey: String) {
        if KeychainManager.set(value, forKey: keychainKey) {
            UserDefaults.standard.removeObject(forKey: fallbackKey)
        } else {
            UserDefaults.standard.set(value, forKey: fallbackKey)
        }
    }

    private func deleteSessionSecret(keychainKey: String, fallbackKey: String) {
        KeychainManager.delete(forKey: keychainKey)
        UserDefaults.standard.removeObject(forKey: fallbackKey)
    }

    private func clearSessionStorage() {
        deleteSessionSecret(keychainKey: "supabase_access_token", fallbackKey: SessionFallbackKeys.accessToken)
        deleteSessionSecret(keychainKey: "supabase_refresh_token", fallbackKey: SessionFallbackKeys.refreshToken)
        deleteSessionSecret(keychainKey: "supabase_token_expires_at", fallbackKey: SessionFallbackKeys.expiry)
        UserDefaults.standard.removeObject(forKey: "supabase_access_token")
    }

    internal func clearSession(disconnectRealtime: Bool = true) {
        var taskToCancel: Task<Void, Never>? = nil
        withStateLock {
            tokenGeneration += 1
            activeRefreshID = nil
            taskToCancel = activeRefreshTask
            activeRefreshTask = nil
            _accessToken = nil
            _refreshToken = nil
            _tokenExpiresAt = nil
            clearSessionStorage()
        }
        taskToCancel?.cancel()
        if disconnectRealtime {
            Task { @MainActor in
                SupabaseRealtimeService.shared.disconnect()
            }
        }
    }

    /// Refreshes the Supabase access token using the stored refresh token.
    /// Concurrent callers share a single in-flight refresh because refresh tokens rotate on use.
    public func refreshSessionIfNeeded(force: Bool = false) async {
        guard isConfigured else { return }

        let taskToAwait: Task<Void, Never>? = withStateLock {
            if let existing = activeRefreshTask {
                return existing
            }
            if !force, let expiry = _tokenExpiresAt, expiry > Date().addingTimeInterval(60) {
                return nil
            }
            guard let refresh = _refreshToken?.trimmingCharacters(in: .whitespacesAndNewlines), !refresh.isEmpty else {
                return nil
            }
            let generation = tokenGeneration
            let refreshID = UUID()
            let baseUrl = _supabaseUrl
            let anonKey = _supabaseAnonKey
            let task = Task.detached(priority: .utility) { [weak self] in
                guard let self else { return }
                await self.performTokenRefresh(
                    refreshToken: refresh,
                    expectedGeneration: generation,
                    refreshID: refreshID,
                    baseUrl: baseUrl,
                    anonKey: anonKey
                )
            }
            activeRefreshID = refreshID
            activeRefreshTask = task
            return task
        }

        if let taskToAwait {
            await taskToAwait.value
        }
    }

    private func finishTokenRefresh(refreshID: UUID) {
        withStateLock {
            if activeRefreshID == refreshID {
                activeRefreshTask = nil
                activeRefreshID = nil
            }
        }
    }

    private func performTokenRefresh(
        refreshToken: String,
        expectedGeneration: Int,
        refreshID: UUID,
        baseUrl: String,
        anonKey: String
    ) async {
        defer { finishTokenRefresh(refreshID: refreshID) }

        guard let normalizedBase = Self.normalizeAndValidateHTTPSURL(baseUrl),
              var components = URLComponents(string: "\(normalizedBase)/auth/v1/token") else {
            AppLogger.warning("Supabase token refresh skipped: invalid HTTPS project URL.")
            return
        }
        components.queryItems = [URLQueryItem(name: "grant_type", value: "refresh_token")]
        guard let url = components.url else {
            AppLogger.warning("Supabase token refresh skipped: invalid token URL.")
            return
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 30
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(anonKey, forHTTPHeaderField: "apikey")
        request.httpBody = try? JSONSerialization.data(withJSONObject: ["refresh_token": refreshToken])

        do {
            let (data, response) = try await session.data(for: request)
            guard !Task.isCancelled else { return }
            guard let http = response as? HTTPURLResponse else { return }

            if (200...299).contains(http.statusCode), let parsed = parseSessionPayload(data) {
                let expiry: Date? = parsed.expiresIn.flatMap { $0 > 0 ? Date().addingTimeInterval($0) : nil }
                let applied: Bool = withStateLock {
                    guard tokenGeneration == expectedGeneration, activeRefreshID == refreshID else {
                        return false
                    }
                    _accessToken = parsed.access
                    if let newRefresh = parsed.refresh, !newRefresh.isEmpty {
                        _refreshToken = newRefresh
                    }
                    _tokenExpiresAt = expiry
                    tokenGeneration += 1
                    activeRefreshID = nil
                    activeRefreshTask = nil

                    // Persist inside the state lock so a logout/new login cannot be overwritten by a stale refresh.
                    persistSessionSecret(parsed.access, keychainKey: "supabase_access_token", fallbackKey: SessionFallbackKeys.accessToken)
                    if let newRefresh = parsed.refresh, !newRefresh.isEmpty {
                        persistSessionSecret(newRefresh, keychainKey: "supabase_refresh_token", fallbackKey: SessionFallbackKeys.refreshToken)
                    }
                    if let expiry {
                        persistSessionSecret(String(expiry.timeIntervalSince1970), keychainKey: "supabase_token_expires_at", fallbackKey: SessionFallbackKeys.expiry)
                    } else {
                        deleteSessionSecret(keychainKey: "supabase_token_expires_at", fallbackKey: SessionFallbackKeys.expiry)
                    }
                    return true
                }
                guard applied else {
                    AppLogger.info("Supabase token refresh result ignored because the session changed while refreshing.")
                    return
                }
                return
            }

            if http.statusCode == 400 || http.statusCode == 401 {
                if invalidateSessionIfCurrent(expectedGeneration: expectedGeneration, refreshID: refreshID) {
                    AppLogger.warning("Supabase refresh token rejected (HTTP \(http.statusCode)); signing out session.")
                } else {
                    AppLogger.info("Supabase refresh rejection ignored because a newer session is active.")
                }
            } else {
                AppLogger.warning("Supabase token refresh failed with HTTP \(http.statusCode).")
            }
        } catch {
            if !Task.isCancelled {
                AppLogger.warning("Supabase token refresh error: \(error.localizedDescription)")
            }
        }
    }

    /// Clears the session only when no newer login/logout/refresh replaced it while this refresh was in flight.
    private func invalidateSessionIfCurrent(expectedGeneration: Int, refreshID: UUID) -> Bool {
        let shouldClear: Bool = withStateLock {
            guard tokenGeneration == expectedGeneration, activeRefreshID == refreshID else {
                return false
            }
            tokenGeneration += 1
            activeRefreshID = nil
            activeRefreshTask = nil
            _accessToken = nil
            _refreshToken = nil
            _tokenExpiresAt = nil
            clearSessionStorage()
            return true
        }
        guard shouldClear else { return false }
        Task { @MainActor in
            SupabaseRealtimeService.shared.disconnect()
        }
        return true
    }

    /// Applies the publishable/anon key only to `apikey` and the user access token only to `Authorization`.
    private func applyAuthHeaders(to request: inout URLRequest) {
        withStateLock {
            let key = _supabaseAnonKey.trimmingCharacters(in: .whitespacesAndNewlines)
            if !key.isEmpty {
                request.setValue(key, forHTTPHeaderField: "apikey")
            }
            if let jwt = _accessToken?.trimmingCharacters(in: .whitespacesAndNewlines), !jwt.isEmpty {
                request.setValue("Bearer \(jwt)", forHTTPHeaderField: "Authorization")
            } else {
                request.setValue(nil, forHTTPHeaderField: "Authorization")
            }
        }
    }

    /// Executes a request, attaching the latest bearer token, refreshing it when needed,
    /// and retrying once after a 401 when a refresh token is available.
    internal func performRequest(_ original: URLRequest, refreshOn401: Bool = true) async throws -> (Data, URLResponse) {
        if refreshOn401 {
            await refreshSessionIfNeeded()
        }
        var request = original
        applyAuthHeaders(to: &request)
        var (data, response) = try await session.data(for: request)
        if refreshOn401, (response as? HTTPURLResponse)?.statusCode == 401 {
            let hasRefresh: Bool = withStateLock {
                guard let refresh = _refreshToken?.trimmingCharacters(in: .whitespacesAndNewlines) else { return false }
                return !refresh.isEmpty
            }
            if hasRefresh {
                await refreshSessionIfNeeded(force: true)
                applyAuthHeaders(to: &request)
                (data, response) = try await session.data(for: request)
            }
            if (response as? HTTPURLResponse)?.statusCode == 401, !hasRefresh {
                clearSession(disconnectRealtime: true)
            }
        }
        return (data, response)
    }

    internal func makeRequest(endpoint: String, method: String = "GET", body: Data? = nil, preferMerge: Bool = false) throws -> URLRequest {
        guard let baseUrl = Self.normalizeAndValidateHTTPSURL(supabaseUrl),
              let url = URL(string: "\(baseUrl)/rest/v1/\(endpoint)") else {
            throw SupabaseError.invalidUrl
        }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = 45
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        applyAuthHeaders(to: &request)
        
        if preferMerge {
            request.setValue("resolution=merge-duplicates", forHTTPHeaderField: "Prefer")
        }
        
        request.httpBody = body
        return request
    }
}
