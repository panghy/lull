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
        XCTAssertEqual(l[.feed]?.text, "Last 2:12 pm", "the newest bottle or breast feed, by its start")
        XCTAssertEqual(l[.sleep]?.text, "Woke 12:38", "awake: when the last sleep ended")
        XCTAssertEqual(l[.diaper]?.text, "Last 1:50 pm")
        XCTAssertEqual(l[.feed]?.spoken, "last at 2:12 PM")
        XCTAssertEqual(l[.sleep]?.spoken, "woke at 12:38 PM")
        XCTAssertFalse(l[.feed]!.isTimer)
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
        XCTAssertEqual(LogTiles.spoken(.feed, line: l[.feed]!), "Feed, last at 2:12 PM")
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
}
