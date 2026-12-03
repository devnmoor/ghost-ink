import CryptoKit
import XCTest
@testable import GhostInk

/// Builds a small fake handwriting style from the Hershey fallback so tests don't need captured ink.
enum TestStyles {
    static func fake(characters: String = "abcdefghijklmnopqrstuvwxyzTHK'.,") -> HandwritingStyle {
        var style = HandwritingStyle()
        for ch in characters {
            guard var sample = HersheyFont.sample(for: ch, metrics: style.metrics) else { continue }
            sample.strokes = sample.strokes.map { HandwritingSynthesizer.retimed($0, speed: 7) }
            style.add(sample)
            var second = sample
            second.id = UUID()
            second.strokes = second.strokes.map { $0.transformed(CGAffineTransform(scaleX: 1.05, y: 0.97)) }
            style.add(second)
        }
        return style
    }
}

final class InkModelTests: XCTestCase {
    func testStrokeRoundTripsThroughCompactEncoding() throws {
        let stroke = InkStroke(points: [
            InkPoint(x: 1.5, y: -2.25, t: 0, force: 0.8, width: 2.5, azimuth: 0.3, altitude: 1.1),
            InkPoint(x: 3.0, y: 4.0, t: 0.05, force: 1.2, width: 2.75, azimuth: 0.31, altitude: 1.0),
        ], startTime: 0.42)
        let data = try JSONEncoder().encode(stroke)
        let decoded = try JSONDecoder().decode(InkStroke.self, from: data)
        XCTAssertEqual(decoded.points.count, 2)
        XCTAssertEqual(decoded.startTime, 0.42, accuracy: 1e-9)
        XCTAssertEqual(decoded.points[1].x, 3.0, accuracy: 1e-5)
        XCTAssertEqual(decoded.points[0].force, 0.8, accuracy: 1e-5)
    }

    func testDensifyKeepsEndpointsAndLimitsSpacing() {
        let stroke = InkStroke(points: [InkPoint(x: 0, y: 0), InkPoint(x: 10, y: 0)])
        let dense = stroke.densified(maxSpacing: 1)
        XCTAssertEqual(dense.points.first?.x, 0)
        XCTAssertEqual(dense.points.last?.x, 10)
        XCTAssertGreaterThanOrEqual(dense.points.count, 11)
    }

    func testPrefixThroughTimeInterpolates() {
        let stroke = InkStroke(points: [InkPoint(x: 0, y: 0, t: 0), InkPoint(x: 10, y: 0, t: 1)])
        let half = stroke.prefix(throughTime: 0.5)
        XCTAssertEqual(half?.points.last?.x ?? -1, 5, accuracy: 1e-9)
        XCTAssertNil(stroke.prefix(throughTime: -1))
    }

    func testSeededRandomIsDeterministic() {
        var a = SeededRandom(seed: 99), b = SeededRandom(seed: 99)
        for _ in 0..<10 { XCTAssertEqual(a.next(), b.next()) }
        XCTAssertEqual("ghost".stableHash, "ghost".stableHash)
        XCTAssertNotEqual("ghost".stableHash, "Ghost".stableHash)
    }
}

final class SynthesizerTests: XCTestCase {
    func testTokenizer() {
        let tokens = HandwritingSynthesizer.tokenize("Hi  there\nfriend")
        XCTAssertEqual(tokens, [.word("Hi"), .space(2), .word("there"), .newline, .word("friend")])
    }

    func testSameSeedGivesSameInkAndDifferentSeedDiffers() {
        let synth = HandwritingSynthesizer(style: TestStyles.fake())
        var options = SynthesisOptions()
        options.seed = 5
        let a = synth.synthesize("hello there", options: options)
        let b = synth.synthesize("hello there", options: options)
        XCTAssertEqual(a.strokes, b.strokes)
        options.seed = 6
        let c = synth.synthesize("hello there", options: options)
        XCTAssertNotEqual(a.strokes, c.strokes)
    }

    func testWordsAreLaidOutLeftToRightAndCaretAdvances() {
        let synth = HandwritingSynthesizer(style: TestStyles.fake())
        var options = SynthesisOptions()
        options.xHeight = 10
        options.origin = CGPoint(x: 100, y: 200)
        let result = synth.synthesize("one two three", options: options)
        XCTAssertEqual(result.words.map(\.text), ["one", "two", "three"])
        XCTAssertLessThan(result.words[0].bounds.maxX, result.words[1].bounds.minX)
        XCTAssertLessThan(result.words[1].bounds.maxX, result.words[2].bounds.minX)
        XCTAssertGreaterThan(Double(result.caret.x), 100)
        // Writing sits on the baseline: x-height letters end near y = 200.
        XCTAssertEqual(Double(result.words[0].bounds.maxY), 200, accuracy: 4)
    }

    func testWrappingStartsNewLines() {
        let synth = HandwritingSynthesizer(style: TestStyles.fake())
        var options = SynthesisOptions()
        options.xHeight = 10
        options.maxLineWidth = 120
        options.lineHeight = 30
        let result = synth.synthesize("the quick brown fox jumps over the lazy dog", options: options)
        XCTAssertGreaterThan(result.lineCount, 1)
        for word in result.words { XCTAssertLessThanOrEqual(Double(word.bounds.maxX), 120 + 15) }
    }

    func testLettersDoNotOverlapHeavily() {
        let synth = HandwritingSynthesizer(style: TestStyles.fake())
        var options = SynthesisOptions()
        options.variation = 0
        options.xHeight = 20
        let result = synth.synthesize("mmm", options: options)
        let glyphBounds = result.strokes.map(\.bounds)
        XCTAssertGreaterThan(glyphBounds.count, 2)
        let width = result.words[0].bounds.width
        XCTAssertGreaterThan(Double(width), 20 * 2.5, "three m's should be clearly wider than a single letter")
    }

    func testPartialAcceptKeepsLeadingWords() {
        let synth = HandwritingSynthesizer(style: TestStyles.fake())
        let result = synth.synthesize("alpha beta gamma", options: SynthesisOptions())
        let prefix = result.prefix(words: 2)
        XCTAssertEqual(prefix.words.map(\.text), ["alpha", "beta"])
        XCTAssertEqual(prefix.strokes.count, result.words[1].strokeRange.upperBound)
    }

    func testMissingCharactersFallBackInsteadOfDisappearing() {
        let synth = HandwritingSynthesizer(style: TestStyles.fake(characters: "abc"))
        let result = synth.synthesize("Q7!", options: SynthesisOptions())
        XCTAssertFalse(result.strokes.isEmpty)
    }

    func testTypographicCharactersAreNormalised() {
        XCTAssertEqual(HandwritingSynthesizer.normalizeForHandwriting("it\u{2019}s \u{201C}x\u{201D} \u{2014} ok\u{2026}"),
                       "it's \"x\" - ok...")
    }
}

final class StyleAnalyzerTests: XCTestCase {
    /// Simulates someone writing in the test boxes at twice the guide size, with a baseline offset.
    func testNormalisesSizeAndBaseline() {
        let metrics = StyleMetrics()
        var boxes: [CapturedBox] = []
        for ch in "acemnorsuvwxzbdhkl" {
            guard let glyph = HersheyFont.sample(for: ch, metrics: metrics) else { continue }
            let strokes = glyph.strokes.map {
                $0.transformed(CGAffineTransform(a: 40, b: 0, c: 0, d: 40, tx: 300, ty: 502), widthScale: 40)
            }
            boxes.append(CapturedBox(character: ch, strokes: strokes, baselineY: 500, guideXHeight: 20))
        }
        let style = StyleAnalyzer.buildStyle(boxes: boxes, calibration: nil)
        XCTAssertEqual(style.metrics.guideRatio, 1.9, accuracy: 0.2)
        let x = style.variants(for: "x").first!
        XCTAssertEqual(-Double(x.bounds.minY), 1, accuracy: 0.2, "x-height normalised to 1")
        XCTAssertEqual(Double(x.bounds.maxY), 0, accuracy: 0.05, "letters sit on the baseline")
        XCTAssertEqual(Double(x.bounds.minX), 0, accuracy: 0.001)
        XCTAssertGreaterThan(style.metrics.ascender, 1.2)
    }

    func testMeasuresWordGapsFromCalibrationLine() {
        // Three "words" of two letters each; letters 0.2 apart, words 1.0 apart.
        var strokes: [InkStroke] = []
        var x = 0.0
        for word in 0..<3 {
            for _ in 0..<2 {
                strokes.append(InkStroke(points: [InkPoint(x: x, y: 0, width: 0), InkPoint(x: x + 1, y: -1, width: 0)]))
                x += 1.2
            }
            if word < 2 { x += 0.8 }
        }
        let gaps = StyleAnalyzer.measureGaps(strokes: strokes, expectedWordGaps: 2)
        XCTAssertEqual(gaps?.word ?? 0, 1.0, accuracy: 0.01)
    }

    func testStyleCodecRoundTrips() throws {
        let style = TestStyles.fake(characters: "ab")
        let key = SymmetricKey(size: .bits256)
        let sealed = try StyleVault.seal(style, using: key)
        let opened = try StyleVault.open(sealed, using: key)
        XCTAssertEqual(opened.sampleCount, style.sampleCount)
        XCTAssertThrowsError(try StyleVault.open(sealed, using: SymmetricKey(size: .bits256)))
    }

    func testStyleSealsAndOpensWithKeychainKey() throws {
        let style = TestStyles.fake(characters: "ab")
        let sealed: Data
        do {
            sealed = try StyleVault.seal(style)
        } catch StyleVault.VaultError.keychain(let status) {
            throw XCTSkip("The keychain isn't available to this unsigned test host (OSStatus \(status)).")
        }
        let opened = try StyleVault.open(sealed)
        XCTAssertEqual(opened.sampleCount, style.sampleCount)
    }
}

final class PolicyTests: XCTestCase {
    let policy = SynthesisPolicy(protectedNames: ["Nora Moor"])

    func testRefusesNameOnItsOwn() {
        XCTAssertNotEqual(policy.evaluate("Nora Moor"), .allowed)
        XCTAssertNotEqual(policy.evaluate("  nora   moor. "), .allowed)
        XCTAssertNotEqual(policy.evaluate("N. Moor"), .allowed)
        XCTAssertNotEqual(policy.evaluate("Signature: anything"), .allowed)
        XCTAssertNotEqual(policy.evaluate("x______"), .allowed)
    }

    func testAllowsOrdinaryNotes() {
        XCTAssertEqual(policy.evaluate("Nora Moor's lab report on signed integers"), .allowed)
        XCTAssertEqual(policy.evaluate("signed integer overflow"), .allowed)
        XCTAssertEqual(policy.evaluate("The mitochondria is the powerhouse"), .allowed)
    }
}
