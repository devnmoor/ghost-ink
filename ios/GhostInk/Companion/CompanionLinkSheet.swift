import CoreImage.CIFilterBuiltins
import SwiftUI

struct CompanionLinkSheet: View {
    @ObservedObject var model: EditorModel
    @EnvironmentObject private var auth: AuthService
    @EnvironmentObject private var settings: AppSettings
    @Environment(\.dismiss) private var dismiss
    @State private var copied = false
    @State private var showAccount = false

    private var companion: CompanionManager { model.companion }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 22) {
                    header
                    content
                }
                .padding(28)
                .frame(maxWidth: 640)
                .frame(maxWidth: .infinity)
            }
            .navigationTitle("Type from your computer")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .sheet(isPresented: $showAccount) { NavigationStack { AccountView() } }
        }
        .task {
            if auth.isSignedIn, auth.isConfigured, !companion.isActive, model.hasStyle {
                await companion.start(noteTitle: model.notebook.title)
            }
        }
    }

    private var header: some View {
        VStack(spacing: 8) {
            Image(systemName: "laptopcomputer.and.arrow.down")
                .font(.system(size: 40)).foregroundStyle(Color.accentColor)
            Text("Open this link on your computer and start typing. Each sentence is written into “\(model.notebook.title)” in your handwriting, in order. Keep typing; nothing waits.")
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var content: some View {
        if !auth.isConfigured {
            InfoCard(systemImage: "icloud.slash", title: "Not set up in this build",
                     message: "The computer link needs the Ghost Ink server. See docs/DEPLOYMENT.md to connect a Supabase project.")
        } else if !auth.isSignedIn {
            InfoCard(systemImage: "person.crop.circle.badge.exclamationmark", title: "Sign in to link a computer",
                     message: "The link is tied to your account so only you can write into your notes.")
            Button("Sign in or create an account") { showAccount = true }.buttonStyle(.borderedProminent)
        } else if !model.hasStyle {
            InfoCard(systemImage: "signature", title: "Set up your handwriting first",
                     message: "Take the handwriting test in the Font Book so Ghost Ink can write in your style.")
        } else {
            switch companion.state {
            case .idle, .creating:
                ProgressView("Creating a private link…").padding(40)
            case .failed(let message):
                InfoCard(systemImage: "exclamationmark.triangle", title: "Couldn't create a link", message: message)
                Button("Try again") { Task { await companion.start(noteTitle: model.notebook.title) } }
                    .buttonStyle(.borderedProminent)
            case .ready(let url):
                ready(url)
            }
        }
    }

    @ViewBuilder private func ready(_ url: URL) -> some View {
        HStack(alignment: .top, spacing: 24) {
            if let qr = Self.qrCode(url.absoluteString) {
                Image(uiImage: qr).interpolation(.none).resizable().scaledToFit()
                    .frame(width: 170, height: 170)
                    .padding(10)
                    .background(.white, in: RoundedRectangle(cornerRadius: 14))
                    .accessibilityLabel("QR code for the link")
            }
            VStack(alignment: .leading, spacing: 12) {
                Text(url.absoluteString)
                    .font(.system(.footnote, design: .monospaced))
                    .lineLimit(3).truncationMode(.middle)
                    .textSelection(.enabled)
                HStack {
                    Button {
                        UIPasteboard.general.url = url
                        copied = true
                    } label: { Label(copied ? "Copied" : "Copy link", systemImage: copied ? "checkmark" : "doc.on.doc") }
                    .buttonStyle(.bordered)
                    ShareLink(item: url, subject: Text("Ghost Ink link"), message: Text("Type into my notes")) {
                        Label("AirDrop / Share", systemImage: "square.and.arrow.up")
                    }
                    .buttonStyle(.borderedProminent)
                }
                if let session = companion.session {
                    Text("Expires \(session.expiresAt.formatted(date: .omitted, time: .shortened)). Anyone with the link can type into this note until then, so only send it to yourself.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }

        GroupBox {
            VStack(alignment: .leading, spacing: 10) {
                LabeledContent("Computer") {
                    Label(companion.session?.computerOnline == true ? "Connected" : "Waiting…",
                          systemImage: companion.session?.computerOnline == true ? "checkmark.circle.fill" : "clock")
                        .foregroundStyle(companion.session?.computerOnline == true ? .green : .secondary)
                }
                LabeledContent("Live connection") {
                    Text(companion.realtimeConnected ? "Realtime" : "Polling").foregroundStyle(.secondary)
                }
                LabeledContent("Writing now") {
                    Text(companion.writingText.map { "“\($0.prefix(40))”" } ?? "Nothing").foregroundStyle(.secondary)
                }
                LabeledContent("Queued") { Text("\(companion.queuedCount)") }
                LabeledContent("Written") { Text("\(companion.writtenCount)") }
                if let notice = companion.lastNotice {
                    Label(notice, systemImage: "info.circle").font(.footnote).foregroundStyle(.orange)
                }
                Toggle("Pause writing", isOn: Binding(get: { companion.isPaused }, set: { companion.isPaused = $0 }))
                Toggle("Animate handwriting", isOn: $settings.companionAnimates)
                if settings.companionAnimates {
                    HStack {
                        Text("Speed")
                        Slider(value: $settings.companionWritingSpeed, in: 1...6, step: 0.5)
                        Text("\(settings.companionWritingSpeed, specifier: "%.1f")×").monospacedDigit()
                    }
                }
            }
        } label: { Label("Status", systemImage: "dot.radiowaves.left.and.right") }

        Button(role: .destructive) {
            Task { await companion.stop() }
        } label: { Label("Turn off link", systemImage: "link.badge.plus").labelStyle(.titleOnly) }
    }

    static func qrCode(_ string: String) -> UIImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(string.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 8, y: 8)),
              let cg = CIContext().createCGImage(output, from: output.extent) else { return nil }
        return UIImage(cgImage: cg)
    }
}

struct InfoCard: View {
    var systemImage: String
    var title: String
    var message: String

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: systemImage).font(.title2).foregroundStyle(Color.accentColor).frame(width: 32)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.headline)
                Text(message).font(.subheadline).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding(16)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 16))
    }
}
