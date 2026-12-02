import Foundation

/// Words and word pairs from what the user is studying: imported slides or readings, the notebook so far,
/// and what the lecturer just said. This is what lets the ghost offer "Kirchhoff's" in circuits notes.
struct ContextVocabulary: Sendable {
    enum Source: String, Sendable { case document, notes, lecture }

    private(set) var counts: [String: Double] = [:]          // lowercased word -> weighted count
    private(set) var display: [String: String] = [:]         // lowercased -> most common written form
    private var displayCounts: [String: [String: Int]] = [:]
    private(set) var bigrams: [String: [String: Double]] = [:] // previous word -> next word -> weighted count
    private(set) var maxCount: Double = 1

    static let stopWords: Set<String> = [
        "the", "a", "an", "and", "or", "of", "to", "in", "on", "for", "is", "are", "was", "were", "be", "it",
        "this", "that", "with", "as", "by", "at", "from", "we", "you", "i", "he", "she", "they", "but", "not",
        "if", "so", "do", "does", "can", "will", "has", "have", "had", "its", "our", "your", "their", "there",
    ]

    init() {}

    init(sources: [(String, Source)]) {
        for (text, source) in sources { add(text, source: source) }
    }

    var isEmpty: Bool { counts.isEmpty }

    mutating func add(_ text: String, source: Source) {
        let weight: Double = switch source {
        case .document: 1.0
        case .notes: 0.7
        case .lecture: 1.3
        }
        let words = Self.words(in: text)
        var previous: String?
        for word in words {
            let key = word.lowercased()
            counts[key, default: 0] += weight
            maxCount = max(maxCount, counts[key] ?? 1)
            var forms = displayCounts[key, default: [:]]
            forms[word, default: 0] += 1
            displayCounts[key] = forms
            if let best = forms.max(by: { $0.value < $1.value })?.key { display[key] = best }
            if let previous {
                bigrams[previous, default: [:]][key, default: 0] += weight
            }
            previous = key
        }
    }

    /// Longer words in the vocabulary that start with `prefix`, best first.
    func completions(forPrefix prefix: String, minimumExtraLetters: Int, limit: Int = 5) -> [(word: String, score: Double)] {
        let p = prefix.lowercased()
        guard p.count >= 2 else { return [] }
        var results: [(String, Double)] = []
        for (key, count) in counts where key.count >= p.count + minimumExtraLetters && key.hasPrefix(p) {
            let frequency = log1p(count) / log1p(maxCount)
            let saved = Double(key.count - p.count)
            let lengthBonus = min(saved / 8, 1) * 0.15
            let rarity = Self.stopWords.contains(key) ? -0.3 : 0
            results.append((display[key] ?? key, 0.45 + 0.4 * frequency + lengthBonus + rarity))
        }
        return results.sorted { $0.1 > $1.1 }.prefix(limit).map { (word: $0.0, score: $0.1) }
    }

    /// Words that usually follow `previous` in the source material, with a probability estimate.
    func nextWords(after previous: String, limit: Int = 3) -> [(word: String, probability: Double, count: Double)] {
        guard let followers = bigrams[previous.lowercased()], !followers.isEmpty else { return [] }
        let total = followers.values.reduce(0, +)
        return followers.sorted { $0.value > $1.value }.prefix(limit).map { key, value in
            (word: display[key] ?? key, probability: value / total, count: value)
        }
    }

    func contains(_ word: String) -> Bool { counts[word.lowercased()] != nil }

    /// Distinctive terms (frequent, not stop words, not tiny). Fed to handwriting recognition and the language model.
    func keyTerms(limit: Int) -> [String] {
        counts.filter { $0.key.count >= 4 && !Self.stopWords.contains($0.key) }
            .sorted { $0.value > $1.value }
            .prefix(limit)
            .map { display[$0.key] ?? $0.key }
    }

    static func words(in text: String) -> [String] {
        var result: [String] = []
        var current = ""
        for ch in text {
            if ch.isLetter || ch.isNumber || ((ch == "'" || ch == "’" || ch == "-") && !current.isEmpty) {
                current.append(ch == "’" ? "'" : ch)
            } else {
                if !current.isEmpty { result.append(trimmed(current)) }
                current = ""
            }
        }
        if !current.isEmpty { result.append(trimmed(current)) }
        return result.filter { !$0.isEmpty }
    }

    private static func trimmed(_ word: String) -> String {
        word.trimmingCharacters(in: CharacterSet(charactersIn: "'-"))
    }
}
