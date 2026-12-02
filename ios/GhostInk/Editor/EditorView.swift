import PencilKit
import SwiftData
import SwiftUI
import UniformTypeIdentifiers

struct CanvasRepresentable: UIViewControllerRepresentable {
    let controller: CanvasViewController
    func makeUIViewController(context: Context) -> CanvasViewController { controller }
    func updateUIViewController(_ controller: CanvasViewController, context: Context) {}
}

struct EditorView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var auth: AuthService
    @StateObject private var model: EditorModel

    @Query(sort: \HandwritingStyleRecord.createdAt) private var styles: [HandwritingStyleRecord]
    @State private var showCompanion = false
    @State private var showStudy = false
    @State private var showImporter = false
    @State private var importAddsPages = false
    @State private var showRecordings = false
    @State private var showRename = false
    @State private var newTitle = ""
    @State private var exportURL: URL?
    @State private var showFontBook = false
    @State private var showPages = true

    init(notebook: Notebook, context: ModelContext) {
        _model = StateObject(wrappedValue: EditorModel(notebook: notebook, context: context))
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            CanvasRepresentable(controller: model.canvas)
                .ignoresSafeArea(edges: .bottom)

            VStack(spacing: 8) {
                statusBar
                Spacer()
                if model.player.recording != nil { PlaybackBar(model: model) }
                if showPages { PageStrip(model: model) }
            }
            .padding(.bottom, 8)
        }
        .navigationTitle(model.notebook.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { toolbarContent }
        .toolbarRole(.editor)
        .onAppear { model.onAppear() }
        .onDisappear { model.onDisappear() }
        .onChange(of: settings.allowFingerDrawing) { _, _ in model.canvas.applyDrawingPolicy() }
        .onChange(of: styles.map(\.updatedAt)) { _, _ in model.refreshStyle() }
        .sheet(isPresented: $showCompanion) { CompanionLinkSheet(model: model) }
        .sheet(isPresented: $showStudy) { StudySheet(model: model) }
        .sheet(isPresented: $showRecordings) { RecordingsSheet(model: model) }
        .sheet(isPresented: $showFontBook, onDismiss: { model.refreshStyle() }) {
            NavigationStack { FontBookView() }
        }
        .sheet(item: $exportURL) { url in ShareSheet(items: [url]) }
        .fileImporter(isPresented: $showImporter, allowedContentTypes: [.pdf]) { result in
            if case .success(let url) = result { model.importDocument(at: url, addPages: importAddsPages) }
        }
        .alert("Rename notebook", isPresented: $showRename) {
            TextField("Title", text: $newTitle)
            Button("Cancel", role: .cancel) {}
            Button("Save") {
                model.notebook.title = newTitle.nilIfEmpty ?? model.notebook.title
                model.save()
            }
        }
        .overlay(alignment: .top) {
            if let notice = model.notice {
                ToastView(text: notice) { model.notice = nil }
                    .padding(.top, 56)
            }
        }
    }

    // MARK: Status

    @ViewBuilder private var statusBar: some View {
        HStack(spacing: 8) {
            if !model.hasStyle && model.mode != .off {
                StatusPill(systemImage: "signature", text: "Set up your handwriting to see suggestions", tint: .orange) {
                    showFontBook = true
                }
            }
            if model.recorder.isRecording {
                StatusPill(systemImage: "record.circle", text: recordingText, tint: .red) { model.toggleRecording() }
            }
            if model.companion.isActive {
                StatusPill(systemImage: "laptopcomputer", text: companionText, tint: .accentColor) { showCompanion = true }
            }
        }
        .padding(.top, 8)
        .animation(.snappy, value: model.recorder.isRecording)
    }

    private var recordingText: String {
        let time = Duration.seconds(model.recorder.elapsed).formatted(.time(pattern: .minuteSecond))
        let words = model.recorder.recentText.split(separator: " ").suffix(6).joined(separator: " ")
        return words.isEmpty ? "Recording \(time)" : "\(time) · …\(words)"
    }

    private var companionText: String {
        let c = model.companion
        if let writing = c.writingText {
            return "Writing “\(writing.prefix(24))…”" + (c.queuedCount > 0 ? " · \(c.queuedCount) queued" : "")
        }
        if c.session?.computerOnline == true { return "Computer connected" }
        return "Waiting for your computer"
    }

    // MARK: Toolbar

    @ToolbarContentBuilder private var toolbarContent: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            Menu {
                Button("Rename…", systemImage: "pencil") { newTitle = model.notebook.title; showRename = true }
                Section("Paper") {
                    ForEach(PageTemplate.allCases) { template in
                        Button(template.title) { model.setTemplate(template, allPages: false) }
                    }
                    Menu("Apply to all pages") {
                        ForEach(PageTemplate.allCases) { template in
                            Button(template.title) { model.setTemplate(template, allPages: true) }
                        }
                    }
                    Picker("Paper color", selection: Binding(get: { model.notebook.paper }, set: { model.setPaper($0) })) {
                        ForEach(PaperColor.allCases) { Text($0.title).tag($0) }
                    }
                }
                Section("Handwriting") {
                    Picker("Write in", selection: Binding(get: { model.notebook.styleID }, set: { id in
                        model.setStyle(styles.first { $0.id == id })
                    })) {
                        Text("Default style").tag(UUID?.none)
                        ForEach(styles) { Text($0.name).tag(Optional($0.id)) }
                    }
                    Button("Font Book…", systemImage: "book.closed") { showFontBook = true }
                }
                Section {
                    Button("Add page", systemImage: "plus.rectangle.portrait") { model.addPage() }
                    Button("Delete page", systemImage: "trash", role: .destructive) { model.deleteCurrentPage() }
                        .disabled(model.pages.count <= 1)
                    Toggle("Show pages", isOn: $showPages)
                }
            } label: {
                Label("Notebook", systemImage: "ellipsis.circle")
            }
        }

        ToolbarItem(placement: .principal) {
            Menu {
                Picker("Ghost mode", selection: $model.mode) {
                    ForEach(GhostMode.allCases) { mode in
                        Label {
                            Text(mode.title)
                            Text(mode.subtitle)
                        } icon: { Image(systemName: mode.systemImage) }
                        .tag(mode)
                    }
                }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: model.mode.systemImage)
                    Text(model.notebook.title).font(.headline).lineLimit(1)
                    Text(model.mode.title)
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 7).padding(.vertical, 2)
                        .background(Capsule().fill(Color.accentColor.opacity(0.15)))
                    Image(systemName: "chevron.down").font(.caption2)
                }
            }
            .accessibilityLabel("Ghost mode: \(model.mode.title)")
        }

        ToolbarItemGroup(placement: .topBarTrailing) {
            Button { model.toggleRecording() } label: {
                Label(model.recorder.isRecording ? "Stop recording" : "Record lecture",
                      systemImage: model.recorder.isRecording ? "stop.circle.fill" : "mic")
            }
            .tint(model.recorder.isRecording ? .red : nil)
            Button { showRecordings = true } label: { Label("Recordings", systemImage: "waveform") }
                .disabled(model.recordings.isEmpty)
            Button { showCompanion = true } label: { Label("Type from computer", systemImage: "laptopcomputer.and.arrow.down") }
            Button { showStudy = true } label: { Label("Study", systemImage: "rectangle.on.rectangle.angled") }
            Menu {
                Button("Add slides or reading for suggestions…", systemImage: "doc.text.magnifyingglass") {
                    importAddsPages = false; showImporter = true
                }
                Button("Import PDF to annotate…", systemImage: "doc.richtext") {
                    importAddsPages = true; showImporter = true
                }
            } label: { Label("Import", systemImage: "square.and.arrow.down") }
            Menu {
                Button("Export PDF", systemImage: "doc") { exportURL = model.exportPDF(tintGenerated: false) }
                Button("Export PDF, generated ink tinted", systemImage: "doc.badge.ellipsis") {
                    exportURL = model.exportPDF(tintGenerated: true)
                }
            } label: { Label("Share", systemImage: "square.and.arrow.up") }
        }
    }
}

// MARK: - Pieces

struct StatusPill: View {
    var systemImage: String
    var text: String
    var tint: Color
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            Label(text, systemImage: systemImage)
                .font(.footnote.weight(.medium))
                .lineLimit(1)
                .padding(.horizontal, 12).padding(.vertical, 7)
                .background(.regularMaterial, in: Capsule())
                .overlay(Capsule().strokeBorder(tint.opacity(0.35)))
                .foregroundStyle(tint)
        }
        .buttonStyle(.plain)
    }
}

struct ToastView: View {
    var text: String
    var onDismiss: () -> Void

    var body: some View {
        Text(text)
            .font(.callout)
            .multilineTextAlignment(.center)
            .padding(.horizontal, 16).padding(.vertical, 10)
            .background(.thickMaterial, in: RoundedRectangle(cornerRadius: 14))
            .shadow(color: .black.opacity(0.1), radius: 8, y: 2)
            .onTapGesture(perform: onDismiss)
            .task {
                try? await Task.sleep(nanoseconds: 4_000_000_000)
                onDismiss()
            }
            .transition(.move(edge: .top).combined(with: .opacity))
    }
}

struct PageStrip: View {
    @ObservedObject var model: EditorModel
    @EnvironmentObject private var settings: AppSettings

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    ForEach(Array(model.pages.enumerated()), id: \.element.id) { index, page in
                        Button { model.go(to: index) } label: {
                            Image(uiImage: ThumbnailCache.shared.thumbnail(for: page, notebook: model.notebook, width: 56,
                                                                           pageSize: settings.pageSize.size))
                                .resizable().scaledToFit()
                                .frame(height: 72)
                                .clipShape(RoundedRectangle(cornerRadius: 4))
                                .overlay(RoundedRectangle(cornerRadius: 4)
                                    .strokeBorder(index == model.pageIndex ? Color.accentColor : .secondary.opacity(0.3),
                                                  lineWidth: index == model.pageIndex ? 2.5 : 0.5))
                                .overlay(alignment: .bottomTrailing) {
                                    if page.generatedStrokeCount > 0 {
                                        Image(systemName: "sparkles").font(.system(size: 9)).padding(3)
                                            .foregroundStyle(Color("GhostTint"))
                                    }
                                }
                        }
                        .buttonStyle(.plain)
                        .id(page.id)
                        .accessibilityLabel("Page \(index + 1)")
                    }
                    Button { model.addPage() } label: {
                        Image(systemName: "plus")
                            .frame(width: 56, height: 72)
                            .background(RoundedRectangle(cornerRadius: 4).strokeBorder(style: StrokeStyle(lineWidth: 1, dash: [4])))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Add page")
                }
                .padding(.horizontal, 14).padding(.vertical, 8)
            }
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
            .padding(.horizontal, 120)
            .onChange(of: model.pageIndex) { _, index in
                if model.pages.indices.contains(index) {
                    withAnimation { proxy.scrollTo(model.pages[index].id, anchor: .center) }
                }
            }
        }
    }
}

struct PlaybackBar: View {
    @ObservedObject var model: EditorModel

    var body: some View {
        HStack(spacing: 14) {
            Button { model.player.toggle() } label: {
                Image(systemName: model.player.isPlaying ? "pause.fill" : "play.fill").font(.title3)
            }
            Text(Duration.seconds(model.player.currentTime).formatted(.time(pattern: .minuteSecond)))
                .monospacedDigit().font(.footnote)
            Slider(value: Binding(get: { model.player.currentTime }, set: { model.player.seek(to: $0) }),
                   in: 0...max(model.player.duration, 1))
            Text(Duration.seconds(model.player.duration).formatted(.time(pattern: .minuteSecond)))
                .monospacedDigit().font(.footnote).foregroundStyle(.secondary)
            Toggle(isOn: $model.replayMode) { Label("Tap ink to jump", systemImage: "hand.tap") }
                .toggleStyle(.button)
            Button { model.player.stop() } label: { Image(systemName: "xmark") }
        }
        .padding(.horizontal, 16).padding(.vertical, 10)
        .background(.regularMaterial, in: Capsule())
        .padding(.horizontal, 80)
    }
}

struct RecordingsSheet: View {
    @ObservedObject var model: EditorModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                ForEach(model.recordings) { recording in
                    Button {
                        model.player.load(recording)
                        model.player.play()
                        dismiss()
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(recording.startedAt.formatted(date: .abbreviated, time: .shortened)).font(.headline)
                            Text(Duration.seconds(recording.duration).formatted(.time(pattern: .hourMinuteSecond)))
                                .font(.subheadline).foregroundStyle(.secondary)
                            if !recording.transcript.isEmpty {
                                Text(recording.transcript).font(.caption).lineLimit(2).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
            .navigationTitle("Lecture recordings")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }
}

struct ShareSheet: UIViewControllerRepresentable {
    var items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

extension URL: @retroactive Identifiable {
    public var id: String { absoluteString }
}
