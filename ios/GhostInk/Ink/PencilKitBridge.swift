import PencilKit
import UIKit

/// Marks strokes that Ghost Ink generated, using the high bits of `PKStroke.randomSeed`.
/// The tag survives saving, undo, copy/paste and partial erasing (PencilKit keeps the seed on masked strokes),
/// so exported files and the "tint generated ink" option can always tell generated ink from original ink.
enum InkProvenance {
    static let magic: UInt32 = 0x6E1C_0000
    static let mask: UInt32 = 0xFFFF_0000

    static func generatedSeed() -> UInt32 { magic | UInt32.random(in: 0...0xFFFF) }

    static func isGenerated(_ stroke: PKStroke) -> Bool { stroke.randomSeed & mask == magic }

    static func generatedCount(in drawing: PKDrawing) -> Int { drawing.strokes.filter(isGenerated).count }
}

extension InkStroke {
    /// Captures a PencilKit stroke as dense points in drawing coordinates.
    init(_ stroke: PKStroke, startTime: Double = 0) {
        let path = stroke.path
        let transform = stroke.transform
        var pts: [InkPoint] = []
        for p in path.interpolatedPoints(by: .distance(1.5)) {
            let loc = p.location.applying(transform)
            pts.append(InkPoint(x: Double(loc.x), y: Double(loc.y), t: p.timeOffset,
                                force: Double(p.force), width: Double(p.size.width),
                                azimuth: Double(p.azimuth), altitude: Double(p.altitude)))
        }
        if pts.isEmpty, let first = path.first {
            let loc = first.location.applying(transform)
            pts.append(InkPoint(x: Double(loc.x), y: Double(loc.y), t: 0, force: Double(first.force),
                                width: Double(first.size.width)))
        }
        self.init(points: pts, startTime: startTime)
    }

    /// Builds a PencilKit stroke. `generated` tags it so it is never mistaken for original ink.
    func pkStroke(ink: PKInk, creationDate: Date, generated: Bool, opacity: CGFloat = 1) -> PKStroke {
        let controlPoints = points.map { p in
            PKStrokePoint(location: CGPoint(x: p.x, y: p.y),
                          timeOffset: p.t,
                          size: CGSize(width: p.width, height: p.width),
                          opacity: opacity,
                          force: CGFloat(max(p.force, 0.05)),
                          azimuth: CGFloat(p.azimuth),
                          altitude: CGFloat(p.altitude))
        }
        let path = PKStrokePath(controlPoints: controlPoints, creationDate: creationDate)
        let seed = generated ? InkProvenance.generatedSeed() : UInt32.random(in: 0...UInt32.max)
        return PKStroke(ink: ink, path: path, transform: .identity, mask: nil, randomSeed: seed)
    }
}

extension Array where Element == InkStroke {
    /// Converts synthesized strokes to PencilKit, matching the width of the pen the user has selected.
    func pkStrokes(ink: PKInk, targetWidth: Double?, generated: Bool, opacity: CGFloat = 1,
                   baseDate: Date = Date()) -> [PKStroke] {
        let widths = flatMap { $0.points.map(\.width) }.sorted()
        let medianWidth = widths.isEmpty ? 1 : widths[widths.count / 2]
        let factor: Double = {
            guard let targetWidth, medianWidth > 0 else { return 1 }
            return targetWidth / medianWidth
        }()
        return map { stroke in
            var s = stroke
            if factor != 1 {
                for i in s.points.indices { s.points[i].width = Swift.max(s.points[i].width * factor, 0.5) }
            }
            return s.pkStroke(ink: ink, creationDate: baseDate.addingTimeInterval(stroke.startTime),
                              generated: generated, opacity: opacity)
        }
    }
}

extension PKDrawing {
    /// Renders strokes on white with a light appearance so recognition works whatever the ink colour or app theme.
    @MainActor
    func recognitionImage(in rect: CGRect, scale: CGFloat = 2) -> UIImage {
        var image = UIImage()
        UITraitCollection(userInterfaceStyle: .light).performAsCurrent {
            let ink = self.image(from: rect, scale: scale)
            let format = UIGraphicsImageRendererFormat()
            format.scale = scale
            format.opaque = true
            image = UIGraphicsImageRenderer(size: rect.size, format: format).image { ctx in
                UIColor.white.setFill()
                ctx.fill(CGRect(origin: .zero, size: rect.size))
                ink.draw(in: CGRect(origin: .zero, size: rect.size))
            }
        }
        return image
    }

    /// A copy with every stroke re-inked (used for previews and tinted exports).
    func recolored(_ color: (PKStroke) -> UIColor?) -> PKDrawing {
        PKDrawing(strokes: strokes.map { stroke in
            guard let newColor = color(stroke) else { return stroke }
            var copy = stroke
            copy.ink = PKInk(stroke.ink.inkType, color: newColor)
            return copy
        })
    }
}

extension PKInk {
    /// Ink used when the user's current tool isn't an inking tool (eraser, lasso).
    static var ghostDefault: PKInk { PKInk(.pen, color: .black) }
}
