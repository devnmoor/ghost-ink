import Foundation
import CoreGraphics

/// Raw handwriting captured from one box of the handwriting test, in canvas coordinates.
struct CapturedBox: Sendable {
    var character: Character
    var strokes: [InkStroke]
    var baselineY: Double
    /// Height of the dashed x-height guide, in points.
    var guideXHeight: Double
}

/// The calibration sentence as written on the ruled line.
struct CapturedCalibration: Sendable {
    var text: String
    var strokes: [InkStroke]
    var baselineY: Double
    var guideXHeight: Double
}

/// Turns handwriting-test captures into a normalised `HandwritingStyle`.
enum StyleAnalyzer {
    static let xHeightLetters = Set("acemnorsuvwxz")
    static let ascenderLetters = Set("bdfhklt")
    static let descenderCharacters = Set("gjpqy,;")
    static let floatingCharacters = Set("'\"-*^~=+")
    static let slantLetters = Set("bdhklt1IHLT")

    static func buildStyle(boxes: [CapturedBox],
                           calibration: CapturedCalibration?,
                           mergingInto existing: HandwritingStyle? = nil) -> HandwritingStyle {
        var style = existing ?? HandwritingStyle()

        // 1. Express every capture in guide units: baseline at 0, guide x-height = 1.
        var guideSamples: [GlyphSample] = boxes.compactMap { box in
            let strokes = box.strokes.filter { $0.points.count > 0 }
            guard !strokes.isEmpty, box.guideXHeight > 0 else { return nil }
            let g = box.guideXHeight
            let minX = Double(strokes.bounds.minX)
            let firstTime = strokes.map(\.startTime).min() ?? 0
            let normalised = strokes.map { stroke -> InkStroke in
                var s = stroke.transformed(CGAffineTransform(a: 1 / g, b: 0, c: 0, d: 1 / g,
                                                             tx: -minX / g, ty: -box.baselineY / g),
                                           widthScale: 1 / g)
                s.startTime = stroke.startTime - firstTime
                return s
            }
            return GlyphSample(character: String(box.character), strokes: normalised)
        }
        guard !guideSamples.isEmpty else { return style }

        // 2. How big does this person write relative to the guide? Rescale so x-height = 1.
        let measuredHeights = guideSamples
            .filter { $0.character.count == 1 && xHeightLetters.contains(Character($0.character)) }
            .map { -Double($0.bounds.minY) }
            .filter { $0 > 0.15 }
        let ratio: Double
        if measuredHeights.count >= 3 {
            ratio = clamp(median(measuredHeights), 0.3, 3)
        } else if existing != nil {
            ratio = style.metrics.guideRatio
        } else {
            ratio = 1
        }
        style.metrics.guideRatio = ratio
        guideSamples = guideSamples.map { scaled($0, by: 1 / ratio) }

        // 3. Sit letters on the baseline. Most people drift a little inside a box; letters without
        //    descenders are snapped to the line, the rest get the median correction.
        let baselineOffsets = guideSamples.compactMap { sample -> Double? in
            guard let ch = sample.character.first, sitsOnBaseline(ch) else { return nil }
            return Double(sample.bounds.maxY)
        }
        let globalOffset = baselineOffsets.isEmpty ? 0 : clamp(median(baselineOffsets), -0.5, 0.5)
        guideSamples = guideSamples.map { sample in
            guard let ch = sample.character.first else { return sample }
            let dy = sitsOnBaseline(ch) ? -Double(sample.bounds.maxY) : -globalOffset
            var copy = sample
            copy.strokes = sample.strokes.offsetBy(dx: 0, dy: dy)
            return copy
        }

        for sample in guideSamples { style.add(sample) }

        // 4. Metrics over every sample in the style (old and new).
        style.metrics = measure(style: style, base: style.metrics)

        // 5. Spacing from the calibration sentence.
        if let calibration, !calibration.strokes.isEmpty {
            let g = calibration.guideXHeight * ratio
            let minX = Double(calibration.strokes.bounds.minX)
            let firstTime = calibration.strokes.map(\.startTime).min() ?? 0
            let normalised = calibration.strokes.map { stroke -> InkStroke in
                var s = stroke.transformed(CGAffineTransform(a: 1 / g, b: 0, c: 0, d: 1 / g,
                                                             tx: -minX / g, ty: -calibration.baselineY / g),
                                           widthScale: 1 / g)
                s.startTime = stroke.startTime - firstTime
                return s
            }
            style.calibration = normalised
            style.calibrationText = calibration.text
            let spaces = calibration.text.filter { $0 == " " }.count
            if let gaps = measureGaps(strokes: normalised, expectedWordGaps: spaces) {
                style.metrics.wordGap = gaps.word
                if let letter = gaps.letter { style.metrics.letterGap = letter }
            }
        }
        return style
    }

    /// Recomputes metrics from the samples in a style. Exposed for the glyph editor, which removes samples.
    static func measure(style: HandwritingStyle, base: StyleMetrics) -> StyleMetrics {
        var m = base
        let samples = style.glyphs.values.flatMap { $0 }
        func heights(_ set: Set<Character>) -> [Double] {
            samples.filter { sample in sample.character.first.map { set.contains($0) } ?? false }.map { -Double($0.bounds.minY) }.filter { $0 > 0.2 }
        }
        let caps = samples.filter {
            guard let c = $0.character.first else { return false }
            return (c.isUppercase && c != "Q" && c != "J") || c.isNumber
        }.map { -Double($0.bounds.minY) }.filter { $0 > 0.3 }
        if caps.count >= 3 { m.capHeight = clamp(median(caps), 1.05, 3.2) }
        let asc = heights(ascenderLetters)
        if asc.count >= 2 { m.ascender = clamp(median(asc), 1.1, 3.4) }
        let desc = samples.filter { $0.character.first.map { "gjpqy".contains($0) } ?? false }
            .map { Double($0.bounds.maxY) }.filter { $0 > 0.1 }
        if desc.count >= 2 { m.descender = clamp(median(desc), 0.2, 1.6) }

        let widths = samples.flatMap { $0.strokes.flatMap { $0.points.map(\.width) } }.filter { $0 > 0 }
        if widths.count > 10 { m.strokeWidth = clamp(median(widths), 0.02, 0.5) }

        var slants: [Double] = []
        for sample in samples where sample.character.first.map({ slantLetters.contains($0) }) ?? false {
            for stroke in sample.strokes {
                let b = stroke.bounds
                guard Double(b.height) > 0.8, b.height > b.width * 1.5 else { continue }
                if let slope = regressionSlope(stroke) { slants.append(atan(-slope) * 180 / .pi) }
            }
        }
        if slants.count >= 3 { m.slantDegrees = clamp(median(slants), -35, 35) }

        var ink = 0.0, time = 0.0
        for sample in samples {
            for stroke in sample.strokes where stroke.duration > 0.02 {
                ink += stroke.length
                time += stroke.duration
            }
        }
        if time > 0.5 { m.speed = clamp(ink / time, 1.5, 40) }
        m.lineHeight = max(m.ascender + m.descender + 0.9, 2.6)
        return m
    }

    /// Finds the gaps between groups of ink in a line of writing. The `expectedWordGaps` widest gaps are
    /// taken to be the spaces between words; the rest (where letters are not joined) are letter gaps.
    static func measureGaps(strokes: [InkStroke], expectedWordGaps: Int) -> (word: Double, letter: Double?)? {
        let intervals = strokes.map { s -> (Double, Double) in
            let b = s.bounds
            let pad = s.medianWidth / 2
            return (Double(b.minX) - pad, Double(b.maxX) + pad)
        }.sorted { $0.0 < $1.0 }
        guard var current = intervals.first else { return nil }
        var clusters: [(Double, Double)] = []
        for interval in intervals.dropFirst() {
            if interval.0 <= current.1 { current.1 = max(current.1, interval.1) } else {
                clusters.append(current); current = interval
            }
        }
        clusters.append(current)
        guard clusters.count > expectedWordGaps, expectedWordGaps > 0 else { return nil }
        var gaps: [Double] = []
        for i in 1..<clusters.count { gaps.append(clusters[i].0 - clusters[i - 1].1) }
        let sorted = gaps.sorted(by: >)
        let word = median(Array(sorted.prefix(expectedWordGaps)))
        let rest = sorted.dropFirst(expectedWordGaps).filter { $0 > 0 }
        let letter = rest.count >= 3 ? clamp(median(Array(rest)), 0.04, 0.5) : nil
        return (clamp(word, 0.3, 2.2), letter)
    }

    // MARK: Helpers

    static func sitsOnBaseline(_ c: Character) -> Bool {
        !descenderCharacters.contains(c) && !floatingCharacters.contains(c) && c != "Q" && c != "J" && c != "f"
            && c != "(" && c != ")" && c != "[" && c != "]" && c != "_"
    }

    static func scaled(_ sample: GlyphSample, by factor: Double) -> GlyphSample {
        var copy = sample
        copy.strokes = sample.strokes.map {
            $0.transformed(CGAffineTransform(scaleX: factor, y: factor), widthScale: factor)
        }
        return copy
    }

    /// Slope dx/dy of the best-fit line through a stroke.
    static func regressionSlope(_ stroke: InkStroke) -> Double? {
        let pts = stroke.points
        guard pts.count >= 4 else { return nil }
        let n = Double(pts.count)
        let my = pts.reduce(0) { $0 + $1.y } / n
        let mx = pts.reduce(0) { $0 + $1.x } / n
        var num = 0.0, den = 0.0
        for p in pts {
            num += (p.y - my) * (p.x - mx)
            den += (p.y - my) * (p.y - my)
        }
        guard den > 1e-9 else { return nil }
        return num / den
    }
}

func median(_ values: [Double]) -> Double {
    guard !values.isEmpty else { return 0 }
    let s = values.sorted()
    let mid = s.count / 2
    return s.count % 2 == 0 ? (s[mid - 1] + s[mid]) / 2 : s[mid]
}

func clamp<T: Comparable>(_ v: T, _ lo: T, _ hi: T) -> T { min(max(v, lo), hi) }
