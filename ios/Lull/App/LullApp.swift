import SwiftUI
import SwiftData

/// An alert's default button is filled with UIKit's tint (system blue unless set), while SwiftUI's tint colours the labels: the app's
/// lavender on blue was hard to read. Alerts get the app's solid purple for the fill; the view that shows one gives its labels the text
/// colour while it is up (see the add-baby alert).
enum AlertTint {
    static let fill = UIColor(Theme.lavenderSolid)
    static func apply() { UIView.appearance(whenContainedInInstancesOf: [UIAlertController.self]).tintColor = fill }
}

@main
struct LullApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @Environment(\.scenePhase) private var scenePhase
    private let env = AppEnvironment.shared

    init() { AlertTint.apply(); Theme.applyNavigationFonts() }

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
