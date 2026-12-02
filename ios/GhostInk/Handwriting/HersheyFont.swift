import Foundation
import CoreGraphics

/// Single-stroke fallback glyphs, reshaped to a writer's metrics so a style that is missing
/// a character still produces something legible and roughly in keeping with their hand.
enum HersheyFont {
    struct Glyph {
        var left: Int
        var right: Int
        /// Polylines in Hershey units (y down, baseline 9, cap line -12).
        var strokes: [[CGPoint]]
    }

    private static let glyphs: [Character: Glyph] = {
        var table: [Character: Glyph] = [:]
        let lines = HersheySimplexData.source.split(separator: "\n", omittingEmptySubsequences: false)
        for (index, line) in lines.enumerated() where index < 95 {
            guard let scalar = Unicode.Scalar(UInt32(32 + index)) else { continue }
            let chars = Array(line.unicodeScalars)
            guard chars.count >= 2 else { continue }
            func value(_ s: Unicode.Scalar) -> Int { Int(s.value) - 82 }
            var strokes: [[CGPoint]] = []
            var current: [CGPoint] = []
            var i = 2
            while i + 1 < chars.count {
                if chars[i] == " " && chars[i + 1] == "R" {
                    if !current.isEmpty { strokes.append(current) }
                    current = []
                } else {
                    current.append(CGPoint(x: value(chars[i]), y: value(chars[i + 1])))
                }
                i += 2
            }
            if !current.isEmpty { strokes.append(current) }
            table[Character(scalar)] = Glyph(left: value(chars[0]), right: value(chars[1]), strokes: strokes)
        }
        return table
    }()

    static func hasGlyph(_ c: Character) -> Bool { glyphs[c] != nil }

    /// Builds a normalised glyph sample (baseline 0, x-height 1, left edge 0) shaped to `metrics`.
    static func sample(for character: Character, metrics: StyleMetrics) -> GlyphSample? {
        guard let glyph = glyphs[character] ?? glyphs["?"] else { return nil }
        let unit = 1.0 / 14.0 // Hershey simplex lowercase x-height is 14 units.
        let tall = character.isUppercase || character.isNumber
        let verticalScale = tall ? metrics.capHeight / 1.5 : 1.0
        let shear = tan(metrics.slantDegrees * .pi / 180)
        let width = metrics.strokeWidth

        var strokes: [InkStroke] = []
        var clock = 0.0
        for polyline in glyph.strokes {
            let smoothed = chaikin(polyline, iterations: polyline.count > 3 ? 2 : 0)
            var points: [InkPoint] = []
            var t = 0.0
            var previous: CGPoint?
            for p in smoothed {
                let y = (Double(p.y) - Double(HersheySimplexData.baseLine)) * unit * verticalScale
                let x = (Double(p.x) - Double(glyph.left)) * unit - y * shear
                let q = CGPoint(x: x, y: y)
                if let prev = previous { t += hypot(q.x - prev.x, q.y - prev.y) / max(metrics.speed, 1) }
                points.append(InkPoint(x: q.x, y: q.y, t: t, force: 1, width: width))
                previous = q
            }
            if points.count == 1 {
                // Dots (for example the period) need a little length to render.
                var dot = points[0]
                dot.x += width * 0.4; dot.t += 0.03
                points.append(dot)
            }
            strokes.append(InkStroke(points: points, startTime: clock))
            clock += t + 0.08
        }
        guard !strokes.isEmpty else {
            // Space or an empty glyph: return an invisible sample with the right advance.
            return GlyphSample(character: String(character), strokes: [])
        }
        let minX = Double(strokes.bounds.minX)
        return GlyphSample(character: String(character), strokes: strokes.offsetBy(dx: -minX, dy: 0))
    }

    static func advance(for character: Character) -> Double {
        guard let g = glyphs[character] else { return 0.6 }
        return Double(g.right - g.left) / 14.0
    }

    private static func chaikin(_ points: [CGPoint], iterations: Int) -> [CGPoint] {
        guard iterations > 0, points.count > 2 else { return points }
        var pts = points
        for _ in 0..<iterations {
            var next: [CGPoint] = [pts[0]]
            for i in 0..<(pts.count - 1) {
                let a = pts[i], b = pts[i + 1]
                next.append(CGPoint(x: 0.75 * a.x + 0.25 * b.x, y: 0.75 * a.y + 0.25 * b.y))
                next.append(CGPoint(x: 0.25 * a.x + 0.75 * b.x, y: 0.25 * a.y + 0.75 * b.y))
            }
            next.append(pts[pts.count - 1])
            pts = next
        }
        return pts
    }
}
