import SwiftUI
import UIKit

/// The iPhone Duo has a system vertical bar at one edge (iOS 27.1 and later) folded, and unfolded in landscape. The system hosts tab bars
/// and toolbar items there, so the app uses a real `TabView` as its navigation whenever the window has one (LUL-2: in the rail layout too,
/// instead of drawing its own rail beside the system's empty bar), and the floating bar or the rail everywhere else.
enum VerticalBar {
    /// The tabs in the vertical bar. Folded (compact): the floating bar's four places, Stats being Home's leftmost page. Unfolded in
    /// landscape (no Home paging): Stats too, one tap away.
    static func tabs(for mode: LayoutMode) -> [RootView.Tab] {
        mode == .compact ? [.home, .chat, .history, .settings] : [.home, .stats, .chat, .history, .settings]
    }
    /// The tab shown for a selection: a Stats selection shows Home where Stats is not a tab.
    static func shown(_ t: RootView.Tab, mode: LayoutMode) -> RootView.Tab { tabs(for: mode).contains(t) ? t : .home }
    static func title(_ t: RootView.Tab) -> String { NavRail.items.first { $0.tab == t }?.title ?? "" }

    /// Whether the system gives this window a vertical bar: an edge is chosen, whatever the layout.
    static func isAvailable(layout: LayoutMode, edge: Int) -> Bool {
        #if DEBUG
        if ProcessInfo.processInfo.environment["LULL_VERTICAL_BAR"] == "0" { return false }
        #endif
        return edge != 0
    }

    /// LUL-144: ignores transient `0` (`unspecified`) reports while detached from a window or not foreground-active, keeping the last known
    /// edge so background snapshot transitions do not tear down `VerticalBarTabs`.
    static func resolvedEdge(current: Int, reported: Int, hasWindow: Bool, isActive: Bool) -> Int {
        if reported != 0 { return reported }
        if current != 0 && (!hasWindow || !isActive) { return current }
        return 0
    }

    /// Whether this OS version can host a system vertical bar (`UIVerticalBarEdge`, iOS 27.1+).
    static var platformSupportsVerticalBar: Bool {
        if #available(iOS 27.1, *) { return true }
        return false
    }

    /// LUL-148: synchronously reads the vertical bar's edge before `RootView`'s first paint so folded iPhone Duo cold launches never
    /// briefly mount the non-bar `TabBarView` branch before `VerticalBarEdgeReader` fires.
    @MainActor
    static func initialEdge() -> Int {
        #if DEBUG
        if ProcessInfo.processInfo.environment["LULL_VERTICAL_BAR"] == "0" { return 0 }
        if let e = debugEdge { return e }
        #endif
        if #available(iOS 27.1, *) {
            for scene in UIApplication.shared.connectedScenes {
                guard let windowScene = scene as? UIWindowScene else { continue }
                if let keyEdge = windowScene.windows.first(where: \.isKeyWindow)?.traitCollection.verticalBarEdge.rawValue,
                   keyEdge != 0 {
                    return Int(keyEdge)
                }
                let sceneEdge = Int(windowScene.traitCollection.verticalBarEdge.rawValue)
                if sceneEdge != 0 { return sceneEdge }
                if let anyWindowEdge = windowScene.windows.lazy.map({ Int($0.traitCollection.verticalBarEdge.rawValue) }).first(where: { $0 != 0 }) {
                    return anyWindowEdge
                }
            }
            let currentEdge = Int(UITraitCollection.current.verticalBarEdge.rawValue)
            if currentEdge != 0 { return currentEdge }
        }
        return 0
    }

    /// LULL_VERTICAL_BAR_EDGE=1|2 (debug builds on the mock server only): the edge the reader reports, so a simulator without the Duo's
    /// runtime can stand in for it (with LULL_WINDOW and LULL_SAFE_TRAILING).
    static var debugEdge: Int? {
        #if DEBUG
        if AppEnvironment.shared.isMock, let e = ProcessInfo.processInfo.environment["LULL_VERTICAL_BAR_EDGE"].flatMap(Int.init) { return e }
        #endif
        return nil
    }
}

private struct VerticalBarInUseKey: EnvironmentKey { static let defaultValue = false }
extension EnvironmentValues {
    /// Whether the system's vertical bar is in use (the iPhone Duo folded, or unfolded in landscape).
    var verticalBarInUse: Bool {
        get { self[VerticalBarInUseKey.self] }
        set { self[VerticalBarInUseKey.self] = newValue }
    }
}

/// An invisible view that reports the trait collection's `verticalBarEdge` (the system gives it no SwiftUI environment value).
/// Receiving `scenePhase` guarantees SwiftUI calls `updateUIView` -> `report()` on `.inactive -> .active`, clearing a stale edge if the Duo
/// unfolded to portrait while backgrounded.
struct VerticalBarEdgeReader: UIViewRepresentable {
    @Binding var edge: Int
    var scenePhase: ScenePhase = .active
    /// LUL-148: notified on each probe report `(reported, hasWindow, isActive)` so `RootLaunchGate` can mark the edge resolved even
    /// when the resolved edge is `0` (ordinary iPhones on iOS 27.1+).
    var onReport: (@MainActor (_ reported: Int, _ hasWindow: Bool, _ isActive: Bool) -> Void)? = nil

    @MainActor final class Coordinator {
        var edge: Binding<Int>
        var onReport: (@MainActor (Int, Bool, Bool) -> Void)?

        init(edge: Binding<Int>, onReport: (@MainActor (Int, Bool, Bool) -> Void)?) {
            self.edge = edge
            self.onReport = onReport
        }

        func handleReport(reported: Int, hasWindow: Bool, isActive: Bool) {
            Task { @MainActor [weak self] in
                guard let self else { return }
                let current = self.edge.wrappedValue
                let next = VerticalBar.resolvedEdge(current: current, reported: reported, hasWindow: hasWindow, isActive: isActive)
                var t = Transaction()
                t.disablesAnimations = true
                withTransaction(t) {
                    if current != next {
                        self.edge.wrappedValue = next
                    }
                    self.onReport?(reported, hasWindow, isActive)
                }
            }
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(edge: $edge, onReport: onReport)
    }

    func makeUIView(context: Context) -> Probe {
        let v = Probe()
        let coordinator = context.coordinator
        v.onChange = { [weak coordinator] reported, hasWindow, isActive in
            coordinator?.handleReport(reported: reported, hasWindow: hasWindow, isActive: isActive)
        }
        return v
    }

    func updateUIView(_ v: Probe, context: Context) {
        context.coordinator.edge = $edge
        context.coordinator.onReport = onReport
        v.report()
    }

    final class Probe: UIView {
        /// 0 unspecified, 1 leading, 2 trailing (`UIVerticalBarEdge`), plus window attachment and foreground-active state.
        var onChange: ((Int, Bool, Bool) -> Void)?
        override init(frame: CGRect) { super.init(frame: frame); isUserInteractionEnabled = false; isAccessibilityElement = false }
        required init?(coder: NSCoder) { fatalError() }
        func report() {
            #if DEBUG
            if ProcessInfo.processInfo.environment["LULL_VERTICAL_BAR"] == "0" { onChange?(0, true, true); return }
            #endif
            if let e = VerticalBar.debugEdge { onChange?(e, true, true); return }
            let reported: Int
            if #available(iOS 27.1, *) {
                let viewEdge = Int(traitCollection.verticalBarEdge.rawValue)
                if viewEdge != 0 {
                    reported = viewEdge
                } else if let winEdge = window.map({ Int($0.traitCollection.verticalBarEdge.rawValue) }), winEdge != 0 {
                    reported = winEdge
                } else if let sceneEdge = window?.windowScene.map({ Int($0.traitCollection.verticalBarEdge.rawValue) }), sceneEdge != 0 {
                    reported = sceneEdge
                } else {
                    reported = 0
                }
            } else {
                reported = 0
            }
            let hasWindow = window != nil
            let isActive = window?.windowScene?.activationState == .foregroundActive
            onChange?(reported, hasWindow, isActive)
        }
        override func didMoveToWindow() { super.didMoveToWindow(); report() }
        override func layoutSubviews() { super.layoutSubviews(); report() }
        override func traitCollectionDidChange(_ previous: UITraitCollection?) { super.traitCollectionDidChange(previous); report() }
    }
}

/// The navigation in the vertical bar (folded, or unfolded in landscape): a real `TabView` (the system draws the bar) with the + as its toolbar's prominent
/// action. Each tab's page is the tab's own content, so a tab keeps its state while the others are shown; folding or unfolding the phone
/// changes the layout and builds the pages again.
struct VerticalBarTabs<Content: View, Sky: View>: View {
    @Binding var selection: RootView.Tab
    /// Folded (compact) or unfolded in landscape (rail, wide): which tabs the bar has (`VerticalBar.tabs(for:)`).
    var mode: LayoutMode = .compact
    var openLog: () -> Void
    /// The + Log panel as a popover from the + (beside the rail layouts), and its content.
    var logPopover: Binding<Bool> = .constant(false)
    var logPanel: () -> AnyView = { AnyView(EmptyView()) }
    @ViewBuilder var sky: (RootView.Tab) -> Sky
    @ViewBuilder var content: (RootView.Tab) -> Content

    private func title(_ t: RootView.Tab) -> String { VerticalBar.title(t) }

    var body: some View {
        TabView(selection: Binding(get: { VerticalBar.shown(selection, mode: mode) }, set: { selection = $0 })) {
            ForEach(VerticalBar.tabs(for: mode), id: \.self) { t in
                Tab(title(t), systemImage: TabBarView.icons(t).off, value: t) {
                    NavigationStack {
                        ZStack { sky(t); content(t) }
                            .containerBackground(.clear, for: .navigation)
                            .toolbar(t == .history || t == .settings ? .automatic : .hidden, for: .navigationBar)
                            .toolbar {
                                // LUL-30: the system's vertical bar collects every page's bottom-bar items (a hidden tab's too, and the
                                // pages built again when the Duo folds or unfolds), so only the shown tab contributes the one +
                                if VerticalBar.shown(selection, mode: mode) == t {
                                    ToolbarItem(placement: .bottomBar) {
                                        // the shared light glass look (the accent at the shared tint, a light label) on the system's prominent glass
                                        // style: a custom glass effect is not moved into the vertical bar (the + stayed on the page)
                                        Button { Haptics.tap(); openLog() } label: { Image(systemName: "plus") }
                                            .buttonStyle(.glassProminent).tint(Theme.accent.opacity(ButtonGlass.tint)).foregroundStyle(Theme.text)
                                            .popover(isPresented: logPopover, arrowEdge: .trailing) { logPanel() }
                                            .accessibilityLabel("Log").accessibilityIdentifier("logButton")
                                    }
                                }
                            }
                    }
                }
                .accessibilityIdentifier("tab.\(t.rawValue)")
            }
        }
        .verticalBarAutomatic()
        .tint(Theme.accent)
        // the + (and its popover) belong to the shown tab: a programmatic tab switch or a fold/unfold must not leave the popover binding set
        .onChange(of: VerticalBar.shown(selection, mode: mode)) { if logPopover.wrappedValue { logPopover.wrappedValue = false } }
        .onChange(of: mode) { if logPopover.wrappedValue { logPopover.wrappedValue = false } }
    }
}

private extension View {
    /// The system decides whether the vertical bar is used (iOS 27.1 and later); earlier systems have none.
    @ViewBuilder func verticalBarAutomatic() -> some View {
        if #available(iOS 27.1, *) { self.toolbarVerticalBehavior(.automatic) } else { self }
    }
}
