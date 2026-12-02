import AVFoundation
import SwiftData
import SwiftUI

/// First launch: what Ghost Ink is, how you'll use it, an account, and the handwriting test (required, since
/// every suggestion is written in the user's own hand).
struct OnboardingView: View {
    enum Step: Int, CaseIterable { case welcome, purpose, account, handwriting, pencil }

    @Environment(\.modelContext) private var context
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var auth: AuthService
    @Query private var styles: [HandwritingStyleRecord]

    @State private var step: Step = .welcome
    @State private var purpose: GhostMode = .lecture
    @State private var showTest = false
    @State private var localName = ""
    @State private var noPencil = false
    @State private var micStatus: String?

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                ForEach(Step.allCases, id: \.self) { s in
                    Capsule().fill(s.rawValue <= step.rawValue ? Color.accentColor : Color.secondary.opacity(0.25))
                        .frame(height: 4)
                }
            }
            .padding(.horizontal, 40).padding(.top, 20)

            ScrollView {
                Group {
                    switch step {
                    case .welcome: welcome
                    case .purpose: purposeStep
                    case .account: accountStep
                    case .handwriting: handwritingStep
                    case .pencil: pencilStep
                    }
                }
                .padding(40)
                .frame(maxWidth: 720)
                .frame(maxWidth: .infinity)
                .transition(.asymmetric(insertion: .move(edge: .trailing).combined(with: .opacity), removal: .opacity))
            }
        }
        .background(Color("PaperCream").ignoresSafeArea())
        .animation(.snappy, value: step)
        .sheet(isPresented: $showTest) {
            HandwritingTestView(name: "Everyday") { style, name in
                let record = HandwritingStyleRecord(name: name)
                record.isDefault = true
                context.insert(record)
                try? StyleStore.shared.save(style, to: record)
                try? context.save()
            }
        }
        .onChange(of: auth.isSignedIn) { _, signedIn in
            if signedIn && step == .account { next() }
        }
    }

    private func next() {
        if let following = Step(rawValue: step.rawValue + 1) { step = following } else { finish() }
    }

    // MARK: Steps

    private var welcome: some View {
        VStack(alignment: .leading, spacing: 28) {
            Image(systemName: "pencil.and.scribble").font(.system(size: 54)).foregroundStyle(Color.accentColor)
            Text("Ghost Ink").font(.system(size: 52, weight: .bold, design: .serif))
            Text("Handwritten notes that finish themselves, in your own handwriting.")
                .font(.title2).foregroundStyle(.secondary)
            DemoLine()
            VStack(alignment: .leading, spacing: 16) {
                feature("wand.and.stars", "A faint “ghost” of your next word appears as you write. Double-tap or squeeze your Pencil to keep it.")
                feature("graduationcap", "Learns your slides and the live lecture, so it knows “Kirchhoff's” in circuits and “mitochondria” in bio.")
                feature("laptopcomputer.and.arrow.down", "Type on your computer and it's written into your notes in your handwriting.")
                feature("lock.shield", "Recognition and suggestions run on your iPad. Your handwriting is encrypted and never writes your signature.")
            }
            primaryButton("Get started") { next() }
        }
    }

    private var purposeStep: some View {
        VStack(alignment: .leading, spacing: 22) {
            Text("How will you use Ghost Ink?").font(.largeTitle.bold())
            Text("This sets your default mode. You can change it per notebook anytime.").foregroundStyle(.secondary)
            ForEach([GhostMode.lecture, .assist, .study], id: \.self) { mode in
                Button { purpose = mode } label: {
                    HStack(alignment: .top, spacing: 16) {
                        Image(systemName: mode.systemImage).font(.title2).frame(width: 36)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(purposeTitle(mode)).font(.headline)
                            Text(mode.subtitle).font(.subheadline).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Image(systemName: purpose == mode ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(purpose == mode ? Color.accentColor : .secondary)
                    }
                    .padding(18)
                    .background(RoundedRectangle(cornerRadius: 16).fill(Color(uiColor: .systemBackground)))
                    .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(purpose == mode ? Color.accentColor : .clear, lineWidth: 2))
                }
                .buttonStyle(.plain)
            }
            primaryButton("Continue") {
                settings.defaultMode = purpose
                if purpose == .assist {
                    settings.eagerness = .eager
                    settings.maxSuggestionWords = 3
                    settings.pauseDelay = 0.6
                }
                next()
            }
        }
    }

    private func purposeTitle(_ mode: GhostMode) -> String {
        switch mode {
        case .lecture: "Taking lecture notes faster"
        case .assist: "Making handwriting easier (dysgraphia, tremor, arthritis, recovery)"
        case .study: "Studying and memorising"
        case .off: "Just writing"
        }
    }

    private var accountStep: some View {
        VStack(alignment: .leading, spacing: 22) {
            Text("Create your account").font(.largeTitle.bold())
            Text("Your account links your computer to your notes and unlocks Claude-powered study tools. Your notebooks still live on your iPad and iCloud.")
                .foregroundStyle(.secondary)
            SignInForm(onDone: { next() }, compact: true)
            Divider()
            VStack(alignment: .leading, spacing: 10) {
                Text("Not now?").font(.headline)
                TextField("Your name (so Ghost Ink never writes it as a signature)", text: $localName)
                    .textFieldStyle(.roundedBorder)
                Button("Continue without an account") {
                    settings.skippedAccount = true
                    if let name = localName.nilIfEmpty { settings.localName = name }
                    next()
                }
            }
        }
    }

    private var handwritingStep: some View {
        VStack(alignment: .leading, spacing: 22) {
            Text("Teach it your handwriting").font(.largeTitle.bold())
            Text("Every suggestion is written in your own hand, so Ghost Ink needs a sample. It takes about five minutes. Later you can add more styles to your Font Book, like a neat one for flashcards and a fast one for lectures.")
                .foregroundStyle(.secondary)
            if let record = styles.first {
                Label("“\(record.name)” saved to your Font Book", systemImage: "checkmark.seal.fill")
                    .font(.headline).foregroundStyle(.green)
                HandwrittenText(text: "Ready when you are.", style: StyleStore.shared.style(for: record), xHeight: 18, maxWidth: 560)
                primaryButton("Continue") { next() }
            } else {
                Toggle("I don't have an Apple Pencil (draw with my finger)", isOn: $noPencil)
                    .onChange(of: noPencil) { _, value in settings.allowFingerDrawing = value }
                primaryButton("Take the handwriting test") { showTest = true }
            }
        }
    }

    private var pencilStep: some View {
        VStack(alignment: .leading, spacing: 22) {
            Text("Using the ghost").font(.largeTitle.bold())
            VStack(alignment: .leading, spacing: 18) {
                feature("hand.tap", "Pause, and a faint suggestion appears where your next word would go.")
                feature("applepencil.doubletap", "Double-tap or squeeze Apple Pencil to keep it. Tap one word of a suggestion to keep up to that word.")
                feature("scribble", "Just keep writing to ignore it. It disappears.")
                feature("sparkles", "Kept suggestions are marked as generated (optionally tinted) so they're never mistaken for your original ink.")
                feature("mic", "In Lecture mode, record the lecture and the ghost learns terms as the professor says them.")
            }
            HStack {
                Button("Allow microphone for lectures") {
                    Task {
                        let granted = await AVAudioApplication.requestRecordPermission()
                        micStatus = granted ? "Microphone allowed." : "You can allow it later in Settings."
                    }
                }
                .buttonStyle(.bordered)
                if let micStatus { Text(micStatus).font(.footnote).foregroundStyle(.secondary) }
            }
            primaryButton("Start writing") { finish() }
        }
    }

    private func finish() {
        let notebook = Notebook(title: "My first notebook", template: settings.defaultTemplate, mode: settings.defaultMode,
                                coverHex: NotebookCover.palette[0])
        notebook.paper = settings.defaultPaper
        context.insert(notebook)
        notebook.appendPage(template: settings.defaultTemplate)
        try? context.save()
        settings.hasCompletedOnboarding = true
    }

    // MARK: Pieces

    private func feature(_ icon: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: icon).font(.title3).foregroundStyle(Color.accentColor).frame(width: 30)
            Text(text).font(.body)
        }
    }

    private func primaryButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.headline).frame(maxWidth: .infinity).padding(.vertical, 6)
        }
        .buttonStyle(.borderedProminent).controlSize(.large)
        .padding(.top, 8)
    }
}

/// A line of handwriting with the ghost of the next words fading in and out.
struct DemoLine: View {
    @State private var showGhost = false
    private let style = HandwritingStyle()

    var body: some View {
        HStack(alignment: .lastTextBaseline, spacing: 10) {
            HandwrittenText(text: "Kirchhoff's current law:", style: style, xHeight: 16, maxWidth: 420, seed: 4, tint: .black)
            HandwrittenText(text: "sum of currents", style: style, xHeight: 16, maxWidth: 300, seed: 9,
                            tint: UIColor(named: "GhostTint") ?? .systemIndigo)
                .opacity(showGhost ? 0.55 : 0)
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 16).fill(Color(uiColor: .systemBackground)))
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_400_000_000)
                withAnimation(.easeInOut(duration: 0.4)) { showGhost.toggle() }
            }
        }
        .accessibilityLabel("Example: Kirchhoff's current law, with a suggested continuation")
    }
}
