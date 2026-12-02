import Foundation
import SwiftUI

enum GhostEagerness: String, CaseIterable, Codable, Identifiable, Sendable {
    case conservative, balanced, eager

    var id: String { rawValue }
    var title: String { rawValue.capitalized }

    var detail: String {
        switch self {
        case .conservative: "Only shows a ghost when it's very likely right."
        case .balanced: "A good mix of help and quiet."
        case .eager: "Suggests more often, even when less certain."
        }
    }

    /// Minimum ranking score (0–1) a suggestion needs before it is shown.
    var threshold: Double {
        switch self {
        case .conservative: 0.72
        case .balanced: 0.55
        case .eager: 0.38
        }
    }
}

/// User preferences, persisted in `UserDefaults`.
@MainActor
final class AppSettings: ObservableObject {
    static let shared = AppSettings()
    private let defaults: UserDefaults

    // Onboarding
    @Published var hasCompletedOnboarding: Bool { didSet { set(hasCompletedOnboarding, "hasCompletedOnboarding") } }
    @Published var skippedAccount: Bool { didSet { set(skippedAccount, "skippedAccount") } }
    /// The name given during onboarding. Ghost Ink never writes it on its own (signature protection).
    @Published var localName: String { didSet { set(localName, "localName") } }

    // Ghost
    @Published var ghostEnabled: Bool { didSet { set(ghostEnabled, "ghostEnabled") } }
    @Published var eagerness: GhostEagerness { didSet { set(eagerness.rawValue, "eagerness") } }
    @Published var pauseDelay: Double { didSet { set(pauseDelay, "pauseDelay") } }
    @Published var maxSuggestionWords: Int { didSet { set(maxSuggestionWords, "maxSuggestionWords") } }
    @Published var minimumLettersSaved: Int { didSet { set(minimumLettersSaved, "minimumLettersSaved") } }
    @Published var acceptWithDoubleTap: Bool { didSet { set(acceptWithDoubleTap, "acceptWithDoubleTap") } }
    @Published var acceptWithSqueeze: Bool { didSet { set(acceptWithSqueeze, "acceptWithSqueeze") } }
    @Published var tapWordToAcceptPart: Bool { didSet { set(tapWordToAcceptPart, "tapWordToAcceptPart") } }
    @Published var showSourceLabel: Bool { didSet { set(showSourceLabel, "showSourceLabel") } }
    @Published var defaultMode: GhostMode { didSet { set(defaultMode.rawValue, "defaultMode") } }

    // Assist mode
    @Published var assistLargeAcceptButton: Bool { didSet { set(assistLargeAcceptButton, "assistLargeAcceptButton") } }
    @Published var assistLongerDisplay: Bool { didSet { set(assistLongerDisplay, "assistLongerDisplay") } }

    // Generated ink
    @Published var tintGeneratedInk: Bool { didSet { set(tintGeneratedInk, "tintGeneratedInk") } }
    @Published var matchPenWidth: Bool { didSet { set(matchPenWidth, "matchPenWidth") } }

    // AI & privacy
    @Published var allowCloudAI: Bool { didSet { set(allowCloudAI, "allowCloudAI") } }

    // Computer link
    @Published var companionLinkHours: Int { didSet { set(companionLinkHours, "companionLinkHours") } }
    @Published var companionWritingSpeed: Double { didSet { set(companionWritingSpeed, "companionWritingSpeed") } }
    @Published var companionAnimates: Bool { didSet { set(companionAnimates, "companionAnimates") } }

    // Canvas
    @Published var allowFingerDrawing: Bool { didSet { set(allowFingerDrawing, "allowFingerDrawing") } }
    @Published var defaultTemplate: PageTemplate { didSet { set(defaultTemplate.rawValue, "defaultTemplate") } }
    @Published var defaultPaper: PaperColor { didSet { set(defaultPaper.rawValue, "defaultPaper") } }
    @Published var pageSize: PageSize { didSet { set(pageSize.rawValue, "pageSize") } }

    // Lecture
    @Published var liveTranscription: Bool { didSet { set(liveTranscription, "liveTranscription") } }
    @Published var keepLectureAudio: Bool { didSet { set(keepLectureAudio, "keepLectureAudio") } }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        func bool(_ k: String, _ d: Bool) -> Bool { defaults.object(forKey: k) as? Bool ?? d }
        func double(_ k: String, _ d: Double) -> Double { defaults.object(forKey: k) as? Double ?? d }
        func int(_ k: String, _ d: Int) -> Int { defaults.object(forKey: k) as? Int ?? d }
        func string(_ k: String) -> String? { defaults.string(forKey: k) }

        hasCompletedOnboarding = bool("hasCompletedOnboarding", false)
        skippedAccount = bool("skippedAccount", false)
        localName = string("localName") ?? ""
        ghostEnabled = bool("ghostEnabled", true)
        eagerness = string("eagerness").flatMap(GhostEagerness.init(rawValue:)) ?? .balanced
        pauseDelay = double("pauseDelay", 0.35)
        maxSuggestionWords = int("maxSuggestionWords", 2)
        minimumLettersSaved = int("minimumLettersSaved", 3)
        acceptWithDoubleTap = bool("acceptWithDoubleTap", true)
        acceptWithSqueeze = bool("acceptWithSqueeze", true)
        tapWordToAcceptPart = bool("tapWordToAcceptPart", true)
        showSourceLabel = bool("showSourceLabel", true)
        defaultMode = string("defaultMode").flatMap(GhostMode.init(rawValue:)) ?? .lecture
        assistLargeAcceptButton = bool("assistLargeAcceptButton", true)
        assistLongerDisplay = bool("assistLongerDisplay", true)
        tintGeneratedInk = bool("tintGeneratedInk", true)
        matchPenWidth = bool("matchPenWidth", true)
        allowCloudAI = bool("allowCloudAI", true)
        companionLinkHours = int("companionLinkHours", 4)
        companionWritingSpeed = double("companionWritingSpeed", 2.5)
        companionAnimates = bool("companionAnimates", true)
        allowFingerDrawing = bool("allowFingerDrawing", false)
        defaultTemplate = string("defaultTemplate").flatMap(PageTemplate.init(rawValue:)) ?? .ruled
        defaultPaper = string("defaultPaper").flatMap(PaperColor.init(rawValue:)) ?? .white
        pageSize = string("pageSize").flatMap(PageSize.init(rawValue:)) ?? .letter
        liveTranscription = bool("liveTranscription", true)
        keepLectureAudio = bool("keepLectureAudio", true)
    }

    private func set(_ value: Any, _ key: String) { defaults.set(value, forKey: key) }

    func resetGhostSettings() {
        eagerness = .balanced
        pauseDelay = 0.35
        maxSuggestionWords = 2
        minimumLettersSaved = 3
        acceptWithDoubleTap = true
        acceptWithSqueeze = true
        tapWordToAcceptPart = true
        showSourceLabel = true
    }
}

/// On-device writing statistics (never uploaded). Mirrors the metrics in the original MVP plan:
/// words per minute, acceptance rate and how often ghosts are ignored.
@MainActor
final class UsageStats: ObservableObject {
    static let shared = UsageStats()

    struct Snapshot: Codable {
        var ghostsShown = 0
        var acceptedFull = 0
        var acceptedPartial = 0
        var ignored = 0
        var lettersSaved = 0
        var wordsWritten = 0
        var writingSeconds = 0.0
        var companionChunks = 0
    }

    @Published private(set) var snapshot: Snapshot
    private let key = "usageStats.v1"

    init() {
        if let data = UserDefaults.standard.data(forKey: key),
           let decoded = try? JSONDecoder().decode(Snapshot.self, from: data) {
            snapshot = decoded
        } else {
            snapshot = Snapshot()
        }
    }

    func record(_ change: (inout Snapshot) -> Void) {
        change(&snapshot)
        if let data = try? JSONEncoder().encode(snapshot) { UserDefaults.standard.set(data, forKey: key) }
    }

    func reset() { record { $0 = Snapshot() } }

    var acceptanceRate: Double {
        let shown = Double(snapshot.ghostsShown)
        return shown > 0 ? Double(snapshot.acceptedFull + snapshot.acceptedPartial) / shown : 0
    }

    var ignoreRate: Double {
        let shown = Double(snapshot.ghostsShown)
        return shown > 0 ? Double(snapshot.ignored) / shown : 0
    }

    var wordsPerMinute: Double {
        snapshot.writingSeconds > 30 ? Double(snapshot.wordsWritten) / (snapshot.writingSeconds / 60) : 0
    }
}
