import Foundation
import SwiftData

// All models follow CloudKit's rules (every property has a default, relationships are optional,
// no unique constraints) so notebooks can sync through the user's private iCloud database.

@Model
final class Notebook {
    var id: UUID = UUID()
    var title: String = "Untitled"
    var createdAt: Date = Date()
    var updatedAt: Date = Date()
    var coverHex: String = "3D4CAA"
    var isFavorite: Bool = false
    var templateRaw: String = PageTemplate.ruled.rawValue
    var paperRaw: String = PaperColor.white.rawValue
    var modeRaw: String = GhostMode.lecture.rawValue
    /// Handwriting style used for suggestions in this notebook. `nil` means the default style.
    var styleID: UUID?
    /// An imported PDF (lecture slides, readings). Its pages can be annotated and its text feeds suggestions.
    @Attribute(.externalStorage) var documentData: Data?
    var documentName: String?
    /// Text extracted from imported material. Used as context for suggestions.
    var contextText: String = ""
    var lastOpenedPageIndex: Int = 0

    @Relationship(deleteRule: .cascade, inverse: \Page.notebook)
    var pages: [Page]? = []
    @Relationship(deleteRule: .cascade, inverse: \LectureRecording.notebook)
    var recordings: [LectureRecording]? = []
    @Relationship(deleteRule: .cascade, inverse: \Flashcard.notebook)
    var flashcards: [Flashcard]? = []

    init(title: String, template: PageTemplate = .ruled, mode: GhostMode = .lecture, coverHex: String = "3D4CAA") {
        self.title = title
        self.templateRaw = template.rawValue
        self.modeRaw = mode.rawValue
        self.coverHex = coverHex
    }

    var orderedPages: [Page] { (pages ?? []).sorted { $0.index < $1.index } }

    var template: PageTemplate {
        get { PageTemplate(rawValue: templateRaw) ?? .ruled }
        set { templateRaw = newValue.rawValue }
    }

    var paper: PaperColor {
        get { PaperColor(rawValue: paperRaw) ?? .white }
        set { paperRaw = newValue.rawValue }
    }

    var mode: GhostMode {
        get { GhostMode(rawValue: modeRaw) ?? .lecture }
        set { modeRaw = newValue.rawValue }
    }

    var recognizedText: String {
        orderedPages.map(\.recognizedText).filter { !$0.isEmpty }.joined(separator: "\n\n")
    }

    var generatedStrokeCount: Int { orderedPages.reduce(0) { $0 + $1.generatedStrokeCount } }

    @discardableResult
    func appendPage(template: PageTemplate? = nil, documentPageIndex: Int? = nil) -> Page {
        let page = Page(index: (orderedPages.last?.index ?? -1) + 1,
                        template: template ?? self.template,
                        documentPageIndex: documentPageIndex)
        page.notebook = self
        if pages == nil { pages = [] }
        pages?.append(page)
        updatedAt = Date()
        return page
    }

    @discardableResult
    func insertPage(after page: Page) -> Page {
        for p in orderedPages where p.index > page.index { p.index += 1 }
        let new = Page(index: page.index + 1, template: page.template)
        new.notebook = self
        pages?.append(new)
        updatedAt = Date()
        return new
    }

    func renumberPages() {
        for (i, p) in orderedPages.enumerated() { p.index = i }
    }
}

@Model
final class Page {
    var id: UUID = UUID()
    var index: Int = 0
    var templateRaw: String = PageTemplate.ruled.rawValue
    /// When set, this page sits on top of that page of the notebook's imported PDF.
    var documentPageIndex: Int?
    @Attribute(.externalStorage) var drawingData: Data = Data()
    /// Handwriting recognised on this page, for search, study tools and suggestion context.
    var recognizedText: String = ""
    /// How many strokes on this page Ghost Ink generated (accepted suggestions, typed-from-computer text).
    var generatedStrokeCount: Int = 0
    var updatedAt: Date = Date()
    var notebook: Notebook?

    init(index: Int, template: PageTemplate, documentPageIndex: Int? = nil) {
        self.index = index
        self.templateRaw = template.rawValue
        self.documentPageIndex = documentPageIndex
    }

    var template: PageTemplate {
        get { PageTemplate(rawValue: templateRaw) ?? .ruled }
        set { templateRaw = newValue.rawValue }
    }
}

/// A handwriting style in the user's Font Book. The style itself (every captured glyph) is sealed with a key
/// held in the user's iCloud Keychain, so it is encrypted at rest and in iCloud.
@Model
final class HandwritingStyleRecord {
    var id: UUID = UUID()
    var name: String = "My handwriting"
    var createdAt: Date = Date()
    var updatedAt: Date = Date()
    var isDefault: Bool = false
    var sampleCount: Int = 0
    var coverage: Double = 0
    @Attribute(.externalStorage, .allowsCloudEncryption) var sealedPayload: Data = Data()

    init(name: String) {
        self.name = name
    }
}

@Model
final class Flashcard {
    var id: UUID = UUID()
    var front: String = ""
    var back: String = ""
    /// Leitner box: 0 = new or forgotten, higher boxes are reviewed less often.
    var box: Int = 0
    var dueAt: Date = Date()
    var createdAt: Date = Date()
    var reviewCount: Int = 0
    var notebook: Notebook?

    init(front: String, back: String) {
        self.front = front
        self.back = back
    }
}

@Model
final class LectureRecording {
    var id: UUID = UUID()
    var startedAt: Date = Date()
    var duration: Double = 0
    @Attribute(.externalStorage) var audioData: Data?
    var transcript: String = ""
    var notebook: Notebook?

    init(startedAt: Date) {
        self.startedAt = startedAt
    }

    var endedAt: Date { startedAt.addingTimeInterval(duration) }
}

enum ModelSchema {
    static let models: [any PersistentModel.Type] = [
        Notebook.self, Page.self, HandwritingStyleRecord.self, Flashcard.self, LectureRecording.self,
    ]
}
