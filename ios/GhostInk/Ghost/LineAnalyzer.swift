import CoreGraphics
import PencilKit

/// Geometry of the line the user is currently writing.
struct WritingLine: Equatable {
    var strokeIndices: [Int]
    var bounds: CGRect
    /// Estimated baseline (y of the bottom of letters without descenders).
    var baseline: Double
    /// Estimated height of lowercase letters, in points.
    var xHeight: Double
    var leftEdge: Double
    var rightEdge: Double

    /// Area to send to handwriting recognition: the line plus a little padding.
    var recognitionRect: CGRect { bounds.insetBy(dx: -xHeight, dy: -xHeight * 0.8) }
}

enum LineAnalyzer {
    /// Finds the strokes on the same line as `strokes[anchorIndex]`.
    static func line(in strokes: [PKStroke], anchorIndex: Int, lineSpacingHint: Double?) -> WritingLine? {
        guard strokes.indices.contains(anchorIndex) else { return nil }
        let boxes = strokes.map(\.renderBounds)
        let anchor = boxes[anchorIndex]
        guard !anchor.isNull else { return nil }

        var center = Double(anchor.midY)
        var halfBand = max(Double(anchor.height) * 0.6, 10)
        if let spacing = lineSpacingHint { halfBand = max(halfBand, spacing * 0.42) }

        var members: [Int] = []
        for _ in 0..<2 {
            members = boxes.indices.filter { i in
                let b = boxes[i]
                guard !b.isNull else { return false }
                return abs(Double(b.midY) - center) <= halfBand
                    && b.maxX >= anchor.minX - 900 && b.minX <= anchor.maxX + 80
            }
            guard !members.isEmpty else { return nil }
            let mids = members.map { Double(boxes[$0].midY) }.sorted()
            center = mids[mids.count / 2]
        }
        // Split the line wherever there's a big horizontal gap and keep the run that contains the anchor,
        // so text in another column isn't treated as part of this line.
        let sorted = members.sorted { boxes[$0].minX < boxes[$1].minX }
        let maxGap = max(halfBand * 6, 140)
        var runs: [[Int]] = []
        var lastMaxX = -Double.infinity
        for i in sorted {
            if runs.isEmpty || Double(boxes[i].minX) - lastMaxX > maxGap {
                runs.append([i])
            } else {
                runs[runs.count - 1].append(i)
            }
            lastMaxX = max(lastMaxX, Double(boxes[i].maxX))
        }
        let lineStrokes = runs.first(where: { $0.contains(anchorIndex) }) ?? members
        let bounds = lineStrokes.reduce(CGRect.null) { $0.union(boxes[$1]) }
        let heights = lineStrokes.map { Double(boxes[$0].height) }.filter { $0 > 2 }.sorted()
        let roughX = heights.isEmpty ? 12 : heights[heights.count / 2] * 0.75
        let bottoms = lineStrokes.map { Double(boxes[$0].maxY) }.sorted()
        let baseline = bottoms.isEmpty ? Double(bounds.maxY) : bottoms[Int(Double(bottoms.count - 1) * 0.7)]
        return WritingLine(strokeIndices: lineStrokes.sorted(), bounds: bounds, baseline: baseline,
                           xHeight: clamp(roughX, 4, 80),
                           leftEdge: Double(bounds.minX), rightEdge: Double(bounds.maxX))
    }

    /// Refines size and baseline once the line has been read, using the writer's own proportions.
    /// A line containing "l" or a capital reaches the ascender height; one with "g" or "y" drops to the descender.
    static func refine(_ line: WritingLine, recognizedText: String, metrics: StyleMetrics) -> WritingLine {
        let letters = recognizedText.filter(\.isLetter)
        guard letters.count >= 2 else { return line }
        let tall = letters.contains { $0.isUppercase || "bdfhklt".contains($0) } || recognizedText.contains { $0.isNumber }
        let deep = letters.contains { "gjpqy".contains($0) }
        let top = tall ? max(metrics.ascender, metrics.capHeight) : 1
        let bottom = deep ? metrics.descender : 0
        let height = Double(line.bounds.height)
        guard height > 2 else { return line }
        var refined = line
        refined.xHeight = clamp(height / (top + bottom), 4, 80)
        refined.baseline = Double(line.bounds.maxY) - bottom * refined.xHeight
        return refined
    }
}
