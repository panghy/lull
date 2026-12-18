import SwiftUI
import WatchKit
import WidgetKit

@main
struct LullWatchApp: App {
    @State private var store = LullWatchApp.makeStore()
    @State private var connectivity = WatchConnectivityReceiver()
    @Environment(\.scenePhase) private var scenePhase

    static func makeStore() -> WatchStore {
        #if DEBUG
        if let scenario = WatchDemo.scenario { return WatchDemo.makeStore(scenario) }
        #endif
        return WatchStore()
    }

    private static var isDemo: Bool {
        #if DEBUG
        WatchDemo.scenario != nil
        #else
        false
        #endif
    }

    var body: some Scene {
        WindowGroup {
            WatchRootView(store: store)
                .modifier(DemoModifier())
                .task { wire() }
                .onOpenURL { store.open($0) }
                .onChange(of: scenePhase) { _, phase in
                    if phase == .active, !Self.isDemo { Task { await store.refresh() } }
                    if phase != .active { store.cancelFollowUp() }
                }
        }
    }

    @MainActor private func wire() {
        store.haptic = { h in WKInterfaceDevice.current().play(h == .success ? .success : .directionDown) }
        store.reloadComplications = { WidgetCenter.shared.reloadAllTimelines() }
        guard !Self.isDemo else { return }
        connectivity.attach(store)
        Task { await store.refresh() }
    }
}

struct WatchRootView: View {
    let store: WatchStore

    var body: some View {
        NavigationStack {
            if store.needsReconnect {
                ReconnectView { store.requestAuth() }
            } else {
                TabView(selection: Binding(get: { store.page }, set: { store.page = $0 })) {
                    NowView(store: store).tag(WatchStore.Page.now)
                    HistoryView(store: store).tag(WatchStore.Page.history)
                }
                .tabViewStyle(.verticalPage)
            }
        }
    }
}

/// Debug builds only: `LULL_WATCH_DEMO=aod` draws the wrist-down, redacted look.
private struct DemoModifier: ViewModifier {
    func body(content: Content) -> some View {
        #if DEBUG
        if WatchDemo.scenario == "aod" {
            content.environment(\.isLuminanceReduced, true).environment(\.redactionReasons, .privacy)
        } else {
            content
        }
        #else
        content
        #endif
    }
}
