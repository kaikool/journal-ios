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

    internal let session = URLSession.shared

    private func withStateLock<T>(_ body: () -> T) -> T {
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
            guard let token = _accessToken?.trimmingCharacters(in: .whitespacesAndNewlines) else { return false }
            return !token.isEmpty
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
        
        let savedUrl = kcUrl.isEmpty ? (UserDefaults.standard.string(forKey: "supabase_url") ?? "") : kcUrl
        let savedKey = kcKey.isEmpty ? (UserDefaults.standard.string(forKey: "supabase_anon_key") ?? "") : kcKey
        let savedToken = kcToken ?? UserDefaults.standard.string(forKey: "supabase_access_token")
        
        // Migrate legacy plain text to Keychain and remove from unencrypted UserDefaults
        if !savedUrl.isEmpty && kcUrl.isEmpty {
            if Self.normalizeAndValidateHTTPSURL(savedUrl) != nil {
                KeychainManager.set(savedUrl, forKey: "supabase_url")
            } else {
                AppLogger.warning("Supabase: Ignoring legacy stored URL because HTTPS is required.")
            }
            UserDefaults.standard.removeObject(forKey: "supabase_url")
        }
        if !savedKey.isEmpty && kcKey.isEmpty {
            if Self.isSecretKey(savedKey) {
                AppLogger.warning("Supabase: Refusing to migrate a secret key from legacy storage.")
            } else {
                KeychainManager.set(Self.normalizeAnonKey(savedKey), forKey: "supabase_anon_key")
            }
            UserDefaults.standard.removeObject(forKey: "supabase_anon_key")
        }
        if let t = savedToken, kcToken == nil {
            KeychainManager.set(t, forKey: "supabase_access_token")
        }
        // Legacy plaintext copies are never retained once read.
        UserDefaults.standard.removeObject(forKey: "supabase_url")
        UserDefaults.standard.removeObject(forKey: "supabase_anon_key")
        UserDefaults.standard.removeObject(forKey: "supabase_access_token")
        
        let candidateUrl = Self.normalizeAndValidateHTTPSURL(savedUrl) ?? Self.defaultSupabaseUrl
        let candidateKey = savedKey.isEmpty ? Self.defaultSupabaseAnonKey : savedKey
        self._supabaseUrl = Self.normalizeAndValidateHTTPSURL(candidateUrl) ?? ""
        if !candidateKey.isEmpty && Self.isSecretKey(candidateKey) {
            AppLogger.warning("Supabase: Refusing to load a secret key into the client configuration.")
            self._supabaseAnonKey = ""
        } else {
            self._supabaseAnonKey = Self.normalizeAnonKey(candidateKey)
        }
        self._accessToken = savedToken
        self._refreshToken = kcRefresh
        if let expiryStr = kcExpiry, let ts = Double(expiryStr) {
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
        let trimmedToken = token?.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanToken: String? = (trimmedToken?.isEmpty ?? true) ? nil : trimmedToken

        var oldRefreshTask: Task<Void, Never>? = nil
        withStateLock {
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
            KeychainManager.set(cleanUrl, forKey: "supabase_url")
            KeychainManager.set(cleanKey, forKey: "supabase_anon_key")
            if let t = cleanToken, !t.isEmpty {
                KeychainManager.set(t, forKey: "supabase_access_token")
            } else {
                KeychainManager.delete(forKey: "supabase_access_token")
            }
            KeychainManager.delete(forKey: "supabase_refresh_token")
            KeychainManager.delete(forKey: "supabase_token_expires_at")
            UserDefaults.standard.removeObject(forKey: "supabase_url")
            UserDefaults.standard.removeObject(forKey: "supabase_anon_key")
            UserDefaults.standard.removeObject(forKey: "supabase_access_token")
        }
        oldRefreshTask?.cancel()
    }
    
    private func storeSession(accessToken: String, refreshToken: String?, expiresIn: Double?) {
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

            KeychainManager.set(accessToken, forKey: "supabase_access_token")
            UserDefaults.standard.removeObject(forKey: "supabase_access_token")
            if let refresh = refreshToken, !refresh.isEmpty {
                KeychainManager.set(refresh, forKey: "supabase_refresh_token")
            } else {
                KeychainManager.delete(forKey: "supabase_refresh_token")
            }
            if let expiry {
                KeychainManager.set(String(expiry.timeIntervalSince1970), forKey: "supabase_token_expires_at")
            } else {
                KeychainManager.delete(forKey: "supabase_token_expires_at")
            }
        }
        taskToCancel?.cancel()
    }

    private func parseSessionPayload(_ data: Data) -> (access: String, refresh: String?, expiresIn: Double?)? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let token = json["access_token"] as? String, !token.isEmpty else { return nil }
        let refresh = json["refresh_token"] as? String
        let expiresIn = (json["expires_in"] as? NSNumber)?.doubleValue ?? Double(json["expires_in"] as? String ?? "")
        return (token, refresh, expiresIn)
    }

    private func clearSessionStorage() {
        KeychainManager.delete(forKey: "supabase_access_token")
        KeychainManager.delete(forKey: "supabase_refresh_token")
        KeychainManager.delete(forKey: "supabase_token_expires_at")
        UserDefaults.standard.removeObject(forKey: "supabase_access_token")
    }

    private func clearSession(disconnectRealtime: Bool = true) {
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
                    KeychainManager.set(parsed.access, forKey: "supabase_access_token")
                    if let newRefresh = parsed.refresh, !newRefresh.isEmpty {
                        KeychainManager.set(newRefresh, forKey: "supabase_refresh_token")
                    }
                    if let expiry {
                        KeychainManager.set(String(expiry.timeIntervalSince1970), forKey: "supabase_token_expires_at")
                    } else {
                        KeychainManager.delete(forKey: "supabase_token_expires_at")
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

    // MARK: - PostgREST Filter & Delete Helpers

    /// Builds a percent-encoded `column=eq.value` filter.
    internal func eqFilter(_ column: String, _ value: String) -> String {
        "\(column)=eq.\(PostgrestEncoding.filterValue(value))"
    }

    /// Builds a percent-encoded `column=in.(...)` filter with correctly escaped/encoded quoted values.
    internal func inFilter(_ column: String, _ values: [String]) -> String {
        "\(column)=in.(\(PostgrestEncoding.inListValues(values)))"
    }

    /// Executes a validated DELETE request; errors are propagated to the caller.
    internal func deleteRows(endpoint: String) async throws {
        let request = try makeRequest(endpoint: endpoint, method: "DELETE")
        let (data, response) = try await performRequest(request)
        try validateResponse(response, data: data, endpoint: endpoint)
    }

    /// Deletes optional audit payload rows, tolerating only missing-table or RLS restrictions.
    internal func deleteOptionalAuditRows(endpoint: String) async throws {
        do {
            try await deleteRows(endpoint: endpoint)
        } catch let error as SupabaseError {
            switch error {
            case .tableNotFound, .rlsBlocked:
                AppLogger.warning("Supabase: Skipping optional prop_audit cleanup: \(error.localizedDescription)")
            default:
                throw error
            }
        }
    }
    
    /// Validates HTTP status and parses PostgREST error messages
    internal func validateResponse(_ response: URLResponse, data: Data, endpoint: String) throws {
        guard let http = response as? HTTPURLResponse else {
            throw SupabaseError.networkError("No HTTP response received from Supabase.")
        }
        
        if (200...299).contains(http.statusCode) {
            return
        }
        
        let tableName = endpoint.components(separatedBy: "?").first ?? endpoint
        let errPayload = try? JSONDecoder().decode(PostgrestErrorPayload.self, from: data)
        let msg = errPayload?.message ?? (String(data: data, encoding: .utf8) ?? "HTTP \(http.statusCode)")
        let code = errPayload?.code
        let hint = errPayload?.hint
        
        if http.statusCode == 404 || code == "42P01" || msg.contains("does not exist") {
            throw SupabaseError.tableNotFound(table: tableName, message: msg)
        } else if http.statusCode == 401 || code == "PGRST301" {
            throw SupabaseError.unauthorized(message: msg)
        } else if http.statusCode == 403 || msg.contains("row-level security") {
            throw SupabaseError.rlsBlocked(table: tableName, message: msg)
        } else {
            throw SupabaseError.postgrestError(statusCode: http.statusCode, code: code, message: msg, hint: hint)
        }
    }
    
    internal var jsonDecoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .useDefaultKeys
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            if let dateStr = try? container.decode(String.self) {
                if let d = FlexibleDateParser.parse(dateStr) {
                    return d
                }
                throw DecodingError.dataCorruptedError(in: container, debugDescription: "Invalid date string: \(dateStr)")
            }
            if let timestamp = try? container.decode(Double.self) {
                if timestamp > 1_000_000_000_000 {
                    return Date(timeIntervalSince1970: timestamp / 1000.0)
                }
                return Date(timeIntervalSince1970: timestamp)
            }
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Unsupported date value")
        }
        return decoder
    }
    
    internal var jsonEncoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .useDefaultKeys
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }
    
    /// Resilient array decoding supporting both arrays and single JSON objects.
    /// Throws when the payload is not valid JSON for `T` so sync never mistakes a corrupt response for an empty table.
    public func decodeArray<T: Decodable>(_ type: T.Type, from data: Data) throws -> [T] {
        if data.isEmpty { return [] }
        if let str = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
           str == "null" || str == "[]" || str.isEmpty {
            return []
        }
        
        // Try standard array decoding
        if let decoded = try? jsonDecoder.decode([T].self, from: data) {
            return decoded
        }
        
        // Try single object decoding wrapped into array
        if let singleItem = try? jsonDecoder.decode(T.self, from: data) {
            return [singleItem]
        }
        
        // Fallback to row-by-row parsing so one bad row reports a precise decoding error
        guard let jsonArray = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            throw SupabaseError.decodingError("Expected a JSON array for \(T.self), received: \(String(data: data, encoding: .utf8)?.prefix(200) ?? "<binary>")")
        }
        
        var results: [T] = []
        results.reserveCapacity(jsonArray.count)
        for itemDict in jsonArray {
            do {
                let itemData = try JSONSerialization.data(withJSONObject: itemDict)
                let item = try jsonDecoder.decode(T.self, from: itemData)
                results.append(item)
            } catch {
                throw SupabaseError.decodingError("Invalid row of \(T.self): \(error.localizedDescription)")
            }
        }
        return results
    }
    
    /// Fetches every row of a PostgREST collection using limit/offset pagination with a stable order.
    /// Continues until an empty page so server-side `max_rows` smaller than `batchSize` does not truncate data.
    internal func fetchPaginated<T: Decodable>(
        _ type: T.Type,
        baseEndpoint: String,
        order: String,
        batchSize: Int = 1000,
        maxPages: Int = 2_000
    ) async throws -> [T] {
        guard isConfigured else { return [] }
        let safeBatchSize = max(1, batchSize)
        let safeMaxPages = max(1, maxPages)
        var results: [T] = []
        var offset = 0
        var page = 0
        while page < safeMaxPages {
            let separator = baseEndpoint.contains("?") ? "&" : "?"
            let endpoint = "\(baseEndpoint)\(separator)select=*&limit=\(safeBatchSize)&offset=\(offset)&order=\(order)"
            let request = try makeRequest(endpoint: endpoint)
            let (data, response) = try await performRequest(request)
            try validateResponse(response, data: data, endpoint: endpoint)
            let records = try decodeArray(type, from: data)
            if records.isEmpty { break }
            results.append(contentsOf: records)
            offset += records.count
            page += 1
        }
        if page >= safeMaxPages {
            AppLogger.warning("Supabase: fetchPaginated reached max-page guard (\(safeMaxPages)) for '\(baseEndpoint)'; results may be truncated.")
        }
        return results
    }

    // MARK: - PostgREST Batching & Dynamic Schema Resilience
    
    /// Tracks missing columns reported by PostgREST schema cache to strip them automatically in fallback retries
    private var missingColumnsByEndpoint: [String: Set<String>] = [:]
    
    internal func extractMissingColumn(from message: String) -> String? {
        // e.g. "Could not find the 'swap' column of 'trades' in the schema cache"
        let pattern = #"Could not find the '([^']+)' column"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: message, range: NSRange(message.startIndex..., in: message)),
              let range = Range(match.range(at: 1), in: message) else {
            return nil
        }
        return String(message[range])
    }
    
    /// Normalizes a JSON dictionary array so that every object has the exact same set of keys (with NSNull for nil values)
    internal func normalizeJsonArrayForPostgrest(_ jsonArray: [[String: Any]]) throws -> Data {
        guard !jsonArray.isEmpty else { return Data("[]".utf8) }
        
        var allKeys = Set<String>()
        for dict in jsonArray {
            for key in dict.keys {
                allKeys.insert(key)
            }
        }
        
        var normalizedArray: [[String: Any]] = []
        normalizedArray.reserveCapacity(jsonArray.count)
        for var dict in jsonArray {
            for key in allKeys {
                if dict[key] == nil {
                    dict[key] = NSNull()
                }
            }
            normalizedArray.append(dict)
        }
        
        return try JSONSerialization.data(withJSONObject: normalizedArray, options: [])
    }
    
    /// Encodes and normalizes a batch of records for PostgREST bulk upsert
    internal func encodeNormalizedBatch<T: Encodable>(_ items: [T]) throws -> Data {
        let rawData = try jsonEncoder.encode(items)
        guard let jsonArray = try JSONSerialization.jsonObject(with: rawData, options: []) as? [[String: Any]],
              !jsonArray.isEmpty else {
            return rawData
        }
        return try normalizeJsonArrayForPostgrest(jsonArray)
    }
    
    /// Executes bulk upsert in chunks of 200 items, with automatic schema-resilient column stripping
    /// when remote Supabase database is missing new schema columns (e.g. 'swap').
    internal func upsertBatches<T: Encodable>(endpoint: String, items: [T], batchSize: Int = 200) async throws {
        guard isConfigured, !items.isEmpty else { return }
        
        let endpointName = endpoint.components(separatedBy: "?").first ?? endpoint
        let chunks = stride(from: 0, to: items.count, by: batchSize).map {
            Array(items[$0..<min($0 + batchSize, items.count)])
        }
        
        for chunk in chunks {
            let rawData = try jsonEncoder.encode(chunk)
            guard var jsonArray = try JSONSerialization.jsonObject(with: rawData, options: []) as? [[String: Any]] else {
                continue
            }
            
            // 1. Strip known missing columns for this endpoint from previous schema cache misses
            if let knownMissing = withStateLock({ missingColumnsByEndpoint[endpointName] }) {
                for i in jsonArray.indices {
                    for col in knownMissing {
                        jsonArray[i].removeValue(forKey: col)
                    }
                }
            }
            
            // 2. Post batch with dynamic fallback retry on column schema cache miss
            var retryCount = 0
            while retryCount < 5 {
                let body = try normalizeJsonArrayForPostgrest(jsonArray)
                let request = try makeRequest(endpoint: endpoint, method: "POST", body: body, preferMerge: true)
                let (data, response) = try await performRequest(request)
                
                do {
                    try validateResponse(response, data: data, endpoint: endpoint)
                    break // Successfully synced batch
                } catch {
                    let errMsg = error.localizedDescription
                    if let missingCol = extractMissingColumn(from: errMsg), retryCount < 5 {
                        AppLogger.warning("Supabase: Remote table '\(endpointName)' is missing column '\(missingCol)'. Stripping from payload and retrying...")
                        withStateLock {
                            if missingColumnsByEndpoint[endpointName] == nil {
                                missingColumnsByEndpoint[endpointName] = Set<String>()
                            }
                            missingColumnsByEndpoint[endpointName]?.insert(missingCol)
                        }
                        for i in jsonArray.indices {
                            jsonArray[i].removeValue(forKey: missingCol)
                        }
                        retryCount += 1
                        continue
                    } else if endpointName == "prop_audit" && (errMsg.contains("row-level security") || errMsg.contains("RLS") || errMsg.contains("403")) {
                        // Tolerate remote prop_audit RLS restriction without aborting the sync
                        AppLogger.warning("Supabase: prop_audit skipped due to remote RLS policy: \(errMsg)")
                        break
                    } else {
                        throw error
                    }
                }
            }
        }
    }
    
    // MARK: - Health Check & Diagnostics
    
    public func pingConnection() async throws -> (success: Bool, message: String) {
        guard isConfigured else {
            return (false, "Please provide a valid HTTPS Supabase Project URL and anon/publishable key (secret keys are rejected).")
        }
        guard let baseUrl = Self.normalizeAndValidateHTTPSURL(supabaseUrl) else {
            return (false, "Invalid Project URL format: HTTPS is required.")
        }
        let anonKey = supabaseAnonKey
        
        // Check Auth service health endpoint (apikey only; never send the anon key as a Bearer token)
        guard let authSettingsUrl = URL(string: "\(baseUrl)/auth/v1/settings") else {
            return (false, "Invalid Project URL format: \(supabaseUrl)")
        }
        
        var authReq = URLRequest(url: authSettingsUrl)
        authReq.httpMethod = "GET"
        authReq.timeoutInterval = 10
        authReq.setValue(anonKey, forHTTPHeaderField: "apikey")
        
        do {
            let (authData, authResp) = try await session.data(for: authReq)
            guard let authHttp = authResp as? HTTPURLResponse else {
                return (false, "No network response received from Supabase.")
            }
            
            if authHttp.statusCode == 401 {
                return (false, "Error 401: Invalid Anon Key for this Project URL. Check Supabase Dashboard -> Project Settings -> API.")
            }
            
            if !(200...299).contains(authHttp.statusCode) {
                let errStr = String(data: authData, encoding: .utf8) ?? ""
                return (false, "Supabase HTTP error \(authHttp.statusCode): \(errStr)")
            }
        } catch {
            return (false, "Cannot connect to Project URL: \(error.localizedDescription). Please check your network connection or URL.")
        }
        
        // Check PostgREST API access and schema presence
        guard let restUrl = URL(string: "\(baseUrl)/rest/v1/accounts?select=id&limit=1") else {
            return (false, "PostgREST URL is not properly formatted.")
        }
        
        var restReq = URLRequest(url: restUrl)
        restReq.httpMethod = "GET"
        restReq.timeoutInterval = 10
        restReq.setValue(anonKey, forHTTPHeaderField: "apikey")
        if let jwt = accessToken?.trimmingCharacters(in: .whitespacesAndNewlines), !jwt.isEmpty {
            restReq.setValue("Bearer \(jwt)", forHTTPHeaderField: "Authorization")
        } else {
            restReq.setValue(nil, forHTTPHeaderField: "Authorization")
        }
        
        do {
            let (restData, restResp) = try await session.data(for: restReq)
            guard let restHttp = restResp as? HTTPURLResponse else {
                return (false, "No response received from PostgREST server.")
            }
            
            if (200...299).contains(restHttp.statusCode) {
                return (true, "Supabase connection verified successfully! 'accounts' table and schema are ready to sync.")
            } else if restHttp.statusCode == 404 {
                let err = try? JSONDecoder().decode(PostgrestErrorPayload.self, from: restData)
                if err?.code == "42P01" || (err?.message?.contains("does not exist") ?? true) {
                    return (true, "URL and Anon Key authenticated successfully! Database is missing 'accounts' table (Code 42P01). Click 'Copy Schema SQL' and execute in Supabase SQL Editor.")
                }
                return (false, "'accounts' table not found: \(err?.message ?? "HTTP 404")")
            } else if restHttp.statusCode == 403 {
                return (true, "URL and Anon Key authenticated successfully! Row Level Security (RLS) is active. Please add RLS policies to allow access.")
            } else {
                let bodyStr = String(data: restData, encoding: .utf8) ?? ""
                return (false, "PostgREST returned HTTP \(restHttp.statusCode): \(bodyStr)")
            }
        } catch {
            return (false, "PostgREST check error: \(error.localizedDescription)")
        }
    }
    
    /// Verifies whether core database tables exist in Supabase
    public func checkDatabaseTables() async -> (allExist: Bool, missing: [String]) {
        let tables = ["accounts", "trades", "executions", "playbooks", "prop_accounts"]
        var missing: [String] = []
        
        for table in tables {
            do {
                let req = try makeRequest(endpoint: "\(table)?limit=1")
                let (data, response) = try await performRequest(req)
                if let http = response as? HTTPURLResponse, http.statusCode == 404 {
                    missing.append(table)
                } else if let http = response as? HTTPURLResponse, http.statusCode >= 400 {
                    let err = try? JSONDecoder().decode(PostgrestErrorPayload.self, from: data)
                    if err?.code == "42P01" || (err?.message?.contains("does not exist") ?? false) {
                        missing.append(table)
                    }
                }
            } catch {
                missing.append(table)
            }
        }
        
        return (missing.isEmpty, missing)
    }
    
    // MARK: - Auth Operations
    
    public func loginWithEmail(email: String, password: String) async throws -> String {
        guard isConfigured else { throw SupabaseError.notConfigured }
        guard let baseUrl = Self.normalizeAndValidateHTTPSURL(supabaseUrl),
              var components = URLComponents(string: "\(baseUrl)/auth/v1/token") else {
            throw SupabaseError.invalidUrl
        }
        components.queryItems = [URLQueryItem(name: "grant_type", value: "password")]
        guard let url = components.url else {
            throw SupabaseError.invalidUrl
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(supabaseAnonKey, forHTTPHeaderField: "apikey")
        
        let payload = ["email": email.trimmingCharacters(in: .whitespacesAndNewlines), "password": password]
        request.httpBody = try JSONSerialization.data(withJSONObject: payload)
        
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw SupabaseError.networkError("No response received from Supabase.")
        }
        
        guard (200...299).contains(http.statusCode) else {
            let errJson = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            let errMsg = errJson?["error_description"] as? String ?? errJson?["msg"] as? String ?? "Login failed (HTTP \(http.statusCode))"
            throw SupabaseError.unauthorized(message: errMsg)
        }
        
        guard let parsed = parseSessionPayload(data) else {
            throw SupabaseError.unauthorized(message: "Access token not found in response.")
        }
        
        storeSession(accessToken: parsed.access, refreshToken: parsed.refresh, expiresIn: parsed.expiresIn)
        return parsed.access
    }
    
    public func logout() {
        clearSession(disconnectRealtime: true)
    }
    
    // MARK: - Web OAuth Login Helper
    
    private func randomUrlSafeString(byteCount: Int = 48) -> String {
        var bytes = [UInt8](repeating: 0, count: byteCount)
        _ = SecRandomCopyBytes(kSecRandomDefault, byteCount, &bytes)
        return Data(bytes).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    /// Initiates PKCE OAuth web flow with external identity providers
    @MainActor
    public func startWebOAuthLogin(provider: String = "google") async throws -> String {
        guard isConfigured, let baseUrl = Self.normalizeAndValidateHTTPSURL(supabaseUrl) else {
            throw SupabaseError.notConfigured
        }
        let callbackScheme = "tradejournal"
        let codeVerifier = randomUrlSafeString()
        let state = randomUrlSafeString(byteCount: 24)
        let challengeData = SHA256.hash(data: Data(codeVerifier.utf8))
        let codeChallenge = Data(challengeData).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")

        var components = URLComponents(string: "\(baseUrl)/auth/v1/authorize")
        components?.queryItems = [
            URLQueryItem(name: "provider", value: provider),
            URLQueryItem(name: "redirect_to", value: "\(callbackScheme)://auth-callback"),
            URLQueryItem(name: "code_challenge", value: codeChallenge),
            URLQueryItem(name: "code_challenge_method", value: "s256"),
            URLQueryItem(name: "state", value: state)
        ]
        guard let authUrl = components?.url else { throw SupabaseError.invalidUrl }
        
        let callbackUrl = try await WebAuthHelper.shared.startSession(url: authUrl, callbackScheme: callbackScheme)
        
        let queryItems = URLComponents(url: callbackUrl, resolvingAgainstBaseURL: false)?.queryItems ?? []
        var params: [String: String] = [:]
        for item in queryItems {
            params[item.name] = item.value ?? ""
        }
        if let fragment = callbackUrl.fragment, !fragment.isEmpty {
            for item in fragment.components(separatedBy: "&") {
                let pair = item.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
                if pair.count == 2 {
                    let key = String(pair[0]).removingPercentEncoding ?? String(pair[0])
                    let val = String(pair[1]).removingPercentEncoding ?? String(pair[1])
                    params[key] = val
                }
            }
        }
        
        if let errDesc = params["error_description"] ?? params["error"] {
            throw SupabaseError.unauthorized(message: errDesc.removingPercentEncoding ?? errDesc)
        }
        guard params["state"] == state else {
            throw SupabaseError.unauthorized(message: "OAuth state mismatch. Please try signing in again.")
        }

        // Preferred PKCE authorization code exchange
        if let code = params["code"], !code.isEmpty {
            guard let tokenUrl = URL(string: "\(baseUrl)/auth/v1/token?grant_type=pkce") else {
                throw SupabaseError.invalidUrl
            }
            var request = URLRequest(url: tokenUrl)
            request.httpMethod = "POST"
            request.timeoutInterval = 30
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.setValue(supabaseAnonKey, forHTTPHeaderField: "apikey")
            request.httpBody = try JSONSerialization.data(withJSONObject: [
                "auth_code": code,
                "code_verifier": codeVerifier
            ])
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                throw SupabaseError.networkError("No response received from Supabase.")
            }
            guard (200...299).contains(http.statusCode), let parsed = parseSessionPayload(data) else {
                let errJson = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
                let errMsg = errJson?["error_description"] as? String ?? errJson?["msg"] as? String ?? "OAuth token exchange failed (HTTP \(http.statusCode))"
                throw SupabaseError.unauthorized(message: errMsg)
            }
            storeSession(accessToken: parsed.access, refreshToken: parsed.refresh, expiresIn: parsed.expiresIn)
            return parsed.access
        }
        
        // Legacy implicit flow fallback
        guard let token = params["access_token"], !token.isEmpty else {
            throw SupabaseError.unauthorized(message: "Access token not present in callback URL.")
        }
        let refresh = params["refresh_token"]
        let expires = Double(params["expires_in"] ?? "")
        storeSession(accessToken: token, refreshToken: refresh, expiresIn: expires)
        return token
    }
}
