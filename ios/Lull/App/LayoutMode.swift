import SwiftUI

/// The layout, chosen from the window's size (not the device), so Split View and Stage Manager windows behave too.
/// - `compact`, under 600 points wide: the iPhone layout (also the folded iPhone Duo's outer display).
/// - `rail`, every other window (the unfolded iPhone Duo's 669 x 951 and 951 x 669, an iPad in portrait, an iPad at half width): the side
///   rail and the whole window for the content, one column, or two when the content area is 720 points or more. No Home paging.
/// - `wide`, 1000 points or more and wider than tall: the rail and two columns (the iPad in landscape).
enum LayoutMode: Equatable {
    case compact, wide, rail

    static func pick(size: CGSize) -> LayoutMode {
        if size.width < 600 { return .compact }
        if size.width >= 1000 && size.width > size.height { return .wide }
        return .rail
    }

    /// The left rail (Home, Chat, Log, Settings and the + at its foot) instead of the floating bar.
    var usesRail: Bool { self == .wide || self == .rail }
    /// The rail beside a window with no safe area on its left: `NavRailMetrics`' 16 pt, the 76 pt pill and 6 pt (LUL-2). In a 951 pt
    /// window that leaves 853 pt, still a two-pane Home (`homeSecondPaneMinContent`, 844).
    static let railWidth = 98.0

    /// The left rail shows in the rail and wide layouts unless the system's vertical bar (the iPhone Duo, iOS 27.1) or the phone's
    /// bottom-right dock carries the navigation.
    static func showsLeftRail(_ mode: LayoutMode, usesVerticalBar: Bool, usesDock: Bool) -> Bool {
        mode.usesRail && !usesVerticalBar && !usesDock
    }
    /// The page's width: the window (inside its safe area) less the rail where the rail shows.
    static func contentWidth(windowWidth: Double, showsLeftRail: Bool, railWidth: Double) -> Double {
        windowWidth - (showsLeftRail ? railWidth : 0)
    }
    /// A fallback for a phone in a rail layout in landscape with no vertical bar (the Duo always has one there): the tabs and the + dock
    /// at the bottom right, where the thumb is, rather than a rail. Never on the iPad.
    /// `forced`: the debug switch (LULL_FORCE_PHONE_DOCK) that shows the dock on any device, for the UI tests (a phone simulator cannot
    /// show a rail-wide window); still never in the phone layout or with the vertical bar.
    static func usesBottomRightPhoneDock(mode: LayoutMode, idiom: UIUserInterfaceIdiom, isLandscape: Bool, usesVerticalBar: Bool, forced: Bool = false) -> Bool {
        if forced { return mode.usesRail && !usesVerticalBar }
        return idiom == .phone && mode.usesRail && isLandscape && !usesVerticalBar
    }
    /// LULL_FORCE_PHONE_DOCK=1 (debug builds on the mock server only).
    static var phoneDockForced: Bool {
        #if DEBUG
        return AppEnvironment.shared.isMock && ProcessInfo.processInfo.environment["LULL_FORCE_PHONE_DOCK"] == "1"
        #else
        return false
        #endif
    }
    /// LUL-42: the unfolded Duo in portrait (a phone, a rail layout, no vertical bar) reports a tall top safe area (~60 pt) for the status
    /// cluster in the top-right corner only; the top-left is empty. There the rail and the headers reclaim it and start 16 pt from the edge.
    /// Never on an ordinary iPhone (compact), the folded Duo or the Duo in landscape (the vertical bar), or any iPad.
    static func usesTopLeftCornerFlow(mode: LayoutMode, idiom: UIUserInterfaceIdiom, isPortrait: Bool, usesVerticalBar: Bool, safeTop: CGFloat) -> Bool {
        idiom == .phone && mode == .rail && isPortrait && !usesVerticalBar && safeTop >= 44
    }
    /// The top-right status cluster (time, signal, battery) of the unfolded Duo in portrait, measured from the window's top-right corner:
    /// no trailing control may sit in it. `.zero` wherever the corner flow is off.
    static let duoStatusClusterWidth: CGFloat = 170
    static func topRightStatusClearance(cornerFlow: Bool, safeTop: CGFloat) -> CGSize {
        cornerFlow ? CGSize(width: duoStatusClusterWidth, height: max(0, safeTop)) : .zero
    }
    /// The right column of the wide Home (status, actions, timeline).
    static let sideColumnWidth = 340.0

    /// One width rule beside the rail: every screen fills the content area (the window less the rail), and with 720 points or more a
    /// screen that has a second pane shows it, this wide.
    static let secondPaneMinContent = 720.0
    static let secondaryPaneWidth = 340.0
    /// Home's own threshold: its ring column (the content less the 340 pt pane and the page's margins) must be a real ring, at least 420 pt.
    static let homePanePadding = 84.0
    static let homeRingMin = 420.0
    static let homeSecondPaneMinContent = homeRingMin + secondaryPaneWidth + homePanePadding   // 844
    static func homeRingColumn(contentWidth: Double) -> Double { contentWidth - secondaryPaneWidth - homePanePadding }
    /// Beside the rail Home splits only in landscape: a tall portrait screen (the 13 inch iPad) reads better as one column.
    static func homeHasSecondPane(_ mode: LayoutMode, contentWidth: Double, isLandscape: Bool = true) -> Bool {
        switch mode {
        case .wide: true
        case .rail: isLandscape && contentWidth >= homeSecondPaneMinContent
        case .compact: false
        }
    }
    /// Whether the content area (the width of the page beside the rail) has room for a screen's second pane.
    static func hasSecondPane(_ mode: LayoutMode, contentWidth: Double) -> Bool {
        switch mode {
        case .wide: true
        case .rail: contentWidth >= secondPaneMinContent
        case .compact: false
        }
    }
}

/// LUL-144: freezes settled window geometry while backgrounded so iOS's background app-switcher snapshot resizes
/// (e.g. folded Duo `(382, 644) -> (867, 635) -> (382, 644)`) never flip `LayoutMode` or tear down Home's pager.
/// Live `.active -> .inactive -> .active` transitions (such as iPad Split View drags, never entering `.background`) continue updating smoothly,
/// and genuine folds, unfolds, or rotations that occurred while backgrounded sync immediately on returning to `.active`.
struct WindowGeometryFreeze: Sendable, Equatable {
    private(set) var activeSize: CGSize = .zero
    private(set) var activeSafeInsets = EdgeInsets()
    private(set) var latestSize: CGSize = .zero
    private(set) var latestSafeInsets = EdgeInsets()
    private(set) var inBackground = false

    mutating func receiveSize(_ next: CGSize) {
        guard next.width > 0, next.height > 0 else { return }
        latestSize = next
        if activeSize == .zero || !inBackground {
            activeSize = next
        }
    }

    mutating func receiveSafeInsets(_ next: EdgeInsets) {
        latestSafeInsets = next
        if activeSize == .zero || !inBackground {
            activeSafeInsets = next
        }
    }

    mutating func scenePhaseChanged(_ phase: ScenePhase) {
        switch phase {
        case .background:
            inBackground = true
        case .active:
            inBackground = false
            if latestSize.width > 0 && latestSize.height > 0 {
                activeSize = latestSize
            }
            activeSafeInsets = latestSafeInsets
        case .inactive:
            break
        @unknown default:
            break
        }
    }
}

/// LUL-148: gates mounting `RootView`'s navigation chrome and pages until both the window's geometry and the system vertical bar's
/// edge have resolved (or a bounded fallback deadline elapses), preventing folded iPhone Duo cold launches from briefly mounting the
/// non-bar `TabBarView` branch and tearing down `HomeView`.
struct RootLaunchGate: Sendable, Equatable {
    static let fallbackTimeout: Duration = .milliseconds(300)

    private(set) var hasWindowSize: Bool
    private(set) var edgeResolved: Bool
    private(set) var timedOut: Bool = false

    init(
        initialEdge: Int = 0,
        hasDebugEdge: Bool = false,
        platformSupportsVerticalBar: Bool = true,
        isLayoutHarness: Bool = false,
        hasWindowSize: Bool = false
    ) {
        self.hasWindowSize = hasWindowSize
        self.edgeResolved = initialEdge != 0 || hasDebugEdge || !platformSupportsVerticalBar || isLayoutHarness
    }

    /// True once geometry is non-zero and either the vertical-bar edge has resolved or the launch fallback deadline elapsed.
    var isReady: Bool {
        hasWindowSize && (edgeResolved || timedOut)
    }

    /// Whether `RootView` still needs the bounded fallback timer to guard against a missing probe callback.
    var needsFallbackTimer: Bool {
        !edgeResolved && !timedOut
    }

    mutating func receiveWindowSize(_ size: CGSize) {
        if size.width > 0 && size.height > 0 {
            hasWindowSize = true
        }
    }

    /// Marks the vertical-bar edge resolved once the probe reports a non-zero edge or has attached to a window.
    mutating func receiveEdgeReport(reported: Int, hasWindow: Bool) {
        if reported != 0 || hasWindow {
            edgeResolved = true
        }
    }

    /// Marks the edge resolved immediately when an override (such as the layout harness) bypasses waiting.
    mutating func markEdgeResolved() {
        edgeResolved = true
    }

    /// Bounded 300 ms fallback so launch can never stall on `Backdrop()` if a platform probe never fires.
    mutating func markTimedOut() {
        timedOut = true
    }
}

private struct LayoutModeKey: EnvironmentKey { static let defaultValue = LayoutMode.compact }
private struct ContentWidthKey: EnvironmentKey { static let defaultValue = 0.0 }
private struct WindowSafeInsetsKey: EnvironmentKey { static let defaultValue = EdgeInsets() }
extension EnvironmentValues {
    var layoutMode: LayoutMode {
        get { self[LayoutModeKey.self] }
        set { self[LayoutModeKey.self] = newValue }
    }
    /// The width of the page beside the rail (the window less the rail): what `LayoutMode.hasSecondPane` is asked with. 0 before it is measured.
    var contentWidth: Double {
        get { self[ContentWidthKey.self] }
        set { self[ContentWidthKey.self] = newValue }
    }
    /// The window's safe area as the root measures it (the ambient sky places its sun and moon from it).
    var windowSafeInsets: EdgeInsets {
        get { self[WindowSafeInsetsKey.self] }
        set { self[WindowSafeInsetsKey.self] = newValue }
    }
}

/// The wide layout's navigation: a rail on the left, the + at the bottom where a thumb reaches it. The + is an action, not a tab, so this is
/// not the system sidebar.
enum NavRail {
    struct Item: Equatable { var tab: RootView.Tab; var title: String }
    static let items: [Item] = [Item(tab: .home, title: "Home"), Item(tab: .stats, title: "Stats"), Item(tab: .chat, title: "Chat"),
                                Item(tab: .history, title: "Log"), Item(tab: .settings, title: "Settings")]
    /// LUL-140 / LUL-151 P&D Dynamic Type Cap Policy:
    /// All 5 iPad rail labels scale identically via `.largeTitle` up to AX3 (`.accessibility3`), where "Settings" (~70 pt) fits cleanly inside
    /// the 72 pt AX item inside the 76 pt pill with zero shrinking (at AX5 "Settings" reaches ~81 pt and would overflow the 76 pt pill).
    /// Exact identifiers for Mac Studio's `performAccessibilityAudit(.all)` allowlist of intentionally AX3-capped rail labels:
    /// `["rail.label.home", "rail.label.stats", "rail.label.chat", "rail.label.history", "rail.label.settings"]`.
    static let labelDesignSize: CGFloat = 11.5
    static let labelTextStyle: UIFont.TextStyle = .largeTitle
    static let labelTypeLimit = DynamicTypeSize.accessibility3
    static let cappedAccessibilityIdentifiers: [String] = items.map { "rail.label.\($0.tab.rawValue)" }
    static func itemSize(for dynamicTypeSize: DynamicTypeSize) -> CGSize {
        dynamicTypeSize.isAccessibilitySize ? CGSize(width: 72, height: 68) : CGSize(width: 64, height: 62)
    }
    static func pillPadding(for dynamicTypeSize: DynamicTypeSize) -> CGFloat {
        dynamicTypeSize.isAccessibilitySize ? 2 : 6
    }
    /// LUL-140: vertical breathing room inside the 30 pt-radius rail pill at AX sizes so "Settings" sits comfortably inside the flat
    /// glass surface rather than riding on the curved bottom specular rim (default non-AX stays 6 pt).
    static func pillVerticalPadding(for dynamicTypeSize: DynamicTypeSize) -> CGFloat {
        dynamicTypeSize.isAccessibilitySize ? 10 : 6
    }
}

/// Where the rail's pill and + sit (LUL-2): calibrated against the window's safe area so the pill follows the display's rounded corner
/// (16 pt from the left edge: with its 30 pt corner a 46 pt outer radius, concentric with the unfolded Duo's) and the + (its 64 pt glass
/// circle, centred 6 pt inside the pill) is as far from the bottom edge as from the left one, 22 pt. The pill's top is the headers' top
/// margin (`EdgeMargins.top(safeTop:mode:)`), so the pill and the baby's chip start on one baseline.
struct NavRailMetrics: Equatable {
    static let pillWidth: CGFloat = 76
    /// The + as drawn: the 56 pt label and the 4 pt of `plusButtonGlass` padding round it.
    static let plusDiameter: CGFloat = 64
    /// The + is centred under the pill.
    static let plusInset: CGFloat = (pillWidth - plusDiameter) / 2
    static let targetPillLeading: CGFloat = 16
    static let minLeading: CGFloat = 6
    static let trailing: CGFloat = 6
    /// The +'s bottom edge this far from the window's bottom edge: as far as its left edge is from the left one.
    static let targetPlusBottom: CGFloat = 22
    static let minBottom: CGFloat = 2
    /// LUL-42: in the top-left corner flow the pill is this far from the physical top edge (as from the left one: 16 + 30 = 46 pt outer radius).
    static let targetPillTop: CGFloat = EdgeMargins.cornerFlowTop

    /// The window's safe area this was made for.
    var safeLeading: CGFloat, safeTop: CGFloat, safeBottom: CGFloat
    /// The rail's padding inside the safe area.
    var leading: CGFloat, trailing: CGFloat, top: CGFloat, bottom: CGFloat
    /// The rail's width beside the safe area (98 pt where there is none on the left).
    var railWidth: Double { Double(leading + Self.pillWidth + trailing) }

    /// `cornerFlow` (LUL-42): the rail ignores the top safe area, so it counts as none and the pill sits `targetPillTop` from the edge.
    static func of(safeLeading: CGFloat, safeTop: CGFloat, safeBottom: CGFloat, cornerFlow: Bool = false) -> NavRailMetrics {
        let l = max(0, safeLeading), t = cornerFlow ? 0 : max(0, safeTop), b = max(0, safeBottom)
        return NavRailMetrics(safeLeading: l, safeTop: t, safeBottom: b,
                              leading: max(minLeading, targetPillLeading - l), trailing: trailing,
                              top: cornerFlow ? targetPillTop : EdgeMargins.top(safeTop: t, mode: .rail), bottom: max(minBottom, targetPlusBottom - b))
    }
    static func of(safeInsets e: EdgeInsets, cornerFlow: Bool = false) -> NavRailMetrics {
        of(safeLeading: e.leading, safeTop: e.top, safeBottom: e.bottom, cornerFlow: cornerFlow)
    }

    /// From the window's edges.
    var pillPhysicalLeft: CGFloat { safeLeading + leading }
    var pillPhysicalTop: CGFloat { safeTop + top }
    var plusPhysicalLeft: CGFloat { pillPhysicalLeft + Self.plusInset }
    var plusPhysicalBottom: CGFloat { safeBottom + bottom }
    /// The rail's right edge from the window's left edge.
    var physicalRight: Double { Double(safeLeading) + railWidth }
}

/// The phone's bottom-right dock (`LayoutMode.usesBottomRightPhoneDock`): its + 22 pt from the right and the bottom edges.
struct PhoneDockMetrics: Equatable {
    static let target: CGFloat = 22, minInset: CGFloat = 2
    var safeTrailing: CGFloat, safeBottom: CGFloat
    var trailing: CGFloat, bottom: CGFloat
    static func of(safeTrailing: CGFloat, safeBottom: CGFloat) -> PhoneDockMetrics {
        let t = max(0, safeTrailing), b = max(0, safeBottom)
        return PhoneDockMetrics(safeTrailing: t, safeBottom: b, trailing: max(minInset, target - t), bottom: max(minInset, target - b))
    }
    var plusPhysicalRight: CGFloat { safeTrailing + trailing }
    var plusPhysicalBottom: CGFloat { safeBottom + bottom }
}

/// The dock: a glass pill with the five places and the tinted + beside it, floating at the bottom right. It is the only navigation shown,
/// so it hosts the + Log popover (as the rail and the vertical bar do).
struct PhoneDockView: View {
    @Binding var selection: RootView.Tab
    var openLog: () -> Void
    var logPopover: Binding<Bool> = .constant(false)
    var logPanel: () -> AnyView = { AnyView(EmptyView()) }
    var safeInsets = EdgeInsets()
    @Namespace private var glass
    var body: some View {
        let m = PhoneDockMetrics.of(safeTrailing: safeInsets.trailing, safeBottom: safeInsets.bottom)
        GlassEffectContainer(spacing: 10) {
            HStack(spacing: 10) {
                HStack(spacing: 2) {
                    ForEach(NavRail.items, id: \.tab) { item in
                        let on = selection == item.tab
                        Button { selection = item.tab } label: {
                            Image(systemName: on ? TabBarView.icons(item.tab).on : TabBarView.icons(item.tab).off).font(.system(size: 20))
                                .foregroundStyle(on ? Theme.accent : Theme.textDim)
                                .frame(width: 48, height: 48)
                                .background(Circle().fill(on ? Theme.accent.opacity(0.12) : .clear))
                        }
                        .accessibilityLabel(item.title).accessibilityAddTraits(on ? .isSelected : [])
                        .accessibilityIdentifier("tab.\(item.tab.rawValue)")
                    }
                }
                .padding(8)
                .background(Capsule().fill(Theme.bg.opacity(ButtonGlass.shade > 0 ? ButtonGlass.ios27ChromeScrim : 0)))
                .glassEffect(GlassRole.plain.glass, in: .capsule)
                .background(Capsule().fill(Theme.bg.opacity(ButtonGlass.shade > 0 ? ButtonGlass.ios27BackdropShield : 0)))
                .glassEffectID("items", in: glass)
                Button { Haptics.tap(); openLog() } label: {
                    Image(systemName: "plus").font(.system(size: 26, weight: .semibold)).frame(width: 56, height: 56)
                }
                .plusButtonGlass()
                .popover(isPresented: logPopover, arrowEdge: .trailing) { logPanel() }
                .glassEffectID("plus", in: glass)
                .accessibilityLabel("Log").accessibilityIdentifier("logButton")
            }
        }
        .padding(.trailing, m.trailing).padding(.bottom, m.bottom).padding(.top, 6)
        .frame(maxWidth: .infinity, alignment: .trailing)
    }
}

struct NavRailView: View {
    @Binding var selection: RootView.Tab
    var openLog: () -> Void
    /// The + Log panel as a popover from the + (the iPad), and its content.
    var logPopover: Binding<Bool> = .constant(false)
    var logPanel: () -> AnyView = { AnyView(EmptyView()) }
    /// The window's safe area: the rail's insets follow it (`NavRailMetrics`).
    var safeInsets = EdgeInsets()
    /// LUL-42: reclaim the top safe area and sit 16 pt from the physical top edge.
    var cornerFlow = false
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Namespace private var glass

    /// A glass pill with the four places and a tinted + under it, in one container (the same glass as the bottom bar), floating at the left.
    var body: some View {
        let m = NavRailMetrics.of(safeInsets: safeInsets, cornerFlow: cornerFlow)
        let itemSz = NavRail.itemSize(for: dynamicTypeSize)
        let pillPad = NavRail.pillPadding(for: dynamicTypeSize)
        // LUL-155: a zero-min-height placeholder reserves the rail's width in `.safeAreaInset(edge: .leading)` without ever forcing
        // the inset container taller than the keyboard-avoided height (e.g. ~320 pt on iPad mini landscape), while the rail itself
        // stays pinned at full window height via `.ignoresSafeArea(.keyboard)`.
        Color.clear
            .frame(width: m.railWidth)
            .overlay(alignment: .topLeading) {
                GlassEffectContainer(spacing: 14) {
                    VStack(spacing: 14) {
                        VStack(spacing: 4) {
                            ForEach(NavRail.items, id: \.tab) { item in
                                let on = selection == item.tab
                                Button { selection = item.tab } label: {
                                    VStack(spacing: 4) {
                                        Image(systemName: on ? TabBarView.icons(item.tab).on : TabBarView.icons(item.tab).off).font(.system(size: 24))
                                            .layoutProbe("rail.icon.\(item.tab.rawValue)")   // LUL-98: LullTests' layout harness (debug only)
                                        // LUL-98 / LUL-140 / LUL-151: all 5 labels scale uniformly up to AX3 so "Settings" matches its siblings
                                        Text(item.title)
                                            .font(Theme.ui(NavRail.labelDesignSize, weight: .medium, relativeTo: NavRail.labelTextStyle))
                                            .lineLimit(1).minimumScaleFactor(0.85)
                                            .accessibilityIdentifier("rail.label.\(item.tab.rawValue)")
                                            .layoutProbe("rail.label.\(item.tab.rawValue)")
                                    }
                                    .dynamicTypeSize(...NavRail.labelTypeLimit)
                                    .foregroundStyle(on ? Theme.accent : Theme.textDim)
                                    .frame(width: itemSz.width, height: itemSz.height)
                                    .layoutProbe("rail.item.\(item.tab.rawValue)")
                                    .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(on ? Theme.accent.opacity(0.12) : .clear))
                                }
                                .hoverEffect(.highlight)
                                .accessibilityLabel(item.title).accessibilityAddTraits(on ? .isSelected : [])
                                // LUL-98 / LUL-140: rail labels stop growing at AX3; a long press shows them large via the Large Content Viewer
                                .accessibilityShowsLargeContentViewer { Image(systemName: TabBarView.icons(item.tab).off); Text(item.title) }
                                .accessibilityIdentifier("tab.\(item.tab.rawValue)")
                            }
                        }
                        .padding(.horizontal, pillPad)
                        .padding(.vertical, NavRail.pillVerticalPadding(for: dynamicTypeSize))
                        .background(RoundedRectangle(cornerRadius: 30, style: .continuous).fill(Theme.bg.opacity(ButtonGlass.shade > 0 ? ButtonGlass.ios27ChromeScrim : 0)))
                        .glassEffect(GlassRole.plain.glass, in: .rect(cornerRadius: 30))
                        .background(RoundedRectangle(cornerRadius: 30, style: .continuous).fill(Theme.bg.opacity(ButtonGlass.shade > 0 ? ButtonGlass.ios27BackdropShield : 0)))
                        .glassEffectID("items", in: glass)
                        Spacer(minLength: 0)
                        Button { Haptics.tap(); openLog() } label: {
                            Image(systemName: "plus").font(.system(size: 26, weight: .semibold)).frame(width: 56, height: 56)
                        }
                        .plusButtonGlass()
                        .popover(isPresented: logPopover, arrowEdge: .leading) { logPanel() }
                        .glassEffectID("plus", in: glass)
                        .accessibilityLabel("Log").accessibilityIdentifier("logButton")
                    }
                    .frame(width: NavRailMetrics.pillWidth)
                }
                // asymmetric: the pill hugs the display's corner, so the rail's frame must not centre it back
                .padding(.leading, m.leading).padding(.trailing, m.trailing).padding(.top, m.top).padding(.bottom, m.bottom)
                .frame(width: m.railWidth, alignment: .leading)
                .frame(maxHeight: .infinity, alignment: .top)
                .ignoresSafeArea(.keyboard)
            }
            .ignoresSafeArea(.container, edges: cornerFlow ? .top : [])
    }
}

/// Cards that open from a tapped point on the ring (a nap, the feeds' "…") or from the Stirring button are popovers on the iPad and the
/// sheets they are today on the iPhone.
enum RingPopover {
    static func usesPopover(_ mode: LayoutMode) -> Bool { mode != .compact }
    /// A ring sheet shown as a popover at the tap: everything on the iPad (where it fits); on the iPhone only the list behind a "…" marker,
    /// the ring's cards (a predicted feed, a stir, a planned nap, the sleep now) rising as bottom cards.
    static func presentsAsPopover(_ s: HomeView.RingSheet, mode: LayoutMode) -> Bool {
        if case .entries = s { return true }
        return usesPopover(mode)
    }
    /// The popover's arrow points at a 44 point square around the tapped target, in the ring box's coordinates.
    static func anchor(center: CGPoint) -> CGRect { CGRect(x: center.x - 22, y: center.y - 22, width: 44, height: 44) }

    /// Where an iPad ring popup opens from its target: under it (preferred), over it, or beside it (`leading`: to its left, `trailing`: to
    /// its right); its arrow on the edge facing the target.
    enum Placement: Equatable {
        case below, above, leading, trailing
        var arrowEdge: Edge {
            switch self { case .below: .top; case .above: .bottom; case .leading: .trailing; case .trailing: .leading }
        }
    }
    /// Kept clear of the window's edges, and the arrow's length.
    static let margin: CGFloat = 12, arrow: CGFloat = 13

    /// LUL-73, the rule (a P&D decision): **under → over → beside → card**. The popup is a popover only when its ideal size fits from the
    /// target (`anchor`) in the window's safe area (`container`): under it if it fits, else over it, else beside it (the side away from the
    /// ring's centre first); nil when none fits: it opens as a card (the sheet the iPhone uses). Decided from the space, not the device, so
    /// Split View is covered too. Whatever it picks, the popover
    /// 1. never covers its target (it opens past the target's edge, the arrow between them);
    /// 2. is whole on the screen (inside `container`, `margin` from its edges);
    /// 3. at the largest text sizes is sized for that text (`editorIdealSize`), so where beside does not fit either it falls back to the card.
    ///
    /// The one exception to that order (LUL-2): `avoid` (the ring's centre, where the countdown is): a popover that fits under or over the
    /// target but would cover it opens beside the target instead (on the side away from the centre first) when it fits there clear of it;
    /// when nothing is fully clear, the placement that covers the least of the centre.
    ///
    /// Which side wins beside: without `avoid`, the side with the more room (the target's middle left of the page's middle: trailing); an
    /// exact tie goes `.leading`. With `avoid`, the side away from the centre (the target's middle left of the centre's: leading); a target
    /// exactly over the centre's middle goes `.trailing` (LUL-2's rule).
    static func placement(ideal: CGSize, anchor: CGRect, container: CGRect, avoid: CGRect? = nil) -> Placement? {
        guard ideal.width <= container.width - 2 * margin else { return nil }
        let vertical = [Placement.below, .above].filter { fits($0, ideal: ideal, anchor: anchor, container: container) }
        guard let avoid, !avoid.isEmpty else {
            // under, else over, else beside (the side with the more room first), else the card
            let beside: [Placement] = anchor.midX < container.midX ? [.trailing, .leading] : [.leading, .trailing]
            return vertical.first ?? beside.first { fits($0, ideal: ideal, anchor: anchor, container: container) }
        }
        let away: [Placement] = anchor.midX >= avoid.midX ? [.trailing, .leading] : [.leading, .trailing]
        let fitting = (vertical + away).filter { fits($0, ideal: ideal, anchor: anchor, container: container) }
        if let clear = fitting.first(where: { !frame($0, ideal: ideal, anchor: anchor, container: container).intersects(avoid) }) { return clear }
        // none is fully clear (a ring riding high under the chip, LUL-2): the one that covers the least of the centre, so the countdown stays
        // readable; with no room beside the target that is the old rule (under it, or over it)
        func covered(_ p: Placement) -> CGFloat {
            let r = frame(p, ideal: ideal, anchor: anchor, container: container).intersection(avoid)
            return r.isNull ? 0 : r.width * r.height
        }
        return fitting.min { covered($0) < covered($1) } ?? vertical.first
    }

    /// The room on that side of the target holds the popup (and its arrow, and the margins).
    static func fits(_ p: Placement, ideal: CGSize, anchor: CGRect, container: CGRect) -> Bool {
        switch p {
        case .below: ideal.height <= container.maxY - margin - (anchor.maxY + arrow)
        case .above: ideal.height <= (anchor.minY - arrow) - (container.minY + margin)
        case .trailing: ideal.width <= container.maxX - margin - (anchor.maxX + arrow) && ideal.height <= container.height - 2 * margin
        case .leading: ideal.width <= (anchor.minX - arrow) - (container.minX + margin) && ideal.height <= container.height - 2 * margin
        }
    }

    /// Where the popup would sit: centred on the target along the other axis, kept inside the margins.
    static func frame(_ p: Placement, ideal: CGSize, anchor: CGRect, container: CGRect) -> CGRect {
        func clampX(_ x: CGFloat) -> CGFloat { min(max(x, container.minX + margin), container.maxX - margin - ideal.width) }
        func clampY(_ y: CGFloat) -> CGFloat { min(max(y, container.minY + margin), container.maxY - margin - ideal.height) }
        let origin: CGPoint = switch p {
        case .below: CGPoint(x: clampX(anchor.midX - ideal.width / 2), y: anchor.maxY + arrow)
        case .above: CGPoint(x: clampX(anchor.midX - ideal.width / 2), y: anchor.minY - arrow - ideal.height)
        case .trailing: CGPoint(x: anchor.maxX + arrow, y: clampY(anchor.midY - ideal.height / 2))
        case .leading: CGPoint(x: anchor.minX - arrow - ideal.width, y: clampY(anchor.midY - ideal.height / 2))
        }
        return CGRect(origin: origin, size: ideal)
    }

    /// The editor's (and the decision's) ideal size in a popover at a text size: 440 × 700; from the accessibility sizes up, where its rows
    /// stack (Theme.stacksRows) and its card is the larger page sheet, 600 × 900 (LUL-73: at accessibility5 a 440 point popover wrapped
    /// "They didn't finish" and cut the amount's row; the card's page sheet is about 570 points wide on the iPad mini). Placement decides
    /// from this size, so at those sizes the editor opens beside its badge only where 600 × 900 fits, else as the card.
    static func editorIdealSize(_ textSize: DynamicTypeSize) -> CGSize {
        Theme.stacksRows(textSize) ? CGSize(width: 600, height: 900) : CGSize(width: PadPopover.width(.editor), height: 700)
    }

    /// The ring's centre, where its label and countdown are: the middle 56% across, 24% to 84% down the sky dome.
    static func centre(ofRing ring: CGRect) -> CGRect {
        CGRect(x: ring.minX + ring.width * 0.22, y: ring.minY + ring.height * 0.24, width: ring.width * 0.56, height: ring.height * 0.60)
    }
}

/// The Log on the iPad in wide landscape: the list and the entry's detail side by side.
enum LogDetail {
    /// LUL-19: the clear space each side of the split's 1 pt hairline (as `SettingsPart.splitDividerGutter`, LUL-17). On the iPhone Duo the system keeps
    /// no margin there, so the list's cards and the editor's touched; 12 + 1 + 12 = 25 pt is the floor between the two columns' cards.
    static let splitDividerGutter: CGFloat = 12
    enum Kind: Equatable { case editor, decision }
    static func kind(for e: EventDTO) -> Kind { e.type == EventKind.decision ? .decision : .editor }
    static func usesSplit(_ mode: LayoutMode, contentWidth: Double) -> Bool { LayoutMode.hasSecondPane(mode, contentWidth: contentWidth) }
}

extension View {
    /// A form sheet on the iPad (a centred sheet over a dimmed screen); the bottom sheet it is on the iPhone. From the accessibility sizes up the larger page sheet, so the big text is not squeezed into a short card (the
    /// editor's rows, the Add baby questions).
    func formSheet() -> some View { modifier(FormSheetSizing()) }
    /// The log sheets (sleep, feed): on the iPad a 560 × 720 form sheet (the page from the accessibility sizes); the phone's own sheet elsewhere.
    /// `regular`: the presenting window's width class (inside the sheet it reads compact on the iPad).
    func logFormSheet(regular: Bool) -> some View { modifier(LogSheetSizing(regular: regular)) }
}

/// How wide a chat line gets: the thread is a centred column, the model's text at the left of it and the parent's at the right, so lines
/// stay readable on a 13 inch iPad. The iPhone is narrower than this and fills its width.
enum ChatLayout {
    static let textMeasure = 640.0
    static let columnWidth = textMeasure + 32
}

/// Chat on the iPad: the conversation fills the content area; in wide landscape a Today-at-a-glance panel beside it.
enum PadChat {
    enum Layout: Equatable { case plain, columnWithGlance }
    static func layout(_ mode: LayoutMode) -> Layout {
        switch mode { case .compact, .rail: .plain; case .wide: .columnWithGlance }
    }
    static let glanceWidth = LayoutMode.secondaryPaneWidth
}

/// Keyboard shortcuts of the iPad (an external keyboard): Command plus the key; Asleep and Awake use Shift as well.
enum PadShortcuts {
    struct Item: Equatable { var title: String; var key: Character; var shift: Bool }
    static let items: [Item] = [Item(title: "Log", key: "n", shift: false), Item(title: "Asleep", key: "s", shift: true), Item(title: "Awake", key: "w", shift: true),
                                Item(title: "Home", key: "1", shift: false), Item(title: "Chat", key: "2", shift: false),
                                Item(title: "Log list", key: "3", shift: false), Item(title: "Settings", key: "4", shift: false)]
    static func item(titled t: String) -> Item? { items.first { $0.title == t } }
    /// The title in the ⌘ menu: Awake follows the wake button (Night waking at night, Up for the day near the morning).
    static func title(_ i: Item, wake: WakeKind) -> String { i.title == "Awake" ? wake.title : i.title }

    /// Whether a shortcut may act now: Asleep and Awake follow the state and the 15 s sleep lock like the buttons, and nothing that opens a
    /// sheet replaces a sheet that is already open. The tab shortcuts always work.
    static func allows(_ title: String, phase: HomeModel.Phase, sheetOpen: Bool, locked: Bool) -> Bool {
        switch title {
        case "Asleep": return phase == .awake && !locked && !sheetOpen
        case "Awake": return phase != .awake && !locked && !sheetOpen
        case "Log": return !sheetOpen
        default: return true
        }
    }
    static func modifiers(_ i: Item) -> EventModifiers { i.shift ? [.command, .shift] : .command }
}

/// The log sheets' size where the window is regular width (an iPad, not a narrow Split View or Slide Over, which get the phone's sheet):
/// 560 × 720, never larger than the window less a margin (40 pt across, 80 pt down) for a short Stage Manager window.
enum LogSheetSize {
    static let preferred = CGSize(width: 560, height: 720)
    static func size(in window: CGSize) -> CGSize {
        CGSize(width: min(preferred.width, window.width - 40), height: min(preferred.height, window.height - 80))
    }
    static var windowSize: CGSize {
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows).first(where: \.isKeyWindow)?.bounds.size
            ?? preferred
    }
}

private struct LogSheetSizing: ViewModifier {
    @Environment(\.dynamicTypeSize) private var size
    let regular: Bool
    @ViewBuilder func body(content: Content) -> some View {
        if Theme.stacksRows(size) { content.presentationSizing(.page) }
        else if regular {
            content.environment(\.fixedSheetSize, true).presentationSizing(FixedSheetSize(size: LogSheetSize.size(in: LogSheetSize.windowSize)))
        }
        else { content.presentationSizing(.form) }
    }
}

extension EnvironmentValues {
    /// The sheet has a fixed size (the log sheets on the iPad): a card in it does not fit its height to its content.
    @Entry var fixedSheetSize = false
}

/// A form sheet of one size (the log sheets' 560 × 720 on the iPad), never larger than the window.
private struct FixedSheetSize: PresentationSizing {
    let size: CGSize
    func proposedSize(for root: PresentationSizingRoot, context: PresentationSizingContext) -> ProposedViewSize {
        .init(width: size.width, height: size.height)
    }
}

private struct FormSheetSizing: ViewModifier {
    @Environment(\.dynamicTypeSize) private var size
    @ViewBuilder func body(content: Content) -> some View {
        if Theme.stacksRows(size) { content.presentationSizing(.page) } else { content.presentationSizing(.form) }
    }
}

/// The edge margins every tab shares (the margin audit): on the phone a custom header's first line (Home's chip, Chat's "Ask Lull") starts
/// 12 pt below the safe area's top, and at least 24 pt from the screen's edge where the safe area is thin (the folded Duo keeps its status bar
/// in the side strip); beside the rail one tighter margin shared with the rail's pill (`top(safeTop:mode:)`). The side margin is 20 pt on the
/// phone and 28 pt beside the rail. The system's navigation bars (History, Settings) keep their own.
nonisolated enum EdgeMargins {
    static let gapBelowStatusBar: CGFloat = 12
    static let minFromEdge: CGFloat = 24
    static let cornerFlowTop: CGFloat = 16
    static func top(safeTop: CGFloat) -> CGFloat { max(gapBelowStatusBar, minFromEdge - safeTop) }
    /// LUL-2: beside the rail (the unfolded Duo in portrait, the iPad) one tight margin shared by the rail's pill and the headers, never
    /// doubled on top of a tall safe area: 2 pt under a tall iPhone status area (44 pt or more), 8 pt under the iPad's status bar, and 16 pt
    /// from the edge with none (the pill's left margin). The phone keeps `top(safeTop:)`.
    /// LUL-42: in the top-left corner flow (the page ignores the top safe area) the headers start `NavRailMetrics.targetPillTop` from the edge.
    static func top(safeTop: CGFloat, mode: LayoutMode, cornerFlow: Bool) -> CGFloat {
        cornerFlow ? cornerFlowTop : top(safeTop: safeTop, mode: mode)
    }
    static func top(safeTop: CGFloat, mode: LayoutMode) -> CGFloat {
        if case .compact = mode { return top(safeTop: safeTop) }
        if safeTop >= 44 { return 2 }
        if safeTop >= 20 { return 8 }
        return max(4, 16 - safeTop)
    }
    static func side(_ mode: LayoutMode) -> CGFloat { if case .compact = mode { return 20 } else { return 28 } }
}

private struct HeaderTopKey: EnvironmentKey { static let defaultValue: CGFloat = EdgeMargins.gapBelowStatusBar }
extension EnvironmentValues {
    /// Above a custom header's first line, below the safe area's top (`EdgeMargins.top`), set by the root from the window's safe area.
    var headerTop: CGFloat {
        get { self[HeaderTopKey.self] }
        set { self[HeaderTopKey.self] = newValue }
    }
}

private struct TopRightStatusClearanceKey: EnvironmentKey { static let defaultValue = CGSize.zero }
extension EnvironmentValues {
    /// The window's top-right status cluster (LUL-42): `.zero` except on the unfolded Duo in portrait. A trailing control in a header
    /// keeps `width` clear of the trailing edge while it sits within `height` of the top.
    var topRightStatusClearance: CGSize {
        get { self[TopRightStatusClearanceKey.self] }
        set { self[TopRightStatusClearanceKey.self] = newValue }
    }
}

private struct ClearsStatusCluster: ViewModifier {
    @Environment(\.topRightStatusClearance) private var clearance
    var side: CGFloat
    func body(content: Content) -> some View {
        content.padding(.trailing, max(0, clearance.width - side))
    }
}
extension View {
    /// A header row whose trailing control must stay out of the window's top-right status cluster (LUL-42): its trailing edge keeps the
    /// cluster's width from the window's edge. `side` is the margin the row already has. No-op wherever the clearance is `.zero`.
    func clearsStatusCluster(side: CGFloat) -> some View { modifier(ClearsStatusCluster(side: side)) }
}

/// The safe area for the margin UI tests only (LULL_SAFE_AREA_PROBE=1, never in a demo or review build): a 1 pt element at its top-left
/// corner, so a test can measure the margins from it. VoiceOver never meets it otherwise.
struct SafeAreaProbe: View {
    static var enabled: Bool { ProcessInfo.processInfo.environment["LULL_SAFE_AREA_PROBE"] == "1" }
    var body: some View {
        if Self.enabled {
            Color.clear.frame(width: 1, height: 1).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .accessibilityElement().accessibilityLabel("safe area").accessibilityIdentifier("safeAreaProbe")
                .allowsHitTesting(false)
        }
    }
}
