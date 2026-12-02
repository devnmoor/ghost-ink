import UIKit

/// Offline English completion and spell checking from the system dictionary.
/// Works on every iPad, with or without Apple Intelligence.
@MainActor
final class Lexicon {
    static let shared = Lexicon()
    private let checker = UITextChecker()
    private let language = "en_US"

    func isWord(_ word: String) -> Bool {
        guard word.count > 1 else { return ["a", "i", "A", "I"].contains(word) }
        let range = NSRange(location: 0, length: (word as NSString).length)
        let miss = checker.rangeOfMisspelledWord(in: word, range: range, startingAt: 0, wrap: false, language: language)
        return miss.location == NSNotFound
    }

    /// Completions for a partial word, most likely first (as ordered by the system).
    func completions(for partial: String, limit: Int = 4) -> [String] {
        guard partial.count >= 2 else { return [] }
        let range = NSRange(location: 0, length: (partial as NSString).length)
        let found = checker.completions(forPartialWordRange: range, in: partial, language: language) ?? []
        return Array(found.prefix(limit)).map { match(case: $0, to: partial) }
    }

    /// Keeps the user's capitalisation ("Mito" → "Mitochondria").
    private func match(case word: String, to partial: String) -> String {
        guard let first = partial.first, first.isUppercase else { return word }
        if partial.count > 1, partial == partial.uppercased() { return word.uppercased() }
        return word.prefix(1).uppercased() + word.dropFirst()
    }
}
