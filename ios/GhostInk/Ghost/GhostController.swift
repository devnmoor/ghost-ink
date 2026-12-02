import PencilKit
import UIKit

/// What the ghost needs from the page it lives on.
@MainActor
protocol GhostHost: AnyObject {
    var canvasView: PKCanvasView { get }
    var ghostOverlay: GhostOverlayView { get }
    var pageSize: CGSize { get }
    var lineSpacingHint: Double? { get }
    /// The ink and width of the user's current pen (falls back to the last pen when erasing).
    func currentInk() -> (ink: PKInk, width: CGFloat?)
    /// Generated strokes were added to the page.
    func ghostDidCommit(count: Int)
}

/// Watches the user write and, when they pause, shows a faint suggestion in their own handwriting.
///
/// Pipeline on each pause: find the current line → read it with on-device handwriting recognition →
/// rank suggestions from course material, notes, the lecture and the dictionary (fast, every iPad) →
/// write the best one in the user's style as a ghost → refine with Apple Intelligence or Claude if still paused.
@MainActor
final class GhostController {
    weak var host: GhostHost?
    var mode: GhostMode = .lecture
    var synthesizer: HandwritingSynthesizer?
    var policy = SynthesisPolicy(protectedNames: [])

    /// Text of imported slides / readings for this notebook.
    var documentText = "" { didSet { vocabularyKey = "" } }
    /// Recognised text of the notebook so far.
    var notesProvider: () -> String = { "" }
    /// Recent lecture transcript (live while recording).
    var lectureProvider: () -> String = { "" }

    private let settings: AppSettings
    private let stats: UsageStats
    private let cloud: CloudAI

    private struct Shown {
        var suggestion: GhostSuggestion
        var result: SynthesisResult
        var line: WritingLine
        var revealed: Int
        var displayText: String
    }

    private var current: Shown?
    private var lastStrokeCount = 0
    private var generation = 0
    private var pauseTask: Task<Void, Never>?
    private var hideTask: Task<Void, Never>?
    private var applyingOwnChange = false
    private var lastCloudCall = Date.distantPast
    private var lastStrokeEnd: Date?

    private var vocabularyKey = ""
    private var vocabulary = ContextVocabulary()
    private var documentVocabulary = ContextVocabulary()
    private var lectureVocabulary = ContextVocabulary()
    private var lineWordCounts: [String: Int] = [:]

    init(settings: AppSettings? = nil, stats: UsageStats? = nil) {
        let settings = settings ?? .shared
        self.settings = settings
        self.stats = stats ?? .shared
        self.cloud = CloudAI(settings: settings)
    }

    var isShowingGhost: Bool { current != nil }

    // MARK: Canvas events

    func reset(strokeCount: Int) {
        dismiss(ignored: false)
        lastStrokeCount = strokeCount
        pauseTask?.cancel()
    }

    func userBeganStroke() {
        pauseTask?.cancel()
        generation += 1
    }

    func drawingChanged(_ drawing: PKDrawing) {
        let count = drawing.strokes.count
        defer { lastStrokeCount = count }
        if applyingOwnChange { return }

        guard count > lastStrokeCount, let stroke = drawing.strokes.last,
              host?.canvasView.tool is PKInkingTool else {
            // Erasing (which can split strokes), undo or lasso edits: the ghost no longer matches the page.
            dismiss(ignored: false)
            pauseTask?.cancel()
            return
        }

        trackWritingTime(stroke)

        if current != nil {
            // A quick tap on a ghost word accepts up to that word.
            if settings.tapWordToAcceptPart, isTap(stroke),
               let index = host?.ghostOverlay.wordIndex(at: CGPoint(x: stroke.renderBounds.midX, y: stroke.renderBounds.midY)) {
                removeLastStroke()
                accept(throughWord: index)
                return
            }
            dismiss(ignored: true)
        }
        schedulePause(anchor: count - 1, delay: pauseDelay)
    }

    /// Apple Pencil double-tap or squeeze. Returns true if the ghost used the gesture.
    func handlePencilGesture(isSqueeze: Bool) -> Bool {
        guard current != nil else { return false }
        if isSqueeze ? settings.acceptWithSqueeze : settings.acceptWithDoubleTap {
            accept(throughWord: nil)
            return true
        }
        return false
    }

    // MARK: Suggesting

    private var pauseDelay: Double {
        settings.pauseDelay + (mode == .assist && settings.assistLongerDisplay ? 0.2 : 0)
    }

    private func schedulePause(anchor: Int, delay: Double) {
        pauseTask?.cancel()
        generation += 1
        let gen = generation
        pauseTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard !Task.isCancelled else { return }
            await self?.suggest(anchor: anchor, generation: gen)
        }
    }

    private func suggest(anchor: Int, generation gen: Int) async {
        guard settings.ghostEnabled, mode != .off, let host, let synthesizer, gen == generation else { return }
        let strokes = host.canvasView.drawing.strokes
        guard strokes.indices.contains(anchor),
              let roughLine = LineAnalyzer.line(in: strokes, anchorIndex: anchor, lineSpacingHint: host.lineSpacingHint)
        else { return }
        // Only suggest when the pause is at the end of the line, not after a correction in the middle.
        guard Double(strokes[anchor].renderBounds.maxX) >= roughLine.rightEdge - roughLine.xHeight * 1.5 else { return }

        refreshVocabulary()
        let keyTerms = vocabulary.keyTerms(limit: 120)
        let pageRect = CGRect(origin: .zero, size: host.pageSize)
        let rect = roughLine.recognitionRect.intersection(pageRect)
        guard !rect.isNull, rect.width > 4, rect.height > 4 else { return }
        let lineDrawing = PKDrawing(strokes: roughLine.strokeIndices.map { strokes[$0] })
        let image = lineDrawing.recognitionImage(in: rect, scale: 2)
        guard let text = await InkRecognizer.recognizeLine(image, customWords: keyTerms),
              gen == generation, !text.isEmpty else { return }

        trackWords(line: roughLine, text: text)
        let line = LineAnalyzer.refine(roughLine, recognizedText: text, metrics: synthesizer.style.metrics)
        let maxWords = settings.maxSuggestionWords + (mode == .assist ? 1 : 0)
        let lecture = lectureProvider()
        let notes = notesProvider()
        let context = PredictionContext(line: text, notes: notes, lecture: lecture, mode: mode,
                                        maxWords: maxWords, minimumLettersSaved: settings.minimumLettersSaved)
        let predictor = GhostPredictor(vocabulary: vocabulary, documentVocabulary: documentVocabulary,
                                       lectureVocabulary: lectureVocabulary)
        let threshold = settings.eagerness.threshold - (mode == .assist ? 0.08 : 0)

        let fast = predictor.fastSuggestions(for: context)
        if let best = fast.first, best.score >= threshold {
            show(best, line: line, generation: gen)
        }

        // Refine with a language model while the user is still paused.
        var guess: (completion: String, nextWords: String, source: GhostSuggestion.Source)?
        if OnDeviceModel.shared.isAvailable {
            if let g = await OnDeviceModel.shared.guess(keyTerms: keyTerms, lecture: lecture, notes: notes,
                                                        currentLine: text, partialWord: context.lastToken,
                                                        maxWords: maxWords) {
                guess = (g.completion, g.nextWords, .appleIntelligence)
            }
        } else if cloud.isUsable, Date().timeIntervalSince(lastCloudCall) > 3 {
            lastCloudCall = Date()
            if let g = try? await cloud.predict(keyTerms: keyTerms, lecture: lecture, notes: notes,
                                                line: text, maxWords: maxWords) {
                guess = (g.completion, g.nextWords, .claude)
            }
        }
        guard gen == generation, let guess,
              let ranked = predictor.rankModelGuess(completion: guess.completion, nextWords: guess.nextWords,
                                                    context: context, source: guess.source, fast: fast),
              ranked.score >= threshold else { return }
        if let shown = current {
            guard ranked.text.lowercased() != shown.suggestion.text.lowercased(),
                  ranked.score > shown.suggestion.score + 0.05 else { return }
        }
        show(ranked, line: line, generation: gen)
    }

    private func show(_ suggestion: GhostSuggestion, line: WritingLine, generation gen: Int, revealed: Int = 1) {
        guard let host, let synthesizer, gen == generation else { return }
        let fullText = suggestion.kind == .completion ? (suggestion.fullWord ?? suggestion.text) : suggestion.text
        if case .refused = policy.evaluate(fullText) { return }

        let displayText = mode == .study ? GhostPredictor.cue(for: suggestion, revealed: revealed) : suggestion.text
        var options = SynthesisOptions()
        options.xHeight = line.xHeight
        options.origin = CGPoint(x: line.rightEdge, y: line.baseline)
        options.seed = fullText.stableHash ^ UInt64(max(0, Int(line.baseline)))
        if suggestion.kind == .completion {
            options.continuesWord = true
        } else {
            options.startsWithSpace = true
            options.lineStartX = line.leftEdge
            options.maxLineWidth = Double(host.pageSize.width) - 36 - line.leftEdge
            options.lineHeight = host.lineSpacingHint ?? line.xHeight * synthesizer.style.metrics.lineHeight
        }
        let result = synthesizer.synthesize(displayText, options: options)
        guard !result.strokes.isEmpty, result.bounds.maxY < host.pageSize.height else { return }

        let ghostInk = PKInk(.pen, color: (UIColor(named: "GhostTint") ?? .systemIndigo).withAlphaComponent(0.55))
        let width = host.currentInk().width
        let ghostStrokes = result.strokes.pkStrokes(ink: ghostInk, targetWidth: settings.matchPenWidth ? width.map(Double.init) : nil,
                                                    generated: false)
        let words = result.words.map { word in
            GhostOverlayView.GhostWord(drawing: PKDrawing(strokes: Array(ghostStrokes[word.strokeRange])), rect: word.bounds)
        }
        let isNew = current == nil
        current = Shown(suggestion: suggestion, result: result, line: line, revealed: revealed, displayText: displayText)
        let assist = mode == .assist
        host.ghostOverlay.showGhost(words: words,
                                    label: settings.showSourceLabel ? suggestion.source.label : nil,
                                    largeAccept: assist && settings.assistLargeAcceptButton)
        if isNew { stats.record { $0.ghostsShown += 1 } }
        UIAccessibility.post(notification: .announcement, argument: "Suggestion: \(fullText)")

        hideTask?.cancel()
        let lifetime: Double = assist && settings.assistLongerDisplay ? 20 : 8
        hideTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(lifetime * 1_000_000_000))
            guard !Task.isCancelled else { return }
            self?.dismiss(ignored: true)
        }
    }

    // MARK: Accepting

    func accept(throughWord index: Int?) {
        guard let shown = current, let host else { return }

        if mode == .study {
            // Study mode never writes the answer: each accept reveals one more letter of the cue.
            let target = shown.suggestion.kind == .completion
                ? shown.suggestion.text
                : String(shown.suggestion.text.split(separator: " ").first ?? "")
            if shown.revealed >= target.count {
                dismiss(ignored: false)
            } else {
                show(shown.suggestion, line: shown.line, generation: generation, revealed: shown.revealed + 1)
            }
            return
        }

        let result = index.map { shown.result.prefix(words: $0 + 1) } ?? shown.result
        let (penInk, width) = host.currentInk()
        var ink = penInk
        if settings.tintGeneratedInk {
            ink = PKInk(penInk.inkType, color: penInk.color.blended(with: UIColor(named: "GhostTint") ?? .systemIndigo, amount: 0.35))
        }
        let strokes = result.strokes.pkStrokes(ink: ink, targetWidth: settings.matchPenWidth ? width.map(Double.init) : nil,
                                               generated: true)
        appendStrokes(strokes, actionName: "Accept Suggestion")

        let letters = result.words.reduce(0) { $0 + $1.text.count }
        stats.record {
            if index != nil && index! + 1 < shown.result.words.count { $0.acceptedPartial += 1 } else { $0.acceptedFull += 1 }
            $0.lettersSaved += letters
            $0.wordsWritten += result.words.count
        }
        current = nil
        hideTask?.cancel()
        host.ghostOverlay.hideGhost(animated: false)
        host.ghostDidCommit(count: strokes.count)

        // Keep the flow going: offer what comes next right away.
        schedulePause(anchor: host.canvasView.drawing.strokes.count - 1, delay: 0.15)
    }

    func dismiss(ignored: Bool) {
        guard current != nil else { return }
        current = nil
        hideTask?.cancel()
        host?.ghostOverlay.hideGhost()
        if ignored { stats.record { $0.ignored += 1 } }
    }

    // MARK: Writing generated ink

    /// Appends strokes to the page as one undoable action.
    func appendStrokes(_ strokes: [PKStroke], actionName: String) {
        guard let canvas = host?.canvasView, !strokes.isEmpty else { return }
        let before = canvas.drawing
        var after = before
        after.strokes.append(contentsOf: strokes)
        replaceDrawing(on: canvas, with: after, previous: before, actionName: actionName)
    }

    /// Sets a drawing and registers undo (and, from the undo, redo).
    private func replaceDrawing(on canvas: PKCanvasView, with new: PKDrawing, previous: PKDrawing, actionName: String) {
        setDrawing(new, on: canvas)
        canvas.undoManager?.registerUndo(withTarget: canvas) { [weak self] target in
            MainActor.assumeIsolated {
                self?.replaceDrawing(on: target, with: previous, previous: new, actionName: actionName)
            }
        }
        canvas.undoManager?.setActionName(actionName)
        host?.ghostDidCommit(count: 0)
    }

    private func setDrawing(_ drawing: PKDrawing, on canvas: PKCanvasView) {
        applyingOwnChange = true
        lastStrokeCount = drawing.strokes.count
        canvas.drawing = drawing
        applyingOwnChange = false
        lastStrokeCount = drawing.strokes.count
    }

    private func removeLastStroke() {
        guard let canvas = host?.canvasView else { return }
        var drawing = canvas.drawing
        guard !drawing.strokes.isEmpty else { return }
        drawing.strokes.removeLast()
        setDrawing(drawing, on: canvas)
    }

    // MARK: Helpers

    private func isTap(_ stroke: PKStroke) -> Bool {
        let b = stroke.renderBounds
        let duration = stroke.path.last.map { $0.timeOffset } ?? 0
        return max(b.width, b.height) < 9 && duration < 0.3
    }

    private func refreshVocabulary() {
        let notes = notesProvider()
        let lecture = lectureProvider()
        let key = "\(documentText.count)-\(notes.count)-\(lecture.count)"
        guard key != vocabularyKey else { return }
        vocabularyKey = key
        documentVocabulary = ContextVocabulary(sources: [(documentText, .document)])
        lectureVocabulary = ContextVocabulary(sources: [(lecture, .lecture)])
        vocabulary = ContextVocabulary(sources: [(documentText, .document), (notes, .notes), (lecture, .lecture)])
    }

    private func trackWritingTime(_ stroke: PKStroke) {
        let now = Date()
        let duration = stroke.path.last.map { $0.timeOffset } ?? 0
        var gap = 0.0
        if let last = lastStrokeEnd {
            let between = now.timeIntervalSince(last) - duration
            if between > 0 && between < 3 { gap = between }
        }
        lastStrokeEnd = now
        stats.record { $0.writingSeconds += duration + gap }
    }

    private func trackWords(line: WritingLine, text: String) {
        let key = "\(Int(line.baseline / 8))-\(Int(line.leftEdge / 40))"
        let count = ContextVocabulary.words(in: text).count
        let previous = lineWordCounts[key] ?? 0
        if count > previous { stats.record { $0.wordsWritten += count - previous } }
        lineWordCounts[key] = max(previous, count)
    }
}

extension UIColor {
    func blended(with other: UIColor, amount: CGFloat) -> UIColor {
        var r1: CGFloat = 0, g1: CGFloat = 0, b1: CGFloat = 0, a1: CGFloat = 0
        var r2: CGFloat = 0, g2: CGFloat = 0, b2: CGFloat = 0, a2: CGFloat = 0
        getRed(&r1, green: &g1, blue: &b1, alpha: &a1)
        other.getRed(&r2, green: &g2, blue: &b2, alpha: &a2)
        return UIColor(red: r1 + (r2 - r1) * amount, green: g1 + (g2 - g1) * amount,
                       blue: b1 + (b2 - b1) * amount, alpha: a1)
    }
}
