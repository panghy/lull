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

/// Whether the thread follows the reply (pinned to the bottom). A send pins it. Any scroll away from the bottom unpins it when it is not
/// the content growing or shrinking, or the visible area changing (the keyboard): the reader's drag, but also a VoiceOver scroll (a
/// three-finger swipe, focus moving to an earlier bubble) and the status bar's tap to the top, which have no drag phase. Reaching the
/// bottom again, any way, pins it.
struct ChatPin: Equatable {
    private(set) var pinned = true
    private var readerScrolling = false

    /// The thread's geometry: its content's height, the visible area's height, how far it is scrolled, and where the bottom is (where
    /// the app's own scroll to the bottom lands).
    struct Geo: Equatable { var contentHeight: CGFloat; var containerHeight: CGFloat; var offsetY: CGFloat; var maxOffsetY: CGFloat }
    /// Within this of the end counts as the bottom.
    static let slack: CGFloat = 48
    /// A move up smaller than this is the scroll view settling (an animation's last frames), not someone scrolling.
    static let minimumScroll: CGFloat = 12

    mutating func sent() { pinned = true }
    mutating func phase(_ p: ScrollPhase) { readerScrolling = p == .interacting || p == .decelerating }

    mutating func geometry(from old: Geo, to new: Geo) {
        let atBottom = new.offsetY >= new.maxOffsetY - Self.slack
        if atBottom { pinned = true; return }
        if readerScrolling { pinned = false; return }
        // no drag: the view moved up while neither the content nor the visible area changed size, so someone scrolled it
        let sameContent = abs(new.contentHeight - old.contentHeight) < 0.5, sameArea = abs(new.containerHeight - old.containerHeight) < 0.5
        if sameContent && sameArea && new.offsetY < old.offsetY - Self.minimumScroll { pinned = false }
    }
}
