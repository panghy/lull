import SwiftUI

/// A fitted sheet's height: what it shows, and the bottom safe area it runs into (the home indicator; 0 with a home button). The cards
/// (ActionCard) and the + Log panel use it, so the two cannot drift.
enum SheetFit {
    static func height(content: CGFloat, bottomInset: CGFloat) -> CGFloat { content + bottomInset }
}

/// Layout metrics and height-settling guard for `LogSheet.menu`.
/// Keeps an unmeasured (`width == 0`) or mode-mismatched pass from overwriting a settled sheet height across remounts.
enum LogMenuLayout: Sendable {
    static let topPadding: CGFloat = 26
    static let horizontalPadding: CGFloat = 16
    static let bottomPadding: CGFloat = 4

    /// Bottom edge of the folded iPhone Duo's system vertical-bar back control (`<`, y = 174...222 on 466×678).
    static let duoTrailingStripBottomY: CGFloat = 222
    /// Breathing room required between the `<` back control and the top of the compact `+ Log` sheet.
    static let duoTrailingStripClearanceMargin: CGFloat = 8
    /// Minimum `sheetTopY` in window coordinates required before `+ Log` may expand over a horizontal safe area.
    static let duoTrailingStripClearanceY: CGFloat = duoTrailingStripBottomY + duoTrailingStripClearanceMargin
    /// Tolerance above `fittedSheetHeight` within which a presented sheet's measured frame is considered settled
    /// (absorbs glass grabber/bottom-margin chrome while ignoring a transient taller prior detent such as `.large`
    /// during `Feed/Sleep/Diaper -> Back -> + Log`).
    static let presentedSheetHeightTolerance: CGFloat = 40

    static func panelWidth(containerWidth: CGFloat) -> CGFloat {
        max(0, containerWidth - horizontalPadding * 2)
    }

    /// Resolves the sheet's top Y in window coordinates once both `windowHeight` and `fittedSheetHeight` are positive.
    /// - Returns `nil` while unmeasured (`windowHeight <= 0 || fittedSheetHeight <= 0`) so an initial `.medium` pass
    ///   never flashes full width or prematurely latches fallback.
    /// - Ignores `measuredSheetTopY` while the sheet is transiently at a significantly taller prior detent
    ///   (`presentedSheetHeight > fittedSheetHeight + 40`), falling back cleanly to `windowHeight - fittedSheetHeight`.
    /// - Otherwise takes `min(measuredSheetTopY, windowHeight - fittedSheetHeight)` so real glass/clamped sheet
    ///   offsets and pending tall detent resizes are both respected.
    static func resolvedSheetTopY(
        measuredSheetTopY: CGFloat?,
        presentedSheetHeight: CGFloat? = nil,
        windowHeight: CGFloat,
        fittedSheetHeight: CGFloat
    ) -> CGFloat? {
        guard windowHeight > 0, fittedSheetHeight > 0 else { return nil }
        let computedTopY = windowHeight - fittedSheetHeight
        if let presentedSheetHeight, presentedSheetHeight > fittedSheetHeight + presentedSheetHeightTolerance {
            return computedTopY
        }
        if let measuredSheetTopY, measuredSheetTopY > 0 {
            return min(measuredSheetTopY, computedTopY)
        }
        return computedTopY
    }

    /// Pure clearance rule (LUL-166 Option A): `+ Log` ignores horizontal container safe areas only when a real
    /// side safe area exists (`sideSafeArea > 0`, no-op on non-Duo devices) and the sheet's top stays at or below
    /// `duoTrailingStripClearanceY` (`230 pt`).
    static func allowsFullWidthOverSideSafeArea(
        sheetTopY: CGFloat,
        windowHeight: CGFloat,
        sideSafeArea: CGFloat
    ) -> Bool {
        guard sideSafeArea > 0, windowHeight > 0 else { return false }
        return sheetTopY >= duoTrailingStripClearanceY
    }

    static func allowsFullWidthOverSideSafeArea(
        measuredSheetTopY: CGFloat? = nil,
        presentedSheetHeight: CGFloat? = nil,
        fittedSheetHeight: CGFloat,
        windowHeight: CGFloat,
        sideSafeArea: CGFloat
    ) -> Bool {
        guard let topY = resolvedSheetTopY(
            measuredSheetTopY: measuredSheetTopY,
            presentedSheetHeight: presentedSheetHeight,
            windowHeight: windowHeight,
            fittedSheetHeight: fittedSheetHeight
        ) else { return false }
        return allowsFullWidthOverSideSafeArea(sheetTopY: topY, windowHeight: windowHeight, sideSafeArea: sideSafeArea)
    }

    /// Anti-oscillation latch: once `+ Log` falls back to native horizontal safe areas for a given
    /// `(dynamicTypeSize, windowHeight)`, it stays in native inset until either changes (narrower rows are never
    /// shorter than full-width rows, so re-expanding cannot safely clear the strip).
    struct FullWidthLatch: Equatable, Sendable {
        var dynamicTypeSize: DynamicTypeSize? = nil
        var windowHeight: CGFloat = 0
        var fellBackToNative = false

        mutating func reset() {
            fellBackToNative = false
        }

        mutating func update(
            dynamicTypeSize: DynamicTypeSize,
            windowHeight: CGFloat,
            sideSafeArea: CGFloat,
            sheetTopY: CGFloat?
        ) -> Bool {
            let roundedHeight = windowHeight.rounded()
            if self.dynamicTypeSize != dynamicTypeSize || abs(self.windowHeight - roundedHeight) >= 1 {
                self.dynamicTypeSize = dynamicTypeSize
                self.windowHeight = roundedHeight
                self.fellBackToNative = false
            }
            guard sideSafeArea > 0, roundedHeight > 0 else { return false }
            if fellBackToNative { return false }
            guard let sheetTopY else { return false }
            if LogMenuLayout.allowsFullWidthOverSideSafeArea(
                sheetTopY: sheetTopY,
                windowHeight: roundedHeight,
                sideSafeArea: sideSafeArea
            ) {
                return true
            }
            fellBackToNative = true
            return false
        }
    }

    static func acceptedHeight(
        current: CGFloat,
        measuredHeight: CGFloat,
        panelWidth: CGFloat,
        renderedUsesRows: Bool,
        dynamicTypeSize: DynamicTypeSize
    ) -> CGFloat? {
        guard measuredHeight > 0, panelWidth > 0 else { return nil }
        let expectedUsesRows = LogTiles.usesRows(dynamicTypeSize, width: panelWidth)
        guard renderedUsesRows == expectedUsesRows else { return nil }
        guard abs(measuredHeight - current) >= 1 else { return nil }
        return measuredHeight
    }
}

/// The + Log panel: three tiles, always Feed, Sleep, Diaper, each in the colour the ring marks it with, and a small line about the last
/// entry (feed and diaper: how long ago, "2h 15m ago"; sleep: "Woke 12:38" or "Asleep 3:05"; "Timer · 12 min" while a feed runs). Rows from xxxLarge up.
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
        func spokenTime(_ d: Date) -> String { RingText.time(d, calendar: calendar) }
        switch t {
        case .feed:
            if let feed {
                let m = Int(feed.activeElapsed(now: now) / 60)
                return Line(text: "Timer · \(m) min", spoken: "timer running, \(m) minute\(m == 1 ? "" : "s")", isTimer: true)
            }
            guard let last = live.filter({ $0.type == EventKind.bottle || $0.type == EventKind.breast }).max(by: { $0.start < $1.start }) else { return Line() }
            return ago(since: last.start, now: now)
        case .sleep:
            let sleeps = live.filter { $0.type == EventKind.sleep }
            if let open = sleeps.filter({ $0.end == nil }).max(by: { $0.start < $1.start }) {
                return Line(text: "Asleep \(Fmt.clock(open.start, calendar: calendar))", spoken: "asleep since \(spokenTime(open.start))")
            }
            guard let woke = sleeps.compactMap(\.end).filter({ $0 <= now }).max() else { return Line() }
            return Line(text: "Woke \(Fmt.clock(woke, calendar: calendar))", spoken: "woke at \(spokenTime(woke))")
        case .diaper:
            guard let last = live.filter({ $0.type == EventKind.diaper }).max(by: { $0.start < $1.start }) else { return Line() }
            return ago(since: last.start, now: now)
        }
    }

    /// How long ago, in floored whole minutes: "Just now", "24m ago", "2h 15m ago", "1d ago" (at most 11 characters).
    static func ago(since start: Date, now: Date) -> Line {
        let total = max(0, Int((now.timeIntervalSince(start) + 1e-6) / 60))
        func plural(_ n: Int, _ unit: String) -> String { "\(n) \(unit)\(n == 1 ? "" : "s")" }
        if total < 1 { return Line(text: "Just now", spoken: "just now") }
        if total < 60 { return Line(text: "\(total)m ago", spoken: "\(plural(total, "minute")) ago") }
        if total < 24 * 60 {
            let h = total / 60, m = total % 60
            if m == 0 { return Line(text: "\(h)h ago", spoken: "\(plural(h, "hour")) ago") }
            return Line(text: "\(h)h \(m)m ago", spoken: "\(plural(h, "hour")) \(plural(m, "minute")) ago")
        }
        let d = total / (24 * 60)
        return Line(text: "\(d)d ago", spoken: "\(plural(d, "day")) ago")
    }

    static func name(_ t: LogPrefs.Tile) -> String { switch t { case .feed: "Feed"; case .sleep: "Sleep"; case .diaper: "Diaper" } }
    /// "Feed, 2 hours 15 minutes ago": the line is part of the button's label, not a separate element.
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
    /// The tile's colour wash over its dark backing: 22% by day, 16% at night.
    static func tintOpacity(night: Bool) -> Double { night ? 0.16 : 0.22 }
    /// The dark backing under the wash. A tinted glass tile on the glass sheet washed out to a pale surface on device (TestFlight: "the
    /// button text is too faint"); a dark backing keeps the light text crisp, by day, at night and in the iPad's popover.
    static func backingOpacity(night: Bool) -> Double { night ? 0.55 : 0.42 }
    /// The last line ("24m ago"): the text colour, a little softer than the title, never the dim colour (too faint on a tile).
    static let lineOpacity = 0.85

    /// From xxxLarge up the last line would wrap in a third of the width: full-width rows instead.
    static func usesRows(_ size: DynamicTypeSize) -> Bool { size >= .xxxLarge }
    /// The narrowest a tile reads well at (its label and last line on one line each).
    static let minTileWidth: CGFloat = 96
    /// Rows also when three tiles (and their 10 pt gaps) would be narrower than that: the folded Duo with its side strip kept clear.
    static func usesRows(_ size: DynamicTypeSize, width: CGFloat) -> Bool {
        usesRows(size) || (width > 0 && width < 3 * minTileWidth + 20)
    }

    /// LUL-141: row icon and chevron metrics scaled with `@ScaledMetric` in `LogTilesPanel`, capped so AX5 rows stay proportional
    /// without cramping titles on narrow phones.
    static let baseRowIconSize: CGFloat = 34
    static let maxRowIconSize: CGFloat = 60
    static let baseRowIconFrame: CGFloat = 44
    static let maxRowIconFrame: CGFloat = 72
    static let baseRowChevronSize: CGFloat = 14
    static let maxRowChevronSize: CGFloat = 26

    static func clampedRowIconSize(_ scaled: CGFloat) -> CGFloat { min(max(scaled, baseRowIconSize), maxRowIconSize) }
    static func clampedRowIconFrame(_ scaled: CGFloat) -> CGFloat { min(max(scaled, baseRowIconFrame), maxRowIconFrame) }
    static func clampedRowChevronSize(_ scaled: CGFloat) -> CGFloat { min(max(scaled, baseRowChevronSize), maxRowChevronSize) }
}

/// A tile's press: it dims and settles a little, as the glass's own press did.
private struct LogTilePress: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .brightness(configuration.isPressed ? -0.06 : 0)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

/// The tiles (or rows), for the iPhone's sheet and the iPad's popover. `pick` opens that entry.
struct LogTilesPanel: View {
    @Bindable var store: AppStore
    var externalWidth: CGFloat? = nil
    let pick: (LogPrefs.Tile) -> Void
    @Environment(\.dynamicTypeSize) private var size
    @State private var localWidth: CGFloat = 0
    @ScaledMetric(relativeTo: .title2) private var scaledRowIconSize: CGFloat = 34
    @ScaledMetric(relativeTo: .title2) private var scaledRowIconFrame: CGFloat = 44
    @ScaledMetric(relativeTo: .body) private var scaledRowChevronSize: CGFloat = 14

    private var effectiveWidth: CGFloat { externalWidth ?? localWidth }
    private var rowIconSize: CGFloat { LogTiles.clampedRowIconSize(scaledRowIconSize) }
    private var rowIconFrame: CGFloat { LogTiles.clampedRowIconFrame(scaledRowIconFrame) }
    private var rowChevronSize: CGFloat { LogTiles.clampedRowChevronSize(scaledRowChevronSize) }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { _ in
            let night = store.home.isNight
            Group {
                if LogTiles.usesRows(size, width: effectiveWidth) {
                    VStack(spacing: 10) { ForEach(LogTiles.order, id: \.self) { item($0, night: night, row: true) } }
                } else {
                    // the three the same height (the tallest's)
                    HStack(spacing: 10) { ForEach(LogTiles.order, id: \.self) { item($0, night: night, row: false) } }
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.width.rounded() } action: { w in
                if externalWidth == nil, w > 0, abs(w - localWidth) >= 1 { localWidth = w }
            }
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
                        icon(t, night: night, size: rowIconSize)
                            .frame(width: rowIconFrame, height: rowIconFrame)
                            .layoutProbe("tile.icon.\(t.rawValue)")
                        VStack(alignment: .leading, spacing: 2) {
                            Text(LogTiles.name(t)).font(Theme.ui(19, weight: .semibold)).foregroundStyle(Theme.text)
                                .lineLimit(1).minimumScaleFactor(0.85)
                            if let text = line.text {
                                Text(text).font(Theme.ui(14, weight: .medium)).foregroundStyle(line.isTimer ? Theme.sun : Theme.text.opacity(LogTiles.lineOpacity))
                                    .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        Spacer(minLength: 8)
                        Image(systemName: "chevron.right").font(.system(size: rowChevronSize, weight: .semibold)).foregroundStyle(Theme.text.opacity(LogTiles.lineOpacity))
                    }
                    .padding(.horizontal, 16).padding(.vertical, 12).frame(maxWidth: .infinity, minHeight: 64)
                } else {
                    VStack(spacing: 6) {
                        icon(t, night: night, size: 34).frame(width: 40, height: 40)
                        Text(LogTiles.name(t)).font(Theme.ui(19, weight: .semibold)).foregroundStyle(Theme.text).lineLimit(1).minimumScaleFactor(0.8)
                        if let text = line.text {
                            Text(text).font(Theme.ui(14, weight: .medium)).foregroundStyle(line.isTimer ? Theme.sun : Theme.text.opacity(LogTiles.lineOpacity)).lineLimit(1).minimumScaleFactor(0.8)
                        }
                    }
                    .padding(.horizontal, 8).padding(.vertical, 14).frame(maxWidth: .infinity, minHeight: 108, maxHeight: .infinity)
                }
            }
            .contentShape(.interaction, shape).contentShape(.accessibility, shape)
            .background {
                // a dark backing, then the ring colour's wash: crisp light text, the tile still reads mint, lavender or peach
                shape.fill(Color.black.opacity(LogTiles.backingOpacity(night: night)))
                shape.fill(tint.opacity(LogTiles.tintOpacity(night: night)))
            }
            .overlay(shape.stroke(tint.opacity(0.5), lineWidth: 1))
        }
        .buttonStyle(LogTilePress())
        .layoutProbe("tile.\(t.rawValue)")
        .accessibilityLabel(LogTiles.spoken(t, line: line))
        .accessibilityIdentifier("tile.\(t.rawValue)")
    }
}
