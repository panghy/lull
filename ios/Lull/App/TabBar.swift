import SwiftUI
import UserNotifications

/// Set by the tab bar's pages: they are not sheets, so they have no Done button.
private struct InTabKey: EnvironmentKey { static let defaultValue = false }
private struct TabActiveKey: EnvironmentKey { static let defaultValue = true }
private struct StatsHandoffKey: EnvironmentKey { static let defaultValue = 0 }
private struct HomeRetapKey: EnvironmentKey { static let defaultValue = 0 }
extension EnvironmentValues {
    /// False for a tab that is kept alive but not the one shown. A page reloads when it becomes active again.
    var tabActive: Bool {
        get { self[TabActiveKey.self] }
        set { self[TabActiveKey.self] = newValue }
    }
    /// `TabState.statsHandoff`: Home's pager turns to its Stats page when it goes up.
    var statsHandoff: Int {
        get { self[StatsHandoffKey.self] }
        set { self[StatsHandoffKey.self] = newValue }
    }
    /// `TabState.homeRetap`: Home goes back to the ring when it goes up.
    var homeRetap: Int {
        get { self[HomeRetapKey.self] }
        set { self[HomeRetapKey.self] = newValue }
    }
    var inTab: Bool {
        get { self[InTabKey.self] }
        set { self[InTabKey.self] = newValue }
    }
}

/// Which tab is showing, and which have been opened: a tab that was opened stays alive (its draft, its Settings state, its scroll).
struct TabState: Equatable {
    var current: RootView.Tab = .home
    private(set) var alive: Set<RootView.Tab> = [.home]
    mutating func select(_ t: RootView.Tab) { current = t; alive.insert(t) }
    func isActive(_ t: RootView.Tab) -> Bool { current == t }
    /// Goes up when Stats left the rail for Home (a narrowing window): Home then shows its Stats page, not the ring.
    private(set) var statsHandoff = 0
    /// Without the rail Stats is not a tab (it is Home's first page): Home shows instead, on its Stats page.
    mutating func fit(_ mode: LayoutMode) {
        guard !mode.usesRail && current == .stats else { return }
        select(.home); statsHandoff += 1
    }
    /// Goes up when Home is tapped while it already shows (in the tab bar, the rail or with ⌘1): Home goes back to the ring.
    private(set) var homeRetap = 0
    /// A tab chosen by the person: it is selected, and Home chosen again while it shows also asks Home to go back to the ring. Coming to
    /// Home from another tab only selects it (Home keeps the page it was on).
    mutating func tap(_ t: RootView.Tab) {
        if t == .home && current == .home { homeRetap += 1 }
        select(t)
    }
    /// A notification tap: the decision it is about is on Home.
    mutating func openHome() { select(.home) }
}

enum NotificationRouting {
    /// A tap on a banner or on one of its buttons opens Home; swiping the notification away does not.
    static func opensHome(actionID: String) -> Bool { actionID != UNNotificationDismissActionIdentifier }
    static let openHome = Notification.Name("lull.openHome")
    /// A Live Activity's Log feed (a predicted bottle with no amount): the Feeding card of that prediction (`userInfo["rowId"]`).
    static let openPredictedFeed = Notification.Name("lull.openPredictedFeed")
    /// A Live Activity's Log Actual on an overdue put-down: the Sleep entry, to log when the sleep really began.
    static let openLogSleep = Notification.Name("lull.openLogSleep")
}

/// Home, Chat, a big + (the Log sheet), History, Settings. Icons only.
struct TabBarView: View {
    @Binding var selection: RootView.Tab
    var openLog: () -> Void
    /// The + Log panel as a popover from the + (the iPad), and its content.
    var logPopover: Binding<Bool> = .constant(false)
    var logPanel: () -> AnyView = { AnyView(EmptyView()) }
    /// Labels under the icons on the iPad in portrait.
    @Environment(\.layoutMode) private var layoutMode

    @Namespace private var glass

    /// Two glass pills (Home, Chat | History, Settings) and a tinted + between them, in one container so they blend and morph together.
    var body: some View {
        GlassEffectContainer(spacing: 12) {
            HStack(spacing: 12) {
                HStack(spacing: 0) { item(.home, "house", "Home"); item(.chat, "bubble.left", "Chat") }
                    .padding(.horizontal, 6).frame(height: 56)
                    .background(Capsule().fill(Theme.bg.opacity(ButtonGlass.shade > 0 ? ButtonGlass.ios27ChromeScrim : 0)))
                    .glassEffect(GlassRole.plain.glass, in: .capsule)
                    .background(Capsule().fill(Theme.bg.opacity(ButtonGlass.shade > 0 ? ButtonGlass.ios27BackdropShield : 0)))
                    .glassEffectID("left", in: glass)
                Button { Haptics.tap(); openLog() } label: {
                    Image(systemName: "plus").font(.system(size: 26, weight: .semibold)).frame(width: 56, height: 56)
                }
                .plusButtonGlass()
                .popover(isPresented: logPopover, arrowEdge: .bottom) { logPanel() }
                .glassEffectID("plus", in: glass)
                .accessibilityLabel("Log").accessibilityIdentifier("logButton")
                HStack(spacing: 0) { item(.history, "clock.arrow.circlepath", "History"); item(.settings, "gearshape", "Settings") }
                    .padding(.horizontal, 6).frame(height: 56)
                    .background(Capsule().fill(Theme.bg.opacity(ButtonGlass.shade > 0 ? ButtonGlass.ios27ChromeScrim : 0)))
                    .glassEffect(GlassRole.plain.glass, in: .capsule)
                    .background(Capsule().fill(Theme.bg.opacity(ButtonGlass.shade > 0 ? ButtonGlass.ios27BackdropShield : 0)))
                    .glassEffectID("right", in: glass)
            }
        }
        .padding(.horizontal, 16).padding(.bottom, 4)
    }

    /// The symbol for a tab, unselected and selected. Not every symbol has a .fill: these names all exist, and the weight is the same.
    static func icons(_ t: RootView.Tab) -> (off: String, on: String) {
        switch t {
        case .home: ("house", "house.fill")
        case .stats: ("chart.bar", "chart.bar.fill")
        case .chat: ("bubble.left", "bubble.left.fill")
        case .history: ("clock.arrow.circlepath", "clock.arrow.circlepath")
        case .settings: ("gearshape", "gearshape.fill")
        }
    }
    static let iconWeight = Font.Weight.regular

    private func item(_ t: RootView.Tab, _ icon: String, _ label: String) -> some View {
        Button { selection = t } label: {
            VStack(spacing: 2) {
                Image(systemName: selection == t ? Self.icons(t).on : Self.icons(t).off).font(.system(size: 22, weight: Self.iconWeight))
            }
            .foregroundStyle(selection == t ? Theme.accent : Theme.textDim).frame(maxWidth: .infinity, minHeight: 50)
        }
        .hoverEffect(.highlight)
        .accessibilityLabel(label).accessibilityAddTraits(selection == t ? .isSelected : [])
        .accessibilityShowsLargeContentViewer { Image(systemName: Self.icons(t).off); Text(label) }
        .accessibilityIdentifier("tab.\(t.rawValue)")
    }
}
