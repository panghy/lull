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

    private func bind(_ v: Probe) {
        let phase = scenePhase
        v.onChange = { e, hasWindow, isActive in
            DispatchQueue.main.async {
                let next = VerticalBar.resolvedEdge(current: edge, reported: e, hasWindow: hasWindow, isActive: isActive)
                guard edge != next else { return }
                if phase == .active {
                    var t = Transaction()
                    t.disablesAnimations = true
                    withTransaction(t) { edge = next }
                } else {
                    edge = next
                }
            }
        }
    }

    func makeUIView(context: Context) -> Probe {
        let v = Probe()
        bind(v)
        return v
    }
    func updateUIView(_ v: Probe, context: Context) {
        bind(v)
        v.report()
    }

    final class Probe: UIView {
        /// 0 unspecified, 1 leading, 2 trailing (`UIVerticalBarEdge`), plus window attachment and foreground-active state.
        var onChange: ((Int, Bool, Bool) -> Void)?
        override init(frame: CGRect) { super.init(frame: frame); isUserInteractionEnabled = false; isAccessibilityElement = false }
        required init?(coder: NSCoder) { fatalError() }
        func report() {
            if let e = VerticalBar.debugEdge { onChange?(e, true, true); return }
            let reported: Int
            if #available(iOS 27.1, *) { reported = Int(traitCollection.verticalBarEdge.rawValue) } else { reported = 0 }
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
