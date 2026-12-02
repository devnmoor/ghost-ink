import Foundation

/// Claude, through the `ai` Supabase Edge Function. The API key stays on the server; requests are tied to the
/// signed-in account and rate limited there. Only used when the user allows cloud AI.
@MainActor
struct CloudAI {
    let auth: AuthService
    let settings: AppSettings

    init(auth: AuthService? = nil, settings: AppSettings? = nil) {
        self.auth = auth ?? .shared
        self.settings = settings ?? .shared
    }

    var isUsable: Bool { settings.allowCloudAI && auth.isConfigured && auth.isSignedIn }

    private func call(_ action: String, _ payload: [String: Any]) async throws -> [String: Any] {
        guard settings.allowCloudAI else { throw BackendError.http(status: 403, message: "Cloud AI is turned off in Settings.") }
        let token = try await auth.validAccessToken()
        var body = payload
        body["action"] = action
        let json = try await auth.client.json(.post, "functions/v1/ai", body: body, accessToken: token)
        guard let dict = json as? [String: Any] else { throw BackendError.invalidResponse }
        return dict
    }

    func predict(keyTerms: [String], lecture: String, notes: String, line: String, maxWords: Int) async throws -> (completion: String, nextWords: String) {
        let result = try await call("predict", [
            "keyTerms": Array(keyTerms.prefix(40)),
            "lecture": String(lecture.suffix(400)),
            "notes": String(notes.suffix(700)),
            "line": line,
            "maxWords": maxWords,
        ])
        return ((result["completion"] as? String) ?? "", (result["nextWords"] as? String) ?? "")
    }

    func flashcards(notes: String) async throws -> [(front: String, back: String)] {
        let result = try await call("flashcards", ["notes": String(notes.prefix(12000))])
        let cards = result["cards"] as? [[String: Any]] ?? []
        return cards.compactMap { card in
            guard let front = card["front"] as? String, let back = card["back"] as? String else { return nil }
            return (front, back)
        }
    }

    func ask(question: String, notes: String) async throws -> String {
        let result = try await call("ask", ["question": question, "notes": String(notes.prefix(12000))])
        return result["answer"] as? String ?? ""
    }

    func tidy(_ text: String) async throws -> String {
        let result = try await call("tidy", ["text": String(text.prefix(4000))])
        return result["text"] as? String ?? text
    }
}
