import Foundation

/// Minimal Supabase Realtime client (Phoenix protocol v1) that listens for row inserts on one table.
/// Used by the computer link so typed text reaches the iPad within a few hundred milliseconds.
/// Callers should also poll occasionally; this channel reconnects but never guarantees delivery.
final class RealtimeChannel: NSObject, URLSessionWebSocketDelegate, @unchecked Sendable {
    enum State: Equatable { case idle, connecting, joined, closed }

    private let config: AppConfig
    private let topic: String
    private let table: String
    private let filter: String
    private let tokenProvider: @Sendable () async throws -> String
    private let onInsert: @Sendable ([String: Any]) -> Void
    private let onState: @Sendable (State) -> Void

    private var socket: URLSessionWebSocketTask?
    private var urlSession: URLSession?
    private var heartbeat: Task<Void, Never>?
    private var ref = 0
    private var stopped = false
    private var retryDelay: Double = 1
    private var reconnectScheduled = false
    private let queue = DispatchQueue(label: "app.ghostink.realtime")

    init(config: AppConfig = .current, topic: String, table: String, filter: String,
         tokenProvider: @escaping @Sendable () async throws -> String,
         onInsert: @escaping @Sendable ([String: Any]) -> Void,
         onState: @escaping @Sendable (State) -> Void = { _ in }) {
        self.config = config
        self.topic = "realtime:\(topic)"
        self.table = table
        self.filter = filter
        self.tokenProvider = tokenProvider
        self.onInsert = onInsert
        self.onState = onState
    }

    func start() {
        stopped = false
        connect()
    }

    func stop() {
        stopped = true
        heartbeat?.cancel()
        socket?.cancel(with: .goingAway, reason: nil)
        socket = nil
        onState(.closed)
    }

    /// Call after the access token changes so row-level security keeps authorising the subscription.
    func updateToken(_ token: String) {
        send(["topic": topic, "event": "access_token", "payload": ["access_token": token]])
    }

    private func connect() {
        guard !stopped, let base = config.supabaseURL else { return }
        var components = URLComponents(url: base.appendingPathComponent("realtime/v1/websocket"), resolvingAgainstBaseURL: false)!
        components.scheme = base.scheme == "http" ? "ws" : "wss"
        components.queryItems = [URLQueryItem(name: "apikey", value: config.supabaseAnonKey),
                                 URLQueryItem(name: "vsn", value: "1.0.0")]
        guard let url = components.url else { return }
        onState(.connecting)
        let session = URLSession(configuration: .default, delegate: self, delegateQueue: nil)
        urlSession = session
        let task = session.webSocketTask(with: url)
        socket = task
        task.resume()
        receive()
        Task { [weak self] in
            guard let self else { return }
            let token = (try? await self.tokenProvider()) ?? self.config.supabaseAnonKey
            self.join(token: token)
        }
        heartbeat?.cancel()
        heartbeat = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 25_000_000_000)
                self?.send(["topic": "phoenix", "event": "heartbeat", "payload": [String: Any]()])
            }
        }
    }

    private func join(token: String) {
        let payload: [String: Any] = [
            "config": [
                "broadcast": ["ack": false, "self": false],
                "presence": ["key": ""],
                "postgres_changes": [["event": "INSERT", "schema": "public", "table": table, "filter": filter]],
                "private": false,
            ],
            "access_token": token,
        ]
        send(["topic": topic, "event": "phx_join", "payload": payload])
    }

    private func send(_ message: [String: Any]) {
        queue.async { [weak self] in
            guard let self, let socket = self.socket else { return }
            self.ref += 1
            var msg = message
            msg["ref"] = String(self.ref)
            guard let data = try? JSONSerialization.data(withJSONObject: msg),
                  let text = String(data: data, encoding: .utf8) else { return }
            socket.send(.string(text)) { _ in }
        }
    }

    private func receive() {
        socket?.receive { [weak self] result in
            guard let self else { return }
            switch result {
            case .failure:
                self.scheduleReconnect()
            case .success(let message):
                if case .string(let text) = message { self.handle(text) }
                self.receive()
            }
        }
    }

    private func handle(_ text: String) {
        guard let data = text.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let event = obj["event"] as? String else { return }
        let payload = obj["payload"] as? [String: Any]
        switch event {
        case "phx_reply":
            if (obj["topic"] as? String) == topic, (payload?["status"] as? String) == "ok" {
                retryDelay = 1
                onState(.joined)
            }
        case "postgres_changes":
            if let dataObj = payload?["data"] as? [String: Any],
               let record = dataObj["record"] as? [String: Any] {
                onInsert(record)
            }
        case "phx_error", "phx_close":
            if (obj["topic"] as? String) == topic { scheduleReconnect() }
        default:
            break
        }
    }

    private func scheduleReconnect() {
        guard !stopped, !reconnectScheduled else { return }
        reconnectScheduled = true
        heartbeat?.cancel()
        socket?.cancel(with: .abnormalClosure, reason: nil)
        socket = nil
        onState(.connecting)
        let delay = retryDelay
        retryDelay = min(retryDelay * 2, 30)
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            self?.reconnectScheduled = false
            self?.connect()
        }
    }

    func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask,
                    didCloseWith closeCode: URLSessionWebSocketTask.CloseCode, reason: Data?) {
        scheduleReconnect()
    }
}
