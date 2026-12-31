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

    /// Whether a pinned thread needs an explicit scroll nudge after a streaming content-height change:
    /// only when pinned, the reader is not actively dragging, the content height actually changed,
    /// and `.defaultScrollAnchor(.bottom, for: .sizeChanges)` left the offset more than 1 pt above the real bottom (LUL-162).
    static func needsStreamingFollow(pinned: Bool, readerScrolling: Bool, old: ChatPin.Geo, new: ChatPin.Geo) -> Bool {
        guard pinned, !readerScrolling else { return false }
        guard abs(new.contentHeight - old.contentHeight) >= 0.5 else { return false }
        return new.offsetY < new.maxOffsetY - 1
    }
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
    /// True while the reader is actively dragging or decelerating the scroll view.
    var isReaderScrolling: Bool { readerScrolling }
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
    /// Splits a streaming reply into its immutable completed paragraphs and its single active trailing paragraph (LUL-162).
    struct StreamingSplit: Equatable {
        let completed: [Part]
        let active: Part?
    }

    static func split(_ text: String) -> [Part] {
        guard !text.isEmpty else { return [] }
        var out: [Part] = []
        var start = text.startIndex
        while start <= text.endIndex {
            let sep = text.range(of: "\n\n", range: start..<text.endIndex)
            let end = sep?.lowerBound ?? text.endIndex
            let trimmed = text[start..<end].trimmingCharacters(in: .newlines)
            if !trimmed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                out.append(Part(id: out.count, text: trimmed))
            }
            guard let sep else { break }
            start = sep.upperBound
        }
        return out
    }

    static func splitStreaming(_ text: String) -> StreamingSplit {
        let parts = split(text)
        guard let last = parts.last else { return StreamingSplit(completed: [], active: nil) }
        return StreamingSplit(completed: Array(parts.dropLast()), active: last)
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
            .accessibilityHidden(false)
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
        if parts.count == 1, let only = parts.first {
            let slice = ReplySlice(text: only.text, first: true, last: true, fill: false).equatable()
            if let copy {
                slice.contextMenu { Button("Copy", systemImage: "doc.on.doc") { UIPasteboard.general.string = copy } }
                    .accessibilityHidden(true)
            } else {
                slice
            }
        } else {
            VStack(spacing: 0) {
                ForEach(parts) { p in
                    // several paragraphs: the slices share the full width as one bubble
                    // Keep `.contextMenu` per slice (never on a 30-paragraph whole reply, which held the main thread > 30 s)
                    // and hide the per-slice context-menu host from UIAccessibility so iOS 27.3 exposes only ReplyMessage (LUL-162).
                    let slice = ReplySlice(text: p.text, first: p.id == 0, last: p.id == parts.count - 1, fill: true).equatable()
                    if let copy {
                        slice.contextMenu { Button("Copy", systemImage: "doc.on.doc") { UIPasteboard.general.string = copy } }
                            .accessibilityHidden(true)
                    } else {
                        slice
                    }
                }
            }
        }
    }
}

/// Immutable completed paragraphs of an active streaming reply. Compared by value and wrapped in
/// `.geometryGroup()` so tokens appended to the trailing paragraph cause zero body evaluations
/// and zero layout/DisplayList work on earlier paragraphs (LUL-162).
struct CompletedReplySlices: View, Equatable {
    let parts: [ChatParagraphs.Part]

    var body: some View {
        VStack(spacing: 0) {
            ForEach(parts) { p in
                ReplySlice(text: p.text, first: p.id == 0, last: false, fill: true).equatable()
            }
        }
        .geometryGroup()
    }
}

/// Active streaming reply bubble: renders immutable completed paragraphs in one Equatable/geometryGroup
/// block and ONLY the trailing active paragraph below it, keeping 0 pt visual drift vs `ReplyBubble` (LUL-162).
struct StreamingReplyBubble: View {
    let text: String

    var body: some View {
        let split = ChatParagraphs.splitStreaming(text)
        if let active = split.active {
            if split.completed.isEmpty {
                ReplySlice(text: active.text, first: true, last: true, fill: false)
            } else {
                VStack(spacing: 0) {
                    CompletedReplySlices(parts: split.completed).equatable()
                    ReplySlice(text: active.text, first: false, last: true, fill: true)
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
            .accessibilityHidden(true)
            .frame(maxWidth: fill ? .infinity : nil, alignment: .leading)
            // 12 pt between paragraphs, 11 pt inside the bubble's top and bottom
            .padding(.horizontal, 14).padding(.top, first ? 11 : 6).padding(.bottom, last ? 11 : 6)
            .background(alignment: .top) {
                shape.fill(Theme.card).padding(.bottom, -Self.overlap(last: last, scale: scale))
            }
            // the outline: an open edge (where the next slice joins) is drawn past the slice and clipped away; only the outline is
            // clipped, so the fill can reach a pixel into the next slice. A single-paragraph bubble has no open edge, so no clip layer.
            .overlay {
                if first && last {
                    shape.strokeBorder(Theme.line, lineWidth: 1)
                } else {
                    Color.clear
                        .overlay { shape.strokeBorder(Theme.line, lineWidth: 1).padding(.top, first ? 0 : -2).padding(.bottom, last ? 0 : -2) }
                        .clipped()
                }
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

/// Keeps the chat's eager `VStack` O(1) in thread length (LUL-162): mounts only the newest `limit` rows
/// while keeping `VStack` (avoiding the iOS 26.5 `LazyVStack` freeze from LUL-63). Older rows load
/// in pages when the reader scrolls near the top or taps "Show earlier messages".
enum ChatHistoryWindow {
    static let initialLimit = 24
    static let pageSize = 36

    struct Slice: Equatable {
        let visible: [ChatMessageDTO]
        let hiddenCount: Int
    }

    /// Slices `rows` to at most the newest `limit` rows.
    static func slice(_ rows: [ChatMessageDTO], limit: Int) -> Slice {
        let clamped = max(1, limit)
        guard rows.count > clamped else {
            return Slice(visible: rows, hiddenCount: 0)
        }
        return Slice(visible: Array(rows.suffix(clamped)), hiddenCount: rows.count - clamped)
    }

    /// Expands `limit` by `pageSize`, clamped to `total`.
    static func expanded(limit: Int, total: Int) -> Int {
        min(total, max(limit, initialLimit) + pageSize)
    }

    /// Whether scrolling near the top should auto-load an earlier page:
    /// only when hidden rows exist, the reader is not pinned to the bottom, not actively dragging/decelerating,
    /// not actively streaming, the thread is scrollable, and the offset has reached near the top of the loaded window.
    static func shouldAutoLoadEarlier(
        hiddenCount: Int,
        pinned: Bool,
        readerScrolling: Bool,
        busy: Bool,
        geo: ChatPin.Geo
    ) -> Bool {
        guard hiddenCount > 0, !pinned, !readerScrolling, !busy else { return false }
        guard geo.contentHeight > geo.containerHeight + 1 else { return false }
        return geo.offsetY <= 160
    }
}
