import Foundation

/// When the page scrolls to the newest row: the key changes with every new last row (also a work row that replaces the one before,
/// so the count stays) and with the typing indicator.
enum ChatScroll {
    static let bottomID = "chat.bottom"

    struct Key: Hashable {
        var count: Int
        var lastID: String?
        var busy: Bool
    }

    static func key(_ rows: [ChatMessageDTO], busy: Bool) -> Key { Key(count: rows.count, lastID: rows.last?.id, busy: busy) }
}

/// The header's state pill: "Asleep 46 min", "Awake 2 h 12 min", or the state alone when there is no start to count from.
enum ChatHeader {
    static func pillText(_ home: HomeModel, now: Date) -> String {
        guard home.phase != .stirring, let value = home.centerValue(now: now) else { return home.title }
        return "\(home.title) \(value)"
    }
}
