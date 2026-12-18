import SwiftUI
import WatchKit
import WidgetKit

/// The one store and receiver of the process, wired as soon as it starts: a background wake (the iPhone's complication push, an app
/// refresh) reaches the store and reloads the face without the UI ever showing.
@MainActor
final class WatchRuntime {
    static let shared = WatchRuntime()

    let store: WatchStore
    let connectivity = WatchConnectivityReceiver()
    private var wired = false

    private init() { store = WatchRuntime.makeStore() }

    static func makeStore() -> WatchStore {
        #if DEBUG
        if let scenario = WatchDemo.scenario { return WatchDemo.makeStore(scenario) }
        #endif
        return WatchStore()
    }

    static var isDemo: Bool {
        #if DEBUG
        WatchDemo.scenario != nil
        #else
        false
        #endif
    }

    /// Idempotent: the app's init and the application delegate both call it.
    func wire() {
        guard !wired else { return }
        wired = true
        store.haptic = { h in WKInterfaceDevice.current().play(h == .success ? .success : .directionDown) }
        store.reloadComplications = { WidgetCenter.shared.reloadTimelines(ofKind: ComplicationStore.complicationKind) }
        store.invalidateRecommendations = { WidgetCenter.shared.invalidateConfigurationRecommendations() }
        guard !Self.isDemo else { return }
        connectivity.attach(store)
        WatchBackgroundRefresh.scheduleIfSignedIn(store: store, isDemo: Self.isDemo, schedule: Self.scheduleRefresh)
    }

    static func scheduleRefresh(at date: Date) {
        WKApplication.shared().scheduleBackgroundRefresh(withPreferredDate: date, userInfo: WatchBackgroundRefresh.identifier as NSString) { _ in }
    }

    /// `.backgroundTask(.appRefresh)`: see `WatchBackgroundRefresh.run`.
    func backgroundRefresh() async {
        wire()
        await WatchBackgroundRefresh.run(store: store, isDemo: Self.isDemo, schedule: Self.scheduleRefresh)
    }
}

/// A launch in the background never builds the scene: the delegate wires the runtime there too.
final class LullWatchAppDelegate: NSObject, WKApplicationDelegate {
    func applicationDidFinishLaunching() {
        MainActor.assumeIsolated { WatchRuntime.shared.wire() }
    }
}

@main
struct LullWatchApp: App {
    @WKApplicationDelegateAdaptor(LullWatchAppDelegate.self) private var delegate
    @State private var store = WatchRuntime.shared.store
    @Environment(\.scenePhase) private var scenePhase

    init() { WatchRuntime.shared.wire() }

    var body: some Scene {
        WindowGroup {
            WatchRootView(store: store)
                .modifier(DemoModifier())
                .task { if !WatchRuntime.isDemo { await store.refresh() } }
                .onOpenURL { store.open($0) }
                .onChange(of: scenePhase) { _, phase in
                    if phase == .active, !WatchRuntime.isDemo { Task { await store.refresh() } }
                    if phase != .active { store.cancelFollowUp() }
                }
        }
        .backgroundTask(.appRefresh(WatchBackgroundRefresh.identifier)) {
            await WatchRuntime.shared.backgroundRefresh()
        }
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
