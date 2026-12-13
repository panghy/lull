import SwiftUI

/// The parts of Settings. In wide landscape on the iPad they are the sidebar's rows; elsewhere they are the sections of one list.
enum SettingsPart: String, CaseIterable, Identifiable {
    case babies, modelKey, night, notifications, account
    var id: String { rawValue }
    /// The single list keeps its order from before the split: the cost row stays between Night and Notifications.
    static let listBlocks: [Block] = [.babies, .key, .model, .night, .cost, .notifications, .account]
    static let initial: SettingsPart = .babies
    static func usesSplit(_ mode: LayoutMode) -> Bool { mode == .wide }

    var title: String {
        switch self {
        case .babies: "Babies"
        case .modelKey: "Model & key"
        case .night: "Night mode"
        case .notifications: "Notifications"
        case .account: "Account"
        }
    }
    var icon: String {
        switch self {
        case .babies: "figure.and.child.holdinghands"
        case .modelKey: "cpu"
        case .night: "moon.stars"
        case .notifications: "bell"
        case .account: "person.crop.circle"
        }
    }

    /// The sections of the single list that make up this part, in the list's order.
    enum Block: Equatable { case babies, key, model, night, cost, notifications, account }
    var blocks: [Block] {
        switch self {
        case .babies: [.babies]
        case .modelKey: [.key, .model, .cost]
        case .night: [.night]
        case .notifications: [.notifications]
        case .account: [.account]
        }
    }
}
