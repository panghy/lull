import SwiftUI
@preconcurrency import UserNotifications

struct RootView: View {
    @Bindable var store: AppStore
    var onSignOut: (_ deleteAccount: Bool, _ force: Bool) async -> AppStore.EndSessionResult
    @Environment(\.scenePhase) private var scenePhase
    @State private var sheet: Sheet? = RootView.testSheet

    private static var testSheet: Sheet? {
        #if DEBUG
        switch ProcessInfo.processInfo.environment["LULL_SHEET"] {
        case "log": Sheet.log
        case "chat": Sheet.chat
        case "settings": Sheet.settings
        case "list": Sheet.list
        default: nil
        }
        #else
        nil
        #endif
    }

    enum Sheet: Identifiable {
        case log, feed, asleep, chat, settings, list
        /// The confirm sheet is built when it opens, from the sleep as it was then.
        case awake(SleepConfirm)
        var id: String {
            switch self { case .log: "log"; case .feed: "feed"; case .asleep: "asleep"; case .awake: "awake"; case .chat: "chat"; case .settings: "settings"; case .list: "list" }
        }
    }

    var body: some View {
        ZStack {
            Backdrop()
            HomeView(store: store, openLog: { sheet = .log }, openFeed: { sheet = .feed }, openAsleep: { sheet = .asleep },
                     openAwake: { if let s = store.home.openSleep, let c = SleepConfirm.awake(sleep: s, now: store.now) { sheet = .awake(c) } }, openChat: { sheet = .chat },
                     openSettings: { sheet = .settings }, openLogList: { sheet = .list })
        }
        .sheet(item: $sheet) { s in
            switch s {
            case .log: LogSheet(store: store).presentationDetents([.large])
            case .feed: LogSheet(store: store, startRoute: .feed).presentationDetents([.large])
            case .asleep: AsleepConfirmSheet(store: store)
            case .awake(let c): AwakeConfirmSheet(store: store, confirm: c)
            case .chat: ChatView(store: store)
            case .settings: SettingsView(api: store.api, onSignOut: onSignOut)
            case .list: LogListView(store: store)
            }
        }
        .task {
            // The first .active phase change also refreshes; refresh() shares one pull between callers.
            await store.refresh()
            // A backstop: the sign-in already sent the manifest, but a failed or older registration must not leave the
            // planner without tools.
            await AppEnvironment.shared.registrar.registerManifest()
            await NightMode.syncFromSystem() // at launch too: the Sleep Focus may have changed while the app was closed
            await requestPush()
        }
        .onChange(of: scenePhase) { _, p in
            if p == .active { Task { await NightMode.syncFromSystem() /* a missed Focus call corrects itself */; AppEnvironment.shared.rescheduleBackupNudges() }; Task { await store.refresh(); await AppEnvironment.shared.registrar.retryIfNeeded(); await AppEnvironment.shared.registrar.registerManifest() } }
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
