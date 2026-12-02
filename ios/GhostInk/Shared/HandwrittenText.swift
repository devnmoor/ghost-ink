import PencilKit
import SwiftUI

/// Renders text in a handwriting style as an image. Used for Font Book previews, onboarding and flashcards.
struct HandwrittenText: View {
    var text: String
    var style: HandwritingStyle?
    var xHeight: CGFloat = 14
    var maxWidth: CGFloat = 520
    var seed: UInt64 = 7
    var variation: Double = 1
    var tint: UIColor = .black

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        if let style, let image = HandwritingRenderer.image(text: text, style: style, xHeight: xHeight, maxWidth: maxWidth,
                                                             seed: seed, variation: variation, tint: tint,
                                                             dark: colorScheme == .dark, scale: displayScale) {
            Image(uiImage: image)
                .accessibilityLabel(text)
        } else {
            Text(text).font(.system(size: xHeight * 1.6, design: .serif)).italic()
        }
    }
}

@MainActor
enum HandwritingRenderer {
    private static let cache = NSCache<NSString, UIImage>()

    static func image(text: String, style: HandwritingStyle, xHeight: CGFloat, maxWidth: CGFloat, seed: UInt64,
                      variation: Double, tint: UIColor, dark: Bool, scale: CGFloat) -> UIImage? {
        let key = "\(text.stableHash)-\(style.sampleCount)-\(style.metrics.hashValue)-\(xHeight)-\(maxWidth)-\(seed)-\(variation)-\(dark)-\(tint.hashValue)" as NSString
        if let cached = cache.object(forKey: key) { return cached }
        let synthesizer = HandwritingSynthesizer(style: style)
        let m = style.metrics
        let pad = Double(xHeight) * 0.6
        var options = SynthesisOptions()
        options.xHeight = Double(xHeight)
        options.origin = CGPoint(x: pad, y: pad + m.ascender * Double(xHeight))
        options.maxLineWidth = Double(maxWidth) - pad * 2
        options.seed = seed
        options.variation = variation
        let result = synthesizer.synthesize(text, options: options)
        guard !result.strokes.isEmpty else { return nil }
        let strokes = result.strokes.pkStrokes(ink: PKInk(.pen, color: tint), targetWidth: nil, generated: false)
        let drawing = PKDrawing(strokes: strokes)
        let bounds = drawing.bounds.insetBy(dx: -CGFloat(pad) / 2, dy: -CGFloat(pad) / 2)
        var image: UIImage?
        UITraitCollection(userInterfaceStyle: dark ? .dark : .light).performAsCurrent {
            image = drawing.image(from: bounds, scale: max(scale, 2))
        }
        if let image { cache.setObject(image, forKey: key) }
        return image
    }
}
