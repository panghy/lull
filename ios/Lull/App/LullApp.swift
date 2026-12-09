import SwiftUI
import SwiftData

@main
struct LullApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @Environment(\.scenePhase) private var scenePhase
    private let env = AppEnvironment.shared

    var body: some Scene {
        WindowGroup {
            Group {
                // Follows the session token, so a 401 handled anywhere (even before this view existed) signs out.
                if env.session.token != nil, env.store.onboardingPending {
                    OnboardingView(env: env)
                } else if env.session.token != nil {
                    RootView(store: env.store) { delete, force in await env.endSession(deleteAccount: delete, force: force) }
                } else {
                    SignInView(env: env)
                }
            }
            .preferredColorScheme(.dark)
            .tint(Theme.lavender)
        }
        .onChange(of: scenePhase) { _, p in if p == .active { env.session.reloadIfNeeded() } }
    }
}
