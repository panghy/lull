import SwiftUI

/// The layout, chosen from the window's size (not the device), so Split View and Stage Manager windows behave too.
/// Under 600 points wide: the iPhone layout. A wide landscape window (1000 points or more, wider than tall): the rail and two columns.
/// Everything else (iPad portrait, a half-width 13 inch): the iPhone structure, widened.
enum LayoutMode: Equatable {
    case compact, portrait, wide

    static func pick(size: CGSize) -> LayoutMode {
        if size.width < 600 { return .compact }
        if size.width >= 1000 && size.width > size.height { return .wide }
        return .portrait
    }

    /// The left rail (Home, Chat, Log, Settings and the + at its foot) instead of the floating bar.
    var usesRail: Bool { self == .wide }
    /// The widest the page's content gets, centred; nil on the iPhone, where it fills the screen.
    var contentWidth: Double? { self == .portrait ? 680 : nil }
    /// The floating bar's widest.
    var barWidth: Double? { self == .compact ? nil : 500 }
    static let railWidth = 92.0
    /// The right column of the wide Home (status, actions, timeline).
    static let sideColumnWidth = 420.0
}

private struct LayoutModeKey: EnvironmentKey { static let defaultValue = LayoutMode.compact }
extension EnvironmentValues {
    var layoutMode: LayoutMode {
        get { self[LayoutModeKey.self] }
        set { self[LayoutModeKey.self] = newValue }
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

    var body: some View {
        VStack(spacing: 6) {
            ForEach(NavRail.items, id: \.tab) { item in
                let on = selection == item.tab
                Button { selection = item.tab } label: {
                    VStack(spacing: 4) {
                        Image(systemName: on ? TabBarView.icons(item.tab).on : TabBarView.icons(item.tab).off).font(.system(size: 24))
                        Text(item.title).font(Theme.ui(11.5, weight: .medium))
                    }
                    .foregroundStyle(on ? Theme.accent : Theme.textDim)
                    .frame(width: 72, height: 64)
                    .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(on ? Theme.accent.opacity(0.14) : .clear))
                }
                .accessibilityLabel(item.title).accessibilityAddTraits(on ? .isSelected : [])
                .accessibilityIdentifier("tab.\(item.tab.rawValue)")
            }
            Spacer(minLength: 0)
            Button { Haptics.tap(); openLog() } label: {
                Image(systemName: "plus").font(.system(size: 28, weight: .semibold)).foregroundStyle(Theme.onAccent)
                    .frame(width: 58, height: 58).background(Circle().fill(Theme.accent))
                    .shadow(color: Theme.accent.opacity(0.42), radius: 11)
            }
            .accessibilityLabel("Log").accessibilityIdentifier("logButton")
        }
        .padding(.vertical, 16)
        .frame(width: LayoutMode.railWidth)
        .frame(maxHeight: .infinity)
        .background(Theme.card.opacity(0.92))
        .overlay(alignment: .trailing) { Rectangle().fill(Theme.line).frame(width: 1) }
    }
}
