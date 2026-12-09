import SwiftUI
@preconcurrency import UserNotifications

struct RootView: View {
    @Bindable var store: AppStore
    var onSignOut: (_ deleteAccount: Bool, _ force: Bool) async -> AppStore.EndSessionResult
    @Environment(\.scenePhase) private var scenePhase
    @State private var sheet: Sheet? = ProcessInfo.processInfo.environment["LULL_SHEET"].flatMap(Sheet.init(rawValue:))

    enum Sheet: String, Identifiable { case log, chat, settings, list; var id: String { rawValue } }

    var body: some View {
        ZStack {
            Backdrop()
            HomeView(store: store, openLog: { sheet = .log }, openChat: { sheet = .chat },
                     openSettings: { sheet = .settings }, openLogList: { sheet = .list })
        }
        .sheet(item: $sheet) { s in
            switch s {
            case .log: LogSheet(store: store).presentationDetents([.large])
            case .chat: ChatView(store: store)
            case .settings: SettingsView(api: store.api, onSignOut: onSignOut)
            case .list: LogListView(store: store)
            }
        }
        .task {
            // The first .active phase change also refreshes; refresh() shares one pull between callers.
            await store.refresh()
            await requestPush()
        }
        .onChange(of: scenePhase) { _, p in
            if p == .active { Task { await store.refresh(); await AppEnvironment.shared.registrar.retryIfNeeded(); await AppEnvironment.shared.registrar.registerManifest() } }
        }
    }

    private func requestPush() async {
        if AppEnvironment.shared.isMock { return }
        // Home never asks: onboarding asks, with a reason, at its end (and Settings can later).
        // If it was allowed, make sure this install has a push token.
        switch await UNUserNotificationCenter.current().notificationSettings().authorizationStatus {
        case .authorized, .provisional, .ephemeral: UIApplication.shared.registerForRemoteNotifications()
        default: break
        }
    }
}
