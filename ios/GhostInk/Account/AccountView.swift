import AuthenticationServices
import SwiftUI

/// Sign in / sign up when signed out; profile and account management when signed in.
struct AccountView: View {
    @EnvironmentObject private var auth: AuthService
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        Group {
            if auth.isSignedIn { ProfileView() } else { SignInForm(onDone: { dismiss() }) }
        }
        .navigationTitle(auth.isSignedIn ? "Account" : "Sign in")
        .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
    }
}

struct SignInForm: View {
    enum Mode: String, CaseIterable, Identifiable { case signIn, signUp; var id: String { rawValue } }

    var onDone: () -> Void
    var compact = false

    @EnvironmentObject private var auth: AuthService
    @EnvironmentObject private var settings: AppSettings
    @Environment(\.colorScheme) private var colorScheme
    @State private var mode: Mode = .signUp
    @State private var name = ""
    @State private var email = ""
    @State private var password = ""
    @State private var working = false
    @State private var message: String?
    @State private var isError = false
    @FocusState private var focus: Field?

    enum Field { case name, email, password }

    var body: some View {
        VStack(spacing: 18) {
            if !auth.isConfigured {
                InfoCard(systemImage: "icloud.slash", title: "Accounts aren't set up in this build",
                         message: "Everything on this iPad still works. Accounts power the computer link and cloud AI. See docs/DEPLOYMENT.md.")
            }
            SignInWithAppleButton(mode == .signUp ? .signUp : .signIn) { request in
                auth.prepareAppleRequest(request)
            } onCompletion: { result in
                Task { await run { try await auth.completeAppleSignIn(result) } }
            }
            .signInWithAppleButtonStyle(colorScheme == .dark ? .white : .black)
            .frame(height: 50)
            .disabled(!auth.isConfigured || working)

            HStack { line; Text("or").font(.footnote).foregroundStyle(.secondary); line }

            Picker("", selection: $mode) {
                Text("Create account").tag(Mode.signUp)
                Text("Sign in").tag(Mode.signIn)
            }
            .pickerStyle(.segmented)

            VStack(spacing: 12) {
                if mode == .signUp {
                    TextField("Your name", text: $name)
                        .textContentType(.name).focused($focus, equals: .name)
                        .submitLabel(.next).onSubmit { focus = .email }
                }
                TextField("Email", text: $email)
                    .textContentType(.emailAddress).keyboardType(.emailAddress)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    .focused($focus, equals: .email)
                    .submitLabel(.next).onSubmit { focus = .password }
                SecureField(mode == .signUp ? "Password (8+ characters)" : "Password", text: $password)
                    .textContentType(mode == .signUp ? .newPassword : .password)
                    .focused($focus, equals: .password)
                    .submitLabel(.go).onSubmit { Task { await submit() } }
            }
            .textFieldStyle(.roundedBorder)

            if let message {
                Text(message).font(.footnote).foregroundStyle(isError ? .red : .green)
                    .multilineTextAlignment(.center)
            }

            Button {
                Task { await submit() }
            } label: {
                Group {
                    if working { ProgressView() } else { Text(mode == .signUp ? "Create account" : "Sign in") }
                }
                .frame(maxWidth: .infinity).padding(.vertical, 4)
            }
            .buttonStyle(.borderedProminent).controlSize(.large)
            .disabled(!canSubmit || working || !auth.isConfigured)

            if mode == .signIn {
                Button("Forgot password?") { Task { await resetPassword() } }
                    .font(.footnote)
                    .disabled(email.nilIfEmpty == nil || working)
            }
            if !compact {
                Text("By continuing you agree to the Terms and Privacy Policy. Your handwriting styles stay encrypted on your devices; the account is used for the computer link and optional cloud AI.")
                    .font(.caption2).foregroundStyle(.secondary).multilineTextAlignment(.center)
                Link("Privacy Policy", destination: AppConfig.current.privacyURL).font(.caption)
            }
        }
        .padding(compact ? 0 : 28)
        .frame(maxWidth: 460)
        .frame(maxWidth: .infinity)
    }

    private var line: some View { Rectangle().fill(.quaternary).frame(height: 1) }

    private var canSubmit: Bool {
        email.contains("@") && password.count >= (mode == .signUp ? 8 : 1) && (mode == .signIn || name.nilIfEmpty != nil)
    }

    private func submit() async {
        guard canSubmit else { return }
        await run {
            if mode == .signUp {
                let outcome = try await auth.signUp(name: name, email: email, password: password)
                settings.localName = name
                if outcome == .confirmEmail {
                    show("Check \(email) for a confirmation link, then come back here.", error: false)
                    return
                }
            } else {
                try await auth.signIn(email: email, password: password)
            }
        }
    }

    private func resetPassword() async {
        await run {
            try await auth.sendPasswordReset(email: email)
            show("If there's an account for \(email), a reset link is on its way.", error: false)
        }
    }

    private func run(_ work: () async throws -> Void) async {
        working = true
        message = nil
        defer { working = false }
        do {
            try await work()
            if auth.isSignedIn && message == nil { onDone() }
        } catch let error as ASAuthorizationError where error.code == .canceled {
            // The user closed the Apple sheet.
        } catch {
            show((error as? LocalizedError)?.errorDescription ?? error.localizedDescription, error: true)
        }
    }

    private func show(_ text: String, error: Bool) {
        message = text
        isError = error
    }
}

struct ProfileView: View {
    @EnvironmentObject private var auth: AuthService
    @EnvironmentObject private var settings: AppSettings
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var newPassword = ""
    @State private var message: String?
    @State private var confirmDelete = false
    @State private var working = false

    var body: some View {
        Form {
            Section {
                HStack(spacing: 16) {
                    Text(String(auth.displayName.prefix(1)).uppercased())
                        .font(.title.bold()).foregroundStyle(.white)
                        .frame(width: 60, height: 60)
                        .background(Circle().fill(Color.accentColor.gradient))
                    VStack(alignment: .leading) {
                        Text(auth.displayName).font(.title3.bold())
                        Text(auth.user?.email ?? "Signed in with Apple").foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 6)
            }
            Section("Name") {
                TextField("Your name", text: $name)
                Button("Save name") {
                    Task {
                        await run { try await auth.updateDisplayName(name); settings.localName = name; message = "Saved." }
                    }
                }
                .disabled(name.nilIfEmpty == nil || name == auth.displayName)
            }
            if auth.user?.email != nil {
                Section("Password") {
                    SecureField("New password (8+ characters)", text: $newPassword).textContentType(.newPassword)
                    Button("Change password") {
                        Task { await run { try await auth.updatePassword(newPassword); newPassword = ""; message = "Password changed." } }
                    }
                    .disabled(newPassword.count < 8)
                }
            }
            if let message { Section { Text(message).foregroundStyle(.secondary) } }
            Section {
                Button("Sign out") { Task { await auth.signOut(); dismiss() } }
                Button("Delete account…", role: .destructive) { confirmDelete = true }
            } footer: {
                Text("Deleting your account removes it and everything stored on the Ghost Ink server. Notebooks and handwriting styles on this iPad (and in your iCloud) stay until you delete them.")
            }
        }
        .disabled(working)
        .onAppear { name = auth.displayName }
        .confirmationDialog("Delete your account?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete account", role: .destructive) {
                Task { await run { try await auth.deleteAccount(); dismiss() } }
            }
        } message: { Text("This permanently deletes your Ghost Ink account. It can't be undone.") }
    }

    private func run(_ work: () async throws -> Void) async {
        working = true
        defer { working = false }
        do { try await work() } catch {
            message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }
}

/// Shown after opening a password-reset link.
struct SetNewPasswordView: View {
    @EnvironmentObject private var auth: AuthService
    @State private var password = ""
    @State private var error: String?
    @State private var working = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    SecureField("New password (8+ characters)", text: $password).textContentType(.newPassword)
                } footer: { if let error { Text(error).foregroundStyle(.red) } }
                Button("Set password") {
                    Task {
                        working = true
                        defer { working = false }
                        do { try await auth.updatePassword(password) } catch {
                            self.error = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                        }
                    }
                }
                .disabled(password.count < 8 || working)
            }
            .navigationTitle("Choose a new password")
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { auth.isRecoveringPassword = false } } }
        }
    }
}
