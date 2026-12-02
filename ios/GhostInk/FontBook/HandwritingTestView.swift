import PencilKit
import SwiftUI

/// Hosts a plain PencilKit canvas for the handwriting test.
@MainActor
final class TestCanvasController: NSObject, ObservableObject, PKCanvasViewDelegate {
    let canvas = PKCanvasView()
    @Published private(set) var strokes: [PKStroke] = []

    override init() {
        super.init()
        canvas.backgroundColor = .clear
        canvas.isOpaque = false
        canvas.isScrollEnabled = false
        canvas.minimumZoomScale = 1
        canvas.maximumZoomScale = 1
        canvas.tool = PKInkingTool(.pen, color: .black, width: 3)
        canvas.delegate = self
        applyPolicy()
    }

    func applyPolicy() {
        canvas.drawingPolicy = AppSettings.shared.allowFingerDrawing ? .anyInput : .pencilOnly
    }

    var drawing: PKDrawing { canvas.drawing }

    func clear() { canvas.drawing = PKDrawing() }

    func clear(in rect: CGRect) {
        canvas.drawing = PKDrawing(strokes: canvas.drawing.strokes.filter {
            !rect.contains(CGPoint(x: $0.renderBounds.midX, y: $0.renderBounds.midY))
        })
    }

    func undo() {
        var d = canvas.drawing
        if !d.strokes.isEmpty { d.strokes.removeLast(); canvas.drawing = d }
    }

    func canvasViewDrawingDidChange(_ canvasView: PKCanvasView) {
        strokes = canvasView.drawing.strokes
    }
}

struct TestCanvasView: UIViewRepresentable {
    @ObservedObject var controller: TestCanvasController
    func makeUIView(context: Context) -> PKCanvasView { controller.canvas }
    func updateUIView(_ view: PKCanvasView, context: Context) {}
}

/// The handwriting test: a calibration sentence, then pages of boxes, one character per box.
/// Every repeat of a character becomes a variant, so generated writing never looks stamped.
struct HandwritingTestView: View {
    @StateObject private var model: HandwritingTestModel
    @StateObject private var canvas = TestCanvasController()
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var settings: AppSettings
    @State private var emptyWarning = 0
    @State private var tryText = "Kirchhoff's current law: the sum of currents into a node is 0."

    var onSave: (HandwritingStyle, String) -> Void

    init(name: String = "Everyday", existing: HandwritingStyle? = nil, onSave: @escaping (HandwritingStyle, String) -> Void) {
        _model = StateObject(wrappedValue: HandwritingTestModel(name: name, existing: existing))
        self.onSave = onSave
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                ProgressView(value: model.progress).tint(.accentColor).padding(.horizontal)
                content
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .navigationTitle(model.isImproving ? "Improve “\(model.name)”" : "Handwriting test")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            }
            .interactiveDismissDisabled(model.step != .intro)
        }
    }

    @ViewBuilder private var content: some View {
        switch model.step {
        case .intro: intro
        case .calibration: calibrationStep
        case .glyphs(let page): glyphStep(page)
        case .analyzing: ProgressView("Learning your handwriting…")
        case .preview: preview
        }
    }

    // MARK: Intro

    private var intro: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                Text(model.isImproving ? "Add another round" : "Teach Ghost Ink your handwriting")
                    .font(.largeTitle.bold())
                Text(model.isImproving
                     ? "You'll write the characters this style has the fewest examples of. More examples make generated writing look more natural."
                     : "You'll write one sentence, then each letter, number and punctuation mark a few times. Every example you write becomes a variant, so suggestions look like you on a real page, not like a font.")
                    .foregroundStyle(.secondary)
                if !model.isImproving {
                    TextField("Style name (e.g. Everyday, Neat, Fast notes)", text: $model.name)
                        .textFieldStyle(.roundedBorder).font(.title3)
                    Picker("Length", selection: $model.depth) {
                        Text(HandwritingTestPlan.Depth.quick.title).tag(HandwritingTestPlan.Depth.quick)
                        Text(HandwritingTestPlan.Depth.full.title).tag(HandwritingTestPlan.Depth.full)
                    }
                    .pickerStyle(.segmented)
                }
                VStack(alignment: .leading, spacing: 10) {
                    Label("Write the way you take notes, not your neatest writing.", systemImage: "pencil.and.scribble")
                    Label("Keep letters roughly between the guide lines; exact size doesn't matter.", systemImage: "ruler")
                    Label("Your handwriting is encrypted and only used to write for you. It never writes your signature.", systemImage: "lock.shield")
                    if !settings.allowFingerDrawing {
                        Label("Use Apple Pencil. (You can allow finger drawing in Settings.)", systemImage: "applepencil")
                    }
                }
                .font(.callout)
                Button {
                    model.begin()
                } label: {
                    Text("Start").frame(maxWidth: .infinity).padding(.vertical, 6)
                }
                .buttonStyle(.borderedProminent).controlSize(.large)
                .disabled(model.name.nilIfEmpty == nil)
            }
            .padding(32)
            .frame(maxWidth: 680)
            .frame(maxWidth: .infinity)
        }
    }

    // MARK: Calibration

    private var calibrationStep: some View {
        VStack(spacing: 18) {
            Text("Write this sentence on the line, at your normal size and speed:").font(.headline)
            Text(HandwritingTestPlan.calibrationSentence).font(.title2.weight(.medium)).foregroundStyle(.secondary)
            GeometryReader { geo in
                let baseline = geo.size.height * 0.62
                let guide: CGFloat = 26
                ZStack {
                    Canvas { ctx, size in
                        var line = Path()
                        line.move(to: CGPoint(x: 20, y: baseline)); line.addLine(to: CGPoint(x: size.width - 20, y: baseline))
                        ctx.stroke(line, with: .color(.accentColor.opacity(0.6)), lineWidth: 1.5)
                        var dashed = Path()
                        dashed.move(to: CGPoint(x: 20, y: baseline - guide)); dashed.addLine(to: CGPoint(x: size.width - 20, y: baseline - guide))
                        ctx.stroke(dashed, with: .color(.secondary.opacity(0.4)), style: StrokeStyle(lineWidth: 1, dash: [5, 5]))
                    }
                    TestCanvasView(controller: canvas)
                }
                .background(RoundedRectangle(cornerRadius: 16).fill(Color(uiColor: .systemBackground)))
                .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(.quaternary))
                .onAppear { canvas.clear() }
                .safeAreaInset(edge: .bottom) {
                    controls(clear: { canvas.clear() }) {
                        if model.captureCalibration(canvas.drawing, baseline: baseline, guideXHeight: guide) { canvas.clear() }
                    }
                }
            }
            if let error = model.error { Text(error).foregroundStyle(.orange) }
        }
        .padding(24)
    }

    // MARK: Glyph pages

    private func glyphStep(_ page: Int) -> some View {
        VStack(spacing: 12) {
            HStack {
                Text("Write each character in its box").font(.headline)
                Spacer()
                Text("Page \(page + 1) of \(model.pageCount)").foregroundStyle(.secondary).monospacedDigit()
            }
            .padding(.horizontal, 24)
            GeometryReader { geo in
                let layout = GlyphGridLayout(size: geo.size)
                let prompts = model.prompts(page: page)
                ZStack(alignment: .topLeading) {
                    GlyphGrid(layout: layout, prompts: prompts)
                    TestCanvasView(controller: canvas)
                    ForEach(prompts.indices, id: \.self) { index in
                        let frame = layout.frame(index)
                        if hasInk(in: frame) {
                            Button { canvas.clear(in: frame) } label: {
                                Image(systemName: "xmark.circle.fill").font(.callout).foregroundStyle(.secondary)
                            }
                            .position(x: frame.maxX - 14, y: frame.minY + 14)
                            .accessibilityLabel("Clear box \(String(prompts[index]))")
                        }
                    }
                }
                .onAppear { model.layout = layout }
                .onChange(of: geo.size) { _, size in
                    model.layout = GlyphGridLayout(size: size)
                    canvas.clear()
                }
            }
            .background(RoundedRectangle(cornerRadius: 16).fill(Color(uiColor: .systemBackground)))
            .padding(.horizontal, 16)
            controls(clear: { canvas.clear() }) {
                let empty = model.captureGlyphs(canvas.drawing, page: page, allowEmpty: emptyWarning > 0)
                if empty > 0 {
                    emptyWarning = empty
                } else {
                    emptyWarning = 0
                    canvas.clear()
                }
            }
            if emptyWarning > 0 {
                Text("\(emptyWarning) box\(emptyWarning == 1 ? " is" : "es are") empty. Fill them in, or tap Next again to skip them.")
                    .font(.footnote).foregroundStyle(.orange)
            }
        }
        .padding(.vertical, 12)
    }

    private func hasInk(in rect: CGRect) -> Bool {
        canvas.strokes.contains { rect.contains(CGPoint(x: $0.renderBounds.midX, y: $0.renderBounds.midY)) }
    }

    private func controls(clear: @escaping () -> Void, next: @escaping () -> Void) -> some View {
        HStack(spacing: 14) {
            Button("Undo", systemImage: "arrow.uturn.backward") { canvas.undo() }
            Button("Clear", systemImage: "trash", role: .destructive, action: clear)
            Spacer()
            Button(action: next) { Label("Next", systemImage: "arrow.right").padding(.horizontal, 10) }
                .buttonStyle(.borderedProminent).controlSize(.large)
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 8)
    }

    // MARK: Preview

    private var preview: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                Text("Here's your handwriting").font(.largeTitle.bold())
                if let style = model.resultStyle {
                    VStack(alignment: .leading, spacing: 16) {
                        HandwrittenText(text: HandwritingTestPlan.calibrationSentence, style: style, xHeight: 16, maxWidth: 640, seed: 3)
                        HandwrittenText(text: tryText, style: style, xHeight: 16, maxWidth: 640, seed: 11)
                    }
                    .padding(24)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 16).fill(Color(uiColor: .systemBackground)))
                    TextField("Try writing anything", text: $tryText).textFieldStyle(.roundedBorder)
                    HStack(spacing: 24) {
                        Label("\(Int(style.coverage * 100))% of characters", systemImage: "character")
                        Label("\(style.sampleCount) samples", systemImage: "square.stack.3d.up")
                        Label(String(format: "%.0f° slant", style.metrics.slantDegrees), systemImage: "italic")
                    }
                    .font(.callout).foregroundStyle(.secondary)
                    if !style.missingCharacters.isEmpty {
                        Text("Not yet captured: \(String(style.missingCharacters.prefix(30))). Those use a simple fallback until you add a round.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    HStack {
                        Button("Start over", role: .destructive) { model.step = .intro }
                        Spacer()
                        Button {
                            onSave(style, model.name.nilIfEmpty ?? "My handwriting")
                            dismiss()
                        } label: { Text("Save to Font Book").padding(.horizontal, 12) }
                        .buttonStyle(.borderedProminent).controlSize(.large)
                    }
                }
            }
            .padding(32)
            .frame(maxWidth: 760)
            .frame(maxWidth: .infinity)
        }
    }
}

/// The boxes with guide lines and a faint printed hint of the character to write.
struct GlyphGrid: View {
    let layout: GlyphGridLayout
    let prompts: [Character]

    var body: some View {
        Canvas { ctx, _ in
            let g = layout.guideXHeight
            for index in prompts.indices {
                let frame = layout.frame(index)
                let base = layout.baseline(index)
                ctx.stroke(Path(roundedRect: frame.insetBy(dx: 3, dy: 3), cornerRadius: 8),
                           with: .color(.secondary.opacity(0.25)), lineWidth: 1)
                var line = Path()
                line.move(to: CGPoint(x: frame.minX + 8, y: base)); line.addLine(to: CGPoint(x: frame.maxX - 8, y: base))
                ctx.stroke(line, with: .color(.accentColor.opacity(0.55)), lineWidth: 1.2)
                for (y, opacity) in [(base - g, 0.35), (base - g * 2.1, 0.18), (base + g * 0.9, 0.18)] {
                    var dashed = Path()
                    dashed.move(to: CGPoint(x: frame.minX + 8, y: y)); dashed.addLine(to: CGPoint(x: frame.maxX - 8, y: y))
                    ctx.stroke(dashed, with: .color(.secondary.opacity(opacity)), style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
                }
                let label = Text(String(prompts[index])).font(.system(size: 15, weight: .semibold)).foregroundStyle(.secondary)
                ctx.draw(label, at: CGPoint(x: frame.minX + 16, y: frame.minY + 16), anchor: .center)
            }
        }
        .allowsHitTesting(false)
    }
}
