import Foundation
import Security

/// A small, dependency-free client for the parts of Supabase Ghost Ink uses:
/// Auth (GoTrue), the REST API (PostgREST) and Edge Functions.
enum BackendError: LocalizedError, Equatable {
    case notConfigured
    case notSignedIn
    case http(status: Int, message: String)
    case invalidResponse
    case offline

    var errorDescription: String? {
        switch self {
        case .notConfigured: "Cloud features aren't set up in this build yet."
        case .notSignedIn: "Sign in to use this feature."
        case .http(_, let message): message
        case .invalidResponse: "The server sent something unexpected. Please try again."
        case .offline: "You're offline. Check your connection and try again."
        }
    }
}

struct SupabaseUser: Codable, Equatable, Sendable {
    var id: UUID
    var email: String?
    var displayName: String?

    init(id: UUID, email: String?, displayName: String?) {
        self.id = id; self.email = email; self.displayName = displayName
    }

    init?(json: [String: Any]) {
        guard let idString = json["id"] as? String, let id = UUID(uuidString: idString) else { return nil }
        let meta = json["user_metadata"] as? [String: Any]
        let name = (meta?["display_name"] as? String) ?? (meta?["full_name"] as? String) ?? (meta?["name"] as? String)
        self.init(id: id, email: json["email"] as? String, displayName: name)
    }
}

struct SupabaseSession: Codable, Equatable, Sendable {
    var accessToken: String
    var refreshToken: String
    var expiresAt: Date
    var user: SupabaseUser

    var needsRefresh: Bool { expiresAt.timeIntervalSinceNow < 90 }

    init(accessToken: String, refreshToken: String, expiresAt: Date, user: SupabaseUser) {
        self.accessToken = accessToken; self.refreshToken = refreshToken
        self.expiresAt = expiresAt; self.user = user
    }

    init?(json: [String: Any]) {
        guard let access = json["access_token"] as? String,
              let refresh = json["refresh_token"] as? String,
              let userJSON = json["user"] as? [String: Any],
              let user = SupabaseUser(json: userJSON) else { return nil }
        let expiresIn = (json["expires_in"] as? Double) ?? (json["expires_in"] as? Int).map(Double.init) ?? 3600
        let expiresAt = (json["expires_at"] as? Double).map { Date(timeIntervalSince1970: $0) }
            ?? Date().addingTimeInterval(expiresIn)
        self.init(accessToken: access, refreshToken: refresh, expiresAt: expiresAt, user: user)
    }
}

final class SupabaseClient: @unchecked Sendable {
    let config: AppConfig
    private let session: URLSession

    init(config: AppConfig = .current, session: URLSession = .shared) {
        self.config = config
        self.session = session
    }

    enum Method: String { case get = "GET", post = "POST", patch = "PATCH", put = "PUT", delete = "DELETE" }

    /// Sends a request and returns the raw body. `accessToken` authorises the call as the signed-in user.
    @discardableResult
    func send(_ method: Method, _ path: String, query: [URLQueryItem] = [], body: Any? = nil,
              accessToken: String? = nil, headers: [String: String] = [:]) async throws -> Data {
        guard let base = config.supabaseURL, config.isBackendConfigured else { throw BackendError.notConfigured }
        var components = URLComponents(url: base.appendingPathComponent(path), resolvingAgainstBaseURL: false)!
        if !query.isEmpty { components.queryItems = query }
        var request = URLRequest(url: components.url!)
        request.httpMethod = method.rawValue
        request.timeoutInterval = 30
        request.setValue(config.supabaseAnonKey, forHTTPHeaderField: "apikey")
        request.setValue("Bearer \(accessToken ?? config.supabaseAnonKey)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        for (k, v) in headers { request.setValue(v, forHTTPHeaderField: k) }
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch let error as URLError where [.notConnectedToInternet, .networkConnectionLost, .timedOut].contains(error.code) {
            throw BackendError.offline
        }
        guard let http = response as? HTTPURLResponse else { throw BackendError.invalidResponse }
        guard (200..<300).contains(http.statusCode) else {
            throw BackendError.http(status: http.statusCode, message: Self.errorMessage(from: data, status: http.statusCode))
        }
        return data
    }

    func json(_ method: Method, _ path: String, query: [URLQueryItem] = [], body: Any? = nil,
              accessToken: String? = nil, headers: [String: String] = [:]) async throws -> Any {
        let data = try await send(method, path, query: query, body: body, accessToken: accessToken, headers: headers)
        if data.isEmpty { return [String: Any]() }
        return try JSONSerialization.jsonObject(with: data)
    }

    func decode<T: Decodable>(_ type: T.Type, _ method: Method, _ path: String, query: [URLQueryItem] = [],
                              body: Any? = nil, accessToken: String? = nil,
                              headers: [String: String] = [:]) async throws -> T {
        let data = try await send(method, path, query: query, body: body, accessToken: accessToken, headers: headers)
        do {
            return try Self.decoder.decode(T.self, from: data)
        } catch {
            throw BackendError.invalidResponse
        }
    }

    static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.keyDecodingStrategy = .convertFromSnakeCase
        d.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            let string = try container.decode(String.self)
            if let date = ISO8601.parse(string) { return date }
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Bad date \(string)")
        }
        return d
    }()

    static func errorMessage(from data: Data, status: Int) -> String {
        if let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            for key in ["error_description", "msg", "message", "error"] {
                if let message = obj[key] as? String, !message.isEmpty { return friendly(message) }
            }
        }
        switch status {
        case 401: return "Your session expired. Please sign in again."
        case 429: return "Too many requests right now. Try again in a minute."
        case 500...: return "The server had a problem. Please try again."
        default: return "Request failed (\(status))."
        }
    }

    private static func friendly(_ message: String) -> String {
        switch message {
        case "Invalid login credentials": "That email and password don't match."
        case "Email not confirmed": "Confirm your email first. We sent you a link."
        case "User already registered": "There's already an account with that email. Try signing in."
        default: message
        }
    }
}

enum ISO8601 {
    private static let withFraction: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
    private static let plain: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    static func parse(_ string: String) -> Date? {
        // Postgres can return microseconds; trim to milliseconds so the formatter accepts it.
        var s = string.replacingOccurrences(of: " ", with: "T")
        if let dot = s.firstIndex(of: ".") {
            let afterDot = s[s.index(after: dot)...]
            let digits = afterDot.prefix { $0.isNumber }
            let rest = afterDot.dropFirst(digits.count)
            s = String(s[..<dot]) + "." + String(digits.prefix(3)).padding(toLength: 3, withPad: "0", startingAt: 0) + rest
        }
        if !s.contains("Z") && !s.contains("+") && s.filter({ $0 == "-" }).count <= 2 { s += "Z" }
        return withFraction.date(from: s) ?? plain.date(from: s)
    }

    static func string(_ date: Date) -> String { withFraction.string(from: date) }
}

/// Stores the auth session in the keychain (this device only).
enum SessionKeychain {
    private static let service = "app.ghostink.session"

    static func save(_ session: SupabaseSession) {
        guard let data = try? JSONEncoder().encode(session) else { return }
        delete()
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: "current",
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
            kSecValueData as String: data,
        ]
        SecItemAdd(query as CFDictionary, nil)
    }

    static func load() -> SupabaseSession? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: "current",
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess, let data = item as? Data else { return nil }
        return try? JSONDecoder().decode(SupabaseSession.self, from: data)
    }

    static func delete() {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: "current",
        ]
        SecItemDelete(query as CFDictionary)
    }
}
