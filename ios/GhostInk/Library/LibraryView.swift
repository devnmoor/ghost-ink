import PDFKit
import SwiftData
import SwiftUI
import UniformTypeIdentifiers

struct LibraryView: View {
    @Environment(\.modelContext) private var context
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var auth: AuthService
    @Query(sort: \Notebook.updatedAt, order: .reverse) private var notebooks: [Notebook]
    @Query private var styles: [HandwritingStyleRecord]

    @State private var path: [Notebook] = []
    @State private var search = ""
    @State private var filter: Filter = .all
    @State private var sort: Sort = .recent
    @State private var showNew = false
    @State private var showImporter = false
    @State private var showSettings = false
    @State private var showFontBook = false
    @State private var renaming: Notebook?
    @State private var renameText = ""
    @State private var deleting: Notebook?
    @State private var exportURL: URL?

    enum Filter: String, CaseIterable, Identifiable { case all, favorites; var id: String { rawValue } }
    enum Sort: String, CaseIterable, Identifiable {
        case recent, title, created
        var id: String { rawValue }
        var title: String { self == .recent ? "Recently edited" : self == .title ? "Title" : "Date created" }
    }

    private var visible: [Notebook] {
        var list = notebooks
        if filter == .favorites { list = list.filter(\.isFavorite) }
        switch sort {
        case .recent: break
        case .title: list.sort { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
        case .created: list.sort { $0.createdAt > $1.createdAt }
        }
        return list
    }

    private var searchHits: [(notebook: Notebook, page: Page?, snippet: String)] {
        let q = search.trimmingCharacters(in: .whitespaces)
        guard q.count >= 2 else { return [] }
        var hits: [(Notebook, Page?, String)] = []
        for notebook in notebooks {
            if notebook.title.localizedCaseInsensitiveContains(q) { hits.append((notebook, nil, notebook.title)) }
            for page in notebook.orderedPages {
                if let range = page.recognizedText.range(of: q, options: [.caseInsensitive, .diacriticInsensitive]) {
                    let text = page.recognizedText
                    let start = text.index(range.lowerBound, offsetBy: -40, limitedBy: text.startIndex) ?? text.startIndex
                    let end = text.index(range.upperBound, offsetBy: 60, limitedBy: text.endIndex) ?? text.endIndex
                    hits.append((notebook, page, "…" + text[start..<end].replacingOccurrences(of: "\n", with: " ") + "…"))
                }
            }
        }
        return hits.map { (notebook: $0.0, page: $0.1, snippet: $0.2) }
    }

    var body: some View {
        NavigationStack(path: $path) {
            Group {
                if search.count >= 2 {
                    searchResults
                } else if notebooks.isEmpty {
                    emptyState
                } else {
                    grid
                }
            }
            .navigationTitle("Notebooks")
            .searchable(text: $search, prompt: "Search titles and handwriting")
            .toolbar { toolbar }
            .navigationDestination(for: Notebook.self) { notebook in
                EditorView(notebook: notebook, context: context)
            }
            .sheet(isPresented: $showNew) {
                NewNotebookSheet { notebook in path.append(notebook) }
            }
            .sheet(isPresented: $showSettings) { SettingsView() }
            .sheet(isPresented: $showFontBook) { NavigationStack { FontBookView() } }
            .sheet(item: $exportURL) { url in ShareSheet(items: [url]) }
            .fileImporter(isPresented: $showImporter, allowedContentTypes: [.pdf]) { result in
                if case .success(let url) = result, let notebook = importPDF(url) { path.append(notebook) }
            }
            .alert("Rename notebook", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
                TextField("Title", text: $renameText)
                Button("Cancel", role: .cancel) { renaming = nil }
                Button("Save") {
                    renaming?.title = renameText.nilIfEmpty ?? renaming?.title ?? ""
                    try? context.save()
                    renaming = nil
                }
            }
            .confirmationDialog("Delete “\(deleting?.title ?? "")”?",
                                isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                                titleVisibility: .visible) {
                Button("Delete notebook", role: .destructive) {
                    if let deleting { context.delete(deleting) }
                    try? context.save()
                    deleting = nil
                }
            } message: { Text("Its pages, recordings and flashcards will be deleted. This can't be undone.") }
        }
    }

    // MARK: Content

    private var grid: some View {
        ScrollView {
            if styles.isEmpty {
                InfoCard(systemImage: "signature", title: "Add your handwriting",
                         message: "Take the handwriting test so the ghost can suggest words in your own writing.")
                    .onTapGesture { showFontBook = true }
                    .padding(.horizontal, 24).padding(.top, 8)
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 170, maximum: 220), spacing: 26)], spacing: 30) {
                Button { showNew = true } label: { NewNotebookTile() }.buttonStyle(.plain)
                ForEach(visible) { notebook in
                    NavigationLink(value: notebook) { NotebookTile(notebook: notebook) }
                        .buttonStyle(.plain)
                        .contextMenu { menu(for: notebook) }
                }
            }
            .padding(24)
        }
    }

    @ViewBuilder private func menu(for notebook: Notebook) -> some View {
        Button(notebook.isFavorite ? "Unfavorite" : "Favorite", systemImage: notebook.isFavorite ? "star.slash" : "star") {
            notebook.isFavorite.toggle(); try? context.save()
        }
        Button("Rename", systemImage: "pencil") { renameText = notebook.title; renaming = notebook }
        Button("Duplicate", systemImage: "plus.square.on.square") { duplicate(notebook) }
        Button("Export PDF", systemImage: "square.and.arrow.up") {
            let doc = notebook.documentData.flatMap { PDFDocument(data: $0) }
            exportURL = ExportService.pdf(for: notebook, document: doc, pageSize: settings.pageSize.size, tintGenerated: false)
        }
        Divider()
        Button("Delete", systemImage: "trash", role: .destructive) { deleting = notebook }
    }

    private var searchResults: some View {
        List {
            if searchHits.isEmpty {
                ContentUnavailableView.search(text: search)
            }
            ForEach(Array(searchHits.enumerated()), id: \.offset) { _, hit in
                Button {
                    if let page = hit.page { hit.notebook.lastOpenedPageIndex = page.index }
                    path.append(hit.notebook)
                } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(hit.notebook.title).font(.headline)
                            if let page = hit.page { Text("Page \(page.index + 1)").font(.caption).foregroundStyle(.secondary) }
                        }
                        if hit.page != nil { Text(hit.snippet).font(.subheadline).foregroundStyle(.secondary).lineLimit(2) }
                    }
                }
            }
        }
    }

    private var emptyState: some View {
        ContentUnavailableView {
            Label("No notebooks yet", systemImage: "book.closed")
        } description: {
            Text("Create a notebook, or import lecture slides to write on. Ghost Ink will learn their vocabulary.")
        } actions: {
            Button("New notebook") { showNew = true }.buttonStyle(.borderedProminent)
            Button("Import slides (PDF)") { showImporter = true }
        }
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .topBarLeading) {
            Picker("Show", selection: $filter) {
                Text("All").tag(Filter.all)
                Text("Favorites").tag(Filter.favorites)
            }
            .pickerStyle(.segmented)
            .frame(width: 200)
            Menu {
                Picker("Sort", selection: $sort) { ForEach(Sort.allCases) { Text($0.title).tag($0) } }
            } label: { Label("Sort", systemImage: "arrow.up.arrow.down") }
        }
        ToolbarItemGroup(placement: .topBarTrailing) {
            Button { showImporter = true } label: { Label("Import PDF", systemImage: "doc.badge.plus") }
            Button { showFontBook = true } label: { Label("Font Book", systemImage: "signature") }
            Button { showSettings = true } label: {
                Label("Settings", systemImage: auth.isSignedIn ? "person.crop.circle.fill" : "gearshape")
            }
            Button { showNew = true } label: { Label("New notebook", systemImage: "square.and.pencil") }
                .keyboardShortcut("n", modifiers: .command)
        }
    }

    // MARK: Actions

    private func importPDF(_ url: URL) -> Notebook? {
        let secured = url.startAccessingSecurityScopedResource()
        defer { if secured { url.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: url), let doc = PDFDocument(data: data) else { return nil }
        let notebook = Notebook(title: url.deletingPathExtension().lastPathComponent, template: settings.defaultTemplate,
                                mode: settings.defaultMode, coverHex: NotebookCover.palette.randomElement() ?? "3D4CAA")
        notebook.paper = settings.defaultPaper
        notebook.documentData = data
        notebook.documentName = notebook.title
        notebook.contextText = doc.string ?? ""
        context.insert(notebook)
        for i in 0..<doc.pageCount { notebook.appendPage(template: .blank, documentPageIndex: i) }
        notebook.appendPage(template: settings.defaultTemplate)
        try? context.save()
        return notebook
    }

    private func duplicate(_ notebook: Notebook) {
        let copy = Notebook(title: notebook.title + " copy", template: notebook.template, mode: notebook.mode, coverHex: notebook.coverHex)
        copy.paper = notebook.paper
        copy.styleID = notebook.styleID
        copy.documentData = notebook.documentData
        copy.documentName = notebook.documentName
        copy.contextText = notebook.contextText
        context.insert(copy)
        for page in notebook.orderedPages {
            let p = copy.appendPage(template: page.template, documentPageIndex: page.documentPageIndex)
            p.drawingData = page.drawingData
            p.recognizedText = page.recognizedText
            p.generatedStrokeCount = page.generatedStrokeCount
        }
        try? context.save()
    }
}

struct NotebookTile: View {
    let notebook: Notebook
    @EnvironmentObject private var settings: AppSettings

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 10)
                    .fill(NotebookCover.color(notebook.coverHex).gradient)
                    .aspectRatio(0.77, contentMode: .fit)
                    .shadow(color: .black.opacity(0.15), radius: 6, y: 3)
                if let first = notebook.orderedPages.first {
                    Image(uiImage: ThumbnailCache.shared.thumbnail(for: first, notebook: notebook, width: 150,
                                                                   pageSize: settings.pageSize.size))
                        .resizable().scaledToFit()
                        .clipShape(RoundedRectangle(cornerRadius: 4))
                        .padding(.leading, 18).padding([.top, .trailing, .bottom], 10)
                }
                Rectangle().fill(.black.opacity(0.12)).frame(width: 8)
                    .clipShape(UnevenRoundedRectangle(topLeadingRadius: 10, bottomLeadingRadius: 10))
            }
            .overlay(alignment: .topTrailing) {
                if notebook.isFavorite {
                    Image(systemName: "star.fill").foregroundStyle(.yellow).padding(8).shadow(radius: 2)
                }
            }
            Text(notebook.title).font(.headline).lineLimit(1)
            HStack(spacing: 6) {
                Image(systemName: notebook.mode.systemImage)
                Text(notebook.updatedAt.formatted(.relative(presentation: .named)))
            }
            .font(.caption).foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }
}

struct NewNotebookTile: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(style: StrokeStyle(lineWidth: 1.5, dash: [6]))
                .foregroundStyle(.secondary)
                .aspectRatio(0.77, contentMode: .fit)
                .overlay { Image(systemName: "plus").font(.largeTitle).foregroundStyle(.secondary) }
            Text("New notebook").font(.headline)
            Text(" ").font(.caption)
        }
    }
}

struct NewNotebookSheet: View {
    var onCreate: (Notebook) -> Void
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var settings: AppSettings
    @Query(sort: \HandwritingStyleRecord.createdAt) private var styles: [HandwritingStyleRecord]

    @State private var title = ""
    @State private var cover = NotebookCover.palette[0]
    @State private var template: PageTemplate = .ruled
    @State private var paper: PaperColor = .white
    @State private var mode: GhostMode = .lecture
    @State private var styleID: UUID?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Title (e.g. 18-100 Lecture Notes)", text: $title)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack {
                            ForEach(NotebookCover.palette, id: \.self) { hex in
                                Circle().fill(NotebookCover.color(hex)).frame(width: 32, height: 32)
                                    .overlay(Circle().strokeBorder(.primary, lineWidth: cover == hex ? 2.5 : 0).padding(-4))
                                    .onTapGesture { cover = hex }
                                    .accessibilityLabel("Cover color")
                                    .accessibilityAddTraits(cover == hex ? .isSelected : [])
                            }
                        }
                        .padding(.vertical, 6).padding(.horizontal, 4)
                    }
                }
                Section("Paper") {
                    Picker("Template", selection: $template) { ForEach(PageTemplate.allCases) { Text($0.title).tag($0) } }
                    Picker("Color", selection: $paper) { ForEach(PaperColor.allCases) { Text($0.title).tag($0) } }
                }
                Section {
                    Picker("Ghost mode", selection: $mode) {
                        ForEach(GhostMode.allCases) { Label($0.title, systemImage: $0.systemImage).tag($0) }
                    }
                    if !styles.isEmpty {
                        Picker("Handwriting", selection: $styleID) {
                            Text("Default").tag(UUID?.none)
                            ForEach(styles) { Text($0.name).tag(Optional($0.id)) }
                        }
                    }
                } footer: { Text(mode.subtitle) }
            }
            .navigationTitle("New notebook")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Create") { create() } }
            }
            .onAppear {
                template = settings.defaultTemplate
                paper = settings.defaultPaper
                mode = settings.defaultMode
                cover = NotebookCover.palette.randomElement() ?? cover
            }
        }
    }

    private func create() {
        let notebook = Notebook(title: title.nilIfEmpty ?? "Untitled", template: template, mode: mode, coverHex: cover)
        notebook.paper = paper
        notebook.styleID = styleID
        context.insert(notebook)
        notebook.appendPage(template: template)
        try? context.save()
        dismiss()
        onCreate(notebook)
    }
}
