import SwiftUI

/// The layout, chosen from the window's size (not the device), so Split View and Stage Manager windows behave too.
/// - `compact`, under 600 points wide: the iPhone layout (also the folded iPhone Duo's outer display).
/// - `rail`, regular windows under 744 points wide, or landscape ones under 1000 (the unfolded iPhone Duo's 669 x 951 and 951 x 669, an iPad
///   at half width): the side rail and the whole window for the content, one column, or two when the content area is 720 points or more.
/// - `wide`, 1000 points or more and wider than tall: the rail and two columns (the iPad in landscape).
/// - `portrait`, the rest (an iPad in portrait, 744 points or more): the iPhone structure, widened.
enum LayoutMode: Equatable {
    case compact, portrait, wide, rail

    static func pick(size: CGSize) -> LayoutMode {
        if size.width < 600 { return .compact }
        if size.width >= 1000 && size.width > size.height { return .wide }
        if size.width < portraitMinWidth || size.width > size.height { return .rail }
        return .portrait
    }
    /// An iPad in portrait is at least this wide (the mini's 744).
    static let portraitMinWidth = 744.0

    /// The left rail (Home, Chat, Log, Settings and the + at its foot) instead of the floating bar.
    var usesRail: Bool { self == .wide || self == .rail }
    /// The widest the page's content gets, centred; nil on the iPhone and beside the rail, where it fills the space.
    var contentWidth: Double? { self == .portrait ? 680 : nil }
    /// History's column on the iPad (portrait; wide landscape has its list pane): the week row and the day, centred.
    var historyWidth: Double? { self == .portrait ? 760 : nil }
    /// The floating bar's widest.
    var barWidth: Double? { self == .compact ? nil : 500 }
    /// Labels under the icons of the floating bar when there is room (iPad portrait).
    var barShowsLabels: Bool { self == .portrait }
    static let railWidth = 92.0
    /// The right column of the wide Home (status, actions, timeline).
    static let sideColumnWidth = 420.0

    /// One width rule beside the rail: every screen fills the content area (the window less the rail), and with 720 points or more a
    /// screen that has a second pane shows it, this wide.
    static let secondPaneMinContent = 720.0
    static let secondaryPaneWidth = 340.0
    /// Whether the content area (the width of the page beside the rail) has room for a screen's second pane.
    static func hasSecondPane(_ mode: LayoutMode, contentWidth: Double) -> Bool {
        switch mode {
        case .wide: true
        case .rail: contentWidth >= secondPaneMinContent
        case .compact, .portrait: false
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
    static let items: [Item] = [Item(tab: .home, title: "Home"), Item(tab: .chat, title: "Chat"), Item(tab: .history, title: "Log"), Item(tab: .settings, title: "Settings")]
}

struct NavRailView: View {
    @Binding var selection: RootView.Tab
    var openLog: () -> Void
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
                .buttonStyle(.glassProminent).buttonBorderShape(.circle).tint(Theme.accent).foregroundStyle(Theme.onAccent)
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

    /// The ring's centre, where its label and countdown are: the middle half across, the middle 40% down.
    static func centre(ofRing ring: CGRect) -> CGRect { ring.insetBy(dx: ring.width * 0.25, dy: ring.height * 0.3) }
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
}

/// Chat on the iPad: a conversation column at most 760 points wide; in wide landscape a Today-at-a-glance panel beside it.
enum PadChat {
    enum Layout: Equatable { case plain, column, columnWithGlance }
    static func layout(_ mode: LayoutMode) -> Layout {
        switch mode { case .compact, .rail: .plain; case .wide: .columnWithGlance; case .portrait: .column }
    }
    static let columnWidth = 760.0
    static let glanceWidth = 380.0
}

/// Settings on the iPad: one grouped list in a readable column.
enum PadSettings {
    static func width(_ mode: LayoutMode) -> Double? { mode == .portrait ? 640 : nil }   // wide has its own sections-and-detail split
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

private struct FormSheetSizing: ViewModifier {
    @Environment(\.dynamicTypeSize) private var size
    @ViewBuilder func body(content: Content) -> some View {
        if Theme.stacksRows(size) { content.presentationSizing(.page) } else { content.presentationSizing(.form) }
    }
}
