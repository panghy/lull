import SwiftUI
import UIKit

/// The folded iPhone Duo's outer display has a system vertical bar at one edge (iOS 27.1 and later). The system hosts tab bars and toolbar
/// items there, so the compact layout uses a real `TabView` as its navigation when the window has one, and the floating bar everywhere else.
enum VerticalBar {
    /// The tabs in the vertical bar: the floating bar's four places. (Stats is Home's leftmost page on the compact layout.)
    static let tabs: [RootView.Tab] = [.home, .chat, .history, .settings]
    /// The tab shown for a selection: a Stats selection (made in a rail layout) shows Home here.
    static func shown(_ t: RootView.Tab) -> RootView.Tab { tabs.contains(t) ? t : .home }
    static func title(_ t: RootView.Tab) -> String { NavRail.items.first { $0.tab == t }?.title ?? "" }

    /// Whether the system gives this window a vertical bar: the compact layout, with an edge chosen.
    static func isAvailable(layout: LayoutMode, edge: Int) -> Bool {
        #if DEBUG
        if ProcessInfo.processInfo.environment["LULL_VERTICAL_BAR"] == "0" { return false }
        #endif
        return layout == .compact && edge != 0
    }
}

private struct VerticalBarInUseKey: EnvironmentKey { static let defaultValue = false }
extension EnvironmentValues {
    /// Whether the system's vertical bar is in use (the folded iPhone Duo's compact layout).
    var verticalBarInUse: Bool {
        get { self[VerticalBarInUseKey.self] }
        set { self[VerticalBarInUseKey.self] = newValue }
    }
}

/// An invisible view that reports the trait collection's `verticalBarEdge` (the system gives it no SwiftUI environment value).
struct VerticalBarEdgeReader: UIViewRepresentable {
    @Binding var edge: Int
    func makeUIView(context: Context) -> Probe { let v = Probe(); v.onChange = { e in DispatchQueue.main.async { if edge != e { edge = e } } }; return v }
    func updateUIView(_ v: Probe, context: Context) { v.onChange = { e in DispatchQueue.main.async { if edge != e { edge = e } } }; v.report() }

    final class Probe: UIView {
        /// 0 unspecified, 1 leading, 2 trailing (`UIVerticalBarEdge`)
        var onChange: ((Int) -> Void)?
        override init(frame: CGRect) { super.init(frame: frame); isUserInteractionEnabled = false; isAccessibilityElement = false }
        required init?(coder: NSCoder) { fatalError() }
        func report() {
            if #available(iOS 27.1, *) { onChange?(Int(traitCollection.verticalBarEdge.rawValue)) } else { onChange?(0) }
        }
        override func didMoveToWindow() { super.didMoveToWindow(); report() }
        override func layoutSubviews() { super.layoutSubviews(); report() }
        override func traitCollectionDidChange(_ previous: UITraitCollection?) { super.traitCollectionDidChange(previous); report() }
    }
}

/// The compact layout's navigation in the vertical bar: a real `TabView` (the system draws the bar) with the + as its toolbar's prominent
/// action. Each tab's page is the tab's own content, so a tab keeps its state while the others are shown; folding or unfolding the phone
/// changes the layout and builds the pages again.
struct VerticalBarTabs<Content: View, Sky: View>: View {
    @Binding var selection: RootView.Tab
    var openLog: () -> Void
    @ViewBuilder var sky: (RootView.Tab) -> Sky
    @ViewBuilder var content: (RootView.Tab) -> Content

    private func title(_ t: RootView.Tab) -> String { VerticalBar.title(t) }

    var body: some View {
        TabView(selection: Binding(get: { VerticalBar.shown(selection) }, set: { selection = $0 })) {
            ForEach(VerticalBar.tabs, id: \.self) { t in
                Tab(title(t), systemImage: TabBarView.icons(t).off, value: t) {
                    NavigationStack {
                        ZStack { sky(t); content(t) }
                            .containerBackground(.clear, for: .navigation)
                            .toolbar(t == .history || t == .settings ? .automatic : .hidden, for: .navigationBar)
                            .toolbar {
                                ToolbarItem(placement: .bottomBar) {
                                    // the shared light glass look (the accent at the shared tint, a light label) on the system's prominent glass
                                    // style: a custom glass effect is not moved into the vertical bar (the + stayed on the page)
                                    Button { Haptics.tap(); openLog() } label: { Image(systemName: "plus") }
                                        .buttonStyle(.glassProminent).tint(Theme.accent.opacity(ButtonGlass.tint)).foregroundStyle(Theme.text)
                                        // each tab has its own + in the tree; only the shown tab's is "logButton"
                                        .accessibilityLabel("Log").accessibilityIdentifier(VerticalBar.shown(selection) == t ? "logButton" : "logButton.\(t.rawValue)")
                                }
                            }
                    }
                }
                .accessibilityIdentifier("tab.\(t.rawValue)")
            }
        }
        .verticalBarAutomatic()
        .tint(Theme.accent)
    }
}

private extension View {
    /// The system decides whether the vertical bar is used (iOS 27.1 and later); earlier systems have none.
    @ViewBuilder func verticalBarAutomatic() -> some View {
        if #available(iOS 27.1, *) { self.toolbarVerticalBehavior(.automatic) } else { self }
    }
}
