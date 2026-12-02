import SwiftData
import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var auth: AuthService
    @ObservedObject private var stats = UsageStats.shared
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @Environment(\.openURL) private var openURL
    @Query(sort: \HandwritingStyleRecord.createdAt) private var styles: [HandwritingStyleRecord]

    @State private var sessions: [CompanionSessionInfo] = []
    @State private var confirmReset = false

    private var appVersion: String {
        let info = Bundle.main.infoDictionary
        return "\(info?["CFBundleShortVersionString"] as? String ?? "1.0") (\(info?["CFBundleVersion"] as? String ?? "1"))"
    }

    var body: some View {
        NavigationStack {
            Form {
                accountSection
                handwritingSection
                ghostSection
                modesSection
                aiSection
                companionSection
                canvasSection
                lectureSection
                statsSection
                aboutSection
            }
            .navigationTitle("Settings")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .task { await loadSessions() }
        }
    }

    // MARK: Sections

    private var accountSection: some View {
        Section {
            NavigationLink {
                AccountView()
            } label: {
                HStack(spacing: 14) {
                    Image(systemName: auth.isSignedIn ? "person.crop.circle.fill" : "person.crop.circle.badge.plus")
                        .font(.largeTitle).foregroundStyle(Color.accentColor)
                    VStack(alignment: .leading) {
                        Text(auth.isSignedIn ? auth.displayName : "Sign in or create an account").font(.headline)
                        Text(auth.isSignedIn ? (auth.user?.email ?? "Signed in with Apple") : "For the computer link and Claude study tools")
                            .font(.subheadline).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private var handwritingSection: some View {
        Section {
            NavigationLink { FontBookView() } label: {
                LabeledContent("Font Book", value: "\(styles.count) style\(styles.count == 1 ? "" : "s")")
            }
            Toggle("Tint generated ink", isOn: $settings.tintGeneratedInk)
            Toggle("Match my pen width", isOn: $settings.matchPenWidth)
            LabeledContent("Signature protection") { Text("Always on").foregroundStyle(.secondary) }
        } header: { Text("Handwriting") } footer: {
            Text("Generated strokes are always tagged in the file and listed in exported PDFs. Tinting also makes them visibly different. Ghost Ink never writes your name on its own.")
        }
    }

    private var ghostSection: some View {
        Section {
            Toggle("Show suggestions", isOn: $settings.ghostEnabled)
            Picker("How eager", selection: $settings.eagerness) {
                ForEach(GhostEagerness.allCases) { Text($0.title).tag($0) }
            }
            VStack(alignment: .leading) {
                HStack { Text("Pause before suggesting"); Spacer(); Text(String(format: "%.2fs", settings.pauseDelay)).monospacedDigit().foregroundStyle(.secondary) }
                Slider(value: $settings.pauseDelay, in: 0.2...1.5, step: 0.05)
            }
            Stepper("Suggest up to \(settings.maxSuggestionWords) word\(settings.maxSuggestionWords == 1 ? "" : "s")",
                    value: $settings.maxSuggestionWords, in: 1...4)
            Stepper("Only if it saves \(settings.minimumLettersSaved)+ letters", value: $settings.minimumLettersSaved, in: 1...6)
            Toggle("Accept with double-tap", isOn: $settings.acceptWithDoubleTap)
            Toggle("Accept with squeeze (Pencil Pro)", isOn: $settings.acceptWithSqueeze)
            Toggle("Tap a word to accept up to it", isOn: $settings.tapWordToAcceptPart)
            Toggle("Show where suggestions come from", isOn: $settings.showSourceLabel)
            Button("Reset suggestion settings") { settings.resetGhostSettings() }
        } header: { Text("Ghost") } footer: { Text(settings.eagerness.detail) }
    }

    private var modesSection: some View {
        Section {
            Picker("Default mode for new notebooks", selection: $settings.defaultMode) {
                ForEach(GhostMode.allCases) { Label($0.title, systemImage: $0.systemImage).tag($0) }
            }
            Toggle("Assist: large Accept button", isOn: $settings.assistLargeAcceptButton)
            Toggle("Assist: more time to accept", isOn: $settings.assistLongerDisplay)
        } header: { Text("Modes") } footer: {
            Text("Assist mode is designed as an accommodation for dysgraphia, tremor, arthritis and stroke recovery. Study mode gives cues instead of answers.")
        }
    }

    private var aiSection: some View {
        Section {
            LabeledContent("Apple Intelligence") {
                Text(OnDeviceModel.shared.isAvailable ? "On" : "Unavailable").foregroundStyle(.secondary)
            }
            Toggle("Allow cloud AI (Claude)", isOn: $settings.allowCloudAI)
        } header: { Text("AI & privacy") } footer: {
            Text("\(OnDeviceModel.shared.availabilityDescription) Handwriting recognition always runs on this iPad. With cloud AI off, nothing from your notes leaves your devices except text you type through the computer link.")
        }
    }

    private var companionSection: some View {
        Section {
            Picker("Links expire after", selection: $settings.companionLinkHours) {
                Text("1 hour").tag(1); Text("4 hours").tag(4); Text("12 hours").tag(12); Text("24 hours").tag(24)
            }
            Toggle("Animate handwriting", isOn: $settings.companionAnimates)
            if settings.companionAnimates {
                VStack(alignment: .leading) {
                    HStack { Text("Writing speed"); Spacer(); Text("\(settings.companionWritingSpeed, specifier: "%.1f")×").foregroundStyle(.secondary) }
                    Slider(value: $settings.companionWritingSpeed, in: 1...6, step: 0.5)
                }
            }
            if !sessions.isEmpty {
                ForEach(sessions) { session in
                    HStack {
                        VStack(alignment: .leading) {
                            Text(session.noteTitle)
                            Text("Expires \(session.expiresAt.formatted(date: .omitted, time: .shortened))").font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Revoke", role: .destructive) { Task { await revoke(session) } }
                    }
                }
            }
        } header: { Text("Type from your computer") } footer: {
            Text("Links are private, expire automatically and can be revoked here.")
        }
    }

    private var canvasSection: some View {
        Section("Paper & Pencil") {
            Toggle("Draw with finger", isOn: $settings.allowFingerDrawing)
            Picker("New page template", selection: $settings.defaultTemplate) {
                ForEach(PageTemplate.allCases) { Text($0.title).tag($0) }
            }
            Picker("Paper color", selection: $settings.defaultPaper) {
                ForEach(PaperColor.allCases) { Text($0.title).tag($0) }
            }
            Picker("Page size", selection: $settings.pageSize) {
                ForEach(PageSize.allCases) { Text($0.title).tag($0) }
            }
        }
    }

    private var lectureSection: some View {
        Section {
            Toggle("Live transcription", isOn: $settings.liveTranscription)
            Toggle("Keep lecture audio", isOn: $settings.keepLectureAudio)
        } header: { Text("Lectures") } footer: {
            Text("Transcription runs on the iPad when supported. Only record lectures where you're allowed to.")
        }
    }

    private var statsSection: some View {
        Section {
            LabeledContent("Suggestions shown", value: "\(stats.snapshot.ghostsShown)")
            LabeledContent("Accepted", value: "\(Int(stats.acceptanceRate * 100))%")
            LabeledContent("Ignored", value: "\(Int(stats.ignoreRate * 100))%")
            LabeledContent("Letters saved", value: "\(stats.snapshot.lettersSaved)")
            LabeledContent("Writing speed", value: stats.wordsPerMinute > 0 ? String(format: "%.0f words/min", stats.wordsPerMinute) : "—")
            LabeledContent("Text from computer", value: "\(stats.snapshot.companionChunks) chunks")
            Button("Reset statistics", role: .destructive) { confirmReset = true }
                .confirmationDialog("Reset your writing statistics?", isPresented: $confirmReset) {
                    Button("Reset", role: .destructive) { stats.reset() }
                }
        } header: { Text("Your writing") } footer: { Text("Stored only on this iPad.") }
    }

    private var aboutSection: some View {
        Section("About") {
            LabeledContent("Version", value: appVersion)
            Link("Privacy Policy", destination: AppConfig.current.privacyURL)
            Button("Contact support") {
                if let url = URL(string: "mailto:\(AppConfig.current.supportEmail)?subject=Ghost%20Ink%20\(appVersion.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? "")") {
                    openURL(url)
                }
            }
            NavigationLink("Acknowledgements") { AcknowledgementsView() }
            Button("Replay welcome tour") { settings.hasCompletedOnboarding = false; dismiss() }
        }
    }

    // MARK: Companion sessions

    private func loadSessions() async {
        guard auth.isSignedIn, let token = try? await auth.validAccessToken() else { return }
        sessions = (try? await auth.client.decode([CompanionSessionInfo].self, .get, "rest/v1/companion_sessions", query: [
            URLQueryItem(name: "select", value: "*"),
            URLQueryItem(name: "revoked_at", value: "is.null"),
            URLQueryItem(name: "expires_at", value: "gt.\(ISO8601.string(Date()))"),
            URLQueryItem(name: "order", value: "created_at.desc"),
        ], accessToken: token)) ?? []
    }

    private func revoke(_ session: CompanionSessionInfo) async {
        guard let token = try? await auth.validAccessToken() else { return }
        _ = try? await auth.client.send(.patch, "rest/v1/companion_sessions",
                                    query: [URLQueryItem(name: "id", value: "eq.\(session.id.uuidString.lowercased())")],
                                    body: ["revoked_at": ISO8601.string(Date())], accessToken: token)
        await loadSessions()
    }
}

struct AcknowledgementsView: View {
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("Hershey fonts").font(.headline)
                Text("Fallback single-stroke glyphs come from the Hershey Fonts, originally created by Dr. A. V. Hershey while working at the U. S. National Bureau of Standards. The format of the font data was originally created by James Hurt, Cognition, Inc.")
                Text("Apple frameworks").font(.headline)
                Text("PencilKit, Vision, Speech and Foundation Models power ink, recognition, transcription and on-device suggestions.")
                Text("Claude").font(.headline)
                Text("Optional cloud features use Claude by Anthropic through Ghost Ink's server. Turn them off in Settings › AI & privacy.")
            }
            .padding(24)
        }
        .navigationTitle("Acknowledgements")
    }
}
