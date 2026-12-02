import PDFKit
import UIKit

/// Draws the paper under the ink: a ruled/grid/dot/Cornell template, or a page of an imported PDF.
final class PageBackgroundView: UIView {
    var template: PageTemplate = .ruled { didSet { setNeedsDisplay() } }
    var paper: PaperColor = .white { didSet { setNeedsDisplay() } }
    var pdfPage: PDFPage? { didSet { setNeedsDisplay() } }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        isOpaque = true
        layer.anchorPoint = .zero
        contentMode = .redraw
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// Re-render at a higher resolution when zoomed in so lines and slides stay sharp.
    func updateResolution(zoomScale: CGFloat) {
        let target = max(traitCollection.displayScale, 1) * min(max(zoomScale, 1), 3)
        if abs(contentScaleFactor - target) > 0.25 {
            contentScaleFactor = target
            setNeedsDisplay()
        }
    }

    override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext() else { return }
        Self.draw(template: template, paper: paper, pdfPage: pdfPage, in: bounds, context: ctx)
    }

    /// Shared with PDF export and thumbnails so every rendering matches.
    static func draw(template: PageTemplate, paper: PaperColor, pdfPage: PDFPage?, in rect: CGRect, context ctx: CGContext) {
        ctx.setFillColor(paper.fill.cgColor)
        ctx.fill(rect)

        if let pdfPage {
            let box = pdfPage.bounds(for: .mediaBox)
            let scale = min(rect.width / box.width, rect.height / box.height)
            let drawn = CGSize(width: box.width * scale, height: box.height * scale)
            let origin = CGPoint(x: rect.minX + (rect.width - drawn.width) / 2, y: rect.minY + (rect.height - drawn.height) / 2)
            ctx.saveGState()
            ctx.setFillColor(UIColor.white.cgColor)
            ctx.fill(CGRect(origin: origin, size: drawn))
            ctx.translateBy(x: origin.x, y: origin.y + drawn.height)
            ctx.scaleBy(x: scale, y: -scale)
            ctx.translateBy(x: -box.minX, y: -box.minY)
            pdfPage.draw(with: .mediaBox, to: ctx)
            ctx.restoreGState()
            return
        }

        let lineColor = paper.lines.cgColor
        let marginColor = paper.margin.cgColor
        let top: CGFloat = 96
        switch template {
        case .blank:
            break
        case .ruled, .narrowRuled:
            let spacing = CGFloat(template.lineSpacing ?? 30)
            ctx.setStrokeColor(lineColor)
            ctx.setLineWidth(0.75)
            var y = top
            while y < rect.maxY - 24 {
                ctx.move(to: CGPoint(x: rect.minX, y: y))
                ctx.addLine(to: CGPoint(x: rect.maxX, y: y))
                y += spacing
            }
            ctx.strokePath()
            ctx.setStrokeColor(marginColor)
            ctx.setLineWidth(1)
            ctx.move(to: CGPoint(x: 84, y: rect.minY))
            ctx.addLine(to: CGPoint(x: 84, y: rect.maxY))
            ctx.strokePath()
        case .grid:
            let spacing = CGFloat(template.lineSpacing ?? 24)
            ctx.setStrokeColor(lineColor)
            ctx.setLineWidth(0.5)
            var x = rect.minX + spacing
            while x < rect.maxX {
                ctx.move(to: CGPoint(x: x, y: rect.minY)); ctx.addLine(to: CGPoint(x: x, y: rect.maxY)); x += spacing
            }
            var y = rect.minY + spacing
            while y < rect.maxY {
                ctx.move(to: CGPoint(x: rect.minX, y: y)); ctx.addLine(to: CGPoint(x: rect.maxX, y: y)); y += spacing
            }
            ctx.strokePath()
        case .dots:
            let spacing = CGFloat(template.lineSpacing ?? 24)
            ctx.setFillColor(lineColor)
            var y = rect.minY + spacing
            while y < rect.maxY {
                var x = rect.minX + spacing
                while x < rect.maxX {
                    ctx.fillEllipse(in: CGRect(x: x - 1.2, y: y - 1.2, width: 2.4, height: 2.4))
                    x += spacing
                }
                y += spacing
            }
        case .cornell:
            let spacing = CGFloat(template.lineSpacing ?? 30)
            let summaryTop = rect.maxY - rect.height * 0.2
            ctx.setStrokeColor(lineColor)
            ctx.setLineWidth(0.75)
            var y = top
            while y < summaryTop - 8 {
                ctx.move(to: CGPoint(x: rect.minX + rect.width * 0.3, y: y))
                ctx.addLine(to: CGPoint(x: rect.maxX, y: y))
                y += spacing
            }
            ctx.strokePath()
            ctx.setStrokeColor(marginColor)
            ctx.setLineWidth(1.25)
            ctx.move(to: CGPoint(x: rect.minX + rect.width * 0.3, y: top - spacing))
            ctx.addLine(to: CGPoint(x: rect.minX + rect.width * 0.3, y: summaryTop))
            ctx.move(to: CGPoint(x: rect.minX, y: summaryTop))
            ctx.addLine(to: CGPoint(x: rect.maxX, y: summaryTop))
            ctx.move(to: CGPoint(x: rect.minX, y: top - spacing))
            ctx.addLine(to: CGPoint(x: rect.maxX, y: top - spacing))
            ctx.strokePath()
            let attrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: 10, weight: .semibold),
                .foregroundColor: UIColor(cgColor: marginColor),
            ]
            UIGraphicsPushContext(ctx)
            ("CUES" as NSString).draw(at: CGPoint(x: rect.minX + 16, y: top - spacing + 6), withAttributes: attrs)
            ("NOTES" as NSString).draw(at: CGPoint(x: rect.minX + rect.width * 0.3 + 12, y: top - spacing + 6), withAttributes: attrs)
            ("SUMMARY" as NSString).draw(at: CGPoint(x: rect.minX + 16, y: summaryTop + 8), withAttributes: attrs)
            UIGraphicsPopContext()
        }
    }
}
