import Foundation
import CryptoKit
import Security

// MARK: - Supabase Health Checks & Authentication

extension SupabaseService {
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
        
        // Refresh an expired access token before probing PostgREST. RLS is per authenticated user,
        // so probing table endpoints with only the anon key would return 401/42501 permission denied.
        await refreshSessionIfNeeded()
        guard let jwt = accessToken?.trimmingCharacters(in: .whitespacesAndNewlines), !jwt.isEmpty else {
            return (true, "Supabase URL and Anon Key are valid. Sign in to enable cloud sync.")
        }

        // Check PostgREST API access and schema presence using the authenticated session
        guard let restUrl = URL(string: "\(baseUrl)/rest/v1/accounts?select=id&limit=1") else {
            return (false, "PostgREST URL is not properly formatted.")
        }
        
        var restReq = URLRequest(url: restUrl)
        restReq.httpMethod = "GET"
        restReq.timeoutInterval = 10
        restReq.setValue(anonKey, forHTTPHeaderField: "apikey")
        restReq.setValue("Bearer \(jwt)", forHTTPHeaderField: "Authorization")
        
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
            } else if restHttp.statusCode == 401 || restHttp.statusCode == 403 {
                let err = try? JSONDecoder().decode(PostgrestErrorPayload.self, from: restData)
                let detail = err?.message ?? String(data: restData, encoding: .utf8) ?? "HTTP \(restHttp.statusCode)"
                if restHttp.statusCode == 401 {
                    return (true, "Supabase URL and Anon Key are valid, but your session needs to be refreshed. Sign in again to sync.")
                }
                return (false, "PostgREST blocked access to 'accounts' (HTTP \(restHttp.statusCode)): \(detail). Check RLS policies and table grants for the authenticated role.")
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
    
    internal func randomUrlSafeString(byteCount: Int = 48) -> String {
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
