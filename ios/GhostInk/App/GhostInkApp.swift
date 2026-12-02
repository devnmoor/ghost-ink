import SwiftData
import SwiftUI

@main
struct GhostInkApp: App {
    @StateObject private var settings = AppSettings.shared
    @StateObject private var auth = AuthService.shared
    private let container: ModelContainer

    init() {
        container = Persistence.makeContainer()
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(settings)
                .environmentObject(auth)
                .onOpenURL { url in auth.handle(url) }
                .tint(Color("AccentColor"))
        }
        .modelContainer(container)
    }
}

enum Persistence {
    /// Uses the app's iCloud container when the build has one (private database, so notebooks follow the user
    /// to their other iPads) and falls back to on-device storage otherwise.
    static func makeContainer() -> ModelContainer {
        let schema = Schema(ModelSchema.models)
        if ProcessInfo.processInfo.arguments.contains("-uiTesting") {
            return try! ModelContainer(for: schema, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        }
        do {
            return try ModelContainer(for: schema, configurations: ModelConfiguration(schema: schema, cloudKitDatabase: .automatic))
        } catch {
            do {
                return try ModelContainer(for: schema, configurations: ModelConfiguration(schema: schema, cloudKitDatabase: .none))
            } catch {
                return try! ModelContainer(for: schema, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
            }
        }
    }
}

struct RootView: View {
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var auth: AuthService

    var body: some View {
        Group {
            if settings.hasCompletedOnboarding {
                LibraryView()
            } else {
                OnboardingView()
            }
        }
        .sheet(isPresented: $auth.isRecoveringPassword) { SetNewPasswordView() }
        .overlay(alignment: .top) {
            if let message = auth.lastMessage {
                ToastView(text: message) { auth.lastMessage = nil }.padding(.top, 12)
            }
        }
        .task {
            if auth.isSignedIn { _ = try? await auth.refresh() }
        }
    }
}
