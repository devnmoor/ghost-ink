import SwiftData
import SwiftUI

/// Study tools built on the user's own notes: flashcards (shown in their handwriting) and "ask your notes".
struct StudySheet: View {
    @ObservedObject var model: EditorModel
    @Environment(\.dismiss) private var dismiss
    @State private var tab = 0

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker("Tool", selection: $tab) {
                    Text("Flashcards").tag(0)
                    Text("Ask your notes").tag(1)
                }
                .pickerStyle(.segmented)
                .padding()
                if tab == 0 { FlashcardsView(model: model) } else { AskNotesView(model: model) }
            }
            .navigationTitle("Study")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }
}

@MainActor
enum StudyAI {
    enum Engine { case onDevice, cloud }

    static var engine: Engine? {
        if OnDeviceModel.shared.isAvailable { return .onDevice }
        if CloudAI().isUsable { return .cloud }
        return nil
    }

    static var unavailableReason: String {
        if !AppSettings.shared.allowCloudAI { return "Turn on Apple Intelligence, or allow cloud AI in Settings." }
        if !AuthService.shared.isSignedIn { return "Turn on Apple Intelligence, or sign in to use Claude." }
        return OnDeviceModel.shared.availabilityDescription
    }

    static func flashcards(from notes: String) async throws -> [(front: String, back: String)] {
        switch engine {
        case .onDevice: return try await OnDeviceModel.shared.flashcards(from: notes).map { ($0.front, $0.back) }
        case .cloud: return try await CloudAI().flashcards(notes: notes)
        case nil: throw BackendError.http(status: 0, message: unavailableReason)
        }
    }

    static func answer(_ question: String, notes: String) async throws -> String {
        switch engine {
        case .onDevice: return try await OnDeviceModel.shared.answer(question: question, notes: notes)
        case .cloud: return try await CloudAI().ask(question: question, notes: notes)
        case nil: throw BackendError.http(status: 0, message: unavailableReason)
        }
    }
}

struct FlashcardsView: View {
    @ObservedObject var model: EditorModel
    @Environment(\.modelContext) private var context
    @Query(sort: \HandwritingStyleRecord.createdAt) private var styles: [HandwritingStyleRecord]
    @State private var working = false
    @State private var error: String?
    @State private var reviewing: [Flashcard] = []
    @State private var index = 0
    @State private var flipped = false

    private var cards: [Flashcard] { (model.notebook.flashcards ?? []).sorted { $0.createdAt < $1.createdAt } }
    private var due: [Flashcard] { cards.filter { $0.dueAt <= Date() } }
    private var style: HandwritingStyle? {
        StyleStore.shared.record(for: model.notebook, in: context).flatMap { StyleStore.shared.style(for: $0) }
    }

    var body: some View {
        Group {
            if !reviewing.isEmpty, index < reviewing.count {
                review(reviewing[index])
            } else {
                overview
            }
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private var overview: some View {
        VStack(spacing: 18) {
            HStack(spacing: 28) {
                stat("\(cards.count)", "cards")
                stat("\(due.count)", "due now")
            }
            if let error { Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.orange).font(.callout) }
            HStack {
                Button {
                    Task { await generate() }
                } label: {
                    Label(working ? "Making cards…" : "Make cards from this notebook", systemImage: "sparkles")
                }
                .buttonStyle(.borderedProminent)
                .disabled(working || model.notebook.recognizedText.isEmpty)
                Button {
                    reviewing = due.isEmpty ? cards.shuffled() : due
                    index = 0; flipped = false
                } label: { Label(due.isEmpty ? "Review all" : "Review \(due.count) due", systemImage: "play.fill") }
                .buttonStyle(.bordered)
                .disabled(cards.isEmpty)
            }
            if model.notebook.recognizedText.isEmpty {
                Text("Write some notes first. Cards are made only from what's on your pages.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            List {
                ForEach(cards) { card in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(card.front).font(.headline)
                        Text(card.back).font(.subheadline).foregroundStyle(.secondary)
                    }
                }
                .onDelete { offsets in
                    for i in offsets { context.delete(cards[i]) }
                    try? context.save()
                }
            }
            .listStyle(.plain)
        }
    }

    private func review(_ card: Flashcard) -> some View {
        VStack(spacing: 24) {
            Text("Card \(index + 1) of \(reviewing.count)").font(.caption).foregroundStyle(.secondary)
            ZStack {
                RoundedRectangle(cornerRadius: 22).fill(Color(uiColor: .systemBackground))
                    .shadow(color: .black.opacity(0.08), radius: 12, y: 4)
                VStack(spacing: 16) {
                    HandwrittenText(text: card.front, style: style, xHeight: 16, maxWidth: 520, seed: card.front.stableHash)
                    if flipped {
                        Divider()
                        HandwrittenText(text: card.back, style: style, xHeight: 12, maxWidth: 520, seed: card.back.stableHash)
                    }
                }
                .padding(28)
            }
            .frame(maxWidth: 600, minHeight: 260)
            .onTapGesture { withAnimation(.snappy) { flipped.toggle() } }
            .accessibilityAddTraits(.isButton)
            .accessibilityHint("Shows the answer")

            if flipped {
                HStack(spacing: 14) {
                    grade("Again", .red) { $0.box = 0; $0.dueAt = Date().addingTimeInterval(600) }
                    grade("Good", .blue) { card in
                        card.box = min(card.box + 1, 5)
                        card.dueAt = Date().addingTimeInterval(Self.interval(card.box))
                    }
                    grade("Easy", .green) { card in
                        card.box = min(card.box + 2, 5)
                        card.dueAt = Date().addingTimeInterval(Self.interval(card.box))
                    }
                }
            } else {
                Button("Show answer") { withAnimation(.snappy) { flipped = true } }.buttonStyle(.borderedProminent)
            }
            Button("End review") { reviewing = [] }.font(.footnote)
        }
    }

    private func grade(_ title: String, _ color: Color, update: @escaping (Flashcard) -> Void) -> some View {
        Button(title) {
            let card = reviewing[index]
            update(card)
            card.reviewCount += 1
            try? context.save()
            flipped = false
            index += 1
            if index >= reviewing.count { reviewing = [] }
        }
        .buttonStyle(.borderedProminent)
        .tint(color)
    }

    static func interval(_ box: Int) -> TimeInterval {
        let days: [Double] = [0.01, 1, 3, 7, 14, 30]
        return days[min(max(box, 0), days.count - 1)] * 86_400
    }

    private func stat(_ value: String, _ label: String) -> some View {
        VStack { Text(value).font(.largeTitle.bold()); Text(label).font(.caption).foregroundStyle(.secondary) }
    }

    private func generate() async {
        working = true
        error = nil
        defer { working = false }
        do {
            let drafts = try await StudyAI.flashcards(from: model.notebook.recognizedText)
            for draft in drafts where !draft.front.isEmpty {
                let card = Flashcard(front: draft.front, back: draft.back)
                card.notebook = model.notebook
                context.insert(card)
            }
            try context.save()
            if drafts.isEmpty { error = "Not enough in these notes to make cards yet." }
        } catch {
            self.error = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }
}

struct AskNotesView: View {
    @ObservedObject var model: EditorModel
    @State private var question = ""
    @State private var answer = ""
    @State private var working = false
    @State private var error: String?
    @State private var wrote = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Ask a question and get an answer drawn only from this notebook's notes, slides and lecture transcripts.")
                .font(.subheadline).foregroundStyle(.secondary)
            HStack {
                TextField("e.g. What does Kirchhoff's current law say?", text: $question, axis: .vertical)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { Task { await ask() } }
                Button { Task { await ask() } } label: { Image(systemName: "arrow.up.circle.fill").font(.title) }
                    .disabled(question.nilIfEmpty == nil || working)
            }
            if working { ProgressView() }
            if let error { Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.orange) }
            if !answer.isEmpty {
                Text(answer).textSelection(.enabled)
                    .padding().frame(maxWidth: .infinity, alignment: .leading)
                    .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 14))
                Button {
                    Task {
                        _ = await model.writeText(answer, kind: .line, animated: true)
                        wrote = true
                    }
                } label: { Label(wrote ? "Written on the page" : "Write it on the page in my handwriting", systemImage: "signature") }
                .buttonStyle(.bordered)
                .disabled(!model.hasStyle || wrote)
            }
            Spacer()
        }
        .padding()
    }

    private func ask() async {
        guard let q = question.nilIfEmpty else { return }
        working = true
        error = nil
        wrote = false
        defer { working = false }
        let notes = [model.notebook.recognizedText, model.notebook.contextText].joined(separator: "\n\n")
        do {
            answer = try await StudyAI.answer(q, notes: notes)
        } catch {
            self.error = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }
}
