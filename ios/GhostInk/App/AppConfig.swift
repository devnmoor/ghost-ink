import Foundation

/// Values injected at build time from `Config/Base.xcconfig` (and the git-ignored `Secrets.xcconfig`).
struct AppConfig: Sendable {
    let supabaseURL: URL?
    let supabaseAnonKey: String
    let companionBaseURL: URL
    let privacyURL: URL
    let supportEmail: String

    static let current = AppConfig(bundle: .main)

    init(bundle: Bundle) {
        func string(_ key: String) -> String {
            let raw = (bundle.object(forInfoDictionaryKey: key) as? String ?? "").trimmingCharacters(in: .whitespaces)
            // Unresolved build settings come through literally, e.g. "$(GHOSTINK_SUPABASE_HOST)".
            return raw.hasPrefix("$(") ? "" : raw
        }
        func url(_ host: String, fallback: String) -> URL {
            let value = host.isEmpty ? fallback : host
            return URL(string: value.hasPrefix("http") ? value : "https://\(value)") ?? URL(string: "https://\(fallback)")!
        }
        let host = string("GISupabaseHost")
        supabaseURL = host.isEmpty ? nil : URL(string: host.hasPrefix("http") ? host : "https://\(host)")
        supabaseAnonKey = string("GISupabaseAnonKey")
        companionBaseURL = url(string("GICompanionHost"), fallback: "devnmoor.github.io/ghost-ink")
        privacyURL = url(string("GIPrivacyURLHost"), fallback: "devnmoor.github.io/ghost-ink/privacy.html")
        let email = string("GISupportEmail")
        supportEmail = email.isEmpty ? "support@ghostink.app" : email
    }

    /// Accounts, the computer link and cloud AI need a Supabase project. Everything else works without one.
    var isBackendConfigured: Bool { supabaseURL != nil && !supabaseAnonKey.isEmpty }

    static let authRedirectURL = URL(string: "ghostink://auth-callback")!
}
