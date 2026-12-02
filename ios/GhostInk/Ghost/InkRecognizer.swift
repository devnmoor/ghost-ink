import UIKit
import Vision

/// Reads handwriting with Vision, entirely on the iPad.
enum InkRecognizer {
    struct Line: Sendable {
        var text: String
        var box: CGRect // normalised, origin bottom-left (Vision coordinates)
        var confidence: Float
    }

    /// Recognises one line of writing. Course terms are passed as custom words so they read correctly.
    static func recognizeLine(_ image: UIImage, customWords: [String]) async -> String? {
        let lines = await recognize(image, customWords: customWords, fast: false)
        guard !lines.isEmpty else { return nil }
        // Vision sometimes splits one line into several observations; join them left to right.
        return lines.sorted { $0.box.minX < $1.box.minX }.map(\.text).joined(separator: " ")
    }

    /// Recognises a whole page, returning lines top to bottom.
    static func recognizePage(_ image: UIImage, customWords: [String]) async -> String {
        let lines = await recognize(image, customWords: customWords, fast: false)
        let sorted = lines.sorted {
            abs($0.box.midY - $1.box.midY) < 0.01 ? $0.box.minX < $1.box.minX : $0.box.midY > $1.box.midY
        }
        return sorted.map(\.text).joined(separator: "\n")
    }

    static func recognize(_ image: UIImage, customWords: [String], fast: Bool) async -> [Line] {
        guard let cgImage = image.cgImage else { return [] }
        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let request = VNRecognizeTextRequest()
                request.recognitionLevel = fast ? .fast : .accurate
                request.usesLanguageCorrection = true
                request.recognitionLanguages = ["en-US"]
                request.customWords = Array(customWords.prefix(200))
                request.minimumTextHeight = 0
                let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
                do {
                    try handler.perform([request])
                    let lines: [Line] = (request.results ?? []).compactMap { observation in
                        guard let top = observation.topCandidates(1).first else { return nil }
                        return Line(text: top.string, box: observation.boundingBox, confidence: top.confidence)
                    }
                    continuation.resume(returning: lines)
                } catch {
                    continuation.resume(returning: [])
                }
            }
        }
    }
}
