import SwiftUI

/// The parts of Settings. In wide landscape on the iPad they are the sidebar's rows; elsewhere they are the sections of one list.
enum SettingsPart: String, CaseIterable, Identifiable {
    case babies, subscription, modelKey, notifications, account
    var id: String { rawValue }
    /// The single list keeps its order from before the split, with Subscription ahead of Model & key and About at the end.
    static let listBlocks: [Block] = [.babies, .stats, .subscription, .modelKey, .notifications, .caregivers, .account, .about]
    static let initial: SettingsPart = .babies
    /// The section list beside the detail in wide landscape.
    static let sidebarWidth = 340.0
    /// Above both headings of the split ("Settings" and the section's): the header margin every tab keeps, at least 16 pt.
    static func splitTop(headerTop: CGFloat) -> CGFloat { max(headerTop, 16) }
    /// Between each heading and its scrolling list, on both sides.
    static let splitScrollTopMargin: CGFloat = 12
    /// The split beside the rail: a 1 pt hairline gap, as the single list and History (the rail's own width is already outside the page).
    static let splitLeadingInset: CGFloat = 1
    /// LUL-17: clear space kept on EACH side of the split's 1 pt hairline (the sections list's right, the detail's left), so the two columns'
    /// cards never touch where the iPhone idiom (the Duo) collapses the system's own list margins. 12 + 1 + 12 = 25 pt card to card at least.
    static let splitDividerGutter: CGFloat = 12
    static func usesSplit(_ mode: LayoutMode, contentWidth: Double) -> Bool { LayoutMode.hasSecondPane(mode, contentWidth: contentWidth) }

    /// Model & key is shown only once the family is confirmed on BYOK, or on Standard / Pro once the owner opted in to their own
    /// OpenRouter key (LUL-7). Never while loading/offline, on Free, or on Standard / Pro with Lull's included AI.
    static func showsModelKey(for billing: BillingStatusDTO?) -> Bool {
        billing?.tier == .byok || (billing?.isManaged == true && billing?.preferByok == true)
    }

    /// LUL-7: the "Switch back to Lull's included AI" row at the foot of Model & key (owner, Standard / Pro with optional BYOK on).
    /// With no key saved, Subscription's key-needed prompt already offers it, so on the single list it shows only once a key is
    /// saved (key or credit errors); the iPad split shows one part at a time, so it stays there.
    static func showsModelKeySwitchBack(isOwner: Bool, billing: BillingStatusDTO?, hasSavedKey: Bool, usesSplit: Bool) -> Bool {
        isOwner && billing?.isManaged == true && billing?.preferByok == true && (hasSavedKey || usesSplit)
    }

    static func visibleCases(for billing: BillingStatusDTO?) -> [SettingsPart] {
        allCases.filter { $0 != .modelKey || showsModelKey(for: billing) }
    }

    static func visibleListBlocks(for billing: BillingStatusDTO?) -> [Block] {
        listBlocks.filter { $0 != .modelKey || showsModelKey(for: billing) }
    }

    static func fallbackSelection(current: SettingsPart, billing: BillingStatusDTO?) -> SettingsPart {
        visibleCases(for: billing).contains(current) ? current : .subscription
    }

    var title: String {
        switch self {
        case .babies: "Babies"
        case .subscription: "Subscription"
        case .modelKey: "Model & key"
        case .notifications: "Notifications"
        case .account: "Account"
        }
    }
    var icon: String {
        switch self {
        case .babies: "figure.and.child.holdinghands"
        case .subscription: "sparkles"
        case .modelKey: "cpu"
        case .notifications: "bell"
        case .account: "person.crop.circle"
        }
    }

    var tint: Color {
        switch self {
        case .babies: Theme.lavender
        case .subscription: Theme.lavender
        case .modelKey: Theme.lavender
        case .notifications: Theme.sunset
        case .account: Theme.sand
        }
    }

    /// The sections of the single list that make up this part, in the list's order.
    enum Block: Equatable { case babies, stats, subscription, modelKey, notifications, caregivers, account, about }
    var blocks: [Block] {
        switch self {
        case .babies: [.babies, .stats]
        case .subscription: [.subscription]
        case .modelKey: [.modelKey]
        case .notifications: [.notifications]
        case .account: [.caregivers, .account, .about]
        }
    }
}

/// The look of Settings: cards are a frosted standard material over the state backdrop (Liquid Glass stays on the controls, not the
/// content), headers are small caps, and each row can lead with a tinted icon tile.
enum SettingsGlass {
    /// A column heading in the display face (the iPad's section list and detail).
    static func heading(_ title: String, id: String) -> some View {
        Text(title).font(Theme.display(30, weight: .semibold)).foregroundStyle(Theme.text)
            .frame(maxWidth: .infinity, alignment: .leading).accessibilityAddTraits(.isHeader).accessibilityIdentifier(id)
    }
    static var card: some View { Rectangle().fill(.regularMaterial) }
    static func header(_ title: String, id: String) -> some View { SectionHeader(title: title, id: id) }
}

extension View {
    /// A Settings row on its card. Every divider starts at the row's leading inset, so a row that leads with an icon tile or a
    /// centred label (Sign out) does not move its divider to where its text starts.
    func settingsCard() -> some View {
        listRowBackground(SettingsGlass.card)
            .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
    }
}

struct IconTile: View {
    let symbol: String
    let tint: Color
    var body: some View {
        Image(systemName: symbol).font(.system(size: 14, weight: .semibold)).foregroundStyle(tint)
            .frame(width: 30, height: 30)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(tint.opacity(0.22)))
            .accessibilityHidden(true)
    }
}

/// A card's small header. In the iPad's split the column heading above already names the section, so it is left out.
struct SectionHeader: View {
    let title: String
    let id: String
    @Environment(\.layoutMode) private var mode
    @Environment(\.contentWidth) private var contentWidth
    var body: some View {
        if !SettingsPart.usesSplit(mode, contentWidth: contentWidth) {
            Text(title).textCase(.uppercase).font(Theme.ui(13, weight: .semibold)).foregroundStyle(Theme.textDim)
                .accessibilityAddTraits(.isHeader).accessibilityIdentifier("settingsSection.\(id)")
        }
    }
}
