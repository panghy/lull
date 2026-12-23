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

    /// Whether the state pill sits right beside the baby chip, on the leading side (LUL-48): on the rail layouts (iPad, unfolded Duo),
    /// so the header's trailing edge stays clear of the window's top-right status cluster. The phone (compact) keeps it trailing.
    static func pairsStatePillLeading(mode: LayoutMode) -> Bool { mode.usesRail }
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

/// A reply's paragraphs, split at blank lines: it is drawn one Text per paragraph, so no single text grows to thousands of points (on the
/// SE at the accessibility sizes a 30-paragraph reply as one Text hung the app, or made the scroll view jump), and as it streams only the
/// last paragraph changes. The ids are the paragraphs' places, so the ones already there keep theirs.
enum ChatParagraphs {
    struct Part: Identifiable, Equatable { let id: Int; let text: String }
    static func split(_ text: String) -> [Part] {
        text.components(separatedBy: "\n\n")
            .map { $0.trimmingCharacters(in: .newlines) }
            .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
            .enumerated().map { Part(id: $0.offset, text: $0.element) }
    }
    /// What VoiceOver reads and Copy copies: the whole reply.
    static func spoken(_ text: String) -> String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
}

/// A reply in its bubble, a slice per paragraph: each paragraph is a Text with its own share of the bubble's background and outline, so no
/// single view or layer is thousands of points tall (on the SE at the accessibility sizes a 30-paragraph reply as one bubble, over 10,000 pt,
/// was not drawn at all). The slices meet with no gap and no line between them.
/// A saved reply: its bubble, and one message to VoiceOver (the whole reply, with Copy, as the long-press offers it on its paragraphs).
struct ReplyMessage: View, Equatable {   // compared by its text: a page redraw leaves an open Copy menu alone (ParentMessage)
    let text: String
    var body: some View {
        let whole = ChatParagraphs.spoken(text)
        ReplyBubble(text: text, copy: whole)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(whole)
            .accessibilityAddTraits(.isStaticText)
            .accessibilityAction(named: "Copy") { UIPasteboard.general.string = whole }
    }
}

struct ReplyBubble: View {
    let text: String
    /// What Copy copies (the whole reply), on a long-press of any paragraph; nil: no menu (a reply still streaming).
    var copy: String? = nil
    var body: some View {
        let parts = ChatParagraphs.split(text)
        VStack(spacing: 0) {
            ForEach(parts) { p in
                // one paragraph: the bubble hugs its text; several: the slices share the full width, one bubble
                let slice = ReplySlice(text: p.text, first: p.id == 0, last: p.id == parts.count - 1, fill: parts.count > 1).equatable()
                if let copy {
                    slice.contextMenu { Button("Copy", systemImage: "doc.on.doc") { UIPasteboard.general.string = copy } }
                } else {
                    slice
                }
            }
        }
    }
}

/// One paragraph of a reply with its slice of the bubble (see ReplyBubble).
struct ReplySlice: View, Equatable {
    let text: String
    let first: Bool
    let last: Bool
    /// Takes the full width (a reply of several paragraphs); else hugs the text.
    var fill = true
    @Environment(\.displayScale) private var scale

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.text == rhs.text && lhs.first == rhs.first && lhs.last == rhs.last && lhs.fill == rhs.fill
    }

    /// How far a slice's fill reaches past its bottom: a pixel into the next slice (which draws over it), so no hairline shows where
    /// slice heights fall between pixels; none for the last.
    static func overlap(last: Bool, scale: CGFloat) -> CGFloat { last ? 0 : 1 / max(scale, 1) }
    struct Radii { var topLeading: CGFloat; var topTrailing: CGFloat; var bottomLeading: CGFloat; var bottomTrailing: CGFloat }
    /// The bubble's corners (ChatView.bubble, Lull's side): the first slice has its top ones, the last its bottom ones.
    static func radii(first: Bool, last: Bool) -> Radii {
        Radii(topLeading: first ? 20 : 0, topTrailing: first ? 20 : 0, bottomLeading: last ? 6 : 0, bottomTrailing: last ? 20 : 0)
    }

    var body: some View {
        let r = Self.radii(first: first, last: last)
        let shape = UnevenRoundedRectangle(topLeadingRadius: r.topLeading, bottomLeadingRadius: r.bottomLeading,
                                           bottomTrailingRadius: r.bottomTrailing, topTrailingRadius: r.topTrailing, style: .continuous)
        Text(text).font(Theme.ui(15.5)).lineSpacing(3).foregroundStyle(Theme.text)
            .frame(maxWidth: fill ? .infinity : nil, alignment: .leading)
            // 12 pt between paragraphs, 11 pt inside the bubble's top and bottom
            .padding(.horizontal, 14).padding(.top, first ? 11 : 6).padding(.bottom, last ? 11 : 6)
            .background(alignment: .top) {
                shape.fill(Theme.card).padding(.bottom, -Self.overlap(last: last, scale: scale))
            }
            // the outline: an open edge (where the next slice joins) is drawn past the slice and clipped away; only the outline is
            // clipped, so the fill can reach a pixel into the next slice
            .overlay {
                Color.clear
                    .overlay { shape.strokeBorder(Theme.line, lineWidth: 1).padding(.top, first ? 0 : -2).padding(.bottom, last ? 0 : -2) }
                    .clipped()
            }
    }
}

/// The one suggested follow-up above the composer.
enum ChatSuggestion {
    /// On an empty thread, or when the server sent none (an older server).
    static let fallback = "What can you do?"

    /// The chip's text, or nil to hide it: hidden while a reply streams and while the composer has text.
    static func chip(suggestion: String?, threadEmpty: Bool, busy: Bool, input: String) -> String? {
        guard !busy, input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        guard !threadEmpty, let s = suggestion?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty else { return fallback }
        return s
    }

    /// The label is the visible text (Voice Control's "Tap <text>"); this says what the chip is.
    static let hint = "Suggested question; sends it"
}
