import SwiftUI

/// A fitted sheet's height: what it shows, and the bottom safe area it runs into (the home indicator; 0 with a home button). The cards
/// (ActionCard) and the + Log panel use it, so the two cannot drift.
enum SheetFit {
    static func height(content: CGFloat, bottomInset: CGFloat) -> CGFloat { content + bottomInset }
}

/// The + Log panel: three tiles, always Feed, Sleep, Diaper, each in the colour the ring marks it with, and a small line about the last
/// entry ("Last 2:12 pm", "Woke 12:38" or "Asleep 3:05", "Timer · 12 min" while a feed runs). Rows from xxxLarge up.
enum LogTiles {
    static let order: [LogPrefs.Tile] = [.feed, .sleep, .diaper]

    struct Line: Equatable {
        var text: String?
        var spoken: String?
        /// A feed timer is running: the line is in the sun colour.
        var isTimer = false
    }

    static func line(_ t: LogPrefs.Tile, events: [EventDTO], now: Date, feed: FeedSession?, calendar: Calendar) -> Line {
        let live = events.filter { !$0.deleted && $0.start <= now }
        func clockAmPm(_ d: Date) -> String { Fmt.clockAmPm(d, calendar: calendar) }
        func spokenTime(_ d: Date) -> String { RingText.time(d, calendar: calendar) }
        switch t {
        case .feed:
            if let feed {
                let m = Int(feed.activeElapsed(now: now) / 60)
                return Line(text: "Timer · \(m) min", spoken: "timer running, \(m) minute\(m == 1 ? "" : "s")", isTimer: true)
            }
            guard let last = live.filter({ $0.type == EventKind.bottle || $0.type == EventKind.breast }).max(by: { $0.start < $1.start }) else { return Line() }
            return Line(text: "Last \(clockAmPm(last.start))", spoken: "last at \(spokenTime(last.start))")
        case .sleep:
            let sleeps = live.filter { $0.type == EventKind.sleep }
            if let open = sleeps.filter({ $0.end == nil }).max(by: { $0.start < $1.start }) {
                return Line(text: "Asleep \(Fmt.clock(open.start, calendar: calendar))", spoken: "asleep since \(spokenTime(open.start))")
            }
            guard let woke = sleeps.compactMap(\.end).filter({ $0 <= now }).max() else { return Line() }
            return Line(text: "Woke \(Fmt.clock(woke, calendar: calendar))", spoken: "woke at \(spokenTime(woke))")
        case .diaper:
            guard let last = live.filter({ $0.type == EventKind.diaper }).max(by: { $0.start < $1.start }) else { return Line() }
            return Line(text: "Last \(clockAmPm(last.start))", spoken: "last at \(spokenTime(last.start))")
        }
    }

    static func name(_ t: LogPrefs.Tile) -> String { switch t { case .feed: "Feed"; case .sleep: "Sleep"; case .diaper: "Diaper" } }
    /// "Feed, last at 2:12 PM": the line is part of the button's label, not a separate element.
    static func spoken(_ t: LogPrefs.Tile, line: Line) -> String { [name(t), line.spoken].compactMap { $0 }.joined(separator: ", ") }

    /// The ring's colours: mint feeds, lavender sleep, peach diapers (dimmer at night).
    static func hex(_ t: LogPrefs.Tile, night: Bool) -> UInt32 {
        switch t {
        case .feed: night ? 0x7FC2AE : 0x93DCC4
        case .sleep: night ? 0x9A90DA : 0xB5ABF7
        case .diaper: night ? 0xD59C7A : 0xF2B48C
        }
    }
    static func color(_ t: LogPrefs.Tile, night: Bool) -> Color {
        let h = hex(t, night: night)
        return Color(red: Double((h >> 16) & 0xFF) / 255, green: Double((h >> 8) & 0xFF) / 255, blue: Double(h & 0xFF) / 255)
    }
    /// The tile's glass tint: 18% by day, 14% at night.
    static func tintOpacity(night: Bool) -> Double { night ? 0.14 : 0.18 }

    /// From xxxLarge up the last line would wrap in a third of the width: full-width rows instead.
    static func usesRows(_ size: DynamicTypeSize) -> Bool { size >= .xxxLarge }
    /// The narrowest a tile reads well at (its label and last line on one line each).
    static let minTileWidth: CGFloat = 96
    /// Rows also when three tiles (and their 10 pt gaps) would be narrower than that: the folded Duo with its side strip kept clear.
    static func usesRows(_ size: DynamicTypeSize, width: CGFloat) -> Bool {
        usesRows(size) || (width > 0 && width < 3 * minTileWidth + 20)
    }
}

/// The tiles (or rows), for the iPhone's sheet and the iPad's popover. `pick` opens that entry.
struct LogTilesPanel: View {
    @Bindable var store: AppStore
    let pick: (LogPrefs.Tile) -> Void
    @Environment(\.dynamicTypeSize) private var size
    @State private var width: CGFloat = 0

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { _ in
            let night = store.home.isNight
            GlassEffectContainer(spacing: 10) {
                if LogTiles.usesRows(size, width: width) {
                    VStack(spacing: 10) { ForEach(LogTiles.order, id: \.self) { item($0, night: night, row: true) } }
                } else {
                    // the three the same height (the tallest's)
                    HStack(spacing: 10) { ForEach(LogTiles.order, id: \.self) { item($0, night: night, row: false) } }
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.width.rounded() } action: { if abs($0 - width) >= 1 { width = $0 } }
        }
    }

    @ViewBuilder private func icon(_ t: LogPrefs.Tile, night: Bool, size: CGFloat) -> some View {
        let palette: RingPalette = night ? .night : .day
        switch t {
        case .feed: RingEntryGlyph(kind: .breast(sides: [], minutes: nil), palette: palette, size: size, outline: false)
        case .sleep: Image(systemName: "moon.zzz").font(.system(size: size * 0.8, weight: .medium)).foregroundStyle(LogTiles.color(.sleep, night: night))
        case .diaper: RingEntryGlyph(kind: .diaper(.wet), palette: palette, size: size, outline: false)
        }
    }

    private func item(_ t: LogPrefs.Tile, night: Bool, row: Bool) -> some View {
        let line = LogTiles.line(t, events: store.events, now: store.now, feed: store.feed, calendar: store.calendar)
        let tint = LogTiles.color(t, night: night)
        let shape = RoundedRectangle(cornerRadius: 24, style: .continuous)
        return Button { Haptics.tap(); pick(t) } label: {
            Group {
                if row {
                    HStack(spacing: 14) {
                        icon(t, night: night, size: 34).frame(width: 44, height: 44)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(LogTiles.name(t)).font(Theme.ui(19, weight: .semibold)).foregroundStyle(Theme.text)
                            if let text = line.text { Text(text).font(Theme.ui(14)).foregroundStyle(line.isTimer ? Theme.sun : Theme.textDim) }
                        }
                        Spacer(minLength: 8)
                        Image(systemName: "chevron.right").font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.textDim)
                    }
                    .padding(.horizontal, 16).padding(.vertical, 12).frame(maxWidth: .infinity, minHeight: 64)
                } else {
                    VStack(spacing: 6) {
                        icon(t, night: night, size: 34).frame(width: 40, height: 40)
                        Text(LogTiles.name(t)).font(Theme.ui(19, weight: .semibold)).foregroundStyle(Theme.text).lineLimit(1).minimumScaleFactor(0.8)
                        if let text = line.text {
                            Text(text).font(Theme.ui(14)).foregroundStyle(line.isTimer ? Theme.sun : Theme.textDim).lineLimit(1).minimumScaleFactor(0.8)
                        }
                    }
                    .padding(.horizontal, 8).padding(.vertical, 14).frame(maxWidth: .infinity, minHeight: 108, maxHeight: .infinity)
                }
            }
            .contentShape(.interaction, shape).contentShape(.accessibility, shape)
            .glassEffect(.regular.tint(tint.opacity(LogTiles.tintOpacity(night: night))).interactive(), in: shape)
            .overlay(shape.stroke(tint.opacity(0.45), lineWidth: 1))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(LogTiles.spoken(t, line: line))
        .accessibilityIdentifier("tile.\(t.rawValue)")
    }
}
