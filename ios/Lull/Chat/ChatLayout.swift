import SwiftUI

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

    /// What changes the streaming reply's size: its words (a reset empties them), and the work line under the dots.
    struct StreamKey: Hashable { var text: String; var activity: String? }
    static func streamKey(_ s: ChatStreamState?) -> StreamKey? { s.map { StreamKey(text: $0.text, activity: $0.activity) } }
}

/// The header's state pill: "Asleep 46 min", "Awake 2 h 12 min", or the state alone when there is no start to count from.
enum ChatHeader {
    static func pillText(_ home: HomeModel, now: Date) -> String {
        guard let value = home.centerValue(now: now) else { return home.title }
        return "\(home.title) \(value)"
    }
}

/// The Ask page's colours: they follow the state tint (awake amber, asleep lavender, stirring, night) like the + button.
enum ChatColors {
    static var sent: Color { Theme.accent }
    static var onSent: Color { Theme.onAccent }
    static var send: Color { Theme.accent }
    static var onSend: Color { Theme.onAccent }
    /// Done, Undo, the cursor.
    static var action: Color { Theme.accent }
    static var pillDot: Color { Theme.accent }
    /// The state pill and the suggestions, on the state's soft tint.
    static var pill: Color { Theme.statusCard }
}

/// Whether the thread follows the reply (pinned to the bottom). A send pins it; only the reader's own scroll (a drag, and the glide after
/// it) changes it: away from the bottom unpins, back at the bottom pins again. The growing reply, the keyboard and the app's own scrolls
/// change the geometry with no scroll of the reader's, so they never unpin.
struct ChatPin {
    private(set) var pinned = true
    private var readerScrolling = false
    mutating func sent() { pinned = true }
    mutating func phase(_ p: ScrollPhase) { readerScrolling = p == .interacting || p == .decelerating }
    mutating func geometry(atBottom: Bool) { if readerScrolling { pinned = atBottom } }
}
