import SwiftData
import SwiftUI

/// The user's handwriting "font book": every style they've captured, each with its own handwriting test.
struct FontBookView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Query(sort: \HandwritingStyleRecord.createdAt) private var records: [HandwritingStyleRecord]
    @ObservedObject private var store = StyleStore.shared

    @State private var showNewTest = false
    @State private var improving: HandwritingStyleRecord?
    @State private var renaming: HandwritingStyleRecord?
    @State private var renameText = ""
    @State private var deleting: HandwritingStyleRecord?
    @State private var error: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Text("Each style is one way you write: everyday notes, neat writing for flashcards, fast lecture scrawl. Pick a style per notebook, or use the default everywhere.")
                    .foregroundStyle(.secondary)
                if let error = error ?? store.lastError {
                    Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 320), spacing: 20)], spacing: 20) {
                    ForEach(records) { record in
                        NavigationLink {
                            StyleDetailView(record: record)
                        } label: {
                            StyleCard(record: record)
                        }
                        .buttonStyle(.plain)
                        .contextMenu { menu(record) }
                    }
                    Button { showNewTest = true } label: {
                        VStack(spacing: 10) {
                            Image(systemName: "plus").font(.largeTitle)
                            Text("New handwriting style").font(.headline)
                            Text("Takes about 5 minutes").font(.caption).foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, minHeight: 170)
                        .background(RoundedRectangle(cornerRadius: 18).strokeBorder(style: StrokeStyle(lineWidth: 1.5, dash: [6])))
                        .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(24)
        }
        .navigationTitle("Font Book")
        .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        .sheet(isPresented: $showNewTest) {
            HandwritingTestView(name: records.isEmpty ? "Everyday" : "Style \(records.count + 1)") { style, name in
                add(style, name: name)
            }
        }
        .sheet(item: $improving) { record in
            HandwritingTestView(name: record.name, existing: store.style(for: record)) { style, _ in
                save(style, to: record)
            }
        }
        .alert("Rename style", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Name", text: $renameText)
            Button("Cancel", role: .cancel) { renaming = nil }
            Button("Save") { renaming?.name = renameText.nilIfEmpty ?? renaming?.name ?? ""; try? context.save(); renaming = nil }
        }
        .confirmationDialog("Delete “\(deleting?.name ?? "")”?",
                            isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                            titleVisibility: .visible) {
            Button("Delete style", role: .destructive) { delete() }
        } message: { Text("Notebooks using it will switch to your default style.") }
    }

    @ViewBuilder private func menu(_ record: HandwritingStyleRecord) -> some View {
        Button("Make default", systemImage: "star") { makeDefault(record) }.disabled(record.isDefault)
        Button("Add another round", systemImage: "plus.circle") { improving = record }
        Button("Rename", systemImage: "pencil") { renameText = record.name; renaming = record }
        Divider()
        Button("Delete", systemImage: "trash", role: .destructive) { deleting = record }
    }

    private func add(_ style: HandwritingStyle, name: String) {
        let record = HandwritingStyleRecord(name: name)
        record.isDefault = records.isEmpty
        context.insert(record)
        save(style, to: record)
    }

    private func save(_ style: HandwritingStyle, to record: HandwritingStyleRecord) {
        do {
            try store.save(style, to: record)
            try context.save()
            error = nil
        } catch {
            self.error = "Couldn't save the style: \(error.localizedDescription)"
        }
    }

    private func makeDefault(_ record: HandwritingStyleRecord) {
        for r in records { r.isDefault = r.id == record.id }
        try? context.save()
    }

    private func delete() {
        guard let record = deleting else { return }
        let wasDefault = record.isDefault
        store.forget(record)
        context.delete(record)
        if wasDefault, let next = records.first(where: { $0.id != record.id }) { next.isDefault = true }
        try? context.save()
        deleting = nil
    }
}

struct StyleCard: View {
    let record: HandwritingStyleRecord
    @ObservedObject private var store = StyleStore.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(record.name).font(.title3.bold())
                if record.isDefault {
                    Text("Default").font(.caption.weight(.semibold))
                        .padding(.horizontal, 8).padding(.vertical, 3)
                        .background(Capsule().fill(Color.accentColor.opacity(0.15)))
                }
                Spacer()
                Image(systemName: "chevron.right").foregroundStyle(.tertiary)
            }
            HandwrittenText(text: "The quick brown fox jumps over the lazy dog", style: store.style(for: record),
                            xHeight: 11, maxWidth: 300, seed: record.id.uuidString.stableHash)
                .frame(maxWidth: .infinity, minHeight: 70, alignment: .leading)
            HStack(spacing: 14) {
                Label("\(Int(record.coverage * 100))%", systemImage: "character")
                Label("\(record.sampleCount) samples", systemImage: "square.stack.3d.up")
                Spacer()
                Text(record.updatedAt.formatted(date: .abbreviated, time: .omitted))
            }
            .font(.caption).foregroundStyle(.secondary)
        }
        .padding(18)
        .background(RoundedRectangle(cornerRadius: 18).fill(Color(uiColor: .secondarySystemGroupedBackground)))
        .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(.quaternary))
    }
}

/// A style's details: a playground to try any text, its measurements, and every captured glyph.
struct StyleDetailView: View {
    let record: HandwritingStyleRecord
    @Environment(\.modelContext) private var context
    @ObservedObject private var store = StyleStore.shared
    @State private var sample = "Ghost Ink writes in your own handwriting."
    @State private var seed: UInt64 = 1
    @State private var variation = 1.0
    @State private var size: CGFloat = 16

    private var style: HandwritingStyle? { store.style(for: record) }

    var body: some View {
        Form {
            Section("Try it") {
                TextField("Type anything", text: $sample, axis: .vertical)
                HandwrittenText(text: sample, style: style, xHeight: size, maxWidth: 640, seed: seed, variation: variation)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 8)
                HStack {
                    Text("Natural variation")
                    Slider(value: $variation, in: 0...1.6)
                }
                HStack {
                    Text("Size")
                    Slider(value: $size, in: 8...30)
                }
                Button("Write it differently", systemImage: "shuffle") { seed &+= 1 }
            }
            if let style {
                Section("Measurements") {
                    LabeledContent("Slant", value: String(format: "%.1f°", style.metrics.slantDegrees))
                    LabeledContent("Capitals vs. lowercase", value: String(format: "%.2f×", style.metrics.capHeight))
                    LabeledContent("Letter spacing", value: String(format: "%.2f", style.metrics.letterGap))
                    LabeledContent("Word spacing", value: String(format: "%.2f", style.metrics.wordGap))
                    LabeledContent("Characters covered", value: "\(Int(style.coverage * 100))%")
                }
                Section {
                    GlyphTable(style: style) { id in
                        var updated = style
                        updated.remove(sampleID: id)
                        updated.metrics = StyleAnalyzer.measure(style: updated, base: updated.metrics)
                        try? store.save(updated, to: record)
                        try? context.save()
                    }
                } header: { Text("Captured characters") } footer: {
                    Text("Long-press a sample to remove it if it doesn't look like your writing.")
                }
            }
        }
        .navigationTitle(record.name)
    }
}

struct GlyphTable: View {
    let style: HandwritingStyle
    var onDelete: (UUID) -> Void

    private var characters: [String] {
        HandwritingTestPlan.allCharacters.map(String.init).filter { style.glyphs[$0] != nil }
    }

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 120), spacing: 12)], spacing: 12) {
            ForEach(characters, id: \.self) { ch in
                VStack(spacing: 6) {
                    Text(ch).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    HStack(spacing: 4) {
                        ForEach(style.glyphs[ch] ?? []) { sample in
                            GlyphThumbnail(sample: sample)
                                .contextMenu {
                                    Button("Remove this sample", systemImage: "trash", role: .destructive) { onDelete(sample.id) }
                                }
                        }
                    }
                }
                .padding(8)
                .frame(maxWidth: .infinity)
                .background(RoundedRectangle(cornerRadius: 10).fill(Color(uiColor: .tertiarySystemFill)))
            }
        }
        .padding(.vertical, 6)
    }
}

struct GlyphThumbnail: View {
    let sample: GlyphSample

    var body: some View {
        Canvas { ctx, size in
            let b = sample.bounds
            guard !b.isNull else { return }
            let scale = min(size.width / max(b.width, 1.2), size.height / max(b.height, 1.2)) * 0.8
            for stroke in sample.strokes where stroke.points.count > 1 {
                var path = Path()
                for (i, p) in stroke.points.enumerated() {
                    let point = CGPoint(x: (CGFloat(p.x) - b.midX) * scale + size.width / 2,
                                        y: (CGFloat(p.y) - b.midY) * scale + size.height / 2)
                    if i == 0 { path.move(to: point) } else { path.addLine(to: point) }
                }
                let lineWidth = max(CGFloat(stroke.medianWidth) * scale, 1)
                ctx.stroke(path, with: .color(.primary), style: StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round))
            }
        }
        .frame(width: 30, height: 36)
    }
}
