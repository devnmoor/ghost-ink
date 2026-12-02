import Foundation

struct GhostSuggestion: Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        /// Letters that finish the word being written.
        case completion
        /// Whole words that come next.
        case nextWords
    }

    enum Source: String, Sendable {
        case slides, lecture, notes, dictionary, appleIntelligence, claude

        var label: String {
            switch self {
            case .slides: "from your slides"
            case .lecture: "from the lecture"
            case .notes: "from your notes"
            case .dictionary: "dictionary"
            case .appleIntelligence: "Apple Intelligence"
            case .claude: "Claude"
            }
        }
    }

    var kind: Kind
    /// What gets written, without a leading space.
    var text: String
    /// For completions, the whole word ("Kirchhoff's"), used for labels and study cues.
    var fullWord: String?
    var score: Double
    var source: Source

    var wordCount: Int { text.split(separator: " ").count }
}

/// What the predictor knows when the user pauses.
struct PredictionContext: Sendable {
    /// The recognised text of the current line.
    var line: String
    /// Recognised text from earlier on the page / notebook.
    var notes: String
    /// Recent lecture transcript, if recording.
    var lecture: String
    var mode: GhostMode
    var maxWords: Int
    var minimumLettersSaved: Int

    var tokens: [String] { ContextVocabulary.words(in: line) }
    var lastToken: String? { tokens.last }
    var previousToken: String? { tokens.count >= 2 ? tokens[tokens.count - 2] : nil }
}

/// Combines several sources of suggestions and ranks them.
///
/// The fast path (course vocabulary + dictionary) answers in a few milliseconds on any iPad, so a ghost can
/// appear within the quarter-second target. Apple Intelligence (or Claude, if the user allows cloud AI on an
/// iPad without Apple Intelligence) then refines the suggestion if the user is still paused.
@MainActor
struct GhostPredictor {
    var vocabulary: ContextVocabulary
    var documentVocabulary: ContextVocabulary
    var lectureVocabulary: ContextVocabulary

    func fastSuggestions(for context: PredictionContext) -> [GhostSuggestion] {
        guard let last = context.lastToken, !last.isEmpty else { return [] }
        let lexicon = Lexicon.shared
        let lastIsWord = lexicon.isWord(last) || vocabulary.contains(last)
        var results: [GhostSuggestion] = []

        // Completions of the word being written.
        let minExtra = max(1, context.minimumLettersSaved)
        for candidate in vocabulary.completions(forPrefix: last, minimumExtraLetters: minExtra) {
            let suffix = String(candidate.word.dropFirst(last.count))
            guard !suffix.isEmpty else { continue }
            var score = candidate.score
            if lastIsWord { score -= 0.2 } // "the" might be finished; only offer "theorem" if it's common here
            results.append(GhostSuggestion(kind: .completion, text: suffix, fullWord: candidate.word,
                                           score: score, source: source(for: candidate.word)))
        }
        if !lastIsWord || last.count >= 4 {
            for (rank, word) in lexicon.completions(for: last).enumerated() {
                let suffix = String(word.dropFirst(last.count))
                guard suffix.count >= minExtra else { continue }
                let score = 0.3 + (rank == 0 ? 0.25 : 0.05) + min(Double(suffix.count) / 30, 0.1) - (lastIsWord ? 0.25 : 0)
                results.append(GhostSuggestion(kind: .completion, text: suffix, fullWord: word,
                                               score: score, source: .dictionary))
            }
        }

        // Next words, when the last word looks finished.
        if lastIsWord {
            var phrase: [String] = []
            var previous = last
            var probability = 1.0
            var minCount = Double.infinity
            while phrase.count < context.maxWords,
                  let best = vocabulary.nextWords(after: previous).first,
                  best.count >= 2, best.probability >= 0.3 {
                phrase.append(best.word)
                probability *= best.probability
                minCount = min(minCount, best.count)
                previous = best.word
            }
            if !phrase.isEmpty {
                let score = 0.4 + 0.5 * probability + min(minCount / 20, 0.1)
                results.append(GhostSuggestion(kind: .nextWords, text: phrase.joined(separator: " "),
                                               fullWord: nil, score: score, source: source(for: phrase[0])))
            }
        }
        return dedupe(results).sorted { $0.score > $1.score }
    }

    /// Scores a language-model guess against the fast candidates.
    func rankModelGuess(completion: String, nextWords: String, context: PredictionContext,
                        source: GhostSuggestion.Source, fast: [GhostSuggestion]) -> GhostSuggestion? {
        guard let last = context.lastToken else { return nil }
        let cleanCompletion = completion.trimmingCharacters(in: .whitespacesAndNewlines)
        let words = ContextVocabulary.words(in: nextWords).prefix(context.maxWords)
        if !cleanCompletion.isEmpty && !cleanCompletion.contains(" ") {
            let full = last + cleanCompletion
            guard cleanCompletion.count >= max(1, context.minimumLettersSaved - 1) else { return nil }
            var score = 0.62
            if fast.contains(where: { $0.kind == .completion && $0.text.lowercased() == cleanCompletion.lowercased() }) { score += 0.2 }
            if !(Lexicon.shared.isWord(full) || vocabulary.contains(full)) { score -= 0.25 }
            return GhostSuggestion(kind: .completion, text: cleanCompletion, fullWord: full, score: score, source: source)
        }
        guard !words.isEmpty else { return nil }
        let text = words.joined(separator: " ")
        var score = 0.6
        if vocabulary.contains(words[words.startIndex]) { score += 0.1 }
        if fast.contains(where: { $0.kind == .nextWords && $0.text.lowercased().hasPrefix(words[words.startIndex].lowercased()) }) { score += 0.15 }
        return GhostSuggestion(kind: .nextWords, text: text, fullWord: nil, score: score, source: source)
    }

    private func source(for word: String) -> GhostSuggestion.Source {
        if lectureVocabulary.contains(word) { return .lecture }
        if documentVocabulary.contains(word) { return .slides }
        return .notes
    }

    private func dedupe(_ suggestions: [GhostSuggestion]) -> [GhostSuggestion] {
        var best: [String: GhostSuggestion] = [:]
        for s in suggestions {
            let key = "\(s.kind)-\(s.text.lowercased())"
            if let existing = best[key], existing.score >= s.score { continue }
            best[key] = s
        }
        return Array(best.values)
    }

    /// Study mode turns an answer into a cue: the first letter and a blank, then one more letter per request.
    static func cue(for suggestion: GhostSuggestion, revealed: Int) -> String {
        let word = suggestion.kind == .completion ? suggestion.text : (suggestion.text.split(separator: " ").first.map(String.init) ?? "")
        let shown = max(1, revealed)
        guard word.count > shown else { return word }
        return String(word.prefix(shown)) + String(repeating: "_", count: min(word.count - shown, 12))
    }
}
