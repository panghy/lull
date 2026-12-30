import SwiftUI
import StoreKit
@preconcurrency import UserNotifications

struct RootView: View {
    /// The window's width class, read here (a sheet's own content is compact on the iPad): it picks the log sheets' size.
    @Environment(\.horizontalSizeClass) private var hSizeClass
    @Bindable var store: AppStore
    var onSignOut: (_ deleteAccount: Bool, _ force: Bool) async -> AppStore.EndSessionResult
    @Environment(\.scenePhase) private var scenePhase
    /// StoreKit's review prompt (LUL-8: asked directly, never after an "Are you enjoying Lull?" question).
    @Environment(\.requestReview) private var requestReview
    #if DEBUG
    /// Set only by LullTests' layout harness (LUL-84): RootView then renders the pages, not the app's launch. Left out: the launch
    /// `.task`'s work after the pull (Live Activities, the manifest, the family, billing, the push prompt) and the scenePhase resume work.
    /// Still run, and harmless in the test host: the rating prompt's scenePhase hook (`initial: true`) and `connectRatingPrompt()` (under
    /// test it keeps its state in a throwaway defaults suite: AppEnvironment), and the tint and keyboard observers.
    @Environment(\.layoutProbe) private var layoutProbe
    /// What RootView reports to the harness when it leaves the launch work out (LullTests checks it).
    static let harnessLaunchProbe = "rootView.launchSkipped"
    /// Set only by the harness: the tab to start on (Chat, for its title's margin).
    @Environment(\.layoutInitialTab) private var layoutInitialTab
    #endif
    @State private var sheet: Sheet?

    /// The tint is set before the first frame, so launch does not flash the wrong colour; LUL-148 also seeds the vertical bar's edge
    /// synchronously so folded iPhone Duo cold launches never briefly mount the non-bar `TabBarView` branch.
    init(store: AppStore, onSignOut: @escaping (_ deleteAccount: Bool, _ force: Bool) async -> AppStore.EndSessionResult) {
        self.store = store; self.onSignOut = onSignOut
        let seedEdge = VerticalBar.initialEdge()
        _verticalBarEdge = State(initialValue: seedEdge)
        _launchGate = State(initialValue: RootLaunchGate(
            initialEdge: seedEdge,
            hasDebugEdge: VerticalBar.debugEdge != nil,
            platformSupportsVerticalBar: VerticalBar.platformSupportsVerticalBar
        ))
        TintState.shared.set(StateTint(home: store.home), animated: false)
    }

    enum Sheet: Identifiable {
        case log, feed, asleep
        /// An entry picked on the iPad's + popover (the sheet opens on it).
        case logEntry(LogSheet.Route)
        /// A predicted feed's Log it: the Feeding card, prefilled with it.
        case predictedFeed(FeedPrefill)
        /// The Stirring card, opened from the glance panel in Chat (Home opens its own).
        case stir(String?)
        /// The confirm sheet is built when it opens, from the sleep as it was then.
        case awake(SleepConfirm)
        /// LUL-112: a sleep is open and a new one was started: the ask.
        case openSleep(OpenSleepAsk)
        /// One per route and prefill: a Log Actual link (or another prediction's Log it) while a Log or Feeding sheet is open replaces it,
        /// rather than leaving the open one's route or prefill on screen.
        var id: String {
            switch self {
            case .log: "log"
            case .logEntry(let r): "log.\(r)"
            case .feed: "feed"
            case .predictedFeed(let f): "feed.\(f.id)"
            case .asleep: "asleep"
            case .awake: "awake"
            case .openSleep: "openSleep"
            case .stir: "stir"
            }
        }
    }
    /// Stats is a rail destination only: on the phone it is Home's first page (`HomePages`).
    enum Tab: String, CaseIterable { case home, stats, chat, history, settings }

    /// The + : on the iPad a glass popover from the + with the three tiles (a sheet when the window is compact); on the iPhone the sheet.
    @State private var logPopover = false
    /// The entry picked on the popover: its sheet opens once the popover has gone.
    @State private var pickedEntry: LogSheet.Route?
    private func openLog() { if RingPopover.usesPopover(layoutMode) { logPopover = true } else { sheet = .log } }
    private func logPanel() -> AnyView {
        AnyView(
            LogTilesPanel(store: store) { t in
                pickedEntry = switch t { case .feed: .feed; case .sleep: .sleep; case .diaper: .diaper }
                logPopover = false
            }
            .padding(16).frame(width: 460)
            .onDisappear { if let r = pickedEntry { pickedEntry = nil; sheet = .logEntry(r) } }
            .presentationCompactAdaptation(.sheet)
            .accessibilityElement(children: .contain).accessibilityIdentifier("logMenu")
        )
    }
    @State private var tabs = TabState()
    @State private var keyboardUp = false
    /// The system vertical bar's edge for this window (the folded iPhone Duo); unspecified on every other device.
    @State private var verticalBarEdge: Int
    /// LUL-148: defers mounting navigation chrome and pages until both window geometry and `verticalBarEdge` resolve (or 300 ms fallback).
    @State private var launchGate: RootLaunchGate
    private var launchReady: Bool {
        #if DEBUG
        if layoutProbe != nil { return windowSize != .zero }
        #endif
        return launchGate.isReady
    }
    private var usesVerticalBar: Bool { VerticalBar.isAvailable(layout: layoutMode, edge: verticalBarEdge) }
    /// A phone in a rail layout in landscape with no vertical bar: the tabs dock at the bottom right (`LayoutMode.usesBottomRightPhoneDock`).
    private var usesDock: Bool {
        LayoutMode.usesBottomRightPhoneDock(mode: layoutMode, idiom: UIDevice.current.userInterfaceIdiom,
                                            isLandscape: windowSize.width > windowSize.height, usesVerticalBar: usesVerticalBar,
                                            forced: LayoutMode.phoneDockForced)
    }
    /// The rail shows unless the system's vertical bar or the dock carries the navigation (LUL-2).
    private var showsLeftRail: Bool { LayoutMode.showsLeftRail(layoutMode, usesVerticalBar: usesVerticalBar, usesDock: usesDock) }

    private static var testTab: Tab {
        #if DEBUG
        switch ProcessInfo.processInfo.environment["LULL_SHEET"] {
        case "chat": return .chat
        case "list": return .history
        case "settings": return .settings
        case "stats": return .stats
        default: return .home
        }
        #else
        .home
        #endif
    }

    /// The first tab: LULL_SHEET's in a debug launch, the harness's when it sets one, else Home.
    private var startTab: Tab {
        #if DEBUG
        if let layoutInitialTab { return layoutInitialTab }
        #endif
        return RootView.testTab
    }

    /// The window's size decides the layout (an iPad window in Split View is as narrow as a phone). It starts empty and is measured before
    /// the first frame is shown, so a window never draws once in the wrong layout; LUL-144 freezes settled geometry while backgrounded so
    /// iOS's snapshot resizes do not flip the layout or tear down Home's pager.
    @State private var geometry = WindowGeometryFreeze()
    private var windowSize: CGSize { geometry.activeSize }
    /// The window's safe area: the headers start a margin below its top (the status bar, the Dynamic Island; EdgeMargins), and the rail's
    /// pill and + are placed from it (NavRailMetrics).
    private var windowSafeInsets: EdgeInsets { geometry.activeSafeInsets }
    private var railMetrics: NavRailMetrics { NavRailMetrics.of(safeInsets: windowSafeInsets, cornerFlow: cornerFlow) }
    /// LUL-42: the unfolded Duo in portrait: the rail and the page reclaim the top safe area the status cluster leaves empty on the left.
    /// LULL_PHONE_IDIOM=1 (debug builds on the mock server only): an iPad window standing in for the Duo counts as a phone.
    private static var idiom: UIUserInterfaceIdiom {
        #if DEBUG
        if AppEnvironment.shared.isMock, ProcessInfo.processInfo.environment["LULL_PHONE_IDIOM"] == "1" { return .phone }
        #endif
        return UIDevice.current.userInterfaceIdiom
    }
    private var cornerFlow: Bool {
        LayoutMode.usesTopLeftCornerFlow(mode: layoutMode, idiom: Self.idiom, isPortrait: windowSize.height > windowSize.width,
                                         usesVerticalBar: usesVerticalBar, safeTop: windowSafeInsets.top)
    }
    private var layoutMode: LayoutMode { LayoutMode.pick(size: windowSize) }

    /// The bars' selection: a tap on the tab that shows still reaches here (Home tapped again goes back to the ring).
    private var selection: Binding<Tab> { Binding(get: { tabs.current }, set: { tabs.tap($0) }) }

    private var hasLayoutProbe: Bool {
        #if DEBUG
        layoutProbe != nil
        #else
        false
        #endif
    }

    var body: some View {
        // The page is one view in one place whatever the layout: only the navigation around it changes (the rail on the left in wide
        // landscape, the floating bar under it otherwise), so crossing the threshold keeps each tab's state (the Ask draft, the scroll).
        // LUL-148: defer mounting navigation chrome and pages until both window size and verticalBarEdge resolve, showing only the outer
        // Backdrop() while the geometry and edge probes run.
        RootContentView(
            store: store,
            tabs: $tabs,
            selection: selection,
            sheet: $sheet,
            logPopover: $logPopover,
            launchReady: launchReady,
            usesVerticalBar: usesVerticalBar,
            showsLeftRail: showsLeftRail,
            usesDock: usesDock,
            keyboardUp: keyboardUp,
            layoutMode: layoutMode,
            windowSafeInsets: windowSafeInsets,
            cornerFlow: cornerFlow,
            onSignOut: onSignOut,
            openLog: openLog,
            logPanel: logPanel,
            openAwakeSheet: openAwakeSheet,
            allowed: allowed
        )
        .modifier(RootGeometryModifier(
            launchReady: launchReady,
            scenePhase: scenePhase,
            hasLayoutProbe: hasLayoutProbe,
            verticalBarEdge: $verticalBarEdge,
            launchGate: $launchGate,
            geometry: $geometry
        ))
        .modifier(RootEnvironmentModifier(
            windowSize: windowSize,
            windowSafeInsets: windowSafeInsets,
            layoutMode: layoutMode,
            cornerFlow: cornerFlow,
            usesVerticalBar: usesVerticalBar,
            showsLeftRail: showsLeftRail,
            railWidth: railMetrics.railWidth
        ))
        .modifier(RootObserversModifier(
            store: store,
            tabs: $tabs,
            startTab: startTab,
            layoutMode: layoutMode,
            presentationOpen: sheet != nil || logPopover,
            onConnectRatingPrompt: connectRatingPrompt
        ))
        .modifier(RootNotificationsModifier(
            store: store,
            tabs: $tabs,
            sheet: $sheet,
            keyboardUp: $keyboardUp
        ))
        .modifier(RootPresentationsModifier(
            store: store,
            sheet: $sheet,
            regular: hSizeClass == .regular
        ))
        .modifier(RootLifecycleModifier(
            store: store,
            scenePhase: scenePhase,
            geometry: $geometry,
            onRequestPush: { await requestPush() }
        ))
    }

    private func openAwakeSheet() {
        if let s = store.home.openSleep, let c = SleepConfirm.awake(sleep: s, now: store.now) { sheet = .awake(c) }
    }

    private func allowed(_ title: String) -> Bool {
        PadShortcuts.allows(title, phase: store.home.phase, sheetOpen: sheet != nil, locked: store.sleepControlsLocked(now: store.now, tick: store.lockTick))
    }

    /// The rating prompt asks through SwiftUI's `requestReview`, never against the mock server or in a test run.
    private func connectRatingPrompt() {
        let env = AppEnvironment.shared, rp = env.ratingPrompt
        rp.setOnHome(tabs.current == .home)
        guard env.allowsSystemReview else { rp.review = nil; return }
        let action = requestReview
        rp.review = { action() }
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

private struct RootContentView: View {
    let store: AppStore
    @Binding var tabs: TabState
    let selection: Binding<RootView.Tab>
    @Binding var sheet: RootView.Sheet?
    @Binding var logPopover: Bool
    let launchReady: Bool
    let usesVerticalBar: Bool
    let showsLeftRail: Bool
    let usesDock: Bool
    let keyboardUp: Bool
    let layoutMode: LayoutMode
    let windowSafeInsets: EdgeInsets
    let cornerFlow: Bool
    let onSignOut: (_ deleteAccount: Bool, _ force: Bool) async -> AppStore.EndSessionResult
    let openLog: () -> Void
    let logPanel: () -> AnyView
    let openAwakeSheet: () -> Void
    let allowed: (String) -> Bool

    var body: some View {
        ZStack {
            if launchReady {
                ZStack {
                    if usesVerticalBar {
                        // the iPhone Duo folded, or unfolded in landscape: the system's tab bar in the vertical bar, each tab's page its own content
                        VerticalBarTabs(
                            selection: selection,
                            mode: layoutMode,
                            openLog: openLog,
                            logPopover: $logPopover,
                            logPanel: logPanel,
                            sky: { RootSkyView(store: store, tab: $0) },
                            content: {
                                RootTabPageView(
                                    store: store,
                                    tab: $0,
                                    tabs: $tabs,
                                    sheet: $sheet,
                                    onSignOut: onSignOut,
                                    openAwakeSheet: openAwakeSheet
                                )
                            }
                        )
                    } else {
                        RootSkyView(store: store, tab: tabs.current)
                        RootPagesStack(
                            store: store,
                            tabs: $tabs,
                            sheet: $sheet,
                            onSignOut: onSignOut,
                            openAwakeSheet: openAwakeSheet
                        )
                        .ignoresSafeArea(.container, edges: cornerFlow ? .top : [])
                    }
                }
                .background {
                    RootShortcutsView(
                        store: store,
                        tabs: $tabs,
                        sheet: $sheet,
                        allowed: allowed,
                        openAwakeSheet: openAwakeSheet
                    )
                }
                .safeAreaInset(edge: .leading, spacing: 0) {
                    if showsLeftRail { NavRailView(selection: selection, openLog: openLog, logPopover: $logPopover, logPanel: logPanel, safeInsets: windowSafeInsets, cornerFlow: cornerFlow) }
                }
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    // While a field has focus, the bar goes, so it does not ride up between the keyboard and the input. Every field has a way to dismiss the keyboard, which brings the bar back.
                    if !layoutMode.usesRail && !keyboardUp && !usesVerticalBar {
                        TabBarView(selection: selection, openLog: openLog, logPopover: $logPopover, logPanel: logPanel)
                    } else if usesDock && !keyboardUp {
                        PhoneDockView(selection: selection, openLog: openLog, logPopover: $logPopover, logPanel: logPanel, safeInsets: windowSafeInsets)
                    }
                }
            } else {
                Color.clear
            }
        }
    }
}

/// Home's sky moves (the ambient backdrop); the other tabs keep the plain tint.
private struct RootSkyView: View {
    let store: AppStore
    let tab: RootView.Tab

    var body: some View {
        if tab == .home { AmbientBackdrop(state: AmbientState.of(store.home)).transition(.opacity) } else { Backdrop() }
    }
}

/// Every tab that was opened stays in the tree, so its state survives a switch; only the current one shows.
private struct RootPagesStack: View {
    let store: AppStore
    @Binding var tabs: TabState
    @Binding var sheet: RootView.Sheet?
    let onSignOut: (_ deleteAccount: Bool, _ force: Bool) async -> AppStore.EndSessionResult
    let openAwakeSheet: () -> Void

    var body: some View {
        ZStack {
            ForEach(RootView.Tab.allCases, id: \.self) { t in
                if tabs.alive.contains(t) {
                    RootTabPageView(
                        store: store,
                        tab: t,
                        tabs: $tabs,
                        sheet: $sheet,
                        onSignOut: onSignOut,
                        openAwakeSheet: openAwakeSheet
                    )
                    .opacity(tabs.current == t ? 1 : 0)
                    .allowsHitTesting(tabs.current == t)
                    .accessibilityHidden(tabs.current != t)
                }
            }
        }
    }
}

private struct RootTabPageView: View {
    let store: AppStore
    let tab: RootView.Tab
    @Binding var tabs: TabState
    @Binding var sheet: RootView.Sheet?
    let onSignOut: (_ deleteAccount: Bool, _ force: Bool) async -> AppStore.EndSessionResult
    let openAwakeSheet: () -> Void

    var body: some View {
        content.environment(\.openBabySettings, { tabs.select(.settings) })
    }

    @ViewBuilder private var content: some View {
        switch tab {
        case .home:
            HomeView(
                store: store,
                openFeed: { sheet = .feed },
                openPredictedFeed: { sheet = .predictedFeed($0) },
                openAsleep: { sheet = .asleep },
                openAwake: openAwakeSheet,
                openDecision: { follow in
                    switch follow { case .asleep: sheet = .asleep; case .awake(let c): sheet = .awake(c); case .feed: sheet = .feed }
                },
                openChat: { text in store.chatDraft = text; tabs.select(.chat) },
                openSettings: { tabs.select(.settings) }
            )
            .environment(\.tabActive, tabs.isActive(.home))
            .environment(\.statsHandoff, tabs.statsHandoff)
            .environment(\.homeRetap, tabs.homeRetap)
        case .chat:
            PadChatPage(store: store, openAsleep: { sheet = .asleep }, openAwake: openAwakeSheet, openFeed: { sheet = .feed },
                        openStir: { sheet = .stir(store.home.openSleep?.id) }) {
                ChatView(store: store).environment(\.inTab, true)
            }
            .environment(\.tabActive, tabs.isActive(.chat))
        case .stats:
            // kept alive behind the other rail items: computed only while it is the one shown
            StatsView(store: store, active: tabs.isActive(.stats),
                      babyChip: { BabyChip(store: store, onSwitch: { _ in }, openSettings: { tabs.select(.settings) }) })
                .environment(\.tabActive, tabs.isActive(.stats))
        case .history:
            LogListView(store: store).environment(\.inTab, true)
        case .settings:
            SettingsView(api: store.api, onSignOut: onSignOut).environment(\.inTab, true).environment(\.tabActive, tabs.isActive(.settings))
        }
    }
}

/// The iPad's keyboard shortcuts (they show when ⌘ is held on a hardware keyboard).
private struct RootShortcutsView: View {
    let store: AppStore
    @Binding var tabs: TabState
    @Binding var sheet: RootView.Sheet?
    let allowed: (String) -> Bool
    let openAwakeSheet: () -> Void

    var body: some View {
        Group {
            Button("Log") { if allowed("Log") { sheet = .log } }.accessibilityIdentifier("shortcut.log").keyboardShortcut(KeyEquivalent("n"), modifiers: .command)
            Button("Asleep") { if allowed("Asleep") { sheet = .asleep } }.accessibilityIdentifier("shortcut.asleep").keyboardShortcut(KeyEquivalent("s"), modifiers: [.command, .shift])
            Button(PadShortcuts.title(PadShortcuts.item(titled: "Awake")!, wake: WakeKind.of(store.home, now: store.now))) { if allowed("Awake") { openAwakeSheet() } }.accessibilityIdentifier("shortcut.awake").keyboardShortcut(KeyEquivalent("w"), modifiers: [.command, .shift])
            Button("Home") { tabs.tap(.home) }.accessibilityIdentifier("shortcut.home").keyboardShortcut(KeyEquivalent("1"), modifiers: .command)
            Button("Chat") { tabs.select(.chat) }.accessibilityIdentifier("shortcut.chat").keyboardShortcut(KeyEquivalent("2"), modifiers: .command)
            Button("Log list") { tabs.select(.history) }.accessibilityIdentifier("shortcut.loglist").keyboardShortcut(KeyEquivalent("3"), modifiers: .command)
            Button("Settings") { tabs.select(.settings) }.accessibilityIdentifier("shortcut.settings").keyboardShortcut(KeyEquivalent("4"), modifiers: .command)
        }
        .frame(width: 0, height: 0).opacity(0).accessibilityHidden(true)
    }
}

private struct RootSheetContent: View {
    let store: AppStore
    let sheet: RootView.Sheet
    let regular: Bool

    var body: some View {
        Group {
            switch sheet {
            case .log: LogSheet(store: store).formSheet()
            case .logEntry(let r): LogSheet(store: store, startRoute: r).logFormSheet(regular: regular)
            case .feed: LogSheet(store: store, startRoute: .feed).logFormSheet(regular: regular)
            case .predictedFeed(let f): LogSheet(store: store, startRoute: .feed, prefill: f).logFormSheet(regular: regular)
            case .asleep: AsleepConfirmSheet(store: store).formSheet()
            case .awake(let c): AwakeConfirmSheet(store: store, confirm: c).formSheet()
            case .openSleep(let a): OpenSleepSheet(store: store, ask: a).formSheet()
            case .stir(let id): StirDetailsSheet(store: store, sleepID: id).formSheet()
            }
        }
        .liveActivityReadout()   // LUL-84: the UI tests' readout, under the sheet too (debug builds only)
        // a Live Activity link for another baby switches the baby under an open sheet: it starts again, for that baby
        .id(store.currentBabyID)
    }
}

private struct RootGeometryModifier: ViewModifier {
    let launchReady: Bool
    let scenePhase: ScenePhase
    let hasLayoutProbe: Bool
    @Binding var verticalBarEdge: Int
    @Binding var launchGate: RootLaunchGate
    @Binding var geometry: WindowGeometryFreeze

    func body(content: Content) -> some View {
        content
            .animation(nil, value: launchReady)
            .background {
                VerticalBarEdgeReader(edge: $verticalBarEdge, scenePhase: scenePhase) { reported, hasWindow, _ in
                    var updated = launchGate
                    updated.receiveEdgeReport(reported: reported, hasWindow: hasWindow)
                    if updated != launchGate { launchGate = updated }
                }
                .allowsHitTesting(false)
            }
            // LUL-155: measure the window's size and container safe area ignoring the keyboard so opening the software keyboard
            // never shrinks `windowSize` (which could flip `LayoutMode` on 13" iPad portrait or `cornerFlow` on unfolded Duo portrait)
            // or replaces `windowSafeInsets.bottom` with the keyboard height.
            .background {
                Color.clear
                    .onGeometryChange(for: CGSize.self) { $0.size } action: { next in
                        geometry.receiveSize(next)
                        var updated = launchGate
                        updated.receiveWindowSize(geometry.activeSize)
                        if updated != launchGate {
                            var t = Transaction()
                            t.disablesAnimations = true
                            withTransaction(t) { launchGate = updated }
                        }
                    }
                    .onGeometryChange(for: EdgeInsets.self) { $0.safeAreaInsets } action: { geometry.receiveSafeInsets($0) }
                    .ignoresSafeArea(.keyboard)
                    .allowsHitTesting(false)
            }
            .task(id: launchGate.needsFallbackTimer) {
                if hasLayoutProbe { return }
                guard launchGate.needsFallbackTimer else { return }
                try? await Task.sleep(for: RootLaunchGate.fallbackTimeout)
                guard !Task.isCancelled, !launchGate.edgeResolved else { return }
                var t = Transaction()
                t.disablesAnimations = true
                withTransaction(t) { launchGate.markTimedOut() }
            }
    }
}

private struct RootEnvironmentModifier: ViewModifier {
    let windowSize: CGSize
    let windowSafeInsets: EdgeInsets
    let layoutMode: LayoutMode
    let cornerFlow: Bool
    let usesVerticalBar: Bool
    let showsLeftRail: Bool
    let railWidth: Double

    func body(content: Content) -> some View {
        content
            .environment(\.headerTop, EdgeMargins.top(safeTop: windowSafeInsets.top, mode: layoutMode, cornerFlow: cornerFlow))
            .environment(\.topRightStatusClearance, LayoutMode.topRightStatusClearance(cornerFlow: cornerFlow, safeTop: windowSafeInsets.top))
            .environment(\.windowSafeInsets, windowSafeInsets)
            .overlay { SafeAreaProbe() }
            .environment(\.layoutMode, layoutMode)
            .environment(\.verticalBarInUse, usesVerticalBar)
            .environment(\.contentWidth, LayoutMode.contentWidth(windowWidth: Double(windowSize.width), showsLeftRail: showsLeftRail, railWidth: railWidth))
            .background(Backdrop())
    }
}

private struct RootObserversModifier: ViewModifier {
    let store: AppStore
    @Binding var tabs: TabState
    let startTab: RootView.Tab
    let layoutMode: LayoutMode
    let presentationOpen: Bool
    let onConnectRatingPrompt: () -> Void

    func body(content: Content) -> some View {
        content
            .onAppear { tabs.select(startTab); tabs.fit(layoutMode); onConnectRatingPrompt() }
            // the rating prompt waits for a calm moment on Home: another tab or a sheet cancels it
            .onChange(of: tabs.current) { _, t in AppEnvironment.shared.ratingPrompt.setOnHome(t == .home) }
            .onChange(of: presentationOpen) { _, open in AppEnvironment.shared.ratingPrompt.presentationChanged(open: open) }
            // Stats is a rail destination: without the rail (a narrow window) it is Home's first page, so Home shows
            .onChange(of: layoutMode) { _, m in tabs.fit(m) }
            // only a change of state changes the tint: a 1.2 s cross-fade (0.3 s with Reduce Motion)
            .onChange(of: StateTint(home: store.home)) { _, tint in TintState.shared.set(tint, animated: true) }
    }
}

private struct RootNotificationsModifier: ViewModifier {
    let store: AppStore
    @Binding var tabs: TabState
    @Binding var sheet: RootView.Sheet?
    @Binding var keyboardUp: Bool

    func body(content: Content) -> some View {
        content
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in keyboardUp = true }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in keyboardUp = false }
            .onReceive(NotificationCenter.default.publisher(for: NotificationRouting.openHome)) { _ in tabs.openHome() }
            .onReceive(NotificationCenter.default.publisher(for: NotificationRouting.openPredictedFeed)) { n in
                let row = n.userInfo?["rowId"] as? String
                if let p = store.feedPredictions.first(where: { $0.id == row }) {
                    let milk = LogPrefs.openingMilk(last: store.prefs.savedLastMilk, feedingTypes: store.baby?.feedingTypes ?? [])
                    sheet = .predictedFeed(FeedPrefill(prediction: p, now: store.now, lastMilk: milk, suggestedSide: p.suggestedSide))
                } else { sheet = .feed }
            }
            .onReceive(NotificationCenter.default.publisher(for: NotificationRouting.openLogSleep)) { _ in sheet = .logEntry(.sleep) }
            // closing a sheet that a decision button opened without confirming it drops that choice: the banner stays
            .onChange(of: store.openSleepAsk) { _, a in
                guard let a else { return }
                sheet = .openSleep(a)
                // The sheet reports when it appears. If it never did, the presentation was dropped (a tab's own sheet was still closing):
                // the store closes the root's sheet and presents the ask again, leaving the ask and a pending decision alone meanwhile.
                Task {
                    await store.presentOpenSleepAsk(a, present: { show in sheet = show ? .openSleep(a) : nil }, wait: { try? await Task.sleep(for: $0) })
                }
            }
    }
}

private struct RootPresentationsModifier: ViewModifier {
    let store: AppStore
    @Binding var sheet: RootView.Sheet?
    let regular: Bool

    func body(content: Content) -> some View {
        content
            .sheet(item: $sheet, onDismiss: { store.rootSheetDismissed() }) { s in
                RootSheetContent(store: store, sheet: s, regular: regular)
            }
    }
}

private struct RootLifecycleModifier: ViewModifier {
    let store: AppStore
    let scenePhase: ScenePhase
    @Binding var geometry: WindowGeometryFreeze
    let onRequestPush: @MainActor () async -> Void
    #if DEBUG
    @Environment(\.layoutProbe) private var layoutProbe
    #endif

    func body(content: Content) -> some View {
        content
            .task {
                #if DEBUG
                // LullTests' layout harness (LUL-84): the page's data, and none of the launch's services, prompts or writes (in the unit-test
                // host the app is not the mock: they would reach the real ones and outlive the test)
                if let layoutProbe {
                    layoutProbe(RootView.harnessLaunchProbe, .zero, UUID())
                    await store.refresh(showPlanning: true)
                    return
                }
                #endif
                // The first .active phase change also refreshes; refresh() shares one pull between callers.
                await store.refresh(showPlanning: true)
                await AppEnvironment.shared.liveActivities.afterRefresh()
                // A backstop: the sign-in already sent the manifest, but a failed or older registration must not leave the
                // planner without tools.
                await AppEnvironment.shared.registrar.registerManifest()
                await AppEnvironment.shared.family.load()   // the baseline for the joined notice
                AppEnvironment.shared.billing.startListening()
                await AppEnvironment.shared.billing.refreshStatus()
                await onRequestPush()
                await AppEnvironment.shared.remindersHint.refresh()
            }
            // initial: the first .active arms the rating prompt's crash marker (a launch never does, see `launched()`)
            .onChange(of: scenePhase, initial: true) { _, p in AppEnvironment.shared.ratingPrompt.scenePhaseChanged(p) }
            .onChange(of: scenePhase) { _, p in
                if p == .active {
                    var t = Transaction()
                    t.disablesAnimations = true
                    withTransaction(t) { geometry.scenePhaseChanged(p) }
                } else {
                    geometry.scenePhaseChanged(p)
                }
                #if DEBUG
                if layoutProbe != nil { return }   // LullTests' layout harness: no launch or resume work (above)
                #endif
                if p == .background { store.pauseRetries() }
                if p == .active { Task { await AppEnvironment.shared.remindersHint.refresh() }; Task { AppEnvironment.shared.rescheduleBackupNudges(); AppEnvironment.shared.reschedulePrepareReminders() }; Task { await store.resumeRetries(); await store.refresh(showPlanning: true); await AppEnvironment.shared.family.load(); await AppEnvironment.shared.reconcileDeliveredPrepareReminders(pullOtherBabies: true); await AppEnvironment.shared.liveActivities.afterRefresh(); await AppEnvironment.shared.billing.refreshStatus(); await AppEnvironment.shared.registrar.retryIfNeeded(); await AppEnvironment.shared.registrar.registerManifest() } }
            }
    }
}
