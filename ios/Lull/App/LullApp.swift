import SwiftUI
import SwiftData

@main
struct LullApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    private let env = AppEnvironment.shared
    @State private var signedIn: Bool

    init() { _signedIn = State(initialValue: AppEnvironment.shared.session.token != nil) }

    var body: some Scene {
        WindowGroup {
            Group {
                if signedIn { RootView(store: env.store, onSignOut: signOut) }
                else { SignInView(env: env) { signedIn = true } }
            }
            .preferredColorScheme(.dark)
            .tint(Theme.lavender)
            .onChange(of: env.store.sessionExpired) { _, expired in
                if expired { env.session.token = nil; signedIn = false; env.store.sessionExpired = false }
            }
        }
    }

    private func signOut(deleteAccount: Bool) async {
        if deleteAccount { try? await env.api.deleteAccount() } else { try? await env.api.signOut() }
        env.session.token = nil
        env.store.wipeLocal()
        env.nudges.clear()
        signedIn = false
    }
}
