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

/// Whether the thread follows the reply (pinned to the bottom). A send pins it. The reader's scroll away from the bottom unpins it: a drag
/// (and its glide), the status bar's tap to the top, and with VoiceOver running any move up (a three-finger swipe, focus moving to an
/// earlier bubble), which have no drag phase. The content growing or shrinking, the keyboard, and the app's own scroll never unpin it, nor
/// does the scroll view's own jump to the middle of a very tall reply at the accessibility sizes (seen on the SE: 7,300 pt with no drag).
/// Reaching the bottom again, any way, pins it.
struct ChatPin: Equatable {
    private(set) var pinned = true
    private var readerScrolling = false
    /// VoiceOver is running: a move up with no drag is its scroll.
    var voiceOver = false
    /// The app's own animated scroll to the bottom runs until then (or until the scroll view is idle, or at the bottom): its frames never
    /// unpin. The deadline keeps a scroll that never moved (already at the bottom) from hiding a later one.
    private var appScrollingUntil = Date.distantPast
    static let appScrollTime: TimeInterval = 0.5

    /// The thread's geometry: its content's height, the visible area's height, how far it is scrolled, and how far it can be (the
    /// bottom: the content's end plus the bottom inset, where scrollTo(edge: .bottom) lands).
    struct Geo: Equatable { var contentHeight: CGFloat; var containerHeight: CGFloat; var offsetY: CGFloat; var maxOffsetY: CGFloat }
    /// Within this of the end counts as the bottom.
    static let slack: CGFloat = 48
    /// A move up smaller than this is the scroll view settling (an animation's last frames), not someone scrolling.
    static let minimumScroll: CGFloat = 12

    mutating func sent() { pinned = true }
    /// The app starts an animated scroll to the bottom.
    mutating func appScrollStarted(at now: Date = Date()) { appScrollingUntil = now.addingTimeInterval(Self.appScrollTime) }
    mutating func phase(_ p: ScrollPhase) {
        readerScrolling = p == .interacting || p == .decelerating
        if p == .idle || readerScrolling { appScrollingUntil = .distantPast }
    }

    mutating func geometry(from old: Geo, to new: Geo, now: Date = Date()) {
        let atBottom = new.offsetY >= new.maxOffsetY - Self.slack
        if atBottom { pinned = true; appScrollingUntil = .distantPast; return }
        if readerScrolling { pinned = false; return }
        // the app's own animated scroll passes above the bottom on its way (seen: 48 pt): not someone scrolling
        if now < appScrollingUntil { return }
        // no drag: the view moved up while neither the content nor the visible area changed size; that is the reader when it lands at
        // the top (the status bar's tap) or VoiceOver is running (its scrolls have no drag)
        let sameContent = abs(new.contentHeight - old.contentHeight) < 0.5, sameArea = abs(new.containerHeight - old.containerHeight) < 0.5
        let movedUp = new.offsetY < old.offsetY - Self.minimumScroll, atTop = new.offsetY <= Self.slack
        if sameContent && sameArea && movedUp && (atTop || voiceOver) { pinned = false }
    }
}
