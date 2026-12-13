import XCTest
@testable import Lull

/// History's week row and day list: which week a day is in (the phone's region decides the first day), the label, the arrows,
/// the month grid, and one day's entries, newest first, with their counts.
@MainActor final class HistoryWeekTests: XCTestCase {
    func cal(firstWeekday: Int, tz: String = "UTC") -> Calendar {
        var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: tz)!; c.firstWeekday = firstWeekday; return c
    }
    func day(_ y: Int, _ m: Int, _ d: Int, _ h: Int = 12, _ min: Int = 0, _ c: Calendar) -> Date {
        c.date(from: DateComponents(year: y, month: m, day: d, hour: h, minute: min))!
    }
    func ev(_ type: String, _ start: Date, end: Date? = nil, id: String = UUID().uuidString) -> EventDTO {
        EventDTO(id: id, type: type, start: start, end: end ?? start, payload: [:], updatedAt: start)
    }

    // MARK: The week

    func testTheWeekStartsOnTheRegionsFirstDay() {
        let us = cal(firstWeekday: 1), uk = cal(firstWeekday: 2)
        let sat = day(2026, 12, 12, 14, 0, us)   // Saturday 12 December
        XCTAssertEqual(HistoryWeek.start(of: sat, calendar: us), day(2026, 12, 6, 0, 0, us), "Sunday first: 6 December")
        XCTAssertEqual(HistoryWeek.start(of: sat, calendar: uk), day(2026, 12, 7, 0, 0, uk), "Monday first: 7 December")
        XCTAssertEqual(HistoryWeek.days(from: HistoryWeek.start(of: sat, calendar: uk), calendar: uk).map { uk.component(.day, from: $0) },
                       [7, 8, 9, 10, 11, 12, 13])
        XCTAssertEqual(HistoryWeek.letters(from: HistoryWeek.start(of: sat, calendar: us), calendar: us), ["S", "M", "T", "W", "T", "F", "S"])
        XCTAssertEqual(HistoryWeek.letters(from: HistoryWeek.start(of: sat, calendar: uk), calendar: uk), ["M", "T", "W", "T", "F", "S", "S"])
    }

    func testTheLabelReadsOneMonthTwoMonthsOrTwoYears() {
        let c = cal(firstWeekday: 1)
        XCTAssertEqual(HistoryWeek.label(day(2026, 12, 7, 0, 0, c), calendar: c), "7 – 13 December")
        XCTAssertEqual(HistoryWeek.label(day(2026, 11, 30, 0, 0, c), calendar: c), "30 Nov – 6 Dec")
        XCTAssertEqual(HistoryWeek.label(day(2026, 12, 27, 0, 0, c), calendar: c), "27 Dec 2026 – 2 Jan 2027")
    }

    func testTheArrowsMoveAWeekAndForwardStopsAtThisWeek() {
        let c = cal(firstWeekday: 2)
        let today = day(2026, 12, 13, 14, 0, c)   // Sunday 13 December: the last day of a Monday-first week
        let this = HistoryWeek.start(of: today, calendar: c)
        XCTAssertEqual(this, day(2026, 12, 7, 0, 0, c))
        XCTAssertFalse(HistoryWeek.canGoForward(this, today: today, calendar: c))
        let back = HistoryWeek.shifted(this, weeks: -1, calendar: c)
        XCTAssertEqual(back, day(2026, 11, 30, 0, 0, c))
        XCTAssertTrue(HistoryWeek.canGoForward(back, today: today, calendar: c))
        // across a year, and a month
        let jan = HistoryWeek.start(of: day(2027, 1, 2, 9, 0, c), calendar: c)
        XCTAssertEqual(jan, day(2026, 12, 28, 0, 0, c))
        XCTAssertEqual(HistoryWeek.shifted(jan, weeks: 1, calendar: c), day(2027, 1, 4, 0, 0, c))
    }

    func testAWeekAcrossTheClockChangeHasSevenDays() {
        let c = cal(firstWeekday: 1, tz: "America/New_York")   // the clocks go back on Sunday 1 November 2026
        let start = HistoryWeek.start(of: day(2026, 11, 3, 12, 0, c), calendar: c)
        let days = HistoryWeek.days(from: start, calendar: c)
        XCTAssertEqual(days.count, 7)
        XCTAssertEqual(days.map { c.component(.day, from: $0) }, [1, 2, 3, 4, 5, 6, 7])
        XCTAssertTrue(days.allSatisfy { c.component(.hour, from: $0) == 0 }, "each day starts at midnight")
    }

    // MARK: The month grid

    func testTheMonthGridStartsOnTheRegionsFirstDayAndHasWholeWeeks() {
        let us = cal(firstWeekday: 1)
        let g = HistoryMonth.grid(for: day(2026, 12, 13, 12, 0, us), calendar: us)
        XCTAssertEqual(g.count % 7, 0)
        XCTAssertEqual(us.component(.day, from: g.first!.date), 29, "Sunday 29 November leads December 2026")
        XCTAssertFalse(g.first!.inMonth)
        XCTAssertEqual(g.filter(\.inMonth).count, 31)
        let uk = cal(firstWeekday: 2)
        XCTAssertEqual(uk.component(.day, from: HistoryMonth.grid(for: day(2026, 12, 13, 12, 0, uk), calendar: uk).first!.date), 30)
        XCTAssertEqual(HistoryMonth.title(day(2026, 12, 13, 12, 0, us), calendar: us), "December 2026")
    }

    // MARK: One day

    func testADaysEntriesAreThatDaysNewestFirst() {
        let c = cal(firstWeekday: 1)
        let d = day(2026, 12, 13, 0, 0, c)
        let all = [ev(EventKind.diaper, day(2026, 12, 13, 9, 0, c), id: "a"), ev(EventKind.bottle, day(2026, 12, 13, 14, 12, c), id: "b"),
                   ev(EventKind.sleep, day(2026, 12, 12, 19, 0, c), end: day(2026, 12, 13, 6, 0, c), id: "night"),
                   ev(EventKind.breast, day(2026, 12, 14, 0, 5, c), id: "next"), ev(EventKind.sleep, day(2026, 12, 13, 11, 4, c), id: "nap")]
        XCTAssertEqual(HistoryDay.events(on: d, in: all, calendar: c).map(\.id), ["b", "nap", "a"],
                       "by the day each entry started; the night that began the evening before is that evening's")
    }

    func testTheHeadingCountsNapsNightsFeedsAndDiapers() {
        let c = cal(firstWeekday: 1)
        func at(_ h: Int) -> Date { day(2026, 12, 13, h, 0, c) }
        let es = [ev(EventKind.sleep, at(9)), ev(EventKind.sleep, at(13)), ev(EventKind.sleep, at(19)),
                  ev(EventKind.bottle, at(7)), ev(EventKind.breast, at(10)), ev(EventKind.diaper, at(8)), ev(EventKind.decision, at(12))]
        XCTAssertEqual(HistoryDay.counts(es, calendar: c), "2 naps · 1 night · 2 feeds · 1 diaper")
        XCTAssertEqual(HistoryDay.counts([ev(EventKind.bottle, at(7))], calendar: c), "1 feed")
        XCTAssertEqual(HistoryDay.counts([], calendar: c), "")
        XCTAssertEqual(HistoryDay.title(day(2026, 12, 12, 0, 0, c), calendar: c), "Saturday 12 December")
        XCTAssertEqual(HistoryDay.addTitle(day(2026, 12, 4, 0, 0, c), calendar: c), "Add an entry for 4 December")
    }

    func testDaysWithEntriesAreMarked() {
        let c = cal(firstWeekday: 1)
        let es = [ev(EventKind.diaper, day(2026, 12, 13, 9, 0, c)), ev(EventKind.bottle, day(2026, 12, 13, 14, 0, c)), ev(EventKind.sleep, day(2026, 12, 10, 23, 30, c))]
        XCTAssertEqual(HistoryDay.daysWithEntries(es, calendar: c), [day(2026, 12, 13, 0, 0, c), day(2026, 12, 10, 0, 0, c)])
    }

    func testAnEntryAddedForAPastDayGetsThatDayAtTheSameTime() {
        let c = cal(firstWeekday: 1)
        let now = day(2026, 12, 13, 14, 10, c)
        XCTAssertEqual(HistoryDay.entryTime(for: day(2026, 12, 4, 0, 0, c), now: now, calendar: c), day(2026, 12, 4, 14, 10, c))
        XCTAssertEqual(HistoryDay.entryTime(for: day(2026, 12, 13, 0, 0, c), now: now, calendar: c), now, "today: now")
    }
}
