import XCTest
import SwiftUI
@testable import Lull

/// The + Log panel: three tiles in a fixed order (Feed, Sleep, Diaper), each tinted as the ring marks it, with a small line about the last
/// entry; rows from xxxLarge up; the sheet as tall as its tiles plus the bottom safe area (as the cards fit).
@MainActor final class LogTilesTests: XCTestCase {
    var cal: Calendar = { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }()
    func t(_ h: Int, _ m: Int = 0) -> Date { cal.date(from: DateComponents(year: 2026, month: 12, day: 8, hour: h, minute: m))! }
    override func setUp() { Fmt.use24hOverride = false }
    override func tearDown() { Fmt.use24hOverride = nil }

    func ev(_ id: String, _ type: String, _ s: Date, _ e: Date? = nil) -> EventDTO { EventDTO(id: id, type: type, start: s, end: e, updatedAt: s) }
    var day: [EventDTO] {
        [ev("n1", EventKind.sleep, t(8, 56), t(9, 50)), ev("n2", EventKind.sleep, t(11, 4), t(12, 38)),
         ev("b1", EventKind.bottle, t(10, 40), t(10, 40)), ev("b2", EventKind.breast, t(14, 12), t(14, 27)),
         ev("d1", EventKind.diaper, t(13, 50))]
    }
    func lines(_ events: [EventDTO], now: Date, feed: FeedSession? = nil) -> [LogPrefs.Tile: LogTiles.Line] {
        Dictionary(uniqueKeysWithValues: LogTiles.order.map { ($0, LogTiles.line($0, events: events, now: now, feed: feed, calendar: cal)) })
    }

    func testTheOrderIsFixed() {
        XCTAssertEqual(LogTiles.order, [.feed, .sleep, .diaper], "always Feed, Sleep, Diaper: never by what was logged last")
    }

    func testEachTileSaysWhenItsLastEntryWas() {
        let l = lines(day, now: t(14, 30))
        XCTAssertEqual(l[.feed]?.text, "18m ago", "the newest bottle or breast feed, by its start")
        XCTAssertEqual(l[.sleep]?.text, "Woke 12:38", "awake: when the last sleep ended")
        XCTAssertEqual(l[.diaper]?.text, "40m ago")
        XCTAssertEqual(l[.feed]?.spoken, "18 minutes ago")
        XCTAssertEqual(l[.sleep]?.spoken, "woke at 12:38 PM")
        XCTAssertFalse(l[.feed]!.isTimer)
    }

    func testRelativeTimeBands() {
        func diaper(_ ago: TimeInterval) -> LogTiles.Line { LogTiles.line(.diaper, events: [ev("d", EventKind.diaper, t(10))], now: t(10).addingTimeInterval(ago), feed: nil, calendar: cal) }
        let cases: [(TimeInterval, String, String)] = [
            (0, "Just now", "just now"), (59, "Just now", "just now"),
            (60, "1m ago", "1 minute ago"), (24 * 60, "24m ago", "24 minutes ago"), (59 * 60 + 59, "59m ago", "59 minutes ago"),
            (3600, "1h ago", "1 hour ago"), (2 * 3600, "2h ago", "2 hours ago"),
            (3600 + 60, "1h 1m ago", "1 hour 1 minute ago"), (2 * 3600 + 15 * 60, "2h 15m ago", "2 hours 15 minutes ago"),
            (23 * 3600 + 59 * 60, "23h 59m ago", "23 hours 59 minutes ago"),
            (24 * 3600, "1d ago", "1 day ago"), (48 * 3600, "2d ago", "2 days ago")]
        for (s, text, spoken) in cases {
            XCTAssertEqual(diaper(s).text, text, "\(s)s"); XCTAssertEqual(diaper(s).spoken, spoken, "\(s)s")
            XCTAssertLessThanOrEqual(diaper(s).text!.count, 11)
        }
        XCTAssertEqual(LogTiles.spoken(.feed, line: LogTiles.line(.feed, events: [ev("b", EventKind.bottle, t(10))], now: t(10), feed: nil, calendar: cal)), "Feed, just now")
        XCTAssertEqual(LogTiles.spoken(.diaper, line: diaper(0)), "Diaper, just now")
        XCTAssertEqual(LogTiles.line(.feed, events: [ev("b", EventKind.bottle, t(10))], now: t(12, 15), feed: nil, calendar: cal).text, "2h 15m ago")
    }

    func testAsleepTheSleepTileSaysSince() {
        let l = lines(day + [ev("n3", EventKind.sleep, t(15, 5))], now: t(15, 40))
        XCTAssertEqual(l[.sleep]?.text, "Asleep 3:05")
        XCTAssertEqual(l[.sleep]?.spoken, "asleep since 3:05 PM")
    }

    func testARunningFeedShowsItsTimer() {
        let f = FeedSession(eventID: "b3", startedAt: t(15, 0), sides: ["left"], pausedAt: nil, pausedTotal: 0, current: "left")
        let l = lines(day, now: t(15, 12), feed: f)
        XCTAssertEqual(l[.feed]?.text, "Timer · 12 min")
        XCTAssertTrue(l[.feed]!.isTimer, "in the sun colour")
        XCTAssertEqual(l[.feed]?.spoken, "timer running, 12 minutes")
    }

    func testNothingLoggedHasNoLine() {
        let l = lines([], now: t(9))
        XCTAssertNil(l[.feed]?.text); XCTAssertNil(l[.sleep]?.text); XCTAssertNil(l[.diaper]?.text)
        XCTAssertTrue(lines([ev("x", EventKind.diaper, t(8), nil)].map { var e = $0; e.deleted = true; return e }, now: t(9))[.diaper]?.text == nil,
                      "a deleted entry does not count")
    }

    func testTheSpokenLabelIsOneSentence() {
        let l = lines(day, now: t(14, 30))
        XCTAssertEqual(LogTiles.spoken(.feed, line: l[.feed]!), "Feed, 18 minutes ago")
        XCTAssertEqual(LogTiles.spoken(.diaper, line: LogTiles.Line(text: nil, spoken: nil)), "Diaper")
    }

    func testTheTintsMatchTheRing() {
        XCTAssertEqual(LogTiles.hex(.feed, night: false), 0x93DCC4); XCTAssertEqual(LogTiles.hex(.feed, night: true), 0x7FC2AE)
        XCTAssertEqual(LogTiles.hex(.sleep, night: false), 0xB5ABF7); XCTAssertEqual(LogTiles.hex(.sleep, night: true), 0x9A90DA)
        XCTAssertEqual(LogTiles.hex(.diaper, night: false), 0xF2B48C); XCTAssertEqual(LogTiles.hex(.diaper, night: true), 0xD59C7A)
        XCTAssertEqual(LogTiles.tintOpacity(night: false), 0.22); XCTAssertEqual(LogTiles.tintOpacity(night: true), 0.16)
    }

    /// The tiles sit on a dark backing (not tinted glass on the glass sheet, which washed out on device), and the last line is the text
    /// colour, softened, never the dim one.
    func testTheTilesHaveADarkBackingAndAReadableLastLine() {
        XCTAssertGreaterThanOrEqual(LogTiles.backingOpacity(night: false), 0.4)
        XCTAssertGreaterThan(LogTiles.backingOpacity(night: true), LogTiles.backingOpacity(night: false), "darker at night")
        XCTAssertGreaterThanOrEqual(LogTiles.lineOpacity, 0.8)
    }

    func testRowsFromXXXLargeUp() {
        XCTAssertFalse(LogTiles.usesRows(.large)); XCTAssertFalse(LogTiles.usesRows(.xxLarge))
        XCTAssertTrue(LogTiles.usesRows(.xxxLarge)); XCTAssertTrue(LogTiles.usesRows(.accessibility3))
    }

    /// Three tiles need about 96 pt each: narrower (the folded Duo, its side strip kept clear on both sides) they become rows.
    func testRowsWhenThreeTilesWouldBeTooNarrow() {
        XCTAssertFalse(LogTiles.usesRows(.large, width: 370), "a 17 Pro")
        XCTAssertFalse(LogTiles.usesRows(.large, width: 327), "an SE")
        XCTAssertTrue(LogTiles.usesRows(.large, width: 266), "the folded Duo")
        XCTAssertTrue(LogTiles.usesRows(.xxxLarge, width: 370), "large text")
        XCTAssertFalse(LogTiles.usesRows(.large, width: 0), "not measured yet: tiles")
    }

    func testTheFittedHeightCountsTheBottomSafeArea() {
        XCTAssertEqual(SheetFit.height(content: 190, bottomInset: 34), 224, "the tiles plus the home indicator's inset")
        XCTAssertEqual(SheetFit.height(content: 190, bottomInset: 0), 190, "a home button: none")
    }

    func testLogMenuLayoutPanelWidthSubtractsPaddingAndFloorsAtZero() {
        XCTAssertEqual(LogMenuLayout.topPadding, 26)
        XCTAssertEqual(LogMenuLayout.horizontalPadding, 16)
        XCTAssertEqual(LogMenuLayout.bottomPadding, 4)
        XCTAssertEqual(LogMenuLayout.panelWidth(containerWidth: 382), 350)
        XCTAssertEqual(LogMenuLayout.panelWidth(containerWidth: 298), 266)
        XCTAssertEqual(LogMenuLayout.panelWidth(containerWidth: 32), 0)
        XCTAssertEqual(LogMenuLayout.panelWidth(containerWidth: 20), 0)
        XCTAssertEqual(LogMenuLayout.panelWidth(containerWidth: 0), 0)
    }

    func testLogMenuLayoutAcceptedHeightRejectsZeroWidthOrNonPositiveHeight() {
        XCTAssertNil(LogMenuLayout.acceptedHeight(current: 0, measuredHeight: 138, panelWidth: 0, renderedUsesRows: false, dynamicTypeSize: .large))
        XCTAssertNil(LogMenuLayout.acceptedHeight(current: 242, measuredHeight: 138, panelWidth: 0, renderedUsesRows: false, dynamicTypeSize: .large))
        XCTAssertNil(LogMenuLayout.acceptedHeight(current: 0, measuredHeight: 0, panelWidth: 350, renderedUsesRows: false, dynamicTypeSize: .large))
        XCTAssertNil(LogMenuLayout.acceptedHeight(current: 0, measuredHeight: -10, panelWidth: 350, renderedUsesRows: false, dynamicTypeSize: .large))
    }

    func testLogMenuLayoutAcceptedHeightRejectsModeMismatchAndPreservesSettledHeight() {
        // Duo width==0 HStack flash bug: rendered HStack (false) when 266 pt expects VStack rows (true)
        XCTAssertNil(LogMenuLayout.acceptedHeight(current: 242, measuredHeight: 138, panelWidth: 266, renderedUsesRows: false, dynamicTypeSize: .large),
                     "must not overwrite settled VStack height with an HStack first-pass measurement")
        XCTAssertNil(LogMenuLayout.acceptedHeight(current: 0, measuredHeight: 138, panelWidth: 266, renderedUsesRows: false, dynamicTypeSize: .large))
        // Wide phone VStack mismatch: rendered rows (true) when 350 pt at .large expects horizontal tiles (false)
        XCTAssertNil(LogMenuLayout.acceptedHeight(current: 138, measuredHeight: 242, panelWidth: 350, renderedUsesRows: true, dynamicTypeSize: .large))
        // AX5 HStack mismatch: rendered tiles (false) when AX5 expects rows (true)
        XCTAssertNil(LogMenuLayout.acceptedHeight(current: 300, measuredHeight: 150, panelWidth: 350, renderedUsesRows: false, dynamicTypeSize: .accessibility5))
    }

    func testLogMenuLayoutAcceptedHeightAcceptsSettledLayoutsAndIgnoresSubPointJitter() {
        XCTAssertEqual(LogMenuLayout.acceptedHeight(current: 0, measuredHeight: 242, panelWidth: 266, renderedUsesRows: true, dynamicTypeSize: .large), 242)
        XCTAssertEqual(LogMenuLayout.acceptedHeight(current: 0, measuredHeight: 138, panelWidth: 350, renderedUsesRows: false, dynamicTypeSize: .large), 138)
        XCTAssertEqual(LogMenuLayout.acceptedHeight(current: 0, measuredHeight: 320, panelWidth: 350, renderedUsesRows: true, dynamicTypeSize: .accessibility5), 320)
        // Sub-1pt jitter is ignored
        XCTAssertNil(LogMenuLayout.acceptedHeight(current: 242, measuredHeight: 242, panelWidth: 266, renderedUsesRows: true, dynamicTypeSize: .large))
        XCTAssertNil(LogMenuLayout.acceptedHeight(current: 242, measuredHeight: 242.9, panelWidth: 266, renderedUsesRows: true, dynamicTypeSize: .large))
        XCTAssertNil(LogMenuLayout.acceptedHeight(current: 242, measuredHeight: 241.1, panelWidth: 266, renderedUsesRows: true, dynamicTypeSize: .large))
        // Genuine >= 1pt update is accepted
        XCTAssertEqual(LogMenuLayout.acceptedHeight(current: 242, measuredHeight: 243, panelWidth: 266, renderedUsesRows: true, dynamicTypeSize: .large), 243)
    }
}
