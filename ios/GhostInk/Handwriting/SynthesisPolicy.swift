import Foundation

/// Guards against the most obvious misuse of a handwriting model: producing someone's signature.
///
/// Ghost Ink refuses to write text that is just the account holder's name (or a style's name),
/// or text that is set up as a signature line. Every stroke it does write is tagged as generated
/// (see `InkProvenance`) and can be tinted so it is never mistaken for original ink.
struct SynthesisPolicy: Sendable {
    enum Decision: Equatable, Sendable {
        case allowed
        case refused(reason: String)
    }

    /// Names the user is known by (account display name, style owner names).
    var protectedNames: [String]

    /// Phrases that set up a signature line. Kept narrow so ordinary notes ("signed integer") still work.
    static let signaturePrefixes = ["signature:", "signed:", "sign:", "/s/"]
    static let signaturePhrases = ["sign here", "autograph"]

    func evaluate(_ text: String) -> Decision {
        let normalised = Self.normalise(text)
        guard !normalised.isEmpty else { return .allowed }

        let looksLikeSignatureLine = Self.signaturePrefixes.contains { normalised.hasPrefix($0) }
            || Self.signaturePhrases.contains { normalised.contains($0) }
            || normalised.range(of: #"x\s*_{3,}"#, options: .regularExpression) != nil
        if looksLikeSignatureLine {
            return .refused(reason: "Ghost Ink doesn't write signatures.")
        }

        for name in protectedNames {
            let n = Self.normalise(name)
            guard n.count >= 2 else { continue }
            // Refuse a line that is only the name (with or without initials or punctuation).
            let stripped = normalised.replacingOccurrences(of: ".", with: "").trimmingCharacters(in: .whitespaces)
            if stripped == n || stripped == n.replacingOccurrences(of: " ", with: "") {
                return .refused(reason: "Ghost Ink won't write your name on its own, so it can't be used as a signature.")
            }
            let parts = n.split(separator: " ")
            if parts.count >= 2, let first = parts.first, let last = parts.last {
                let initialForm = "\(first.prefix(1)) \(last)"
                if stripped == initialForm || stripped == "\(first) \(last.prefix(1))" {
                    return .refused(reason: "Ghost Ink won't write your name on its own, so it can't be used as a signature.")
                }
            }
        }
        return .allowed
    }

    static func normalise(_ s: String) -> String {
        s.lowercased()
            .folding(options: [.diacriticInsensitive], locale: nil)
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
            .trimmingCharacters(in: CharacterSet(charactersIn: ",;:!-–—"))
    }
}
