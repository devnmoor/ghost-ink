import AuthenticationServices
import CryptoKit
import Foundation

/// Sign up, sign in (email or Apple), password reset, profile and account deletion.
@MainActor
final class AuthService: ObservableObject {
    static let shared = AuthService()

    enum SignUpOutcome: Equatable { case signedIn, confirmEmail }

    @Published private(set) var session: SupabaseSession?
    /// Set when the user opens a password-reset link; the UI then asks for a new password.
    @Published var isRecoveringPassword = false
    @Published var lastMessage: String?

    let client: SupabaseClient
    private var refreshTask: Task<SupabaseSession, Error>?

    init(client: SupabaseClient = SupabaseClient()) {
        self.client = client
        self.session = SessionKeychain.load()
    }

    var isConfigured: Bool { client.config.isBackendConfigured }
    var isSignedIn: Bool { session != nil }
    var user: SupabaseUser? { session?.user }
    var displayName: String { session?.user.displayName ?? session?.user.email?.components(separatedBy: "@").first ?? "" }

    // MARK: Email

    func signUp(name: String, email: String, password: String) async throws -> SignUpOutcome {
        let body: [String: Any] = ["email": email, "password": password, "data": ["display_name": name]]
        let json = try await client.json(.post, "auth/v1/signup",
                                         query: [URLQueryItem(name: "redirect_to", value: AppConfig.authRedirectURL.absoluteString)],
                                         body: body)
        if let dict = json as? [String: Any], let session = SupabaseSession(json: dict) {
            adopt(session)
            return .signedIn
        }
        return .confirmEmail
    }

    func signIn(email: String, password: String) async throws {
        let json = try await client.json(.post, "auth/v1/token",
                                         query: [URLQueryItem(name: "grant_type", value: "password")],
                                         body: ["email": email, "password": password])
        guard let dict = json as? [String: Any], let session = SupabaseSession(json: dict) else {
            throw BackendError.invalidResponse
        }
        adopt(session)
    }

    func sendPasswordReset(email: String) async throws {
        try await client.send(.post, "auth/v1/recover",
                              query: [URLQueryItem(name: "redirect_to", value: AppConfig.authRedirectURL.absoluteString)],
                              body: ["email": email])
    }

    func updatePassword(_ newPassword: String) async throws {
        let token = try await validAccessToken()
        try await client.send(.put, "auth/v1/user", body: ["password": newPassword], accessToken: token)
        isRecoveringPassword = false
    }

    // MARK: Sign in with Apple

    /// Random nonce for the Apple request. Apple receives its SHA-256; Supabase receives the raw value.
    private(set) var currentAppleNonce: String?

    func prepareAppleRequest(_ request: ASAuthorizationAppleIDRequest) {
        let nonce = Self.randomNonce()
        currentAppleNonce = nonce
        request.requestedScopes = [.fullName, .email]
        request.nonce = Self.sha256(nonce)
    }

    func completeAppleSignIn(_ result: Result<ASAuthorization, Error>) async throws {
        let authorization = try result.get()
        guard let credential = authorization.credential as? ASAuthorizationAppleIDCredential,
              let tokenData = credential.identityToken,
              let idToken = String(data: tokenData, encoding: .utf8),
              let nonce = currentAppleNonce else {
            throw BackendError.invalidResponse
        }
        let json = try await client.json(.post, "auth/v1/token",
                                         query: [URLQueryItem(name: "grant_type", value: "id_token")],
                                         body: ["provider": "apple", "id_token": idToken, "nonce": nonce])
        guard let dict = json as? [String: Any], let session = SupabaseSession(json: dict) else {
            throw BackendError.invalidResponse
        }
        adopt(session)
        // Apple only shares the name on the very first sign-in, so store it right away.
        if let name = credential.fullName,
           let formatted = PersonNameComponentsFormatter().string(from: name).nilIfEmpty,
           session.user.displayName == nil {
            _ = try? await updateDisplayName(formatted)
        }
    }

    // MARK: Profile

    func updateDisplayName(_ name: String) async throws {
        let token = try await validAccessToken()
        let json = try await client.json(.put, "auth/v1/user", body: ["data": ["display_name": name]], accessToken: token)
        if let dict = json as? [String: Any], let user = SupabaseUser(json: dict), var current = session {
            current.user = user
            adopt(current)
        }
        if let id = session?.user.id {
            _ = try? await client.send(.patch, "rest/v1/profiles",
                                   query: [URLQueryItem(name: "id", value: "eq.\(id.uuidString.lowercased())")],
                                   body: ["display_name": name], accessToken: token)
        }
    }

    func signOut() async {
        if let token = session?.accessToken {
            _ = try? await client.send(.post, "auth/v1/logout", accessToken: token)
        }
        clear()
    }

    /// Permanently deletes the account and everything stored on the server. Notes on this iPad stay unless the
    /// caller also wipes them.
    func deleteAccount() async throws {
        let token = try await validAccessToken()
        try await client.send(.post, "functions/v1/delete-account", body: [String: Any](), accessToken: token)
        clear()
    }

    // MARK: Tokens

    func validAccessToken() async throws -> String {
        guard let current = session else { throw BackendError.notSignedIn }
        if !current.needsRefresh { return current.accessToken }
        return try await refresh().accessToken
    }

    @discardableResult
    func refresh() async throws -> SupabaseSession {
        if let task = refreshTask { return try await task.value }
        guard let refreshToken = session?.refreshToken else { throw BackendError.notSignedIn }
        let client = self.client
        let task = Task<SupabaseSession, Error> {
            let json = try await client.json(.post, "auth/v1/token",
                                             query: [URLQueryItem(name: "grant_type", value: "refresh_token")],
                                             body: ["refresh_token": refreshToken])
            guard let dict = json as? [String: Any], let s = SupabaseSession(json: dict) else {
                throw BackendError.invalidResponse
            }
            return s
        }
        refreshTask = task
        defer { refreshTask = nil }
        do {
            let new = try await task.value
            adopt(new)
            return new
        } catch BackendError.http(let status, _) where (400..<500).contains(status) {
            clear()
            throw BackendError.notSignedIn
        }
    }

    // MARK: Deep links

    /// Handles `ghostink://auth-callback#access_token=…` links from confirmation and reset emails.
    func handle(_ url: URL) {
        guard url.scheme == "ghostink", url.host == "auth-callback" else { return }
        let fragment = url.fragment ?? url.query ?? ""
        var params: [String: String] = [:]
        for pair in fragment.split(separator: "&") {
            let parts = pair.split(separator: "=", maxSplits: 1).map(String.init)
            if parts.count == 2 { params[parts[0]] = parts[1].removingPercentEncoding ?? parts[1] }
        }
        if let error = params["error_description"] {
            lastMessage = error.replacingOccurrences(of: "+", with: " ")
            return
        }
        guard let access = params["access_token"], let refresh = params["refresh_token"] else { return }
        let expiresIn = Double(params["expires_in"] ?? "") ?? 3600
        let type = params["type"]
        Task {
            do {
                let json = try await client.json(.get, "auth/v1/user", accessToken: access)
                guard let dict = json as? [String: Any], let user = SupabaseUser(json: dict) else { return }
                adopt(SupabaseSession(accessToken: access, refreshToken: refresh,
                                      expiresAt: Date().addingTimeInterval(expiresIn), user: user))
                if type == "recovery" { isRecoveringPassword = true }
                lastMessage = type == "signup" ? "Email confirmed. You're signed in." : nil
            } catch {
                lastMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            }
        }
    }

    // MARK: Private

    private func adopt(_ new: SupabaseSession) {
        session = new
        SessionKeychain.save(new)
    }

    private func clear() {
        session = nil
        SessionKeychain.delete()
    }

    static func randomNonce(length: Int = 32) -> String {
        let charset = Array("0123456789ABCDEFGHIJKLMNOPQRSTUVXYZabcdefghijklmnopqrstuvwxyz-._")
        var generator = SystemRandomNumberGenerator()
        return String((0..<length).map { _ in charset[Int(generator.next() % UInt64(charset.count))] })
    }

    static func sha256(_ input: String) -> String {
        SHA256.hash(data: Data(input.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}

extension String {
    var nilIfEmpty: String? {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
