import CryptoKit
import Foundation
import Security

struct CompanionSessionInfo: Decodable, Identifiable, Equatable, Sendable {
    var id: UUID
    var noteTitle: String
    var createdAt: Date
    var expiresAt: Date
    var revokedAt: Date?
    var webSeenAt: Date?
    var webClient: String?

    var isActive: Bool { revokedAt == nil && expiresAt > Date() }
    var computerOnline: Bool { webSeenAt.map { Date().timeIntervalSince($0) < 45 } ?? false }
}

enum CompanionChunkKind: String, Codable, Sendable {
    /// Continues the current line.
    case text
    /// Starts on a new line.
    case line
    case heading
    case bullet
}

struct CompanionChunk: Decodable, Identifiable, Equatable, Sendable {
    var id: Int64
    var sessionId: UUID
    var seq: Int
    var text: String
    var kind: String
    var status: String

    var chunkKind: CompanionChunkKind { CompanionChunkKind(rawValue: kind) ?? .text }

    init?(record: [String: Any]) {
        guard let seq = record["seq"] as? Int, let text = record["text"] as? String,
              let sessionString = record["session_id"] as? String, let session = UUID(uuidString: sessionString)
        else { return nil }
        let id: Int64? = (record["id"] as? Int64) ?? (record["id"] as? Int).map(Int64.init) ?? (record["id"] as? NSNumber)?.int64Value
        guard let id else { return nil }
        self.id = id
        self.sessionId = session
        self.seq = seq
        self.text = text
        self.kind = record["kind"] as? String ?? "text"
        self.status = record["status"] as? String ?? "queued"
    }
}

enum CompanionWriteResult: Equatable {
    case written
    case refused(String)
    case failed(String)
}

/// The page that receives text typed on the computer.
@MainActor
protocol CompanionWriter: AnyObject {
    func writeCompanionText(_ text: String, kind: CompanionChunkKind) async -> CompanionWriteResult
}

/// "Type from your computer": creates a private link for the open note, receives text as it's typed
/// (in chunks, through Supabase Realtime with polling as a backup) and writes each chunk in the user's
/// handwriting, in order. Typing never waits for writing; chunks queue up.
@MainActor
final class CompanionManager: ObservableObject {
    enum LinkState: Equatable {
        case idle
        case creating
        case ready(URL)
        case failed(String)
    }

    @Published private(set) var state: LinkState = .idle
    @Published private(set) var session: CompanionSessionInfo?
    @Published private(set) var queuedCount = 0
    @Published private(set) var writingText: String?
    @Published private(set) var writtenCount = 0
    @Published private(set) var lastNotice: String?
    @Published private(set) var realtimeConnected = false
    @Published var isPaused = false { didSet { if !isPaused { pump() } } }

    weak var writer: CompanionWriter?

    private let auth: AuthService
    private let settings: AppSettings
    private var channel: RealtimeChannel?
    private var pending: [Int: CompanionChunk] = [:]
    private var nextSeq = 1
    private var gapSince: Date?
    private var isWriting = false
    private var loop: Task<Void, Never>?

    init(auth: AuthService? = nil, settings: AppSettings? = nil) {
        self.auth = auth ?? .shared
        self.settings = settings ?? .shared
    }

    var isActive: Bool { if case .ready = state { return true } else { return false } }

    // MARK: Session lifecycle

    func start(noteTitle: String) async {
        guard auth.isConfigured else { state = .failed(BackendError.notConfigured.localizedDescription); return }
        guard let user = auth.user else { state = .failed(BackendError.notSignedIn.localizedDescription); return }
        if case .ready = state { return }
        state = .creating

        let token = Self.makeToken()
        let expires = Date().addingTimeInterval(Double(settings.companionLinkHours) * 3600)
        do {
            let access = try await auth.validAccessToken()
            let rows = try await auth.client.decode([CompanionSessionInfo].self, .post, "rest/v1/companion_sessions",
                                                    body: [
                                                        "user_id": user.id.uuidString.lowercased(),
                                                        "token_hash": Self.hash(token),
                                                        "note_title": String(noteTitle.prefix(120)),
                                                        "expires_at": ISO8601.string(expires),
                                                    ],
                                                    accessToken: access,
                                                    headers: ["Prefer": "return=representation"])
            guard let created = rows.first else { throw BackendError.invalidResponse }
            session = created
            nextSeq = 1
            pending = [:]
            writtenCount = 0
            // The token travels in the URL fragment, which browsers never send to a server.
            var components = URLComponents(url: AppConfig.current.companionBaseURL, resolvingAgainstBaseURL: false)!
            components.fragment = token
            state = .ready(components.url!)
            connect(sessionID: created.id)
        } catch {
            state = .failed((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
        }
    }

    func stop() async {
        loop?.cancel()
        channel?.stop()
        channel = nil
        if let id = session?.id, let access = try? await auth.validAccessToken() {
            _ = try? await auth.client.send(.patch, "rest/v1/companion_sessions",
                                        query: [URLQueryItem(name: "id", value: "eq.\(id.uuidString.lowercased())")],
                                        body: ["revoked_at": ISO8601.string(Date())], accessToken: access)
        }
        session = nil
        state = .idle
        pending = [:]
        queuedCount = 0
        realtimeConnected = false
    }

    // MARK: Receiving

    private func connect(sessionID: UUID) {
        let auth = self.auth
        let id = sessionID.uuidString.lowercased()
        channel = RealtimeChannel(topic: "companion-\(id)", table: "companion_chunks", filter: "session_id=eq.\(id)",
                                  tokenProvider: { try await auth.validAccessToken() },
                                  onInsert: { [weak self] record in
                                      Task { @MainActor in
                                          if let chunk = CompanionChunk(record: record) { self?.receive(chunk) }
                                      }
                                  },
                                  onState: { [weak self] state in
                                      Task { @MainActor in self?.realtimeConnected = state == .joined }
                                  })
        channel?.start()

        loop?.cancel()
        loop = Task { [weak self] in
            var tick = 0
            while !Task.isCancelled {
                guard let self else { return }
                // Polling covers anything Realtime missed; heartbeat lets the computer show "iPad connected".
                let interval = self.realtimeConnected ? 4 : 1
                if tick % interval == 0 { await self.poll() }
                if tick % 10 == 0 { await self.heartbeat() }
                tick += 1
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
        }
    }

    private func poll() async {
        guard let id = session?.id, let access = try? await auth.validAccessToken() else { return }
        let rows = try? await auth.client.json(.get, "rest/v1/companion_chunks", query: [
            URLQueryItem(name: "session_id", value: "eq.\(id.uuidString.lowercased())"),
            URLQueryItem(name: "seq", value: "gte.\(nextSeq)"),
            URLQueryItem(name: "status", value: "eq.queued"),
            URLQueryItem(name: "order", value: "seq.asc"),
            URLQueryItem(name: "limit", value: "50"),
        ], accessToken: access)
        for record in (rows as? [[String: Any]]) ?? [] {
            if let chunk = CompanionChunk(record: record) { receive(chunk) }
        }
    }

    private func heartbeat() async {
        guard let id = session?.id, let access = try? await auth.validAccessToken() else { return }
        let idValue = "eq.\(id.uuidString.lowercased())"
        _ = try? await auth.client.send(.patch, "rest/v1/companion_sessions",
                                    query: [URLQueryItem(name: "id", value: idValue)],
                                    body: ["ipad_seen_at": ISO8601.string(Date())], accessToken: access)
        if let rows = try? await auth.client.decode([CompanionSessionInfo].self, .get, "rest/v1/companion_sessions",
                                                     query: [URLQueryItem(name: "id", value: idValue),
                                                             URLQueryItem(name: "select", value: "*")],
                                                     accessToken: access),
           let fresh = rows.first {
            session = fresh
            if !fresh.isActive { await stop(); lastNotice = "The computer link expired." }
        }
    }

    private func receive(_ chunk: CompanionChunk) {
        guard chunk.sessionId == session?.id, chunk.seq >= nextSeq, pending[chunk.seq] == nil,
              chunk.status == "queued" else { return }
        pending[chunk.seq] = chunk
        queuedCount = pending.count
        pump()
    }

    // MARK: Writing, in order

    private func pump() {
        guard !isWriting, !isPaused, let writer else { return }
        guard let chunk = pending[nextSeq] else {
            // If a chunk never arrives (rare), don't block the rest of the queue forever.
            if let lowest = pending.keys.min(), lowest > nextSeq {
                if gapSince == nil { gapSince = Date() }
                if let since = gapSince, Date().timeIntervalSince(since) > 8 {
                    nextSeq = lowest
                    gapSince = nil
                    pump()
                } else {
                    Task { [weak self] in
                        try? await Task.sleep(nanoseconds: 1_000_000_000)
                        self?.pump()
                    }
                }
            }
            return
        }
        gapSince = nil
        isWriting = true
        pending[nextSeq] = nil
        queuedCount = pending.count
        writingText = chunk.text
        Task { [weak self] in
            guard let self else { return }
            await self.setStatus(chunk, "writing")
            let result = await writer.writeCompanionText(chunk.text, kind: chunk.chunkKind)
            switch result {
            case .written:
                await self.setStatus(chunk, "done")
                self.writtenCount += 1
                UsageStats.shared.record { $0.companionChunks += 1 }
            case .refused(let reason):
                self.lastNotice = reason
                await self.setStatus(chunk, "skipped", note: reason)
            case .failed(let reason):
                self.lastNotice = reason
                await self.setStatus(chunk, "failed", note: reason)
            }
            self.writingText = nil
            self.nextSeq = chunk.seq + 1
            self.isWriting = false
            self.pump()
        }
    }

    private func setStatus(_ chunk: CompanionChunk, _ status: String, note: String? = nil) async {
        guard let access = try? await auth.validAccessToken() else { return }
        var body: [String: Any] = ["status": status]
        if let note { body["note"] = note }
        _ = try? await auth.client.send(.patch, "rest/v1/companion_chunks",
                                    query: [URLQueryItem(name: "id", value: "eq.\(chunk.id)")],
                                    body: body, accessToken: access)
    }

    // MARK: Tokens

    nonisolated static func makeToken() -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return Data(bytes).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    nonisolated static func hash(_ token: String) -> String {
        SHA256.hash(data: Data(token.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}
