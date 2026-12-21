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

    /// LULL_OPEN_URL: the invite link a tap would open (a UI test cannot tap a universal link).
    private func openTestLink() async {
        #if DEBUG
        if env.isMock, let s = ProcessInfo.processInfo.environment["LULL_OPEN_URL"], let url = URL(string: s) { _ = await env.join.open(url: url) }
        #endif
    }

    var body: some Scene {
        WindowGroup {
            Group {
                // Follows the session token, so a 401 handled anywhere (even before this view existed) signs out.
                if env.session.token != nil, env.store.onboardingPending {
                    OnboardingView(env: env)
                } else if env.session.token != nil {
                    RootView(store: env.store) { delete, force in await env.endSession(deleteAccount: delete, force: force) }
                        .debugWindow()
                } else {
                    SignInView(env: env)
                }
            }
            .sheet(isPresented: Binding(get: { env.join.presented }, set: { if !$0 && env.join.presented { env.join.finish() } })) {
                JoinSheet(join: env.join, env: env)
            }
            .onOpenURL { url in
                // lull://baby/<id> from a Live Activity; anything else is an invite link
                if let link = LullDeepLink(url: url) { Task { await env.openDeepLink(link) } }
                else { Task { _ = await env.join.open(url: url) } }
            }
            .task { await openTestLink() }
            .task(id: env.session.token != nil) {
                if env.session.token != nil {
                    env.billing.startListening()
                }
            }
            .preferredColorScheme(.dark)
            .tint(Theme.lavender)
            .uiTestNoAnimations(env.uiTestNoAnimations)
            .liveActivityReadout()
        }
        .onChange(of: scenePhase) { _, p in
            if p == .active { env.session.reloadIfNeeded() }   // the cards follow RootView's pull (`LiveActivityManager.afterRefresh`)
            // the widgets' snapshot: once the changes settle when coming forward; at once when going back, since iOS may suspend the app
            // before a debounce ends (an unchanged, fresh snapshot is skipped, so this costs no reload)
            if p == .active { env.widgets.schedule() }
            if p == .background { env.widgets.publishNow() }
            // the debounced Watch face too, at once (an unchanged one sends nothing, so this spends no transfer)
            if p == .background { env.watchBridge.publishComplication() }
        }
    }
}


extension View {
    /// LULL_LA_READOUT=1 (LUL-84, debug builds on the mock server only): a hidden 1 pt element, "liveActivityReadout", whose value is
    /// the Live Activities running and the last request's error (`LiveActivityManager.testReadout`), read every half second. On the
    /// root and on RootView's sheets (the feed timer is in one), so a UI test finds it under a sheet too.
    @ViewBuilder func liveActivityReadout() -> some View {
        #if DEBUG
        if UITestSwitches.liveActivityReadoutOn(ProcessInfo.processInfo.environment, isMock: AppEnvironment.shared.isMock) {
            overlay(alignment: .topLeading) {
                TimelineView(.periodic(from: .now, by: 0.5)) { _ in
                    Color.clear.frame(width: 1, height: 1).accessibilityElement().accessibilityLabel("live activity readout")
                        .accessibilityValue(AppEnvironment.shared.liveActivities.testReadout).accessibilityIdentifier("liveActivityReadout")
                }
                .allowsHitTesting(false)
            }
        } else {
            self
        }
        #else
        self
        #endif
    }

    /// LULL_UITEST_NO_ANIM=1 (LUL-84, debug builds only): SwiftUI's animations off below this view, so a UI test waits for no transition.
    @ViewBuilder func uiTestNoAnimations(_ off: Bool) -> some View {
        #if DEBUG
        if off { transaction { t in t.disablesAnimations = true; t.animation = nil } } else { self }
        #else
        self
        #endif
    }

    /// LULL_WINDOW=669x951 (a debug build on the mock server only): the app lays out in a window of that size, centred on the screen, as in a
    /// resized iPad window. It stands in for the iPhone Duo's displays, which need a simulator runtime this Mac does not have.
    @ViewBuilder func debugWindow() -> some View {
        #if DEBUG
        if AppEnvironment.shared.isMock, let raw = ProcessInfo.processInfo.environment["LULL_WINDOW"] {
            let parts = raw.split(separator: "x").compactMap { Double($0) }
            if parts.count == 2 {
                // LULL_SAFE_LEADING=62: a safe area only on the leading side (a notch or a hinge on one side), to see that nothing peeks
                // LULL_SAFE_TRAILING=100: one on the trailing side (the folded Duo's vertical bar)
                // LULL_SAFE_TOP=59 and LULL_FAKE_STATUS=1 (LUL-42): the unfolded Duo's tall top safe area and a stand-in for its top-right
                // status cluster (10:42, signal, battery), to see that nothing collides with it
                self.safeAreaPadding(.top, Double(ProcessInfo.processInfo.environment["LULL_SAFE_TOP"] ?? "") ?? 0)
                    .overlay(alignment: .topTrailing) {
                        if ProcessInfo.processInfo.environment["LULL_FAKE_STATUS"] == "1" {
                            HStack(spacing: 8) {
                                Text("10:42").font(.system(size: 17, weight: .semibold)); Image(systemName: "cellularbars"); Image(systemName: "battery.75percent")
                            }
                            .foregroundStyle(.white).padding(.top, 18).padding(.trailing, 20).allowsHitTesting(false)
                        }
                    }
                    .safeAreaPadding(.leading, Double(ProcessInfo.processInfo.environment["LULL_SAFE_LEADING"] ?? "") ?? 0)
                    .safeAreaPadding(.trailing, Double(ProcessInfo.processInfo.environment["LULL_SAFE_TRAILING"] ?? "") ?? 0)
                    .frame(width: parts[0], height: parts[1]).clipped()
                    .frame(maxWidth: .infinity, maxHeight: .infinity).background(Color.black).ignoresSafeArea()
            } else { self }
        } else { self }
        #else
        self
        #endif
    }
}
