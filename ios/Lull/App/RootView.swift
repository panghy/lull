import SwiftUI
@preconcurrency import UserNotifications

struct RootView: View {
    @Bindable var store: AppStore
    var onSignOut: (_ deleteAccount: Bool, _ force: Bool) async -> AppStore.EndSessionResult
    @Environment(\.scenePhase) private var scenePhase
    @State private var sheet: Sheet?

    /// The tint is set before the first frame, so launch does not flash the wrong colour.
    init(store: AppStore, onSignOut: @escaping (_ deleteAccount: Bool, _ force: Bool) async -> AppStore.EndSessionResult) {
        self.store = store; self.onSignOut = onSignOut
        TintState.shared.set(StateTint(home: store.home), animated: false)
    }

    enum Sheet: Identifiable {
        case log, feed, asleep
        /// The confirm sheet is built when it opens, from the sleep as it was then.
        case awake(SleepConfirm)
        var id: String {
            switch self { case .log: "log"; case .feed: "feed"; case .asleep: "asleep"; case .awake: "awake" }
        }
    }
    enum Tab: String, CaseIterable { case home, chat, history, settings }
    @State private var tabs = TabState()
    @State private var keyboardUp = false

    private static var testTab: Tab {
        #if DEBUG
        switch ProcessInfo.processInfo.environment["LULL_SHEET"] {
        case "chat": return .chat
        case "list": return .history
        case "settings": return .settings
        default: return .home
        }
        #else
        .home
        #endif
    }

    /// The window's size decides the layout (an iPad window in Split View is as narrow as a phone).
    @State private var windowSize: CGSize = UIScreen.main.bounds.size
    private var layoutMode: LayoutMode { LayoutMode.pick(size: windowSize) }

    private var selection: Binding<Tab> { Binding(get: { tabs.current }, set: { tabs.select($0) }) }

    var body: some View {
        Group {
            if layoutMode.usesRail {
                // wide: the rail on the left, the page beside it
                HStack(spacing: 0) {
                    NavRailView(selection: selection, openLog: { sheet = .log })
                    ZStack { Backdrop(); page }
                }
            } else {
                VStack(spacing: 0) {
                    ZStack {
                        Backdrop()
                        page
                    }
                    // While a field has focus, the bar goes, so it does not ride up between the keyboard and the input. Every field has a way to dismiss the keyboard, which brings the bar back.
                    if !keyboardUp { TabBarView(selection: selection, openLog: { sheet = .log }).frame(maxWidth: layoutMode.barWidth.map { CGFloat($0) }) }
                }
            }
        }
        .onGeometryChange(for: CGSize.self) { $0.size } action: { windowSize = $0 }
        .environment(\.layoutMode, layoutMode)
        .background(Backdrop())
        .onAppear { tabs.select(RootView.testTab) }
        // only a change of state changes the tint: a 1.2 s cross-fade (0.3 s with Reduce Motion)
        .onChange(of: StateTint(home: store.home)) { _, tint in TintState.shared.set(tint, animated: true) }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in keyboardUp = true }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in keyboardUp = false }
        .onReceive(NotificationCenter.default.publisher(for: NotificationRouting.openHome)) { _ in tabs.openHome() }
        // closing a sheet that a decision button opened without confirming it drops that choice: the banner stays
        .sheet(item: $sheet, onDismiss: { store.cancelPendingDecision() }) { s in
            switch s {
            case .log: LogSheet(store: store)
            case .feed: LogSheet(store: store, startRoute: .feed)
            case .asleep: AsleepConfirmSheet(store: store)
            case .awake(let c): AwakeConfirmSheet(store: store, confirm: c)
            }
        }
        .task {
            // The first .active phase change also refreshes; refresh() shares one pull between callers.
            await store.refresh(showPlanning: true)
            // A backstop: the sign-in already sent the manifest, but a failed or older registration must not leave the
            // planner without tools.
            await AppEnvironment.shared.registrar.registerManifest()
            await NightMode.syncFromSystem() // at launch too: the Sleep Focus may have changed while the app was closed
            await requestPush()
        }
        .onChange(of: scenePhase) { _, p in
            if p == .active { Task { await NightMode.syncFromSystem() /* a missed Focus call corrects itself */; AppEnvironment.shared.rescheduleBackupNudges() }; Task { await store.refresh(showPlanning: true); await AppEnvironment.shared.registrar.retryIfNeeded(); await AppEnvironment.shared.registrar.registerManifest() } }
        }
    }

    /// Every tab that was opened stays in the tree, so its state survives a switch; only the current one shows.
    @ViewBuilder private var page: some View {
        ZStack {
            ForEach(Tab.allCases, id: \.self) { t in
                if tabs.alive.contains(t) {
                    pageView(t)
                        .opacity(tabs.current == t ? 1 : 0)
                        .allowsHitTesting(tabs.current == t)
                        .accessibilityHidden(tabs.current != t)
                }
            }
        }
    }

    @ViewBuilder private func pageView(_ t: Tab) -> some View {
        switch t {
        case .home: HomeView(store: store, openFeed: { sheet = .feed }, openAsleep: { sheet = .asleep },
                             openAwake: { if let s = store.home.openSleep, let c = SleepConfirm.awake(sleep: s, now: store.now) { sheet = .awake(c) } },
                             openDecision: { follow in
                                 switch follow { case .asleep: sheet = .asleep; case .awake(let c): sheet = .awake(c); case .feed: sheet = .feed }
                             },
                             openChat: { text in store.chatDraft = text; tabs.select(.chat) },
                             openSettings: { tabs.select(.settings) })
        case .chat: ChatView(store: store).environment(\.inTab, true).environment(\.tabActive, tabs.isActive(.chat))
        case .history: LogListView(store: store).environment(\.inTab, true)
        case .settings: SettingsView(api: store.api, onSignOut: onSignOut).environment(\.inTab, true).environment(\.tabActive, tabs.isActive(.settings))
        }
    }

    private func requestPush() async {
        if AppEnvironment.shared.isMock { return }
        // Onboarding asks, with a reason, at its end. Home asks only once, for an account that did not go through
        // onboarding (a reinstall, a second phone). If it was allowed, make sure this install has a push token.
        let status = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
        if store.shouldAskForNotifications(status: status), !store.onboardingPending {
            store.markNotificationPromptDone()
            _ = await AppEnvironment.shared.requestNotificationPermission()
            return
        }
        switch status {
        case .authorized, .provisional, .ephemeral: UIApplication.shared.registerForRemoteNotifications()
        default: break
        }
    }
}
