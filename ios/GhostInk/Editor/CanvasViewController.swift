import PDFKit
import PencilKit
import UIKit

/// One page of a notebook: the PencilKit canvas with the paper underneath and the ghost on top.
@MainActor
final class CanvasViewController: UIViewController, PKCanvasViewDelegate, UIPencilInteractionDelegate, UIGestureRecognizerDelegate, GhostHost {
    let canvasView = PKCanvasView()
    let ghostOverlay = GhostOverlayView()
    let ghost: GhostController
    private let background = PageBackgroundView()
    private let toolPicker = PKToolPicker()
    private var lastInkingTool = PKInkingTool(.pen, color: .black, width: 2.5)

    private(set) var pageSize: CGSize = PageSize.letter.size
    private(set) var template: PageTemplate = .ruled
    private var hasFittedZoom = false
    /// True while a page is being loaded, so loading isn't mistaken for the user writing.
    private var isLoadingPage = false

    /// Called (debounced by the caller) whenever the drawing changes.
    var onDrawingChanged: ((PKDrawing) -> Void)?
    /// Called when the user taps ink while "tap ink to replay audio" is on.
    var onInkTapped: ((PKStroke) -> Void)?
    var replayMode = false { didSet { tapToReplay.isEnabled = replayMode } }

    private lazy var tapToReplay: UITapGestureRecognizer = {
        let g = UITapGestureRecognizer(target: self, action: #selector(handleReplayTap(_:)))
        g.isEnabled = false
        g.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        return g
    }()

    /// A finger tap on a ghost word accepts up to that word. (Pencil taps are handled by GhostController.)
    private lazy var ghostTap: UITapGestureRecognizer = {
        let g = UITapGestureRecognizer(target: self, action: #selector(handleGhostTap(_:)))
        g.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        g.cancelsTouchesInView = false
        g.delegate = self
        return g
    }()

    init(ghost: GhostController) {
        self.ghost = ghost
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    var lineSpacingHint: Double? { template.lineSpacing }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .secondarySystemBackground

        canvasView.delegate = self
        canvasView.backgroundColor = .clear
        canvasView.isOpaque = false
        canvasView.alwaysBounceVertical = true
        canvasView.minimumZoomScale = 0.5
        canvasView.maximumZoomScale = 4
        canvasView.contentInsetAdjustmentBehavior = .never
        canvasView.translatesAutoresizingMaskIntoConstraints = false
        canvasView.tool = lastInkingTool
        view.addSubview(canvasView)
        NSLayoutConstraint.activate([
            canvasView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            canvasView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            canvasView.topAnchor.constraint(equalTo: view.topAnchor),
            canvasView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])

        canvasView.insertSubview(background, at: 0)
        canvasView.addSubview(ghostOverlay)
        canvasView.addGestureRecognizer(tapToReplay)
        canvasView.addGestureRecognizer(ghostTap)

        ghost.host = self
        ghostOverlay.onAccept = { [weak self] in self?.ghost.accept(throughWord: nil) }

        let pencil = UIPencilInteraction(delegate: self)
        view.addInteraction(pencil)

        toolPicker.addObserver(canvasView)
        applyDrawingPolicy()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        toolPicker.setVisible(true, forFirstResponder: canvasView)
        canvasView.becomeFirstResponder()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        if !hasFittedZoom, canvasView.bounds.width > 0 {
            fitToWidth()
            hasFittedZoom = true
        }
        centerContent()
    }

    func applyDrawingPolicy() {
        canvasView.drawingPolicy = AppSettings.shared.allowFingerDrawing ? .anyInput : .pencilOnly
    }

    func setToolPickerVisible(_ visible: Bool) {
        toolPicker.setVisible(visible, forFirstResponder: canvasView)
        if visible { canvasView.becomeFirstResponder() }
    }

    // MARK: Loading pages

    func load(drawing: PKDrawing, template: PageTemplate, paper: PaperColor, pdfPage: PDFPage?, pageSize: CGSize) {
        self.template = template
        self.pageSize = pageSize
        background.template = template
        background.paper = paper
        background.pdfPage = pdfPage
        background.bounds = CGRect(origin: .zero, size: pageSize)
        ghostOverlay.bounds = CGRect(origin: .zero, size: pageSize)
        ghostOverlay.cancelAnimations()
        canvasView.overrideUserInterfaceStyle = paper.isDark ? .dark : .light
        ghost.reset(strokeCount: drawing.strokes.count)
        isLoadingPage = true
        canvasView.drawing = drawing
        isLoadingPage = false
        canvasView.undoManager?.removeAllActions()
        if canvasView.bounds.width > 0 { fitToWidth() }
    }

    func fitToWidth() {
        let scale = max(min(canvasView.bounds.width / pageSize.width, 2), 0.5)
        canvasView.minimumZoomScale = min(scale, 0.5)
        canvasView.zoomScale = scale
        updateContentSize()
        canvasView.contentOffset = CGPoint(x: -canvasView.contentInset.left, y: 0)
    }

    private func updateContentSize() {
        let scale = canvasView.zoomScale
        canvasView.contentSize = CGSize(width: pageSize.width * scale, height: pageSize.height * scale)
        for overlay in [background as UIView, ghostOverlay as UIView] {
            overlay.layer.position = .zero
            overlay.transform = CGAffineTransform(scaleX: scale, y: scale)
        }
        ghostOverlay.zoomScale = scale
        background.updateResolution(zoomScale: scale)
        centerContent()
    }

    private func centerContent() {
        let horizontal = max((canvasView.bounds.width - canvasView.contentSize.width) / 2, 0)
        canvasView.contentInset = UIEdgeInsets(top: 12, left: horizontal, bottom: 120, right: horizontal)
    }

    // MARK: GhostHost

    func currentInk() -> (ink: PKInk, width: CGFloat?) {
        if let inking = canvasView.tool as? PKInkingTool {
            lastInkingTool = inking
        }
        return (lastInkingTool.ink, lastInkingTool.width)
    }

    func ghostDidCommit(count: Int) {
        onDrawingChanged?(canvasView.drawing)
    }

    // MARK: PKCanvasViewDelegate

    func canvasViewDrawingDidChange(_ canvasView: PKCanvasView) {
        guard !isLoadingPage else { return }
        ghost.drawingChanged(canvasView.drawing)
        onDrawingChanged?(canvasView.drawing)
    }

    func canvasViewDidBeginUsingTool(_ canvasView: PKCanvasView) {
        ghost.userBeganStroke()
    }

    func scrollViewDidZoom(_ scrollView: UIScrollView) {
        updateContentSize()
    }

    // MARK: Apple Pencil

    func pencilInteraction(_ interaction: UIPencilInteraction, didReceiveTap tap: UIPencilInteraction.Tap) {
        if ghost.handlePencilGesture(isSqueeze: false) {
            keepPenAfterGhostGesture()
            return
        }
        if !toolPicker.isVisible { performPreferredAction(UIPencilInteraction.preferredTapAction) }
    }

    func pencilInteraction(_ interaction: UIPencilInteraction, didReceiveSqueeze squeeze: UIPencilInteraction.Squeeze) {
        guard squeeze.phase == .ended else { return }
        if ghost.handlePencilGesture(isSqueeze: true) {
            keepPenAfterGhostGesture()
            return
        }
        if !toolPicker.isVisible { performPreferredAction(UIPencilInteraction.preferredSqueezeAction) }
    }

    /// When the tool picker is visible, PencilKit also reacts to Pencil gestures (for example switching to the
    /// eraser). If the gesture was used to accept a suggestion, put the pen back.
    private func keepPenAfterGhostGesture() {
        let pen = lastInkingTool
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) { [weak self] in
            guard let self, !(self.canvasView.tool is PKInkingTool) else { return }
            // Re-select the matching pen in the tool picker so its UI and the canvas agree.
            if let item = self.toolPicker.toolItems.first(where: {
                ($0 as? PKToolPickerInkingItem)?.inkingTool.inkType == pen.inkType
            }) {
                self.toolPicker.selectedToolItemIdentifier = item.identifier
            }
            self.canvasView.tool = pen
        }
    }

    private func performPreferredAction(_ action: UIPencilPreferredAction) {
        switch action {
        case .switchEraser:
            if canvasView.tool is PKEraserTool {
                canvasView.tool = lastInkingTool
            } else {
                _ = currentInk()
                canvasView.tool = PKEraserTool(.vector)
            }
        case .switchPrevious:
            if canvasView.tool is PKInkingTool { canvasView.tool = PKEraserTool(.vector) } else { canvasView.tool = lastInkingTool }
        case .showColorPalette, .showInkAttributes, .showContextualPalette:
            toolPicker.setVisible(!toolPicker.isVisible, forFirstResponder: canvasView)
        default:
            break
        }
    }

    // MARK: Taps

    @objc private func handleGhostTap(_ gesture: UITapGestureRecognizer) {
        if let index = ghostWordIndex(for: gesture) { ghost.accept(throughWord: index) }
    }

    private func ghostWordIndex(for gesture: UIGestureRecognizer) -> Int? {
        let point = gesture.location(in: canvasView)
        let scale = canvasView.zoomScale
        return ghostOverlay.wordIndex(at: CGPoint(x: point.x / scale, y: point.y / scale), tolerance: 14)
    }

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard gestureRecognizer === ghostTap else { return true }
        return ghost.isShowingGhost && ghostWordIndex(for: gestureRecognizer) != nil
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        gestureRecognizer === ghostTap
    }

    // MARK: Replay

    @objc private func handleReplayTap(_ gesture: UITapGestureRecognizer) {
        let point = gesture.location(in: canvasView)
        let scale = canvasView.zoomScale
        let drawingPoint = CGPoint(x: point.x / scale, y: point.y / scale)
        let hit = canvasView.drawing.strokes.last { $0.renderBounds.insetBy(dx: -8, dy: -8).contains(drawingPoint) }
        if let hit { onInkTapped?(hit) }
    }

    // MARK: Generated writing (computer link, "write it on the page")

    /// Writes strokes with a write-on animation, then commits them as real (tagged) ink.
    func writeAnimated(_ strokes: [InkStroke], speed: Double, animated: Bool, completion: @escaping () -> Void) {
        let (penInk, width) = currentInk()
        var ink = penInk
        let settings = AppSettings.shared
        if settings.tintGeneratedInk {
            ink = PKInk(penInk.inkType, color: penInk.color.blended(with: UIColor(named: "GhostTint") ?? .systemIndigo, amount: 0.35))
        }
        let target = settings.matchPenWidth ? width.map(Double.init) : nil
        let pk = strokes.pkStrokes(ink: ink, targetWidth: target, generated: true)
        let commit = { [weak self] in
            self?.ghost.appendStrokes(pk, actionName: "Write Text")
            completion()
        }
        guard animated, speed > 0 else { commit(); return }
        let widths = strokes.flatMap { $0.points.map(\.width) }.sorted()
        let median = widths.isEmpty ? 1 : widths[widths.count / 2]
        let widthScale = CGFloat((target ?? median) / max(median, 0.1))
        let color = ink.color.resolvedColor(with: canvasView.traitCollection)
        ghostOverlay.animateWriting(strokes, color: color, widthScale: widthScale, speed: speed, completion: commit)
    }

    /// Where the next block of generated text should start: below the lowest ink on the page, at the margin.
    func nextWritingOrigin(xHeight: Double) -> CGPoint {
        let left: Double = template == .cornell ? Double(pageSize.width) * 0.3 + 16 : (template == .ruled || template == .narrowRuled ? 96 : 48)
        let bottom = canvasView.drawing.strokes.map { Double($0.renderBounds.maxY) }.max() ?? 0
        if let spacing = template.lineSpacing, template != .grid, template != .dots {
            let firstLine = 96.0
            var y = firstLine + spacing
            while y < bottom + spacing * 0.6 { y += spacing }
            return CGPoint(x: left, y: y - 6)
        }
        return CGPoint(x: left, y: max(bottom + xHeight * 3, 110))
    }
}
