import Combine
import PDFKit
import PencilKit
import SwiftData
import SwiftUI

/// Everything behind an open notebook: pages, saving, background handwriting recognition, the ghost,
/// lecture recording and the computer link.
@MainActor
final class EditorModel: ObservableObject, CompanionWriter {
    let notebook: Notebook
    let context: ModelContext
    let ghost = GhostController()
    let canvas: CanvasViewController
    let recorder = LectureRecorder()
    let player = LecturePlayer()
    let companion = CompanionManager()

    @Published private(set) var pages: [Page] = []
    @Published private(set) var pageIndex = 0
    @Published var mode: GhostMode { didSet { notebook.mode = mode; ghost.mode = mode; save() } }
    @Published private(set) var hasStyle = false
    @Published var notice: String?
    @Published var replayMode = false { didSet { canvas.replayMode = replayMode } }

    private(set) var pdf: PDFDocument?
    private var saveTask: Task<Void, Never>?
    private var recognizeTask: Task<Void, Never>?
    private var pendingDrawing: PKDrawing?
    private var companionCaret: (pageID: UUID, point: CGPoint)?
    private var cancellables: Set<AnyCancellable> = []
    private let settings = AppSettings.shared

    init(notebook: Notebook, context: ModelContext) {
        self.notebook = notebook
        self.context = context
        self.mode = notebook.mode
        self.canvas = CanvasViewController(ghost: ghost)
        if let data = notebook.documentData { pdf = PDFDocument(data: data) }
        if notebook.orderedPages.isEmpty { notebook.appendPage(template: notebook.template) }
        pages = notebook.orderedPages
        pageIndex = min(max(notebook.lastOpenedPageIndex, 0), pages.count - 1)

        ghost.mode = mode
        ghost.documentText = notebook.contextText
        ghost.notesProvider = { [weak self] in self?.notebook.recognizedText ?? "" }
        ghost.lectureProvider = { [weak self] in self?.recorder.recentText ?? "" }
        refreshStyle()

        canvas.onDrawingChanged = { [weak self] drawing in self?.drawingChanged(drawing) }
        canvas.onInkTapped = { [weak self] stroke in self?.replay(from: stroke) }
        companion.writer = self

        // Re-publish nested objects so SwiftUI views observing the editor update.
        recorder.objectWillChange.sink { [weak self] in self?.objectWillChange.send() }.store(in: &cancellables)
        companion.objectWillChange.sink { [weak self] in self?.objectWillChange.send() }.store(in: &cancellables)
        player.objectWillChange.sink { [weak self] in self?.objectWillChange.send() }.store(in: &cancellables)
    }

    var currentPage: Page? { pages.indices.contains(pageIndex) ? pages[pageIndex] : nil }

    func onAppear() {
        loadCurrentPage()
        OnDeviceModel.shared.prewarm()
    }

    func onDisappear() {
        flushSave()
        if recorder.isRecording { stopRecording() }
        player.stop()
        Task { await companion.stop() }
    }

    func refreshStyle() {
        let synth = StyleStore.shared.synthesizer(for: notebook, in: context)
        ghost.synthesizer = synth
        hasStyle = synth != nil
        var names: [String] = []
        if !AuthService.shared.displayName.isEmpty { names.append(AuthService.shared.displayName) }
        if !settings.localName.isEmpty { names.append(settings.localName) }
        ghost.policy = SynthesisPolicy(protectedNames: names)
    }

    // MARK: Pages

    func go(to index: Int) {
        guard pages.indices.contains(index), index != pageIndex else { return }
        flushSave()
        pageIndex = index
        notebook.lastOpenedPageIndex = index
        loadCurrentPage()
    }

    func addPage() {
        flushSave()
        guard let current = currentPage else { return }
        let page = notebook.insertPage(after: current)
        page.template = current.documentPageIndex != nil ? notebook.template : current.template
        pages = notebook.orderedPages
        save()
        go(to: pages.firstIndex(where: { $0.id == page.id }) ?? pages.count - 1)
    }

    func deleteCurrentPage() {
        guard let page = currentPage, pages.count > 1 else { return }
        context.delete(page)
        notebook.pages?.removeAll { $0.id == page.id }
        notebook.renumberPages()
        pages = notebook.orderedPages
        pageIndex = min(pageIndex, pages.count - 1)
        save()
        loadCurrentPage()
    }

    func setTemplate(_ template: PageTemplate, allPages: Bool) {
        if allPages {
            notebook.template = template
            for page in pages where page.documentPageIndex == nil { page.template = template }
        } else {
            currentPage?.template = template
        }
        save()
        loadCurrentPage(keepZoom: true)
    }

    func setPaper(_ paper: PaperColor) {
        notebook.paper = paper
        save()
        loadCurrentPage(keepZoom: true)
    }

    func setStyle(_ record: HandwritingStyleRecord?) {
        notebook.styleID = record?.id
        save()
        refreshStyle()
    }

    private func loadCurrentPage(keepZoom: Bool = false) {
        guard let page = currentPage else { return }
        let drawing = (try? PKDrawing(data: page.drawingData)) ?? PKDrawing()
        let pdfPage = page.documentPageIndex.flatMap { pdf?.page(at: $0) }
        canvas.loadViewIfNeeded()
        canvas.load(drawing: drawing, template: page.template, paper: notebook.paper, pdfPage: pdfPage,
                    pageSize: settings.pageSize.size)
    }

    // MARK: Saving & recognition

    private func drawingChanged(_ drawing: PKDrawing) {
        pendingDrawing = drawing
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 800_000_000)
            guard !Task.isCancelled else { return }
            self?.flushSave()
        }
        recognizeTask?.cancel()
        recognizeTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            guard !Task.isCancelled else { return }
            await self?.recognizeCurrentPage()
        }
    }

    func flushSave() {
        saveTask?.cancel()
        guard let drawing = pendingDrawing, let page = currentPage else { return }
        pendingDrawing = nil
        page.drawingData = drawing.dataRepresentation()
        page.generatedStrokeCount = InkProvenance.generatedCount(in: drawing)
        page.updatedAt = Date()
        notebook.updatedAt = Date()
        ThumbnailCache.shared.invalidate(page.id)
        save()
    }

    func save() {
        do { try context.save() } catch { notice = "Couldn't save: \(error.localizedDescription)" }
    }

    private func recognizeCurrentPage() async {
        guard let page = currentPage else { return }
        let drawing = canvas.canvasView.drawing
        guard !drawing.strokes.isEmpty else { page.recognizedText = ""; return }
        let rect = CGRect(origin: .zero, size: settings.pageSize.size)
        let image = drawing.recognitionImage(in: rect, scale: 1.5)
        let terms = ContextVocabulary(sources: [(notebook.contextText, .document)]).keyTerms(limit: 150)
        let text = await InkRecognizer.recognizePage(image, customWords: terms)
        guard page.id == currentPage?.id else { return }
        page.recognizedText = text
        save()
    }

    // MARK: Context material

    /// Adds a PDF's text to what the ghost knows about. Optionally adds its pages to annotate.
    func importDocument(at url: URL, addPages: Bool) {
        let secured = url.startAccessingSecurityScopedResource()
        defer { if secured { url.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: url), let document = PDFDocument(data: data) else {
            notice = "That file couldn't be opened as a PDF."
            return
        }
        let text = document.string ?? ""
        notebook.contextText += (notebook.contextText.isEmpty ? "" : "\n\n") + text
        ghost.documentText = notebook.contextText
        if addPages {
            if notebook.documentData == nil {
                notebook.documentData = data
                notebook.documentName = url.deletingPathExtension().lastPathComponent
                pdf = document
                flushSave()
                for i in 0..<document.pageCount { notebook.appendPage(template: .blank, documentPageIndex: i) }
                pages = notebook.orderedPages
            } else {
                notice = "This notebook already has a document. Its text was added for suggestions."
            }
        }
        save()
        let words = ContextVocabulary.words(in: text).count
        notice = words > 0
            ? "Added \(words.formatted()) words from \(url.lastPathComponent). The ghost will use its terms."
            : "No text found in that PDF (it may be scanned images)."
    }

    // MARK: Lecture recording

    func toggleRecording() {
        if recorder.isRecording { stopRecording() } else { startRecording() }
    }

    private func startRecording() {
        player.stop()
        Task {
            await recorder.start(saveAudio: settings.keepLectureAudio, liveTranscription: settings.liveTranscription)
            if let error = recorder.errorMessage { notice = error }
        }
    }

    private func stopRecording() {
        guard let finished = recorder.stop() else { return }
        let recording = LectureRecording(startedAt: finished.startedAt)
        recording.duration = finished.duration
        recording.transcript = finished.transcript
        if let url = finished.fileURL {
            recording.audioData = try? Data(contentsOf: url)
            try? FileManager.default.removeItem(at: url)
        }
        recording.notebook = notebook
        context.insert(recording)
        if !finished.transcript.isEmpty {
            notebook.contextText += "\n\nLecture transcript (\(finished.startedAt.formatted(date: .abbreviated, time: .shortened))):\n" + finished.transcript
            ghost.documentText = notebook.contextText
        }
        save()
        notice = "Recording saved (\(Duration.seconds(finished.duration).formatted(.time(pattern: .minuteSecond))))."
    }

    var recordings: [LectureRecording] {
        (notebook.recordings ?? []).sorted { $0.startedAt > $1.startedAt }
    }

    private func replay(from stroke: PKStroke) {
        let created = stroke.path.creationDate
        if player.recording != nil, player.seek(toInkCreatedAt: created) { return }
        for rec in recordings where created >= rec.startedAt.addingTimeInterval(-2) && created <= rec.endedAt.addingTimeInterval(2) {
            player.load(rec)
            player.seek(toInkCreatedAt: created)
            return
        }
        notice = "That ink wasn't written during a recording."
    }

    // MARK: Writing text in the user's hand

    /// Writes text at the next free spot on the page (new pages are added when needed).
    func writeText(_ text: String, kind: CompanionChunkKind, animated: Bool) async -> CompanionWriteResult {
        guard let synthesizer = ghost.synthesizer else {
            return .failed("Set up a handwriting style first (Font Book).")
        }
        if case .refused(let reason) = ghost.policy.evaluate(text) { return .refused(reason) }

        let metrics = synthesizer.style.metrics
        let spacing = canvas.template.lineSpacing
        var xHeight = spacing.map { $0 * 0.36 } ?? 11
        if kind == .heading { xHeight *= 1.35 }
        let lineHeight = spacing ?? xHeight * metrics.lineHeight
        let pageSize = settings.pageSize.size
        let leftMargin = Double(canvas.nextWritingOrigin(xHeight: xHeight).x)
        let indent = kind == .bullet ? xHeight * 2.2 : 0

        var remaining = kind == .bullet ? "• " + text : text
        var startsInline = kind == .text
        var safety = 0
        while !remaining.isEmpty && safety < 20 {
            safety += 1
            guard let page = currentPage else { return .failed("No page is open.") }
            var origin: CGPoint
            var continuing = false
            if startsInline, let caret = companionCaret, caret.pageID == page.id {
                origin = caret.point
                continuing = true
            } else {
                origin = canvas.nextWritingOrigin(xHeight: xHeight)
                if let caret = companionCaret, caret.pageID == page.id, Double(caret.point.y) + lineHeight > Double(origin.y) {
                    origin.y = caret.point.y + lineHeight
                }
            }
            var options = SynthesisOptions()
            options.xHeight = xHeight
            options.origin = origin
            options.lineStartX = leftMargin + (kind == .bullet ? indent : 0)
            options.maxLineWidth = Double(pageSize.width) - (options.lineStartX ?? leftMargin) - 48
            options.lineHeight = lineHeight
            options.startsWithSpace = continuing
            options.seed = UInt64(Date().timeIntervalSince1970 * 1000)
            options.timeScale = 1
            let result = synthesizer.synthesize(remaining, options: options)

            // Keep only the words that fit on this page.
            let limit = Double(pageSize.height) - 40
            let fitting = result.words.prefix { Double($0.bounds.maxY) < limit }.count
            let written = fitting == result.words.count ? result : result.prefix(words: fitting)
            if fitting > 0 {
                await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                    canvas.writeAnimated(written.strokes, speed: settings.companionWritingSpeed,
                                         animated: animated && settings.companionAnimates) {
                        continuation.resume()
                    }
                }
                companionCaret = (page.id, written.caret)
            }
            if fitting == result.words.count {
                remaining = ""
            } else {
                // Continue on a fresh page.
                remaining = result.words.dropFirst(fitting).map(\.text).joined(separator: " ")
                if pageIndex == pages.count - 1 { addPage() } else { go(to: pageIndex + 1) }
                companionCaret = nil
                startsInline = false
            }
        }
        flushSave()
        return .written
    }

    func writeCompanionText(_ text: String, kind: CompanionChunkKind) async -> CompanionWriteResult {
        await writeText(text, kind: kind, animated: true)
    }

    // MARK: Export

    func exportPDF(tintGenerated: Bool) -> URL? {
        flushSave()
        return ExportService.pdf(for: notebook, document: pdf, pageSize: settings.pageSize.size,
                                 tintGenerated: tintGenerated)
    }
}
