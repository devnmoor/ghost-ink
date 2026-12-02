import Foundation
import CoreGraphics

struct SynthesisOptions: Sendable {
    /// Height of a lowercase "x", in points.
    var xHeight: Double = 12
    /// Baseline point where writing starts.
    var origin: CGPoint = .zero
    /// Where wrapped lines start. Defaults to `origin.x`.
    var lineStartX: Double?
    /// Wrap width measured from `lineStartX`. `nil` writes one line.
    var maxLineWidth: Double?
    /// Baseline-to-baseline distance in points. Defaults to the style's line height.
    var lineHeight: Double?
    var seed: UInt64 = 1
    /// 0 gives tidy, repeatable handwriting; 1 is natural variation.
    var variation: Double = 1
    /// Start with a word gap (used when suggesting the next word).
    var startsWithSpace = false
    /// Start with a letter gap (used when finishing a word the user started).
    var continuesWord = false
    var widthScale: Double = 1
    /// Values above 1 slow the write-on animation down.
    var timeScale: Double = 1
}

struct SynthesizedWord: Sendable, Hashable {
    var text: String
    /// Indices into `SynthesisResult.strokes`.
    var strokeRange: Range<Int>
    var bounds: CGRect
    var line: Int
}

struct SynthesisResult: Sendable {
    var strokes: [InkStroke]
    var words: [SynthesizedWord]
    /// Baseline point where the next character would go.
    var caret: CGPoint
    var lineCount: Int
    var duration: Double
    var bounds: CGRect { strokes.bounds }

    static let empty = SynthesisResult(strokes: [], words: [], caret: .zero, lineCount: 0, duration: 0)

    /// Keeps only the first `count` words (used when the user accepts part of a suggestion).
    func prefix(words count: Int) -> SynthesisResult {
        guard count < words.count else { return self }
        let kept = Array(words.prefix(count))
        let end = kept.last?.strokeRange.upperBound ?? 0
        let strokes = Array(self.strokes.prefix(end))
        let caretX = (kept.last?.bounds.maxX ?? caret.x)
        return SynthesisResult(strokes: strokes, words: kept,
                               caret: CGPoint(x: caretX, y: caret.y),
                               lineCount: (kept.last?.line ?? 0) + 1,
                               duration: strokes.duration)
    }
}

/// Writes text in a captured handwriting style.
///
/// Each character picks one of the writer's own samples (never the same one twice in a row),
/// then gets small, smooth changes in size, angle, baseline and stroke path so repeated letters
/// don't look stamped. Letters are spaced by comparing their actual ink outlines band by band,
/// which keeps pairs like "To" and "ry" natural instead of using fixed boxes.
final class HandwritingSynthesizer {
    let style: HandwritingStyle
    private var fallbackCache: [Character: GlyphSample] = [:]

    private static let bandTop = -3.0
    private static let bandBottom = 1.6
    private static let bandCount = 18
    private static var bandHeight: Double { (bandBottom - bandTop) / Double(bandCount) }

    init(style: HandwritingStyle) {
        self.style = style
    }

    // MARK: Public API

    func synthesize(_ rawText: String, options: SynthesisOptions) -> SynthesisResult {
        let text = Self.normalizeForHandwriting(rawText)
        var rng = SeededRandom(seed: options.seed ^ text.stableHash)
        let m = style.metrics
        let xh = options.xHeight
        let v = clamp(options.variation, 0, 2)
        let lineStart = options.lineStartX ?? Double(options.origin.x)
        let lineHeight = options.lineHeight ?? m.lineHeight * xh

        var out: [InkStroke] = []
        var words: [SynthesizedWord] = []
        var penX = Double(options.origin.x)
        var baseline = Double(options.origin.y)
        var line = 0
        var clock = 0.0
        var pendingGap = options.startsWithSpace ? m.wordGap * xh : (options.continuesWord ? m.letterGap * xh : 0)
        var lastVariant: [Character: Int] = [:]
        var drift = 0.0

        for token in Self.tokenize(text) {
            switch token {
            case .newline:
                penX = lineStart
                baseline += lineHeight
                line += 1
                pendingGap = 0
                clock += 0.25
            case .space(let count):
                pendingGap += Double(count) * m.wordGap * xh * (1 + rng.gaussian(0.12) * v)
                clock += 0.12
            case .word(let word):
                let layout = layoutWord(word, rng: &rng, variation: v, lastVariant: &lastVariant, drift: &drift)
                let width = layout.width * xh
                if let maxWidth = options.maxLineWidth, penX > lineStart + 1,
                   penX + pendingGap + width > lineStart + maxWidth {
                    penX = lineStart
                    baseline += lineHeight
                    line += 1
                    pendingGap = 0
                }
                let originX = penX + pendingGap
                let firstIndex = out.count
                for glyph in layout.glyphs {
                    let glyphStart = clock
                    var glyphEnd = clock
                    for stroke in glyph.strokes {
                        var placed = stroke
                        placed.points = stroke.points.map { p in
                            var q = p
                            q.x = originX + (glyph.dx + p.x) * xh
                            q.y = baseline + (p.y + glyph.dy) * xh
                            q.width = max(p.width * xh * options.widthScale, 0.4)
                            q.t = p.t * options.timeScale
                            return q
                        }
                        placed.startTime = glyphStart + stroke.startTime * options.timeScale
                        glyphEnd = max(glyphEnd, placed.endTime)
                        out.append(placed)
                    }
                    clock = glyphEnd + 0.04 * options.timeScale
                }
                let range = firstIndex..<out.count
                let wordBounds = range.isEmpty
                    ? CGRect(x: originX, y: baseline - xh, width: width, height: xh)
                    : Array(out[range]).bounds
                words.append(SynthesizedWord(text: word, strokeRange: range, bounds: wordBounds, line: line))
                penX = originX + width
                pendingGap = 0
                clock += 0.1 * options.timeScale
            }
        }
        return SynthesisResult(strokes: out, words: words,
                               caret: CGPoint(x: penX, y: baseline),
                               lineCount: line + 1, duration: clock)
    }

    /// Width of `text` written on one line at the given x-height, in points.
    func width(of text: String, xHeight: Double) -> Double {
        var options = SynthesisOptions()
        options.xHeight = xHeight
        options.variation = 0
        let result = synthesize(text, options: options)
        return Double(result.caret.x)
    }

    // MARK: Layout

    private struct PlacedGlyph {
        var strokes: [InkStroke]
        var dx: Double
        var dy: Double
    }

    private struct WordLayout {
        var glyphs: [PlacedGlyph]
        var width: Double
    }

    private struct Instance {
        var strokes: [InkStroke]
        var left: [Double?]
        var right: [Double?]
        var minX: Double
        var maxX: Double
        var advanceOnly: Double?
    }

    private func layoutWord(_ word: String, rng: inout SeededRandom, variation v: Double,
                            lastVariant: inout [Character: Int], drift: inout Double) -> WordLayout {
        let m = style.metrics
        var glyphs: [PlacedGlyph] = []
        var previous: (instance: Instance, dx: Double)?
        var width = 0.0
        for ch in word {
            let instance = makeInstance(ch, rng: &rng, variation: v, lastVariant: &lastVariant)
            let gap = m.letterGap * (1 + rng.gaussian(0.15) * v)
            var dx = 0.0
            if let prev = previous {
                dx = kern(prev.instance, prevDX: prev.dx, next: instance, gap: gap)
            }
            drift = drift * 0.7 + rng.gaussian(m.baselineJitter) * v
            glyphs.append(PlacedGlyph(strokes: instance.strokes, dx: dx, dy: drift))
            width = max(width, dx + (instance.advanceOnly ?? instance.maxX))
            previous = (instance, dx)
        }
        return WordLayout(glyphs: glyphs, width: width)
    }

    private func kern(_ prev: Instance, prevDX: Double, next: Instance, gap: Double) -> Double {
        if let advance = prev.advanceOnly { return prevDX + advance + gap }
        var needed = -Double.infinity
        let n = Self.bandCount
        for b in 0..<n {
            guard let r = prev.right[b] else { continue }
            for nb in max(0, b - 1)...min(n - 1, b + 1) {
                if let l = next.left[nb] { needed = max(needed, prevDX + r + gap - l) }
            }
        }
        if needed == -Double.infinity {
            needed = prevDX + prev.maxX + gap - next.minX
        }
        // Never start a letter before the middle of the previous one.
        let earliest = prevDX + (prev.minX + prev.maxX) / 2 - next.minX + gap * 0.5
        return max(needed, earliest)
    }

    private func makeInstance(_ ch: Character, rng: inout SeededRandom, variation v: Double,
                              lastVariant: inout [Character: Int]) -> Instance {
        let m = style.metrics
        guard let sample = pickSample(ch, rng: &rng, lastVariant: &lastVariant), !sample.strokes.isEmpty else {
            let advance = HersheyFont.advance(for: ch)
            return Instance(strokes: [], left: [], right: [], minX: 0, maxX: advance, advanceOnly: advance)
        }

        let b = sample.bounds
        let scale = 1 + rng.gaussian(m.sizeJitter) * v
        let angle = rng.gaussian(m.rotationJitterDegrees) * v * .pi / 180
        let pivot = CGPoint(x: b.midX, y: -0.5)
        let transform = CGAffineTransform(translationX: pivot.x, y: pivot.y)
            .rotated(by: angle)
            .scaledBy(x: scale, y: scale)
            .translatedBy(x: -pivot.x, y: -pivot.y)

        let amplitude = 0.013 * v
        let forceScale = 1 + rng.gaussian(0.05) * v
        var strokes: [InkStroke] = sample.strokes.map { stroke in
            var s = stroke.transformed(transform, widthScale: scale)
            if s.duration < 0.005 && s.points.count > 1 {
                s = Self.retimed(s, speed: m.speed)
            }
            if amplitude > 0 {
                let p1 = rng.unit() * 2 * .pi, p2 = rng.unit() * 2 * .pi
                let p3 = rng.unit() * 2 * .pi, p4 = rng.unit() * 2 * .pi
                var arc = 0.0
                for i in s.points.indices {
                    if i > 0 {
                        arc += hypot(s.points[i].x - s.points[i - 1].x, s.points[i].y - s.points[i - 1].y)
                    }
                    s.points[i].x += amplitude * (0.6 * sin(2 * .pi * arc / 0.9 + p1) + 0.4 * sin(2 * .pi * arc / 0.37 + p2))
                    s.points[i].y += amplitude * (0.6 * sin(2 * .pi * arc / 0.8 + p3) + 0.4 * sin(2 * .pi * arc / 0.41 + p4))
                    s.points[i].force *= forceScale
                }
            }
            return s
        }
        let minX = Double(strokes.bounds.minX)
        strokes = strokes.offsetBy(dx: -minX, dy: 0)
        let profile = Self.profile(of: strokes)
        return Instance(strokes: strokes, left: profile.left, right: profile.right,
                        minX: 0, maxX: Double(strokes.bounds.maxX), advanceOnly: nil)
    }

    private func pickSample(_ ch: Character, rng: inout SeededRandom,
                            lastVariant: inout [Character: Int]) -> GlyphSample? {
        let own = style.variants(for: ch)
        if !own.isEmpty {
            var index = Int(rng.unit() * Double(own.count)) % own.count
            if own.count > 1, let last = lastVariant[ch], last == index {
                index = (index + 1 + Int(rng.unit() * Double(own.count - 1))) % own.count
                if index == last { index = (last + 1) % own.count }
            }
            lastVariant[ch] = index
            return own[index]
        }
        if ch == "\u{2022}" { return Self.bulletSample(metrics: style.metrics) }
        if let borrowed = borrowedCase(ch, rng: &rng) { return borrowed }
        if let cached = fallbackCache[ch] { return cached }
        let fallback = HersheyFont.sample(for: ch, metrics: style.metrics)
        fallbackCache[ch] = fallback
        return fallback
    }

    /// Letters whose upper- and lowercase shapes match can stand in for each other at a different size.
    private func borrowedCase(_ ch: Character, rng: inout SeededRandom) -> GlyphSample? {
        let sameShape = Set("cosuvwxzCOSUVWXZ")
        guard sameShape.contains(ch) else { return nil }
        let other: Character = ch.isUppercase ? Character(ch.lowercased()) : Character(ch.uppercased())
        let variants = style.variants(for: other)
        guard !variants.isEmpty else { return nil }
        let pick = variants[Int(rng.unit() * Double(variants.count)) % variants.count]
        let factor = ch.isUppercase ? style.metrics.capHeight : 1 / style.metrics.capHeight
        var sample = StyleAnalyzer.scaled(pick, by: factor)
        sample.character = String(ch)
        return sample
    }

    // MARK: Geometry helpers

    private static func profile(of strokes: [InkStroke]) -> (left: [Double?], right: [Double?]) {
        var left = [Double?](repeating: nil, count: bandCount)
        var right = [Double?](repeating: nil, count: bandCount)
        for stroke in strokes {
            let dense = stroke.densified(maxSpacing: 0.06)
            for p in dense.points {
                let band = Int(((p.y - bandTop) / bandHeight).rounded(.down))
                guard band >= 0 && band < bandCount else { continue }
                let half = p.width / 2
                left[band] = min(left[band] ?? .infinity, p.x - half)
                right[band] = max(right[band] ?? -.infinity, p.x + half)
            }
        }
        return (left, right)
    }

    /// A small filled dot for bullet points, drawn as a tight spiral so it renders solid.
    static func bulletSample(metrics: StyleMetrics) -> GlyphSample {
        var points: [InkPoint] = []
        let turns = 2.5
        let steps = 24
        for i in 0...steps {
            let f = Double(i) / Double(steps)
            let angle = f * turns * 2 * .pi
            let r = 0.13 * (1 - f * 0.8)
            points.append(InkPoint(x: 0.15 + r * cos(angle), y: -0.5 + r * sin(angle), t: f * 0.25,
                                   force: 1, width: metrics.strokeWidth * 1.2))
        }
        return GlyphSample(character: "\u{2022}", strokes: [InkStroke(points: points)])
    }

    static func retimed(_ stroke: InkStroke, speed: Double) -> InkStroke {
        var s = stroke
        var t = 0.0
        for i in s.points.indices {
            if i > 0 {
                t += hypot(s.points[i].x - s.points[i - 1].x, s.points[i].y - s.points[i - 1].y) / max(speed, 0.5)
            }
            s.points[i].t = t
        }
        return s
    }

    // MARK: Tokenising

    /// Maps typographic characters people type on computers to ones people write by hand.
    static func normalizeForHandwriting(_ text: String) -> String {
        var out = ""
        for ch in text {
            switch ch {
            case "\u{2018}", "\u{2019}", "`": out.append("'")
            case "\u{201C}", "\u{201D}": out.append("\"")
            case "\u{2013}", "\u{2014}", "\u{2212}": out.append("-")
            case "\u{2026}": out.append("...")
            case "\u{00A0}": out.append(" ")
            case "\u{2022}", "\u{25CF}", "\u{00B7}": out.append("\u{2022}")
            default: out.append(ch)
            }
        }
        return out
    }

    enum Token: Equatable {
        case word(String)
        case space(Int)
        case newline
    }

    static func tokenize(_ text: String) -> [Token] {
        var tokens: [Token] = []
        var word = ""
        var spaces = 0
        func flushWord() { if !word.isEmpty { tokens.append(.word(word)); word = "" } }
        func flushSpaces() { if spaces > 0 { tokens.append(.space(spaces)); spaces = 0 } }
        for ch in text {
            if ch == "\n" || ch == "\r" {
                flushWord(); spaces = 0
                tokens.append(.newline)
            } else if ch == " " || ch == "\t" {
                flushWord()
                spaces += ch == "\t" ? 4 : 1
            } else {
                flushSpaces()
                word.append(ch)
            }
        }
        flushWord(); flushSpaces()
        return tokens
    }
}
