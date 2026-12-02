import PencilKit
import SwiftUI

/// Layout of the glyph boxes on one page of the handwriting test. Shared by the drawing of the grid and the
/// assignment of strokes to boxes, so both always agree.
struct GlyphGridLayout: Equatable {
    var size: CGSize
    var columns: Int
    var rows: Int

    init(size: CGSize) {
        self.size = size
        columns = size.width > size.height ? 8 : 6
        let boxWidth = size.width / CGFloat(columns)
        rows = max(2, min(5, Int(size.height / (boxWidth * 1.2))))
    }

    var capacity: Int { columns * rows }
    var boxSize: CGSize {
        let w = size.width / CGFloat(columns)
        return CGSize(width: w, height: min(w * 1.25, size.height / CGFloat(rows)))
    }

    func frame(_ index: Int) -> CGRect {
        let b = boxSize
        let col = index % columns, row = index / columns
        let top = (size.height - b.height * CGFloat(rows)) / 2
        return CGRect(x: CGFloat(col) * b.width, y: top + CGFloat(row) * b.height, width: b.width, height: b.height)
    }

    /// Guide x-height inside a box.
    var guideXHeight: CGFloat { boxSize.height * 0.2 }
    func baseline(_ index: Int) -> CGFloat { frame(index).minY + boxSize.height * 0.64 }

    func boxIndex(containing point: CGPoint) -> Int? {
        (0..<capacity).first { frame($0).contains(point) }
    }
}

@MainActor
final class HandwritingTestModel: ObservableObject {
    enum Step: Equatable { case intro, calibration, glyphs(page: Int), analyzing, preview }

    @Published var step: Step = .intro
    @Published var name: String
    @Published var depth: HandwritingTestPlan.Depth
    @Published var error: String?
    @Published private(set) var resultStyle: HandwritingStyle?

    let existing: HandwritingStyle?
    private(set) var plan: HandwritingTestPlan
    private var boxes: [CapturedBox] = []
    private var calibration: CapturedCalibration?
    var layout = GlyphGridLayout(size: CGSize(width: 1000, height: 600))

    init(name: String, existing: HandwritingStyle?) {
        self.name = name
        self.existing = existing
        let depth: HandwritingTestPlan.Depth = existing == nil ? .quick : .improve
        self.depth = depth
        self.plan = HandwritingTestPlan(depth: depth, existing: existing)
    }

    var isImproving: Bool { existing != nil }

    func begin() {
        plan = HandwritingTestPlan(depth: depth, existing: existing)
        boxes = []
        calibration = nil
        step = plan.includesCalibration ? .calibration : .glyphs(page: 0)
    }

    var pageCount: Int { max(1, Int(ceil(Double(plan.prompts.count) / Double(max(layout.capacity, 1))))) }

    func prompts(page: Int) -> [Character] {
        let start = page * layout.capacity
        guard start < plan.prompts.count else { return [] }
        return Array(plan.prompts[start..<min(start + layout.capacity, plan.prompts.count)])
    }

    var progress: Double {
        switch step {
        case .intro: 0
        case .calibration: 0.05
        case .glyphs(let page): 0.1 + 0.85 * Double(page) / Double(pageCount)
        case .analyzing, .preview: 1
        }
    }

    // MARK: Capture

    func captureCalibration(_ drawing: PKDrawing, baseline: CGFloat, guideXHeight: CGFloat) -> Bool {
        let strokes = Self.inkStrokes(drawing.strokes)
        guard strokes.count >= 8 else {
            error = "Write the whole sentence on the line, then tap Next."
            return false
        }
        calibration = CapturedCalibration(text: HandwritingTestPlan.calibrationSentence, strokes: strokes,
                                          baselineY: Double(baseline), guideXHeight: Double(guideXHeight))
        error = nil
        step = .glyphs(page: 0)
        return true
    }

    /// Returns the number of empty boxes (the page is not accepted unless `allowEmpty`).
    func captureGlyphs(_ drawing: PKDrawing, page: Int, allowEmpty: Bool) -> Int {
        let prompts = prompts(page: page)
        var perBox: [Int: [PKStroke]] = [:]
        for stroke in drawing.strokes {
            let b = stroke.renderBounds
            if let index = layout.boxIndex(containing: CGPoint(x: b.midX, y: b.midY)), index < prompts.count {
                perBox[index, default: []].append(stroke)
            }
        }
        let empty = prompts.indices.filter { perBox[$0] == nil }.count
        if empty > 0 && !allowEmpty { return empty }
        for (index, strokes) in perBox {
            boxes.append(CapturedBox(character: prompts[index], strokes: Self.inkStrokes(strokes),
                                     baselineY: Double(layout.baseline(index)), guideXHeight: Double(layout.guideXHeight)))
        }
        if page + 1 < pageCount {
            step = .glyphs(page: page + 1)
        } else {
            finish()
        }
        return 0
    }

    private func finish() {
        step = .analyzing
        let style = StyleAnalyzer.buildStyle(boxes: boxes, calibration: calibration, mergingInto: existing)
        guard style.sampleCount > 0 else {
            error = "No handwriting was captured. Please try again."
            step = .intro
            return
        }
        resultStyle = style
        step = .preview
    }

    static func inkStrokes(_ strokes: [PKStroke]) -> [InkStroke] {
        guard let first = strokes.map(\.path.creationDate).min() else { return [] }
        return strokes.map { InkStroke($0, startTime: $0.path.creationDate.timeIntervalSince(first)) }
    }
}
