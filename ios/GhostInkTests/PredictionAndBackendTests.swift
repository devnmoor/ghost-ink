import XCTest
@testable import GhostInk

final class VocabularyTests: XCTestCase {
    let slides = """
    Kirchhoff's current law states that the sum of currents into a node is zero.
    Kirchhoff's voltage law states that the sum of voltages around a loop is zero.
    Thevenin equivalent circuits. Kirchhoff's laws apply to every node.
    """

    func testCompletesCourseTerms() {
        let vocab = ContextVocabulary(sources: [(slides, .document)])
        let completions = vocab.completions(forPrefix: "Kirch", minimumExtraLetters: 2)
        XCTAssertEqual(completions.first?.word, "Kirchhoff's")
        XCTAssertTrue(vocab.completions(forPrefix: "x", minimumExtraLetters: 1).isEmpty)
    }

    func testPredictsNextWordsFromBigrams() {
        let vocab = ContextVocabulary(sources: [(slides, .document)])
        XCTAssertEqual(vocab.nextWords(after: "current").first?.word, "law")
        XCTAssertEqual(vocab.nextWords(after: "sum").first?.word, "of")
    }

    func testKeyTermsSkipStopWords() {
        let vocab = ContextVocabulary(sources: [(slides, .document)])
        let terms = vocab.keyTerms(limit: 5).map { $0.lowercased() }
        XCTAssertFalse(terms.contains("the"))
        XCTAssertTrue(terms.contains("kirchhoff's"))
    }

    func testWordSplitting() {
        XCTAssertEqual(ContextVocabulary.words(in: "It’s 5-volt, well-known!"), ["It's", "5-volt", "well-known"])
    }
}

@MainActor
final class PredictorTests: XCTestCase {
    func testOffersCourseTermForPartialWord() {
        let vocab = ContextVocabulary(sources: [("Kirchhoff's law. Kirchhoff's law. Kirchhoff's voltage law.", .document)])
        let predictor = GhostPredictor(vocabulary: vocab, documentVocabulary: vocab, lectureVocabulary: ContextVocabulary())
        let context = PredictionContext(line: "By Kirch", notes: "", lecture: "", mode: .lecture, maxWords: 2, minimumLettersSaved: 3)
        let best = predictor.fastSuggestions(for: context).first
        XCTAssertEqual(best?.kind, .completion)
        XCTAssertEqual(best?.text, "hoff's")
        XCTAssertEqual(best?.source, .slides)
    }

    func testStudyCueRevealsGradually() {
        let suggestion = GhostSuggestion(kind: .completion, text: "mitochondria", fullWord: "mitochondria", score: 1, source: .notes)
        XCTAssertEqual(GhostPredictor.cue(for: suggestion, revealed: 1), "m___________")
        XCTAssertEqual(GhostPredictor.cue(for: suggestion, revealed: 3), "mit_________")
    }
}

final class BackendParsingTests: XCTestCase {
    func testParsesPostgresTimestamps() {
        XCTAssertNotNil(ISO8601.parse("2026-12-02T16:48:17.134512+00:00"))
        XCTAssertNotNil(ISO8601.parse("2026-12-02T16:48:17Z"))
        XCTAssertNotNil(ISO8601.parse("2026-12-02 16:48:17.1+00"))
    }

    func testParsesRealtimeChunkRecord() {
        let chunk = CompanionChunk(record: [
            "id": 42, "session_id": "6F9619FF-8B86-D011-B42D-00C04FC964FF", "seq": 3,
            "text": "Hello there.", "kind": "line", "status": "queued",
        ])
        XCTAssertEqual(chunk?.seq, 3)
        XCTAssertEqual(chunk?.chunkKind, .line)
        XCTAssertEqual(chunk?.id, 42)
    }

    func testTokensAreURLSafeAndHashStable() {
        let token = CompanionManager.makeToken()
        XCTAssertGreaterThanOrEqual(token.count, 42)
        XCTAssertNil(token.rangeOfCharacter(from: CharacterSet(charactersIn: "+/=")))
        XCTAssertEqual(CompanionManager.hash("abc"), "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    }

    func testSessionParsing() {
        let json: [String: Any] = [
            "access_token": "a", "refresh_token": "r", "expires_in": 3600,
            "user": ["id": "6F9619FF-8B86-D011-B42D-00C04FC964FF", "email": "n@example.com",
                     "user_metadata": ["display_name": "Nora"]],
        ]
        let session = SupabaseSession(json: json)
        XCTAssertEqual(session?.user.displayName, "Nora")
        XCTAssertFalse(session?.needsRefresh ?? true)
    }
}
