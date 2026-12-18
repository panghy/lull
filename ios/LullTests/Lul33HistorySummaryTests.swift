import XCTest
@testable import Lull

/// LUL-33: History's day heading counts full night wakings (not stirs, not the morning wake) and totals the day's feeds midnight to
/// midnight; the Home Screen medium widget has a round Feed button beside a full-width Woke up / Asleep capsule.
@MainActor final class Lul33HistorySummaryTests: XCTestCase {
    var c: Calendar = { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }()
    /// 12 December 2026 is the day under test; `d` is its midnight.
    var d: Date { at(12, 0, 0) }
    func at(_ day: Int, _ h: Int, _ m: Int) -> Date { c.date(from: DateComponents(year: 2026, month: 12, day: day, hour: h, minute: m))! }
    func ev(_ type: String, _ start: Date, end: Date? = nil, _ payload: [String: JSONValue] = [:], deleted: Bool = false) -> EventDTO {
        var e = EventDTO(id: UUID().uuidString, type: type, start: start, end: end, payload: payload, updatedAt: start)
        if deleted { e.deletedAt = start }
        return e
    }
    func dayEvents(_ all: [EventDTO]) -> [EventDTO] { HistoryDay.events(on: d, in: all, calendar: c) }
    func counts(_ all: [EventDTO]) -> String { HistoryDay.counts(dayEvents(all), day: d, allEvents: all, plan: nil, calendar: c) }

    // MARK: Night wakings

    func testASleepThroughTheNightIsTheMorningWakeNotAWaking() {
        XCTAssertEqual(counts([ev(EventKind.sleep, at(11, 19, 30), end: at(12, 6, 50))]), "")
    }
    func testAPostMidnightWakeFromYesterdaysSleepIsOneWaking() {
        XCTAssertEqual(counts([ev(EventKind.sleep, at(11, 19, 30), end: at(12, 2, 15))]), "1 night waking")
    }
    func testTwoOrMoreWakingsArePlural() {
        let all = [ev(EventKind.sleep, at(11, 19, 30), end: at(11, 22, 30)), ev(EventKind.sleep, at(11, 23, 0), end: at(12, 2, 15)),
                   ev(EventKind.sleep, at(12, 2, 40), end: at(12, 6, 50))]
        XCTAssertEqual(counts(all), "1 night waking", "only the 2:15 AM wake ends on the 12th at night; the 10:30 PM one is the 11th's")
        let other = [ev(EventKind.sleep, at(12, 19, 30), end: at(12, 22, 30)), ev(EventKind.sleep, at(12, 1, 0), end: at(12, 2, 15)),
                     ev(EventKind.sleep, at(12, 3, 0), end: at(12, 3, 40))]
        XCTAssertEqual(counts(other), "3 night wakings")
    }
    func testAStirIsNotAWaking() {
        XCTAssertEqual(counts([ev(EventKind.stir, at(12, 1, 20)), ev(EventKind.sleep, at(11, 19, 30), end: at(12, 6, 50))]), "")
    }
    func testUpForTheDayMakesTheWakeTheMorningNotAWaking() {
        let all = [ev(EventKind.sleep, at(11, 19, 30), end: at(12, 4, 50)), ev(EventKind.dayStart, at(12, 4, 52))]
        XCTAssertEqual(counts(all), "")
    }
    func testDeletedAndOpenSleepsAreNotWakings() {
        XCTAssertEqual(counts([ev(EventKind.sleep, at(11, 19, 30), end: at(12, 2, 15), deleted: true), ev(EventKind.sleep, at(12, 1, 0))]), "")
    }
    func testNapsStillCountFromTheDaysOwnDaytimeSleeps() {
        let all = [ev(EventKind.sleep, at(12, 9, 0), end: at(12, 10, 0)), ev(EventKind.sleep, at(12, 13, 0), end: at(12, 14, 0)),
                   ev(EventKind.sleep, at(11, 19, 30), end: at(12, 2, 15))]
        XCTAssertEqual(counts(all), "2 naps · 1 night waking")
    }

    // MARK: Feed totals

    func bottle(_ h: Int, taken: Double? = nil, offered: Double? = nil, day: Int = 12) -> EventDTO {
        var p: [String: JSONValue] = [:]
        if let taken { p["takenMl"] = .number(taken) }
        if let offered { p["offeredMl"] = .number(offered) }
        return ev(EventKind.bottle, at(day, h, 0), p)
    }
    func breast(_ h: Int, minutes: Int?) -> EventDTO {
        ev(EventKind.breast, at(12, h, 0), end: minutes.map { at(12, h, 0).addingTimeInterval(Double($0) * 60) })
    }
    func testBottleOnlyTakenFallsBackToOfferedOnlyWhenTakenIsMissing() {
        XCTAssertEqual(counts([bottle(7, taken: 120, offered: 150), bottle(10, offered: 90), bottle(13, taken: 0, offered: 100)]), "3 feeds (210 ml)")
    }
    func testBreastOnlyInMinutes() {
        XCTAssertEqual(counts([breast(7, minutes: 12), breast(10, minutes: 20), breast(13, minutes: 16)]), "3 feeds (48 min)")
    }
    func testMixedAndAmountlessAndUnended() {
        XCTAssertEqual(counts([bottle(7, taken: 90), breast(9, minutes: 15)]), "2 feeds (90 ml, 15 min)")
        XCTAssertEqual(counts([bottle(7), breast(9, minutes: nil), breast(11, minutes: 0)]), "3 feeds")
        XCTAssertEqual(counts([bottle(7, taken: 60)]), "1 feed (60 ml)")
    }
    func testTotalsAreMidnightToMidnightAndSkipDeleted() {
        let gone = ev(EventKind.bottle, at(12, 8, 0), ["takenMl": .number(500)], deleted: true)
        let yesterday = bottle(23, taken: 200, day: 11)
        XCTAssertEqual(counts([bottle(0, taken: 100), bottle(23, taken: 50), gone, yesterday]), "2 feeds (150 ml)")
    }

    // MARK: Widget

    func testMediumWidgetHasARoundFeedButtonAndAFullWidthPrimaryCapsule() throws {
        let root = #filePath.replacingOccurrences(of: "LullTests/Lul33HistorySummaryTests.swift", with: "")
        let s = try String(contentsOfFile: root + "LullWidgetShared/LullWidgetViews.swift", encoding: .utf8)
        let lo = try XCTUnwrap(s.range(of: "struct LullHomeMediumView")), hi = try XCTUnwrap(s.range(of: "// MARK: Lock Screen"))
        let m = String(s[lo.lowerBound..<hi.lowerBound])
        for needle in ["Image(systemName: \"drop.fill\")", ".system(size: 14, weight: .semibold)", ".frame(width: 34, height: 34)", "Circle().fill(ink.pill)",
                       ".contentShape(Circle())", ".accessibilityLabel(\"Log a feed\")", "\"Woke up\"", "\"Asleep\"", ".padding(.horizontal, 10)",
                       ".frame(maxWidth: .infinity, minHeight: 34)", "Capsule().fill(ink.accent(display))", ".widgetAccentable(true)"] {
            XCTAssertTrue(m.contains(needle), needle)
        }
        XCTAssertFalse(m.contains("pill(\"Feed\""), "no Feed capsule any more")
    }
}
