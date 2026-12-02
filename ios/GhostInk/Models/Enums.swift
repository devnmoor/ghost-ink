import SwiftUI

/// How the ghost behaves in a notebook.
enum GhostMode: String, CaseIterable, Codable, Identifiable, Sendable {
    case lecture, assist, study, off

    var id: String { rawValue }

    var title: String {
        switch self {
        case .lecture: "Lecture"
        case .assist: "Assist"
        case .study: "Study"
        case .off: "Off"
        }
    }

    var subtitle: String {
        switch self {
        case .lecture: "Finishes long terms, names and notation from your slides and the lecture."
        case .assist: "Fewer strokes per word: bigger targets, longer suggestions, more time to accept."
        case .study: "Gives cues instead of answers, so you still do the recalling."
        case .off: "No suggestions. Just you and the page."
        }
    }

    var systemImage: String {
        switch self {
        case .lecture: "graduationcap"
        case .assist: "hand.raised"
        case .study: "brain.head.profile"
        case .off: "moon.zzz"
        }
    }
}

enum PageTemplate: String, CaseIterable, Codable, Identifiable, Sendable {
    case blank, ruled, narrowRuled, grid, dots, cornell

    var id: String { rawValue }

    var title: String {
        switch self {
        case .blank: "Blank"
        case .ruled: "College ruled"
        case .narrowRuled: "Narrow ruled"
        case .grid: "Grid"
        case .dots: "Dot grid"
        case .cornell: "Cornell notes"
        }
    }

    /// Spacing between guide lines, in points. Also used to size ghost writing on lined paper.
    var lineSpacing: Double? {
        switch self {
        case .ruled, .cornell: 30
        case .narrowRuled: 24
        case .grid, .dots: 24
        case .blank: nil
        }
    }
}

enum PaperColor: String, CaseIterable, Codable, Identifiable, Sendable {
    case white, cream, dark

    var id: String { rawValue }
    var title: String { rawValue.capitalized }

    var fill: UIColor {
        switch self {
        case .white: UIColor(white: 1, alpha: 1)
        case .cream: UIColor(red: 0.992, green: 0.976, blue: 0.937, alpha: 1)
        case .dark: UIColor(red: 0.11, green: 0.114, blue: 0.137, alpha: 1)
        }
    }

    var lines: UIColor {
        switch self {
        case .white, .cream: UIColor(red: 0.62, green: 0.71, blue: 0.86, alpha: 0.55)
        case .dark: UIColor(white: 1, alpha: 0.14)
        }
    }

    var margin: UIColor {
        switch self {
        case .white, .cream: UIColor(red: 0.91, green: 0.45, blue: 0.47, alpha: 0.45)
        case .dark: UIColor(red: 0.91, green: 0.45, blue: 0.47, alpha: 0.3)
        }
    }

    var isDark: Bool { self == .dark }
}

enum PageSize: String, CaseIterable, Codable, Identifiable, Sendable {
    case letter, a4

    var id: String { rawValue }
    var title: String { self == .letter ? "US Letter" : "A4" }

    /// Page size in points (1/72 inch).
    var size: CGSize {
        switch self {
        case .letter: CGSize(width: 612 * 1.25, height: 792 * 1.25)
        case .a4: CGSize(width: 595 * 1.25, height: 842 * 1.25)
        }
    }
}

enum NotebookCover {
    static let palette: [String] = ["3D4CAA", "2F7D6D", "B5523B", "7A4AA8", "C28A1E", "3B3B44", "2E6FB5", "A8436A"]

    static func color(_ hex: String) -> Color { Color(uiColor: UIColor(hex: hex)) }
}

extension UIColor {
    convenience init(hex: String) {
        var value: UInt64 = 0
        Scanner(string: hex.trimmingCharacters(in: CharacterSet(charactersIn: "#"))).scanHexInt64(&value)
        self.init(red: CGFloat((value >> 16) & 0xFF) / 255,
                  green: CGFloat((value >> 8) & 0xFF) / 255,
                  blue: CGFloat(value & 0xFF) / 255,
                  alpha: 1)
    }
}
