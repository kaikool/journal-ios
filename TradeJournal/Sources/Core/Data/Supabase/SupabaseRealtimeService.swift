import Foundation
import Combine

/// Native WebSocket client for Supabase Realtime (Phoenix Channels v1 - Postgres Changes).
/// Streams INSERT/UPDATE/DELETE events for `accounts`, `executions`, and `trades` straight into
/// `TradeDataStore` in real time without requiring manual sync taps or external SDK dependencies.
@MainActor
public final class SupabaseRealtimeService: ObservableObject {
    public static let shared = SupabaseRealtimeService()

    public enum ConnectionState: String, Equatable {
        case disconnected
        case connecting
        case connected
        case reconnecting
    }

    @Published public private(set) var state: ConnectionState = .disconnected
    @Published public private(set) var lastEventDate: Date? = nil
    @Published public private(set) var lastError: String? = nil

    private var webSocketTask: URLSessionWebSocketTask? = nil
    private var receiveTask: Task<Void, Never>? = nil
    private var heartbeatTask: Task<Void, Never>? = nil
    private var reconnectTask: Task<Void, Never>? = nil
    private var joinRefreshTask: Task<Void, Never>? = nil
    private var connectionGeneration: Int = 0

    private var messageRef: Int = 0
    private var reconnectAttempt: Int = 0
    private var isManuallyStopped: Bool = true
    private let channelTopic = "realtime:tradejournal-live"

    private let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.waitsForConnectivity = true
        config.timeoutIntervalForRequest = 30
        return URLSession(configuration: config)
    }()

    private init() {}

    // MARK: - Public Lifecycle

    /// Opens the Realtime WebSocket connection when Supabase is configured and a user is signed in.
    public func connect() {
        let service = SupabaseService.shared
        guard service.isConfigured else {
            AppLogger.debug("SupabaseRealtime: Skipping connect (Supabase not configured).")
            if state != .disconnected { disconnect() }
            return
        }
        guard service.hasAuthenticatedSession else {
            AppLogger.debug("SupabaseRealtime: Skipping connect (no authenticated session).")
            if state != .disconnected { disconnect() }
            return
        }

        if state == .connected || state == .connecting {
            return
        }

        isManuallyStopped = false
        reconnectTask?.cancel()
        reconnectTask = nil

        guard let wsUrl = makeWebSocketURL(baseUrl: service.supabaseUrl, anonKey: service.supabaseAnonKey) else {
            lastError = "Invalid HTTPS Supabase URL for Realtime WebSocket."
            state = .disconnected
            AppLogger.error("SupabaseRealtime: Could not construct secure WebSocket URL from '\(service.supabaseUrl)'.")
            return
        }

        tearDownSocketOnly()
        connectionGeneration += 1
        let generation = connectionGeneration
        state = reconnectAttempt > 0 ? .reconnecting : .connecting
        lastError = nil

        let task = session.webSocketTask(with: wsUrl)
        self.webSocketTask = task
        task.resume()

        AppLogger.info("SupabaseRealtime: Connecting to \(wsUrl.host ?? "supabase")...")

        startHeartbeat()
        startReceiveLoop(task: task)

        // Refresh the session before joining so the join payload always carries a current access token.
        joinRefreshTask?.cancel()
        joinRefreshTask = Task { @MainActor [weak self] in
            await SupabaseService.shared.refreshSessionIfNeeded()
            guard !Task.isCancelled, let self, !self.isManuallyStopped, self.connectionGeneration == generation else {
                return
            }
            guard SupabaseService.shared.isConfigured, SupabaseService.shared.hasAuthenticatedSession,
                  let token = SupabaseService.shared.accessToken?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !token.isEmpty else {
                self.lastError = "No authenticated Supabase session for Realtime join."
                self.disconnect()
                return
            }
            self.sendJoin(accessToken: token)
        }
    }

    /// Cleanly disconnects (e.g. when app enters background or user signs out) without scheduling reconnect.
    public func disconnect() {
        isManuallyStopped = true
        reconnectAttempt = 0
        connectionGeneration += 1
        reconnectTask?.cancel()
        reconnectTask = nil
        tearDownSocketOnly()
        state = .disconnected
        AppLogger.info("SupabaseRealtime: Disconnected.")
    }

    // MARK: - Internal Helpers

    private func makeWebSocketURL(baseUrl: String, anonKey: String) -> URL? {
        guard let normalizedBase = SupabaseService.normalizeAndValidateHTTPSURL(baseUrl),
              var components = URLComponents(string: normalizedBase),
              let host = components.host, !host.isEmpty else { return nil }

        // Only HTTPS project URLs are accepted; never downgrade HTTP or allow ws/http schemes.
        guard components.scheme?.lowercased() == "https" else { return nil }
        components.scheme = "wss"

        let cleanPath = components.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        components.path = cleanPath.isEmpty ? "/realtime/v1/websocket" : "/\(cleanPath)/realtime/v1/websocket"
        components.queryItems = [
            URLQueryItem(name: "apikey", value: anonKey),
            URLQueryItem(name: "vsn", value: "1.0.0")
        ]
        return components.url
    }

    private func nextRef() -> String {
        messageRef += 1
        return String(messageRef)
    }

    private func sendJSON(_ object: [String: Any]) {
        guard let task = webSocketTask,
              let data = try? JSONSerialization.data(withJSONObject: object),
              let text = String(data: data, encoding: .utf8) else {
            return
        }
        task.send(.string(text)) { [weak self] error in
            if let error {
                Task { @MainActor [weak self] in
                    self?.handleDisconnect(reason: error.localizedDescription)
                }
            }
        }
    }

    private func sendJoin(accessToken: String?) {
        var config: [String: Any] = [
            "broadcast": ["self": false],
            "presence": ["key": ""],
            "postgres_changes": [
                ["event": "*", "schema": "public", "table": "accounts"],
                ["event": "*", "schema": "public", "table": "executions"],
                ["event": "*", "schema": "public", "table": "trades"]
            ]
        ]
        var payload: [String: Any] = ["config": config]
        if let token = accessToken, !token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            payload["access_token"] = token
        } else {
            config["private"] = false
            payload["config"] = config
        }

        let message: [String: Any] = [
            "topic": channelTopic,
            "event": "phx_join",
            "payload": payload,
            "ref": nextRef()
        ]
        sendJSON(message)
    }

    private func startHeartbeat() {
        heartbeatTask?.cancel()
        heartbeatTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 25_000_000_000)
                guard !Task.isCancelled, let self, self.webSocketTask != nil else { break }
                let heartbeat: [String: Any] = [
                    "topic": "phoenix",
                    "event": "heartbeat",
                    "payload": [String: Any](),
                    "ref": self.nextRef()
                ]
                self.sendJSON(heartbeat)
            }
        }
    }

    private func startReceiveLoop(task: URLSessionWebSocketTask) {
        receiveTask?.cancel()
        receiveTask = Task { [weak self] in
            while !Task.isCancelled {
                do {
                    let message = try await task.receive()
                    guard !Task.isCancelled, let self else { break }
                    switch message {
                    case .string(let text):
                        self.handleMessage(text)
                    case .data(let data):
                        if let text = String(data: data, encoding: .utf8) {
                            self.handleMessage(text)
                        }
                    @unknown default:
                        break
                    }
                } catch {
                    guard !Task.isCancelled, let self else { break }
                    self.handleDisconnect(reason: error.localizedDescription)
                    break
                }
            }
        }
    }

    private func tearDownSocketOnly() {
        joinRefreshTask?.cancel()
        joinRefreshTask = nil
        heartbeatTask?.cancel()
        heartbeatTask = nil
        receiveTask?.cancel()
        receiveTask = nil
        webSocketTask?.cancel(with: .normalClosure, reason: nil)
        webSocketTask = nil
    }

    private func handleDisconnect(reason: String) {
        guard !isManuallyStopped else { return }
        tearDownSocketOnly()
        lastError = reason
        state = .reconnecting
        AppLogger.warning("SupabaseRealtime: Disconnected (\(reason)). Scheduling reconnect...")

        guard reconnectTask == nil else { return }
        reconnectAttempt = min(reconnectAttempt + 1, 5)
        let delaySeconds = min(30.0, pow(2.0, Double(reconnectAttempt)))
        reconnectTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delaySeconds * 1_000_000_000))
            guard !Task.isCancelled, let self, !self.isManuallyStopped else { return }
            self.reconnectTask = nil
            let service = SupabaseService.shared
            guard service.isConfigured, service.hasAuthenticatedSession else {
                self.disconnect()
                return
            }
            self.connect()
        }
    }

    // MARK: - Message Handling

    private func handleMessage(_ text: String) {
        guard let data = text.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let event = json["event"] as? String else {
            return
        }

        let payload = json["payload"] as? [String: Any]

        switch event {
        case "phx_reply":
            if let topic = json["topic"] as? String, topic == channelTopic,
               let status = payload?["status"] as? String {
                if status == "ok" {
                    state = .connected
                    reconnectAttempt = 0
                    lastError = nil
                    AppLogger.info("SupabaseRealtime: Subscribed to accounts, executions, and trades.")
                } else {
                    let reason = "Realtime join failed: \(status)"
                    AppLogger.warning("SupabaseRealtime: Channel join status '\(status)'. Reconnecting...")
                    handleDisconnect(reason: reason)
                }
            }
        case "phx_error", "phx_close":
            handleDisconnect(reason: "Channel event '\(event)'")
        case "postgres_changes":
            if let changeData = payload?["data"] as? [String: Any] {
                handlePostgresChange(changeData)
            }
        default:
            break
        }
    }

    private func handlePostgresChange(_ changeData: [String: Any]) {
        guard let table = changeData["table"] as? String,
              let type = changeData["type"] as? String else {
            return
        }

        let recordDict = changeData["record"] as? [String: Any]
        let oldRecordDict = changeData["old_record"] as? [String: Any]
        let store = TradeDataStore.shared
        lastEventDate = Date()

        switch table {
        case "accounts":
            if type == "DELETE" {
                if let id = oldRecordDict?["id"] as? String, !id.isEmpty {
                    store.applyRealtimeAccountDelete(id: id)
                }
            } else if let recordDict,
                      let data = try? JSONSerialization.data(withJSONObject: recordDict),
                      let dto = try? JSONDecoder().decode(SupabaseAccountRecord.self, from: data) {
                store.applyRealtimeAccount(dto.toAccount())
            }

        case "executions":
            if type == "DELETE" {
                if let id = oldRecordDict?["id"] as? String, !id.isEmpty {
                    store.applyRealtimeExecutionDelete(id: id)
                }
            } else if let recordDict,
                      let data = try? JSONSerialization.data(withJSONObject: recordDict),
                      let dto = try? JSONDecoder().decode(SupabaseExecutionRecord.self, from: data) {
                store.applyRealtimeExecution(dto.toExecution())
            }

        case "trades":
            if type == "DELETE" {
                if let key = oldRecordDict?["key"] as? String, !key.isEmpty {
                    store.applyRealtimeTradeDelete(key: key)
                }
            } else if let recordDict,
                      let data = try? JSONSerialization.data(withJSONObject: recordDict),
                      let dto = try? JSONDecoder().decode(SupabaseTradeRecord.self, from: data) {
                store.applyRealtimeTrade(dto.toTrade())
            }

        default:
            break
        }
    }
}
