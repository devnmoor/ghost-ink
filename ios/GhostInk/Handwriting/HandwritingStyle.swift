import Foundation
import CoreGraphics

/// One captured example of a character, normalised so the baseline is y = 0,
/// the writer's x-height is 1 and the left edge of the ink is x = 0 (y grows downward).
struct GlyphSample: Codable, Hashable, Identifiable, Sendable {
    var id = UUID()
    var character: String
    var strokes: [InkStroke]
    var capturedAt = Date()

    var bounds: CGRect { strokes.bounds }
    var advance: Double { max(bounds.maxX, 0) }
}

/// Measurements that describe how someone writes, all in x-height units.
struct StyleMetrics: Codable, Hashable, Sendable {
    var capHeight: Double = 1.5
    var ascender: Double = 1.65
    var descender: Double = 0.6
    /// Gap between letters inside a word.
    var letterGap: Double = 0.16
    /// Gap between words.
    var wordGap: Double = 0.75
    /// Positive values lean to the right.
    var slantDegrees: Double = 0
    /// Baseline-to-baseline distance used when text wraps.
    var lineHeight: Double = 3.0
    /// Median ink width.
    var strokeWidth: Double = 0.11
    var sizeJitter: Double = 0.035
    var rotationJitterDegrees: Double = 1.1
    var baselineJitter: Double = 0.03
    /// Ink travelled per second while writing, in x-heights.
    var speed: Double = 7
    /// Measured x-height divided by the test's guide x-height. Lets later test rounds be scaled consistently.
    var guideRatio: Double = 1
}

/// A handwriting style: a set of captured glyph variants plus measured metrics.
/// Several styles live together in the user's Font Book.
struct HandwritingStyle: Codable, Hashable, Sendable {
    var version = 1
    var glyphs: [String: [GlyphSample]] = [:]
    var metrics = StyleMetrics()
    /// The calibration sentence as written, normalised like glyphs. Used for previews and spacing.
    var calibration: [InkStroke] = []
    var calibrationText = ""

    func variants(for character: Character) -> [GlyphSample] {
        glyphs[String(character)] ?? []
    }

    var sampleCount: Int { glyphs.values.reduce(0) { $0 + $1.count } }

    /// Share of the standard character set this style can write without falling back.
    var coverage: Double {
        let required = HandwritingTestPlan.coreCharacters
        let have = required.filter { !(glyphs[String($0)]?.isEmpty ?? true) }.count
        return Double(have) / Double(required.count)
    }

    var missingCharacters: [Character] {
        HandwritingTestPlan.allCharacters.filter { glyphs[String($0)]?.isEmpty ?? true }
    }

    mutating func add(_ sample: GlyphSample) {
        glyphs[sample.character, default: []].append(sample)
    }

    mutating func remove(sampleID: UUID) {
        for key in glyphs.keys {
            glyphs[key]?.removeAll { $0.id == sampleID }
            if glyphs[key]?.isEmpty == true { glyphs[key] = nil }
        }
    }
}

/// What the handwriting test asks someone to write.
struct HandwritingTestPlan: Hashable, Sendable {
    enum Depth: String, CaseIterable, Identifiable, Codable, Sendable {
        case quick, full, improve
        var id: String { rawValue }
        var title: String {
            switch self {
            case .quick: "Quick (about 5 minutes)"
            case .full: "Full (about 10 minutes, most natural)"
            case .improve: "Add another round"
            }
        }
    }

    static let lowercase = Array("abcdefghijklmnopqrstuvwxyz")
    static let uppercase = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ")
    static let digits = Array("0123456789")
    static let basicPunctuation = Array(".,'!?:-()")
    static let extraPunctuation = Array("\";/&@#%+=$*<>[]_")
    static var coreCharacters: [Character] { lowercase + uppercase + digits + basicPunctuation }
    static var allCharacters: [Character] { coreCharacters + extraPunctuation }

    static let calibrationSentence = "The quick brown fox jumps over the lazy dog"

    var depth: Depth
    /// Characters in the order they are asked for. Repeats are intentional: every repeat becomes a variant.
    var prompts: [Character]
    var includesCalibration: Bool

    init(depth: Depth, existing: HandwritingStyle? = nil) {
        self.depth = depth
        switch depth {
        case .quick:
            prompts = Self.interleave(Self.lowercase, rounds: 2) + Self.uppercase + Self.digits + Self.basicPunctuation
            includesCalibration = true
        case .full:
            prompts = Self.interleave(Self.lowercase, rounds: 3)
                + Self.interleave(Self.uppercase, rounds: 2)
                + Self.interleave(Self.digits, rounds: 2)
                + Self.basicPunctuation + Self.extraPunctuation
            includesCalibration = true
        case .improve:
            // One more round of everything, prioritising characters with the fewest variants.
            let style = existing ?? HandwritingStyle()
            let sorted = Self.allCharacters.sorted {
                style.variants(for: $0).count < style.variants(for: $1).count
            }
            prompts = Array(sorted.prefix(60))
            includesCalibration = false
        }
    }

    /// Rounds are spread out ("abc…abc…") rather than repeated back to back ("aaa"),
    /// which gives more natural, independent variants.
    private static func interleave(_ chars: [Character], rounds: Int) -> [Character] {
        (0..<rounds).flatMap { _ in chars }
    }
}
