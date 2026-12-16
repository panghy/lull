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
    static let railWidth = 92.0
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

private struct LayoutModeKey: EnvironmentKey { static let defaultValue = LayoutMode.compact }
private struct ContentWidthKey: EnvironmentKey { static let defaultValue = 0.0 }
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
}

/// The wide layout's navigation: a rail on the left, the + at the bottom where a thumb reaches it. The + is an action, not a tab, so this is
/// not the system sidebar.
enum NavRail {
    struct Item: Equatable { var tab: RootView.Tab; var title: String }
    static let items: [Item] = [Item(tab: .home, title: "Home"), Item(tab: .stats, title: "Stats"), Item(tab: .chat, title: "Chat"),
                                Item(tab: .history, title: "Log"), Item(tab: .settings, title: "Settings")]
}

struct NavRailView: View {
    @Binding var selection: RootView.Tab
    var openLog: () -> Void
    /// The + Log panel as a popover from the + (the iPad), and its content.
    var logPopover: Binding<Bool> = .constant(false)
    var logPanel: () -> AnyView = { AnyView(EmptyView()) }
    @Namespace private var glass

    /// A glass pill with the four places and a tinted + under it, in one container (the same glass as the bottom bar), floating at the left.
    var body: some View {
        GlassEffectContainer(spacing: 14) {
            VStack(spacing: 14) {
                VStack(spacing: 4) {
                    ForEach(NavRail.items, id: \.tab) { item in
                        let on = selection == item.tab
                        Button { selection = item.tab } label: {
                            VStack(spacing: 4) {
                                Image(systemName: on ? TabBarView.icons(item.tab).on : TabBarView.icons(item.tab).off).font(.system(size: 24))
                                Text(item.title).font(Theme.ui(11.5, weight: .medium))
                            }
                            .foregroundStyle(on ? Theme.accent : Color.secondary)
                            .frame(width: 64, height: 62)
                            .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(on ? Theme.accent.opacity(0.16) : .clear))
                        }
                        .hoverEffect(.highlight)
                        .accessibilityLabel(item.title).accessibilityAddTraits(on ? .isSelected : [])
                        .accessibilityIdentifier("tab.\(item.tab.rawValue)")
                    }
                }
                .padding(6)
                .glassEffect(.regular.interactive(), in: .rect(cornerRadius: 30)).glassEffectID("items", in: glass)
                Spacer(minLength: 0)
                Button { Haptics.tap(); openLog() } label: {
                    Image(systemName: "plus").font(.system(size: 26, weight: .semibold)).frame(width: 56, height: 56)
                }
                .plusButtonGlass()
                .popover(isPresented: logPopover, arrowEdge: .leading) { logPanel() }
                .glassEffectID("plus", in: glass)
                .accessibilityLabel("Log").accessibilityIdentifier("logButton")
            }
        }
        .padding(.vertical, 16).padding(.horizontal, 10)
        .frame(width: LayoutMode.railWidth)
        .frame(maxHeight: .infinity)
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

    /// Where an iPad ring popup opens from its target: under it (preferred) or over it, or beside it (`leading`: to its left, `trailing`: to
    /// its right) when under or over would cover the ring's centre; its arrow on the edge facing the target.
    enum Placement: Equatable {
        case below, above, leading, trailing
        var arrowEdge: Edge {
            switch self { case .below: .top; case .above: .bottom; case .leading: .trailing; case .trailing: .leading }
        }
    }
    /// Kept clear of the window's edges, and the arrow's length.
    static let margin: CGFloat = 12, arrow: CGFloat = 13

    /// The popup is a popover only when its ideal size fits from the target (`anchor`) in the window's safe area (`container`), under it or
    /// over it; nil: it opens as a card (the sheet the iPhone uses). Decided from the space, not the device, so Split View is covered too.
    ///
    /// `avoid` (the ring's centre, where the countdown is): a popover that fits under or over the target but would cover it opens beside the
    /// target instead (on the side away from the centre first) when it fits there clear of it; with no such room, the rule above stands.
    static func placement(ideal: CGSize, anchor: CGRect, container: CGRect, avoid: CGRect? = nil) -> Placement? {
        guard ideal.width <= container.width - 2 * margin else { return nil }
        let vertical = [Placement.below, .above].filter { fits($0, ideal: ideal, anchor: anchor, container: container) }
        guard let avoid, !avoid.isEmpty else { return vertical.first }
        let away: [Placement] = anchor.midX >= avoid.midX ? [.trailing, .leading] : [.leading, .trailing]
        for p in vertical + away where fits(p, ideal: ideal, anchor: anchor, container: container) {
            if !frame(p, ideal: ideal, anchor: anchor, container: container).intersects(avoid) { return p }
        }
        return vertical.first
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

    /// The ring's centre, where its label and countdown are: the middle 56% across, 24% to 84% down the sky dome.
    static func centre(ofRing ring: CGRect) -> CGRect {
        CGRect(x: ring.minX + ring.width * 0.22, y: ring.minY + ring.height * 0.24, width: ring.width * 0.56, height: ring.height * 0.60)
    }
}

/// The Log on the iPad in wide landscape: the list and the entry's detail side by side.
enum LogDetail {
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

/// The edge margins every tab shares (the margin audit): a custom header's first line (Home's chip, Chat's "Ask Lull") starts 12 pt below
/// the safe area's top, and at least 24 pt from the screen's edge where the safe area is thin (the folded Duo keeps its status bar in the side
/// strip); the side margin is 20 pt on the phone and 28 pt beside the rail. The system's navigation bars (History, Settings) keep their own.
nonisolated enum EdgeMargins {
    static let gapBelowStatusBar: CGFloat = 12
    static let minFromEdge: CGFloat = 24
    static func top(safeTop: CGFloat) -> CGFloat { max(gapBelowStatusBar, minFromEdge - safeTop) }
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
