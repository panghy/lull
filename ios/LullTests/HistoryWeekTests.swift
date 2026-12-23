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
        let es = [ev(EventKind.sleep, at(9)), ev(EventKind.sleep, at(13)), EventDTO(type: EventKind.sleep, start: at(20), end: nil, updatedAt: at(20)),
                  ev(EventKind.bottle, at(7)), ev(EventKind.breast, at(10)), ev(EventKind.diaper, at(8)), ev(EventKind.decision, at(12))]
        let d = day(2026, 12, 13, 0, 0, c)
        XCTAssertEqual(HistoryDay.counts(es, day: d, allEvents: es, plan: nil, calendar: c), "2 naps · 2 feeds · 1 diaper", "an open night sleep is no waking")
        XCTAssertEqual(HistoryDay.counts([ev(EventKind.bottle, at(7))], day: d, allEvents: [], plan: nil, calendar: c), "1 feed")
        XCTAssertEqual(HistoryDay.counts([], day: d, allEvents: [], plan: nil, calendar: c), "")
        XCTAssertEqual(HistoryDay.title(day(2026, 12, 12, 0, 0, c), calendar: c), "Saturday 12 December")
        XCTAssertEqual(HistoryDay.addTitle(day(2026, 12, 4, 0, 0, c), calendar: c), "Add an entry for 4 December")
    }

    func testANightIsWhatHomeCallsANightThePlansBedtimeDecides() {
        let c = cal(firstWeekday: 1)
        let early = ev(EventKind.sleep, day(2026, 12, 12, 18, 40, c))
        let d = day(2026, 12, 12, 0, 0, c)
        XCTAssertEqual(HistoryDay.counts([early], day: d, allEvents: [early], plan: nil, calendar: c), "1 nap", "LUL-156: short evening sleep without a plan is a nap")
        let longEvening = ev(EventKind.sleep, day(2026, 12, 12, 18, 40, c), end: day(2026, 12, 12, 20, 10, c))
        XCTAssertEqual(HistoryDay.counts([longEvening], day: d, allEvents: [longEvening], plan: nil, calendar: c), "1 night waking", "90+ min from 6:40 PM is night")
        let bed = PlanRow(id: "b", kind: "bedtime", earliest: day(2026, 12, 12, 20, 30, c), likely: day(2026, 12, 12, 20, 30, c), latest: day(2026, 12, 12, 20, 45, c))
        let plan = PlanDTO(rows: [bed], dayStart: nil, createdAt: day(2026, 12, 12, 7, 0, c))
        XCTAssertEqual(HistoryDay.counts([early], day: d, allEvents: [early], plan: plan, calendar: c), "1 nap", "a late nap with bedtime at 8:30")
        let late = ev(EventKind.sleep, day(2026, 12, 12, 19, 20, c))
        XCTAssertEqual(HistoryDay.counts([late], day: d, allEvents: [late], plan: plan, calendar: c), "")
    }

    func testTheLabelsAreGregorianWhateverCalendarThePhoneUses() {
        var b = Calendar(identifier: .buddhist); b.timeZone = TimeZone(identifier: "UTC")!; b.firstWeekday = 2
        let g = cal(firstWeekday: 2)
        let start = HistoryWeek.start(of: day(2026, 12, 30, 12, 0, g), calendar: b)
        XCTAssertEqual(start, day(2026, 12, 28, 0, 0, g), "the week still starts on the region's Monday")
        XCTAssertEqual(HistoryWeek.label(start, calendar: b), "28 Dec 2026 – 3 Jan 2027")
        XCTAssertEqual(HistoryDay.title(day(2026, 12, 12, 0, 0, g), calendar: b), "Saturday 12 December")
        XCTAssertEqual(HistoryMonth.title(day(2026, 12, 12, 0, 0, g), calendar: b), "December 2026")
        XCTAssertEqual(HistoryWeek.letters(from: start, calendar: b), ["M", "T", "W", "T", "F", "S", "S"])
    }

    // MARK: A sleep still going

    /// LUL-84 step 5 (from HistoryUITests.testHistoryOpensOnTodayAndADayChipShowsThatDay, deleted): the day's heading. Its order and
    /// counts are testADaysEntriesAreThatDaysNewestFirst's and testTheHeadingCountsNapsNightsFeedsAndDiapers'. Swiping past today is
    /// testADayDoesNotMoveBeyondTodayAndSaysSo's; the chips of days to come being disabled is decided in the view (HistoryWeekViews)
    /// and has no test now (listed in the LUL-84 notes).
    func testTheDaysHeadingIsTheWeekdayTheDayAndTheMonth() {
        let c = cal(firstWeekday: 1)
        XCTAssertEqual(HistoryDay.title(day(2026, 12, 8, 14, 10, c), calendar: c), "Tuesday 8 December")
        XCTAssertEqual(HistoryDay.title(day(2026, 12, 7, 0, 0, c), calendar: c), "Monday 7 December")
    }

    func testASleepStillGoingFromLastEveningShowsOnToday() {
        let c = cal(firstWeekday: 1)
        let now = day(2026, 12, 8, 2, 0, c)
        var night = ev(EventKind.sleep, day(2026, 12, 7, 19, 10, c), id: "night"); night.end = nil
        let today = day(2026, 12, 8, 0, 0, c)
        XCTAssertEqual(HistoryDay.ongoing(on: today, in: [night], now: now, calendar: c)?.id, "night")
        XCTAssertNil(HistoryDay.ongoing(on: day(2026, 12, 7, 0, 0, c), in: [night], now: now, calendar: c), "on its own day it is an ordinary row")
        XCTAssertNil(HistoryDay.ongoing(on: day(2026, 12, 6, 0, 0, c), in: [night], now: now, calendar: c))
        var over = night; over.end = day(2026, 12, 8, 1, 0, c)
        XCTAssertNil(HistoryDay.ongoing(on: today, in: [over], now: now, calendar: c), "over: it stays on the evening it began")
        var started = ev(EventKind.sleep, day(2026, 12, 8, 1, 30, c)); started.end = nil
        XCTAssertNil(HistoryDay.ongoing(on: today, in: [started], now: now, calendar: c), "began today: already in today's list")
        XCTAssertEqual(HistoryRowText.ongoingTitle(night, calendar: c), "Asleep since 7:10 PM")
        night.payload["location"] = "crib"
        XCTAssertEqual(HistoryRowText.ongoingDetail(night, baby: .they, now: now, calendar: c), "Started yesterday · Crib")
    }

    // MARK: The rows

    func testARowHasItsTimeAndASleepItsSpanAndDuration() {
        let c = cal(firstWeekday: 1)
        let now = day(2026, 12, 8, 14, 10, c)
        var nap = ev(EventKind.sleep, day(2026, 12, 8, 11, 4, c), end: day(2026, 12, 8, 12, 38, c)); nap.payload["location"] = "crib"
        XCTAssertEqual(HistoryRowText.time(nap, calendar: c), "11:04 AM")
        XCTAssertEqual(HistoryRowText.detail(nap, baby: .they, calendar: c), "11:04 AM – 12:38 PM · Crib")
        XCTAssertEqual(HistoryRowText.duration(nap, now: now), "1 h 34")
        var open = nap; open.end = nil
        XCTAssertEqual(HistoryRowText.duration(open, now: now), "3 h 06", "still going: until now")
        XCTAssertNil(HistoryRowText.duration(ev(EventKind.bottle, day(2026, 12, 8, 13, 40, c)), now: now), "only sleeps have one")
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

    func testActionLoggedDecisionsAreHiddenFromTheDayAndDoNotMarkIt() {
        let c = cal(firstWeekday: 1)
        func dec(_ choice: String, _ d: Int) -> EventDTO {
            EventDTO(id: choice, type: EventKind.decision, start: day(2026, 12, d, 9, 0, c), payload: ["choice": .string(choice)], updatedAt: day(2026, 12, d, 9, 0, c))
        }
        for choice in ["putting_down", "waking_now", "feeding"] {
            XCTAssertTrue(HistoryDay.events(on: day(2026, 12, 8, 0, 0, c), in: [dec(choice, 8)], calendar: c).isEmpty, choice)
            XCTAssertTrue(HistoryDay.daysWithEntries([dec(choice, 8)], calendar: c).isEmpty, choice)
        }
        for choice in ["ten_more", "let_sleep", "not_tired", "skip", "mystery"] {
            XCTAssertEqual(HistoryDay.events(on: day(2026, 12, 8, 0, 0, c), in: [dec(choice, 8)], calendar: c).count, 1, choice)
            XCTAssertEqual(HistoryDay.daysWithEntries([dec(choice, 8)], calendar: c), [day(2026, 12, 8, 0, 0, c)], choice)
        }
    }

    // MARK: Swiping between days

    func testADayMovesBackAndForwardAndTheWeekFollows() {
        for first in [1, 2] {
            let c = cal(firstWeekday: first)
            let today = day(2026, 12, 13, 14, 0, c)   // Sunday
            let sel = HistorySelection(today: today, calendar: c)
            XCTAssertTrue(sel.move(days: -1, today: today, calendar: c))
            XCTAssertEqual(sel.day, day(2026, 12, 12, 0, 0, c))
            XCTAssertEqual(sel.weekStart, HistoryWeek.start(of: day(2026, 12, 12, 0, 0, c), calendar: c))
            XCTAssertTrue(sel.move(days: 1, today: today, calendar: c))
            XCTAssertEqual(sel.day, day(2026, 12, 13, 0, 0, c))
            // across a week boundary
            sel.select(day(2026, 12, 7, 0, 0, c), calendar: c)   // Monday
            XCTAssertTrue(sel.move(days: -1, today: today, calendar: c))   // Sunday 6th
            XCTAssertEqual(sel.day, day(2026, 12, 6, 0, 0, c))
            XCTAssertEqual(sel.weekStart, HistoryWeek.start(of: day(2026, 12, 6, 0, 0, c), calendar: c), "first weekday \(first)")
        }
    }

    func testADayMovesAcrossMonthYearAndClockChanges() {
        let c = cal(firstWeekday: 1, tz: "America/Los_Angeles")
        let today = day(2027, 6, 1, 12, 0, c)
        let sel = HistorySelection(today: today, calendar: c)
        sel.select(day(2027, 1, 1, 0, 0, c), calendar: c)
        XCTAssertTrue(sel.move(days: -1, today: today, calendar: c))
        XCTAssertEqual(sel.day, day(2026, 12, 31, 0, 0, c))
        sel.select(day(2027, 3, 1, 0, 0, c), calendar: c)
        XCTAssertTrue(sel.move(days: -1, today: today, calendar: c))
        XCTAssertEqual(sel.day, day(2027, 2, 28, 0, 0, c))
        sel.select(day(2027, 3, 13, 0, 0, c), calendar: c)   // spring forward is the 14th
        XCTAssertTrue(sel.move(days: 1, today: today, calendar: c))
        XCTAssertTrue(sel.move(days: 1, today: today, calendar: c))
        XCTAssertEqual(sel.day, day(2027, 3, 15, 0, 0, c))
        sel.select(day(2026, 11, 1, 0, 0, c), calendar: c)   // fall back on the 1st
        XCTAssertTrue(sel.move(days: 1, today: day(2026, 12, 1, 0, 0, c), calendar: c))
        XCTAssertEqual(sel.day, day(2026, 11, 2, 0, 0, c))
        XCTAssertTrue(sel.move(days: -2, today: today, calendar: c))
        XCTAssertEqual(sel.day, day(2026, 10, 31, 0, 0, c))
    }

    func testADayDoesNotMoveBeyondTodayAndSaysSo() {
        let c = cal(firstWeekday: 1)
        let today = day(2026, 12, 13, 14, 0, c)
        let sel = HistorySelection(today: today, calendar: c)
        XCTAssertFalse(sel.move(days: 1, today: today, calendar: c))
        XCTAssertFalse(sel.move(days: 0, today: today, calendar: c))
        XCTAssertEqual(sel.day, day(2026, 12, 13, 0, 0, c))
        sel.select(day(2026, 12, 11, 0, 0, c), calendar: c)
        XCTAssertTrue(sel.move(days: 5, today: today, calendar: c), "a jump past today stops at today")
        XCTAssertEqual(sel.day, day(2026, 12, 13, 0, 0, c))
        XCTAssertFalse(sel.move(days: 5, today: today, calendar: c))
    }

    func testOnlyAClearHorizontalDragChangesTheDay() {
        func d(_ w: CGFloat, _ h: CGFloat) -> Int? { HistoryDaySwipe.delta(translation: CGSize(width: w, height: h)) }
        XCTAssertEqual(d(80, 0), -1)
        XCTAssertEqual(d(60, 20), -1)
        XCTAssertEqual(d(-80, 0), 1)
        XCTAssertEqual(d(-60, -20), 1)
        XCTAssertNil(d(48, 0)); XCTAssertNil(d(-30, 0))
        XCTAssertNil(d(0, 120)); XCTAssertNil(d(20, -200))
        XCTAssertNil(d(60, 40)); XCTAssertNil(d(-60, 45))
    }

    // MARK: LUL-156: History & Stats parity for evening catnaps and continuations

    func testLul156HistoryDayCountsMatchStatsForEveningCatnapAndContinuation() {
        let c = cal(firstWeekday: 1)
        func at(_ d: Int, _ h: Int, _ m: Int) -> Date { day(2026, 12, d, h, m, c) }
        func sleep(_ a: Date, _ b: Date?, id: String) -> EventDTO {
            EventDTO(id: id, type: EventKind.sleep, start: a, end: b, updatedAt: a)
        }

        // Case 1: 18:40-19:15 catnap -> History says 2 naps (0 night wakings), matching Stats napCount == 2
        let d12 = at(12, 0, 0)
        let catnap = [sleep(at(12, 9, 30), at(12, 10, 30), id: "n1"), sleep(at(12, 18, 40), at(12, 19, 15), id: "catnap")]
        let catnapStats = StatsEngine.day(
            StatsEngine.window(containing: at(12, 12, 0), boundary: .midnight, events: catnap, calendar: c),
            events: catnap, now: at(13, 12, 0), calendar: c
        )
        XCTAssertEqual(catnapStats.napCount, 2)
        XCTAssertEqual(catnapStats.night, 0)
        XCTAssertEqual(HistoryDay.counts(HistoryDay.events(on: d12, in: catnap, calendar: c), day: d12, allEvents: catnap, plan: nil, calendar: c), "2 naps")
        XCTAssertEqual(HistoryDay.nightWakings(on: d12, in: catnap, plan: nil, calendar: c), 0)

        // Case 2: 19:00-20:40 (100 min, night by A.2) + 21:00-21:45 (45 min, continuation by A.3) -> 0 naps, 2 night wakings in History & 0 naps in Stats
        let cont = [sleep(at(12, 19, 0), at(12, 20, 40), id: "night1"), sleep(at(12, 21, 0), at(12, 21, 45), id: "night2")]
        let contStats = StatsEngine.day(
            StatsEngine.window(containing: at(12, 12, 0), boundary: .midnight, events: cont, calendar: c),
            events: cont, now: at(13, 12, 0), calendar: c
        )
        XCTAssertEqual(contStats.napCount, 0)
        XCTAssertEqual(contStats.night, 145 * 60, accuracy: 0.5)
        XCTAssertEqual(HistoryDay.counts(HistoryDay.events(on: d12, in: cont, calendar: c), day: d12, allEvents: cont, plan: nil, calendar: c), "2 night wakings")
        XCTAssertEqual(HistoryDay.nightWakings(on: d12, in: cont, plan: nil, calendar: c), 2)

        // Case 3: day_start at 20:50 ends night1 as morning wake and breaks continuation so 21:00-21:45 is a nap in BOTH History and Stats
        let broken = cont + [EventDTO(id: "up", type: EventKind.dayStart, start: at(12, 20, 50), updatedAt: at(12, 20, 50))]
        let brokenStats = StatsEngine.day(
            StatsEngine.window(containing: at(12, 12, 0), boundary: .midnight, events: broken, calendar: c),
            events: broken, now: at(13, 12, 0), calendar: c
        )
        XCTAssertEqual(brokenStats.napCount, 1)
        XCTAssertEqual(HistoryDay.counts(HistoryDay.events(on: d12, in: broken, calendar: c), day: d12, allEvents: broken, plan: nil, calendar: c), "1 nap")
        XCTAssertEqual(HistoryDay.nightWakings(on: d12, in: broken, plan: nil, calendar: c), 0)

        // Case 4: overnight + 03:00-04:00 (night) + 05:30-06:15 (morning nap) on the 13th
        let d13 = at(13, 0, 0)
        let overnight = [
            sleep(at(12, 19, 0), at(13, 2, 0), id: "n1"),
            sleep(at(13, 3, 0), at(13, 4, 0), id: "n2"),
            sleep(at(13, 5, 30), at(13, 6, 15), id: "nap1"),
        ]
        let d13Stats = StatsEngine.day(
            StatsEngine.window(containing: at(13, 12, 0), boundary: .midnight, events: overnight, calendar: c),
            events: overnight, now: at(14, 12, 0), calendar: c
        )
        XCTAssertEqual(d13Stats.napCount, 1)
        XCTAssertEqual(HistoryDay.counts(HistoryDay.events(on: d13, in: overnight, calendar: c), day: d13, allEvents: overnight, plan: nil, calendar: c), "1 nap · 2 night wakings")
    }

    func testLul156HistoryCountsWithNowFollowsRuleBForOpenEveningSleeps() {
        let c = cal(firstWeekday: 1)
        func at(_ h: Int, _ m: Int) -> Date { day(2026, 12, 12, h, m, c) }
        func open(_ h: Int, _ m: Int, id: String) -> EventDTO {
            EventDTO(id: id, type: EventKind.sleep, start: at(h, m), end: nil, updatedAt: at(h, m))
        }
        let d12 = at(0, 0)

        // 19:00-nil: nap at 19:30 (before 20:00 / 90m), night (0 naps) at 20:30
        let s1900 = [open(19, 0, id: "s1900")]
        XCTAssertEqual(HistoryDay.counts(s1900, day: d12, allEvents: s1900, plan: nil, calendar: c, now: at(19, 30)), "1 nap")
        XCTAssertEqual(HistoryDay.counts(s1900, day: d12, allEvents: s1900, plan: nil, calendar: c, now: at(20, 30)), "")

        // 18:00-nil: nap at 19:29 (89m), night (0 naps) at 19:30 (90m)
        let s1800 = [open(18, 0, id: "s1800")]
        XCTAssertEqual(HistoryDay.counts(s1800, day: d12, allEvents: s1800, plan: nil, calendar: c, now: at(19, 29)), "1 nap")
        XCTAssertEqual(HistoryDay.counts(s1800, day: d12, allEvents: s1800, plan: nil, calendar: c, now: at(19, 30)), "")

        // 17:30-nil: nap at 21:59, night (0 naps) at 22:01
        let s1730 = [open(17, 30, id: "s1730")]
        XCTAssertEqual(HistoryDay.counts(s1730, day: d12, allEvents: s1730, plan: nil, calendar: c, now: at(21, 59)), "1 nap")
        XCTAssertEqual(HistoryDay.counts(s1730, day: d12, allEvents: s1730, plan: nil, calendar: c, now: at(22, 1)), "")
    }

    // MARK: LUL-124: Post-pre-5:00-waking night sleep in History (free + paid tiers)

    func testLul124HistoryCountsAndNightWakingsBothTiers() {
        let c = cal(firstWeekday: 1, tz: "America/New_York")
        func d7(_ h: Int, _ m: Int) -> Date { day(2026, 12, 7, h, m, c) }
        func d8(_ h: Int, _ m: Int) -> Date { day(2026, 12, 8, h, m, c) }
        func sl(_ id: String, _ start: Date, _ end: Date, deleted: Bool = false) -> EventDTO {
            EventDTO(id: id, type: EventKind.sleep, start: start, end: end, updatedAt: start, deleted: deleted)
        }
        let d8Mid = d8(0, 0)
        let paidPlan = PlanDTO(
            rows: [PlanRow(id: "bed", kind: PlanKind.bedtime, earliest: d7(19, 15), likely: d7(19, 30), latest: d7(19, 45))],
            dayStart: nil,
            createdAt: d7(14, 0)
        )

        for (label, p) in [("free", nil as PlanDTO?), ("paid", paidPlan)] {
            // 04:50 -> 05:05-07:00 (15 min): 0 naps, 1 night waking (04:50 only; 07:00 is morning wake, NOT a 2nd waking)
            let e15 = [sl("s1", d7(20, 0), d8(4, 50)), sl("s2", d8(5, 5), d8(7, 0))]
            XCTAssertEqual(HistoryDay.nightWakings(on: d8Mid, in: e15, plan: p, calendar: c), 1, "\(label): 15 min gap")
            XCTAssertEqual(HistoryDay.counts(HistoryDay.events(on: d8Mid, in: e15, calendar: c), day: d8Mid, allEvents: e15, plan: p, calendar: c),
                           "1 night waking", "\(label): 05:05 is night, not a nap")

            // 04:50 -> 05:20-06:45 (30 min inclusive): 0 naps, 1 night waking
            let e30 = [sl("s1", d7(20, 0), d8(4, 50)), sl("s2", d8(5, 20), d8(6, 45))]
            XCTAssertEqual(HistoryDay.nightWakings(on: d8Mid, in: e30, plan: p, calendar: c), 1, "\(label): 30 min gap")
            XCTAssertEqual(HistoryDay.counts(HistoryDay.events(on: d8Mid, in: e30, calendar: c), day: d8Mid, allEvents: e30, plan: p, calendar: c),
                           "1 night waking", "\(label): 05:20 is night")

            // 04:50 -> 05:25-06:45 (35 min): 1 nap + 1 night waking
            let e35 = [sl("s1", d7(20, 0), d8(4, 50)), sl("s2", d8(5, 25), d8(6, 45))]
            XCTAssertEqual(HistoryDay.counts(HistoryDay.events(on: d8Mid, in: e35, calendar: c), day: d8Mid, allEvents: e35, plan: p, calendar: c),
                           "1 nap · 1 night waking", "\(label): 05:25 is a nap")

            // 05:10 -> 05:15-06:30 (waking >= 05:00): 1 nap, 0 night wakings
            let eLate = [sl("s1", d7(20, 0), d8(5, 10)), sl("s2", d8(5, 15), d8(6, 30))]
            XCTAssertEqual(HistoryDay.counts(HistoryDay.events(on: d8Mid, in: eLate, calendar: c), day: d8Mid, allEvents: eLate, plan: p, calendar: c),
                           "1 nap", "\(label): 05:10 waking -> 05:15 is a nap")

            // Deleted 04:50 waking -> 05:05-07:00: 1 nap, 0 night wakings
            let eDel = [sl("s1", d7(20, 0), d8(4, 50), deleted: true), sl("s2", d8(5, 5), d8(7, 0))]
            XCTAssertEqual(HistoryDay.counts(HistoryDay.events(on: d8Mid, in: eDel, calendar: c), day: d8Mid, allEvents: eDel, plan: p, calendar: c),
                           "1 nap", "\(label): deleted waking ignored")

            // day_start at 04:55 between 04:50 and 05:05: 1 nap, 0 night wakings
            let ds = EventDTO(id: "ds1", type: EventKind.dayStart, start: d8(4, 55), updatedAt: d8(4, 55))
            let eDs = [sl("s1", d7(20, 0), d8(4, 50)), ds, sl("s2", d8(5, 5), d8(7, 0))]
            XCTAssertEqual(HistoryDay.counts(HistoryDay.events(on: d8Mid, in: eDs, calendar: c), day: d8Mid, allEvents: eDs, plan: p, calendar: c),
                           "1 nap", "\(label): day_start breaks continuation")
        }
    }
}
