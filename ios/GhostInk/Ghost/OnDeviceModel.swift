import Foundation
import FoundationModels

@Generable
struct GhostGuess {
    @Guide(description: "Only the letters that finish the writer's last, unfinished word. Empty if that word is already complete.")
    var completion: String

    @Guide(description: "The next one to three words the writer will most likely write after that. No punctuation unless needed.")
    var nextWords: String
}

@Generable
struct FlashcardDraft {
    @Guide(description: "A short question or term, at most 12 words")
    var front: String
    @Guide(description: "The answer or definition, at most 30 words, taken from the notes")
    var back: String
}

@Generable
struct FlashcardDeckDraft {
    @Guide(description: "Between 4 and 12 flashcards covering the most important ideas in the notes")
    var cards: [FlashcardDraft]
}

/// Apple's on-device foundation model (Apple Intelligence). Private, offline and free per request.
/// Everything here degrades gracefully on iPads without Apple Intelligence.
@MainActor
final class OnDeviceModel {
    static let shared = OnDeviceModel()

    private var warmSession: LanguageModelSession?

    var isAvailable: Bool {
        if case .available = SystemLanguageModel.default.availability { return true }
        return false
    }

    var availabilityDescription: String {
        switch SystemLanguageModel.default.availability {
        case .available:
            return "Apple Intelligence is on. Suggestions are generated on this iPad."
        case .unavailable(let reason):
            switch reason {
            case .deviceNotEligible: return "This iPad doesn't support Apple Intelligence. Ghost Ink uses your slides, notes and the dictionary instead."
            case .appleIntelligenceNotEnabled: return "Turn on Apple Intelligence in Settings for smarter on-device suggestions."
            case .modelNotReady: return "Apple Intelligence is still downloading. Smarter suggestions will start soon."
            @unknown default: return "Apple Intelligence isn't available right now."
            }
        }
    }

    private static let ghostInstructions = """
    You predict what a student will handwrite next in their notes. You are shown course keywords, \
    recent lecture speech and the notes so far. Prefer exact terms from the course keywords and lecture. \
    Return only the continuation, never commentary. Keep it short.
    """

    /// Keeps a session ready so the first suggestion after a pause is fast.
    func prewarm() {
        guard isAvailable, warmSession == nil else { return }
        let session = LanguageModelSession(instructions: Self.ghostInstructions)
        session.prewarm()
        warmSession = session
    }

    func guess(keyTerms: [String], lecture: String, notes: String, currentLine: String,
               partialWord: String?, maxWords: Int) async -> GhostGuess? {
        guard isAvailable else { return nil }
        let session = warmSession ?? LanguageModelSession(instructions: Self.ghostInstructions)
        warmSession = nil
        defer { prewarm() }

        var prompt = ""
        if !keyTerms.isEmpty { prompt += "Course keywords: \(keyTerms.prefix(40).joined(separator: ", "))\n" }
        if !lecture.isEmpty { prompt += "Lecture, just said: \"\(lecture.suffix(400))\"\n" }
        if !notes.isEmpty { prompt += "Notes so far: \"\(notes.suffix(700))\"\n" }
        prompt += "Line being written: \"\(currentLine)\"\n"
        if let partialWord, !partialWord.isEmpty {
            prompt += "The last word \"\(partialWord)\" may be unfinished.\n"
        }
        prompt += "Suggest at most \(maxWords) next word\(maxWords == 1 ? "" : "s")."

        let options = GenerationOptions(sampling: .greedy, maximumResponseTokens: 24)
        do {
            let response = try await session.respond(to: prompt, generating: GhostGuess.self, options: options)
            return response.content
        } catch {
            return nil
        }
    }

    func flashcards(from notes: String) async throws -> [FlashcardDraft] {
        let session = LanguageModelSession(instructions: """
        You turn a student's notes into study flashcards. Use only facts that appear in the notes. \
        Fronts are short questions or terms; backs are short answers.
        """)
        let response = try await session.respond(to: "Notes:\n\(notes.prefix(6000))",
                                                 generating: FlashcardDeckDraft.self)
        return response.content.cards
    }

    func answer(question: String, notes: String) async throws -> String {
        let session = LanguageModelSession(instructions: """
        You answer questions about a student's own notes. Use only the notes. If the notes don't cover it, \
        say so briefly. Answer in at most four sentences.
        """)
        let response = try await session.respond(to: "Notes:\n\(notes.prefix(6000))\n\nQuestion: \(question)")
        return response.content
    }

    func tidy(_ text: String) async throws -> String {
        let session = LanguageModelSession(instructions: """
        Rewrite rough typed lecture notes as clean, concise study notes. Fix typos, keep every fact, \
        use short lines and "- " bullets where it helps. Return only the rewritten notes.
        """)
        return try await session.respond(to: text).content
    }
}
