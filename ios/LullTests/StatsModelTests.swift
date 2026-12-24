import XCTest
@testable import Lull

/// Stats: the day windows (midnight to midnight, or wake to wake), the night rule, a day's sums, the periods (complete days only),
/// and the age band.
@MainActor final class StatsModelTests: XCTestCase {
    var cal: Calendar = {
        var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c
    }()

    func t(_ s: String, _ c: Calendar? = nil) -> Date {
        let f = DateFormatter(); f.calendar = c ?? cal; f.timeZone = (c ?? cal).timeZone; f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd'T'HH:mm"
        return f.date(from: s)!
    }
    func sleep(_ a: String, _ b: String?, _ c: Calendar? = nil) -> EventDTO {
        EventDTO(type: EventKind.sleep, start: t(a, c), end: b.map { t($0, c) })
    }
    func bottle(_ at: String, taken: Double, offered: Double? = nil, milk: String? = "formula") -> EventDTO {
        var p: [String: JSONValue] = ["takenMl": .number(taken), "offeredMl": .number(offered ?? taken)]
        if let milk { p["milk"] = .string(milk) }
        return EventDTO(type: EventKind.bottle, start: t(at), end: t(at), payload: p)
    }
    func breast(_ a: String, _ b: String?, sides: [String]) -> EventDTO {
        EventDTO(type: EventKind.breast, start: t(a), end: b.map { t($0) }, payload: ["sides": .array(sides.map { .string($0) })])
    }
    func diaper(_ at: String, _ kind: String) -> EventDTO { EventDTO(type: EventKind.diaper, start: t(at), payload: ["kind": .string(kind)]) }
    func status(_ at: String, _ kind: String) -> EventDTO { EventDTO(type: EventKind.status, start: t(at), payload: ["kind": .string(kind)]) }
    func dayStart(_ at: String) -> EventDTO { EventDTO(type: EventKind.dayStart, start: t(at)) }
    let h: TimeInterval = 3600

    // MARK: The night rule

    func testTheNightRule() {
        XCTAssertTrue(StatsEngine.isNight(start: t("2026-12-14T19:10"), end: t("2026-12-15T07:05"), calendar: cal), "bedtime to morning")
        XCTAssertTrue(StatsEngine.isNight(start: t("2026-12-15T01:30"), end: t("2026-12-15T06:40"), calendar: cal), "after a night waking")
        XCTAssertTrue(StatsEngine.isNight(start: t("2026-12-14T19:00"), end: t("2026-12-14T21:00"), calendar: cal),
                      "an evening stretch of 90 min or more, before a waking")
        XCTAssertTrue(StatsEngine.isNight(start: t("2026-12-15T04:40"), end: t("2026-12-15T06:30"), calendar: cal), "back to sleep before 5 am")
        XCTAssertFalse(StatsEngine.isNight(start: t("2026-12-14T18:00"), end: t("2026-12-14T18:30"), calendar: cal), "an evening catnap")
        XCTAssertFalse(StatsEngine.isNight(start: t("2026-12-15T09:30"), end: t("2026-12-15T11:00"), calendar: cal), "a morning nap")
        XCTAssertFalse(StatsEngine.isNight(start: t("2026-12-15T13:00"), end: t("2026-12-15T16:30"), calendar: cal), "a long afternoon nap")
        XCTAssertFalse(StatsEngine.isNight(start: t("2026-12-15T05:30"), end: t("2026-12-15T06:30"), calendar: cal), "an early morning nap")
    }

    // MARK: Day windows

    func testMidnightToMidnight() {
        let w = StatsEngine.window(containing: t("2026-12-15T14:15"), boundary: .midnight, events: [], calendar: cal)
        XCTAssertEqual(w.start, t("2026-12-15T00:00")); XCTAssertEqual(w.end, t("2026-12-16T00:00"))
    }

    /// Wake to wake: a day starts at the morning wake-up (the end of the night, or Up for the day), so the night belongs to the day before.
    func testWakeToWake() {
        let ev = [sleep("2026-12-14T19:10", "2026-12-15T01:00"), sleep("2026-12-15T01:20", "2026-12-15T07:05"),
                  sleep("2026-12-15T09:30", "2026-12-15T10:45"), sleep("2026-12-15T19:00", "2026-12-16T06:30")]
        let w = StatsEngine.window(containing: t("2026-12-15T14:15"), boundary: .wake, events: ev, calendar: cal)
        XCTAssertEqual(w.start, t("2026-12-15T07:05"), "the last night stretch's end, not the 1 am waking or the morning nap")
        XCTAssertEqual(w.end, t("2026-12-16T06:30"))
        let early = StatsEngine.window(containing: t("2026-12-15T05:00"), boundary: .wake, events: ev, calendar: cal)
        XCTAssertEqual(early.end, t("2026-12-15T07:05"), "before the wake-up it is still the day before")
        let d = StatsEngine.day(early, events: ev, now: t("2026-12-15T14:15"), calendar: cal)
        XCTAssertEqual(d.night, 5 * h + 50 * 60 + 5 * h + 45 * 60, "the whole night counts for the day before it")
    }

    func testUpForTheDayDecidesTheWake() {
        let ev = [sleep("2026-12-14T19:10", "2026-12-15T06:10"), dayStart("2026-12-15T06:40")]
        XCTAssertEqual(StatsEngine.window(containing: t("2026-12-15T14:15"), boundary: .wake, events: ev, calendar: cal).start, t("2026-12-15T06:40"))
    }

    func testWithoutAWakeTheDayTurnsAt6() {
        XCTAssertEqual(StatsEngine.window(containing: t("2026-12-15T14:15"), boundary: .wake, events: [], calendar: cal).start, t("2026-12-15T06:00"))
    }

    /// Midnight to midnight across the spring DST change: a 23-hour day; the night is split at midnight.
    func testDSTMidnightDay() {
        var ny = Calendar(identifier: .gregorian); ny.timeZone = TimeZone(identifier: "America/New_York")!
        let w = StatsEngine.window(containing: t("2026-03-08T12:00", ny), boundary: .midnight, events: [], calendar: ny)
        XCTAssertEqual(w.duration, 23 * h)
        let ev = [sleep("2026-03-07T20:00", "2026-03-08T06:00", ny)]
        let d = StatsEngine.day(w, events: ev, now: t("2026-03-09T12:00", ny), calendar: ny)
        XCTAssertEqual(d.night, 5 * h, "midnight to 6 am, one hour shorter that morning")
        XCTAssertTrue(d.complete)
    }

    // MARK: A day's sums

    func testADaysSleep() {
        let ev = [sleep("2026-12-14T19:10", "2026-12-15T07:05"), sleep("2026-12-15T09:30", "2026-12-15T10:45"),
                  sleep("2026-12-15T13:00", "2026-12-15T14:13")]
        let w = StatsEngine.window(containing: t("2026-12-15T14:15"), boundary: .wake, events: ev, calendar: cal)
        let yesterday = StatsEngine.window(containing: t("2026-12-15T05:00"), boundary: .wake, events: ev, calendar: cal)
        let d = StatsEngine.day(yesterday, events: ev, now: t("2026-12-15T14:15"), calendar: cal)
        XCTAssertEqual(d.night, 11 * h + 55 * 60)
        let today = StatsEngine.day(w, events: ev, now: t("2026-12-15T14:15"), calendar: cal)
        XCTAssertFalse(today.complete)
        XCTAssertEqual(today.naps, 75 * 60 + 73 * 60)
        XCTAssertEqual(today.napCount, 2)
        XCTAssertEqual(today.longest, 75 * 60)
    }

    func testAnOpenSleepCountsUntilNow() {
        let ev = [sleep("2026-12-15T13:00", nil)]
        let w = StatsEngine.window(containing: t("2026-12-15T14:15"), boundary: .midnight, events: ev, calendar: cal)
        XCTAssertEqual(StatsEngine.day(w, events: ev, now: t("2026-12-15T14:15"), calendar: cal).naps, 75 * 60)
    }

    /// An open sleep counts for at most 18 hours from its start (a forgotten end), as Home and History treat it.
    func testAnOpenSleepIsCappedAt18Hours() {
        let ev = [sleep("2026-12-14T08:00", nil)]
        let now = t("2026-12-15T14:15")
        let d14 = StatsEngine.day(StatsEngine.window(containing: t("2026-12-14T12:00"), boundary: .midnight, events: ev, calendar: cal), events: ev, now: now, calendar: cal)
        let d15 = StatsEngine.day(StatsEngine.window(containing: now, boundary: .midnight, events: ev, calendar: cal), events: ev, now: now, calendar: cal)
        XCTAssertEqual(d14.total, 16 * h, "8 am to midnight")
        XCTAssertEqual(d15.total, 2 * h, "to 2 am, 18 h after it began; not to now")
    }

    /// Overlapping sleeps count once: a nap logged twice, and a nap logged inside the night (it takes the longer sleep's kind).
    func testOverlappingSleepsCountOnce() {
        let ev = [sleep("2026-12-14T19:00", "2026-12-15T07:00"), sleep("2026-12-15T02:00", "2026-12-15T03:00"),
                  sleep("2026-12-15T13:00", "2026-12-15T14:00"), sleep("2026-12-15T13:00", "2026-12-15T14:00"),
                  sleep("2026-12-15T13:30", "2026-12-15T14:30")]
        let w = StatsEngine.window(containing: t("2026-12-15T12:00"), boundary: .midnight, events: ev, calendar: cal)
        let d = StatsEngine.day(w, events: ev, now: t("2026-12-15T18:00"), calendar: cal)
        XCTAssertEqual(d.night, 7 * h, "the 2 am nap is inside the night")
        XCTAssertEqual(d.naps, 90 * 60, "1 pm to 2:30 PM once")
        XCTAssertEqual(d.napCount, 1)
        XCTAssertEqual(d.longest, 7 * h)
    }

    /// A period reads only the events near it, and gives the same sums as reading the whole history.
    func testAPeriodReadsOnlyTheEventsNearIt() {
        var ev = regularDays()
        var old: [EventDTO] = []
        for i in 0..<400 {
            let day: String = String(format: "2025-%02d-%02d", 1 + i % 12, 1 + i % 28)
            old.append(sleep(day + "T13:00", day + "T14:00"))
        }
        ev = old + ev
        XCTAssertEqual(StatsEngine.span(of: ev, from: t("2026-12-01T00:00"), to: t("2026-12-15T14:15")).count, ev.count - old.count)
        let p = StatsEngine.period(.week, offset: 0, events: ev, now: t("2026-12-15T14:15"), boundary: .wake, calendar: cal)
        let q = StatsEngine.period(.week, offset: 0, events: regularDays(), now: t("2026-12-15T14:15"), boundary: .wake, calendar: cal)
        XCTAssertEqual(p, q)
    }

    func testADaysFeedsAndDiapers() {
        let ev = [bottle("2026-12-15T07:30", taken: 90, offered: 120), bottle("2026-12-15T10:30", taken: 120),
                  bottle("2026-12-15T12:50", taken: 60, milk: "breast_milk"), bottle("2026-12-15T13:00", taken: 30, milk: nil),
                  breast("2026-12-15T05:00", "2026-12-15T05:14", sides: ["left"]), breast("2026-12-15T08:00", "2026-12-15T08:12", sides: ["right"]),
                  breast("2026-12-15T11:00", "2026-12-15T11:20", sides: ["left", "right"]),
                  diaper("2026-12-15T07:00", "wet"), diaper("2026-12-15T09:00", "dirty"), diaper("2026-12-15T11:00", "both"),
                  diaper("2026-12-14T23:00", "wet")]
        let w = StatsEngine.window(containing: t("2026-12-15T14:15"), boundary: .midnight, events: ev, calendar: cal)
        let d = StatsEngine.day(w, events: ev, now: t("2026-12-15T14:15"), calendar: cal)
        XCTAssertEqual(d.formulaMl, 210); XCTAssertEqual(d.breastMilkMl, 60); XCTAssertEqual(d.unspecifiedMl, 30); XCTAssertEqual(d.milkMl, 300)
        XCTAssertEqual(d.bottles, 4); XCTAssertEqual(d.bottleTakenMl, 300); XCTAssertEqual(d.bottleOfferedMl, 330)
        XCTAssertEqual(d.breastFeeds, 3); XCTAssertEqual(d.feeds, 7)
        XCTAssertEqual(d.breastMinutes, 46); XCTAssertEqual(d.leftMinutes, 14); XCTAssertEqual(d.rightMinutes, 12); XCTAssertEqual(d.bothMinutes, 20)
        XCTAssertEqual(d.diapers, 3); XCTAssertEqual(d.wet, 2); XCTAssertEqual(d.dirty, 2)
        XCTAssertEqual(d.lastFeed, t("2026-12-15T13:00"))
    }

    /// Minutes by side only when a feed was on one side; a feed on both is "both sides", never split by guess.
    /// Diapers by kind, each counted once (wet only, dirty only, both, and a kind not given), and the last one; `wet` and `dirty` still
    /// count a both in each.
    func testADaysDiapersByKindAndTheLastOne() {
        let ev = [diaper("2026-12-15T07:00", "wet"), diaper("2026-12-15T09:00", "dirty"), diaper("2026-12-15T11:00", "both"),
                  diaper("2026-12-15T12:30", "both"), EventDTO(type: EventKind.diaper, start: t("2026-12-15T13:40")),
                  diaper("2026-12-14T23:00", "wet")]
        let w = StatsEngine.window(containing: t("2026-12-15T14:15"), boundary: .midnight, events: ev, calendar: cal)
        let d = StatsEngine.day(w, events: ev, now: t("2026-12-15T14:15"), calendar: cal)
        XCTAssertEqual(d.diapers, 5)
        XCTAssertEqual(d.wetOnly, 1); XCTAssertEqual(d.dirtyOnly, 1); XCTAssertEqual(d.bothDiapers, 2); XCTAssertEqual(d.otherDiapers, 1)
        XCTAssertEqual(d.wet, 3); XCTAssertEqual(d.dirty, 3)
        XCTAssertEqual(d.lastDiaper, t("2026-12-15T13:40"))
        XCTAssertTrue(d.diaperLogged)
        let none = StatsEngine.day(w, events: [bottle("2026-12-15T10:00", taken: 120)], now: t("2026-12-15T14:15"), calendar: cal)
        XCTAssertFalse(none.diaperLogged); XCTAssertNil(none.lastDiaper); XCTAssertEqual(none.otherDiapers, 0)
    }

    /// Diaper averages are over the days with a diaper logged, not the days with a feed: a week of feeds with diapers on 4 days averages
    /// those 4; diapers on days with no feed count too.
    func testDiaperAveragesAreOverTheDaysWithADiaper() {
        let now = t("2026-12-15T14:15")
        var ev = regularDays(from: 1, to: 14)
        for d in [8, 10, 12, 14] {
            let day = String(format: "2026-12-%02d", d)
            ev += [diaper("\(day)T08:00", "wet"), diaper("\(day)T12:00", "dirty"), diaper("\(day)T17:00", "both")]
        }
        let p = StatsEngine.period(.week, offset: 0, events: ev, now: now, boundary: .midnight, calendar: cal)
        XCTAssertEqual(p.loggedFeedDays, 7); XCTAssertEqual(p.loggedDiaperDays, 4)
        XCTAssertEqual(p.averageDiapers!, 3, accuracy: 0.001, "over the 4 days with diapers, not the 7 with feeds")
        XCTAssertEqual(p.averageWet!, 2, accuracy: 0.001); XCTAssertEqual(p.averageDirty!, 2, accuracy: 0.001)
        XCTAssertEqual(p.totalDiapers, 12); XCTAssertEqual(p.totalWet, 8); XCTAssertEqual(p.totalDirty, 8)
        XCTAssertEqual(p.averageBottles!, 1, accuracy: 0.001)
        // no feeds at all: the diapers still average
        var noFeeds: [EventDTO] = []
        for d in 8...14 { noFeeds.append(diaper(String(format: "2026-12-%02dT09:00", d), "wet")) }
        let q = StatsEngine.period(.week, offset: 0, events: noFeeds, now: now, boundary: .midnight, calendar: cal)
        XCTAssertNil(q.averageFeeds); XCTAssertEqual(q.averageDiapers!, 1, accuracy: 0.001)
        XCTAssertNil(StatsEngine.period(.week, offset: 0, events: Array(noFeeds.prefix(2)), now: now, boundary: .midnight, calendar: cal).averageDiapers,
                     "fewer than 3 days with diapers: no average yet")
    }

    /// The comparison's Diapers row: the change over the days with diapers, and nothing when no diapers were logged.
    func testTheComparisonsDiapersRow() {
        let now = t("2026-12-15T14:15")
        var ev = regularDays(from: 1, to: 14)
        for d in 1...14 {
            let day = String(format: "2026-12-%02d", d)
            ev += [diaper("\(day)T08:00", "wet"), diaper("\(day)T12:00", "dirty"), diaper("\(day)T17:00", "wet")]
            if d >= 8 { ev.append(diaper("\(day)T20:00", "both")) }   // this week: one more a day
        }
        let p = StatsEngine.period(.week, offset: 0, events: ev, now: now, boundary: .midnight, calendar: cal)
        let row = StatsCompare.rows(p).first { $0.label == "Diapers" }
        XCTAssertEqual(row?.value, "4.0 a day"); XCTAssertEqual(row?.change, "▲ +1.0")
        let unlogged = StatsCompare.rows(StatsEngine.period(.week, offset: 0, events: regularDays(from: 1, to: 14), now: now, boundary: .midnight, calendar: cal))
            .first { $0.label == "Diapers" }
        XCTAssertEqual(unlogged?.value, "–"); XCTAssertNil(unlogged?.change)
    }

    func testTheSidesText() {
        XCTAssertEqual(StatsText.sides(left: 14, right: 12, both: 0), "left 14 · right 12")
        XCTAssertEqual(StatsText.sides(left: 14, right: 0, both: 20), "left 14 · both 20")
        XCTAssertNil(StatsText.sides(left: 0, right: 0, both: 0))
        XCTAssertEqual(StatsText.sideShare(left: 52, right: 48, both: 0), "L 52% · R 48%")
        XCTAssertNil(StatsText.sideShare(left: 30, right: 30, both: 10), "a share only when every feed has one side")
    }

    // MARK: Periods

    /// A night and a nap every day from 1 to 14 Dec; today (15 Dec) has only its nap so far.
    func regularDays(from: Int = 1, to: Int = 14) -> [EventDTO] {
        var ev: [EventDTO] = []
        for d in from...to {
            let day = String(format: "2026-12-%02d", d), next = String(format: "2026-12-%02d", d + 1)
            ev.append(sleep("\(day)T19:00", "\(next)T07:00"))   // 12 h night
            ev.append(sleep("\(day)T13:00", "\(day)T15:00"))      // 2 h nap
            ev.append(bottle("\(day)T10:00", taken: 600))
        }
        return ev
    }

    func testAWeekIsTheLast7CompleteDaysAndTodayIsApart() {
        var ev = regularDays()
        ev.append(sleep("2026-12-15T12:00", "2026-12-15T13:00"))
        let p = StatsEngine.period(.week, offset: 0, events: ev, now: t("2026-12-15T14:15"), boundary: .midnight, calendar: cal)
        XCTAssertEqual(p.days.count, 7)
        XCTAssertEqual(p.days.first?.start, t("2026-12-08T00:00")); XCTAssertEqual(p.days.last?.end, t("2026-12-15T00:00"))
        XCTAssertTrue(p.days.allSatisfy(\.complete))
        XCTAssertEqual(p.today?.start, t("2026-12-15T00:00"))
        // midnight to midnight: each day has the night's 7 h before 7 am and 5 h after 7 pm, and the 2 h nap
        XCTAssertEqual(p.averageTotal!, 14 * h, accuracy: 1)
        XCTAssertEqual(p.averageMilk!, 600, accuracy: 0.1)
        let previous = StatsEngine.period(.week, offset: 1, events: ev, now: t("2026-12-15T14:15"), boundary: .midnight, calendar: cal)
        XCTAssertEqual(previous.days.last?.end, t("2026-12-08T00:00"))
        XCTAssertNil(previous.today)
    }

    func testAMonthIsTheLast30CompleteDaysAndComparesWithThe30Before() {
        var ev = regularDays()
        ev += [sleep("2026-11-10T19:00", "2026-11-11T06:00")]   // in the 30 days before
        let p = StatsEngine.period(.month, offset: 0, events: ev, now: t("2026-12-15T14:15"), boundary: .midnight, calendar: cal)
        XCTAssertEqual(p.days.count, 30)
        XCTAssertEqual(p.days.first?.start, t("2026-11-15T00:00"))
        XCTAssertEqual(p.loggedSleepDays, 14, "1 to 14 Dec")
        XCTAssertEqual(p.previous.count, 30)
        XCTAssertEqual(p.previous.first?.start, t("2026-10-16T00:00"))
    }

    /// Wake to wake: the week's days start at each morning's wake-up; an average day is 12 h of night and 2 h of naps.
    func testAWeekWakeToWake() {
        let ev = regularDays()
        let p = StatsEngine.period(.week, offset: 0, events: ev, now: t("2026-12-15T14:15"), boundary: .wake, calendar: cal)
        XCTAssertEqual(p.days.count, 7)
        XCTAssertEqual(p.days.last?.start, t("2026-12-14T07:00"))
        XCTAssertEqual(p.days.last?.end, t("2026-12-15T07:00"))
        XCTAssertEqual(p.averageNight!, 12 * h, accuracy: 1)
        XCTAssertEqual(p.averageNaps!, 2 * h, accuracy: 1)
    }

    /// The first days: no averages before 3 complete logged days; the chart keeps empty slots.
    func testEarlyData() throws {
        let ev = regularDays(from: 13, to: 14)
        let p = StatsEngine.period(.week, offset: 0, events: ev, now: t("2026-12-15T14:15"), boundary: .wake, calendar: cal)
        XCTAssertEqual(p.days.count, 7)
        XCTAssertEqual(p.loggedSleepDays, 2)
        XCTAssertEqual(StatsPeriod.minimumDays, 3)
        XCTAssertNil(p.averageTotal, "shows after 3 full days")
        XCTAssertTrue(p.fillingIn)
        let none = StatsEngine.period(.week, offset: 0, events: [], now: t("2026-12-15T14:15"), boundary: .midnight, calendar: cal)
        XCTAssertEqual(none.loggedSleepDays, 0); XCTAssertNil(none.averageMilk); XCTAssertTrue(none.fillingIn)
        let statsView = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Lull/Stats/StatsView.swift")
        try XCTSkipUnless(FileManager.default.fileExists(atPath: statsView.path), "the app sources are not on this runner")
        let src = try String(contentsOf: statsView, encoding: .utf8)
        XCTAssertTrue(src.contains(#"period.fillingIn ? "\(logged) of \(period.days.count) days logged""#), "StatsView shows logged-days note while filling in")
        XCTAssertTrue(src.contains(#"period.fillingIn ? "shows after \(StatsPeriod.minimumDays) full days""#), "StatsView shows minimum-days note while filling in")
        XCTAssertTrue(src.contains("stats are filling in"), "StatsFillingIn banner explains early data")
    }

    func testDaysInTargetAndUnderTargetNotes() {
        var ev = regularDays(from: 7, to: 14)
        // 13 Dec: a short night (4 + 5 h of night and a 2 h nap: 11 h), and teething logged that day
        ev.removeAll { $0.start == t("2026-12-12T19:00") }
        ev += [sleep("2026-12-12T21:00", "2026-12-13T04:00"), status("2026-12-13T18:00", "teething")]
        let band = TargetBand(low: 12, high: 16, source: .aasm)
        let p = StatsEngine.period(.week, offset: 0, events: ev, now: t("2026-12-15T14:15"), boundary: .midnight, calendar: cal)
        XCTAssertEqual(p.inTarget(band), 6)
        let under = p.underTarget(band)
        XCTAssertEqual(under.map(\.start), [t("2026-12-13T00:00")])
        XCTAssertEqual(under.first?.statuses, ["teething"])
    }

    /// Teething logged in the evening explains the short night after it: with midnight to midnight that night's day is the next one.
    func testAStatusFromTheEveningBeforeCountsForTheDay() {
        let ev = [sleep("2026-12-12T20:40", "2026-12-13T05:30"), status("2026-12-12T18:00", "teething"), status("2026-12-12T06:00", "travel")]
        let w = StatsEngine.window(containing: t("2026-12-13T12:00"), boundary: .midnight, events: ev, calendar: cal)
        XCTAssertEqual(StatsEngine.day(w, events: ev, now: t("2026-12-15T14:15"), calendar: cal).statuses, ["teething"],
                       "the 12 hours before the day count; the morning before does not")
    }

    // MARK: The age band

    func testTheAgeBand() {
        let now = t("2026-12-15T14:15")
        XCTAssertEqual(TargetBand.band(birthDate: "2026-11-20", dueDate: nil, now: now, calendar: cal), TargetBand(low: 14, high: 17, source: .nsf))
        XCTAssertEqual(TargetBand.band(birthDate: "2026-05-12", dueDate: nil, now: now, calendar: cal), TargetBand(low: 12, high: 16, source: .aasm))
        XCTAssertEqual(TargetBand.band(birthDate: "2025-10-01", dueDate: nil, now: now, calendar: cal), TargetBand(low: 11, high: 14, source: .aasm))
        XCTAssertEqual(TargetBand.band(birthDate: "2024-06-01", dueDate: nil, now: now, calendar: cal), TargetBand(low: 10, high: 13, source: .aasm))
        // born 2 months early: 5 months old, 3 months corrected → the newborn band
        XCTAssertEqual(TargetBand.band(birthDate: "2026-07-10", dueDate: "2026-09-10", now: now, calendar: cal), TargetBand(low: 14, high: 17, source: .nsf))
        XCTAssertNil(TargetBand.band(birthDate: nil, dueDate: nil, now: now, calendar: cal))
        XCTAssertEqual(TargetBand(low: 14, high: 17, source: .nsf).label, "14–17 h · NSF")
        XCTAssertEqual(TargetBand(low: 12, high: 16, source: .aasm).label, "12–16 h")
    }

    // MARK: Text

    func testDurations() {
        XCTAssertEqual(StatsText.hm(13 * h + 58 * 60), "13 h 58")
        XCTAssertEqual(StatsText.hm(11 * h), "11 h")
        XCTAssertEqual(StatsText.hm(45 * 60), "45 min")
    }

    // MARK: The rail layout

    /// Sleep and Feeding side by side when the page is wide enough (the iPad, the unfolded Duo); one column on the phone.
    func testColumnsByWidth() {
        // TF31 round 2: beside the rail the page keeps Home's margins and its chip row, so the baby's chip does not move between them
        XCTAssertEqual(StatsLayout.sideMargin(.compact), 20)
        XCTAssertEqual(StatsLayout.sideMargin(.rail), 28)
        XCTAssertEqual(StatsLayout.sideMargin(.wide), 28)
        XCTAssertEqual(StatsLayout.sideMargin(.rail), EdgeMargins.side(.rail), "Home's side margin")
        XCTAssertEqual(StatsLayout.rangeSegmentMinHeight, 36)
        XCTAssertEqual(StatsLayout.rangePickerInset, 4)
        XCTAssertEqual(StatsLayout.rangePickerHeight, 44, "as tall as the baby's chip: they share one centre line")
        XCTAssertEqual(StatsLayout.rangePickerHeight, StatsLayout.rangeSegmentMinHeight + 2 * StatsLayout.rangePickerInset)
        XCTAssertTrue(StatsLayout.pinsHeader(hasChip: true), "rail and wide: the chip row is pinned above the scroll, as on Home")
        XCTAssertFalse(StatsLayout.pinsHeader(hasChip: false), "the phone: the chip is Home's, pinned above the pages")
        XCTAssertEqual(StatsLayout.columns(width: 390), 1)
        XCTAssertEqual(StatsLayout.columns(width: 700), 1)
        XCTAssertEqual(StatsLayout.columns(width: 820), 2)
        XCTAssertEqual(StatsLayout.columns(width: 1100), 2)
    }

    /// "Compared with the week before": each average with its change; none when the week before has no averages.
    func testTheComparisonRows() {
        let now = t("2026-12-15T14:15")
        var ev = regularDays(from: 1, to: 14)
        // this week (8 to 14 Dec): 30 min more nap a day
        for d in 8...14 { let day = String(format: "2026-12-%02d", d); ev.append(sleep("\(day)T16:00", "\(day)T16:30")) }
        let p = StatsEngine.period(.week, offset: 0, events: ev, now: now, boundary: .wake, calendar: cal)
        let rows = StatsCompare.rows(p)
        XCTAssertEqual(rows.map(\.label), ["Total sleep", "Night", "Naps", "Milk", "Feeds", "Diapers"])
        XCTAssertEqual(rows[0].value, "14 h 30"); XCTAssertEqual(rows[0].change, "▲ +30 min")
        XCTAssertEqual(rows[1].change, "same")
        XCTAssertEqual(rows[2].change, "▲ +30 min")
        XCTAssertEqual(rows[3].value, "600 ml a day"); XCTAssertEqual(rows[3].change, "same")
        XCTAssertEqual(rows[4].value, "1.0 a day")
        let early = StatsEngine.period(.week, offset: 0, events: regularDays(from: 8, to: 14), now: now, boundary: .wake, calendar: cal)
        XCTAssertTrue(StatsCompare.rows(early).allSatisfy { $0.change == nil }, "nothing to compare with")
    }

    // MARK: Computing only when shown

    /// Off screen (Home's other pages, or another rail item), Stats shows its last sums and computes nothing, whatever ticks or arrives;
    /// it computes again when it is shown.
    func testOffScreenStatsDoNotRecompute() {
        let memo = StatsMemo()
        var computed = 0
        let day = StatsDay(start: t("2026-12-15T00:00"), end: t("2026-12-16T00:00"), complete: false)
        func key(revision: Int, minute: Int) -> StatsMemo.Key {
            StatsMemo.Key(baby: "b1", range: .week, offset: 0, boundary: .midnight, revision: revision, minute: minute)
        }
        let compute: () -> StatsMemo.Sums = { computed += 1; return .day(day) }
        XCTAssertNil(StatsMemo().sums(for: key(revision: 1, minute: 1), active: false, compute: compute), "never shown: nothing computed")
        XCTAssertEqual(computed, 0)
        XCTAssertNotNil(memo.sums(for: key(revision: 1, minute: 1), active: true, compute: compute))
        XCTAssertEqual(computed, 1)
        XCTAssertNotNil(memo.sums(for: key(revision: 1, minute: 2), active: false, compute: compute), "a minute ticks off screen")
        XCTAssertNotNil(memo.sums(for: key(revision: 2, minute: 3), active: false, compute: compute), "an event arrives off screen")
        XCTAssertEqual(computed, 1, "nothing computed off screen")
        _ = memo.sums(for: key(revision: 2, minute: 3), active: true, compute: compute)
        XCTAssertEqual(computed, 2, "computed once shown again")
        _ = memo.sums(for: key(revision: 2, minute: 3), active: true, compute: compute)
        XCTAssertEqual(computed, 2, "and not again while nothing changed")
    }

    // MARK: A touched bar's legend

    func legendDay(night: Double = 0, naps: Double = 0, formula: Double = 0, breastMilk: Double = 0, unspecified: Double = 0,
                   bottles: Int = 0, breastFeeds: Int = 0, breastMinutes: Double = 0) -> StatsDay {
        var d = StatsDay(start: t("2026-12-10T00:00"), end: t("2026-12-11T00:00"), complete: true)
        d.night = night; d.naps = naps; d.formulaMl = formula; d.breastMilkMl = breastMilk; d.unspecifiedMl = unspecified
        d.bottles = bottles; d.breastFeeds = breastFeeds; d.breastMinutes = breastMinutes
        return d
    }

    func testATouchedSleepBarShowsItsDateTotalNightAndNaps() {
        let l = StatsSelectionLegend.sleepDay(legendDay(night: 10 * h + 15 * 60, naps: 3 * h + 30 * 60), date: "Tue 10 Dec")
        XCTAssertEqual(l.title, "Tue 10 Dec · 13 h 45")
        XCTAssertEqual(l.keys, [.init(part: .night, label: "Night 10 h 15"), .init(part: .naps, label: "Naps 3 h 30")])
        XCTAssertEqual(l.spoken, "Tue 10 Dec · 13 h 45, Night 10 h 15, Naps 3 h 30")
    }

    func testATouchedSleepBarOnAnEmptyDaySaysNothingLogged() {
        let l = StatsSelectionLegend.sleepDay(legendDay(), date: "Tue 10 Dec")
        XCTAssertEqual(l.title, "Tue 10 Dec · Nothing logged")
        XCTAssertEqual(l.keys, [])
        XCTAssertEqual(l.spoken, "Tue 10 Dec · Nothing logged")
    }

    func testATouchedMilkBarShowsItsTotalAndOnlyTheNonZeroParts() {
        let l = StatsSelectionLegend.milkDay(legendDay(formula: 480, breastMilk: 300, bottles: 5), date: "Tue 10 Dec")
        XCTAssertEqual(l.title, "Tue 10 Dec · 780 ml")
        XCTAssertEqual(l.keys, [.init(part: .formula, label: "Formula 480 ml"), .init(part: .breastMilk, label: "Breast milk 300 ml")])
        let all = StatsSelectionLegend.milkDay(legendDay(formula: 200, breastMilk: 100, unspecified: 90, bottles: 4, breastFeeds: 2, breastMinutes: 45),
                                               date: "Tue 10 Dec")
        XCTAssertEqual(all.title, "Tue 10 Dec · 390 ml · 45 min breast", "breast minutes ride along with the milk")
        XCTAssertEqual(all.keys.map(\.label), ["Formula 200 ml", "Breast milk 100 ml", "Not specified 90 ml"])
    }

    func testATouchedMilkBarOnABreastOnlyDayShowsTheMinutes() {
        let l = StatsSelectionLegend.milkDay(legendDay(breastFeeds: 3, breastMinutes: 45), date: "Tue 10 Dec")
        XCTAssertEqual(l.title, "Tue 10 Dec · 45 min breast", "0 ml, breastfed: the minutes, not 0 ml")
        XCTAssertEqual(l.keys, [])
        XCTAssertEqual(StatsSelectionLegend.milkDay(legendDay(), date: "Tue 10 Dec").title, "Tue 10 Dec · Nothing logged")
    }

    func testTheTouchedDayMeterShowsTheTotalWithPlannedAndTargetWhenThereAreSome() {
        let d = legendDay(night: 10 * h + 40 * 60, naps: 3 * h + 18 * 60)
        let plain = StatsSelectionLegend.dayMeter(d, planned: 0, band: nil)
        XCTAssertEqual(plain.title, "Total 13 h 58")
        XCTAssertEqual(plain.keys, [.init(part: .night, label: "Night 10 h 40"), .init(part: .naps, label: "Naps 3 h 18")])
        let full = StatsSelectionLegend.dayMeter(d, planned: h + 15 * 60, band: TargetBand(low: 12, high: 16, source: .aasm))
        XCTAssertEqual(full.keys.map(\.label), ["Night 10 h 40", "Naps 3 h 18", "Planned 1 h 15", "Target 12–16 h"])
        XCTAssertEqual(full.keys.map(\.part), [.night, .naps, .planned, .target])
    }

    func testTheTouchedDayMilkBarShowsTheTotal() {
        let l = StatsSelectionLegend.dayMilk(legendDay(formula: 480, breastMilk: 300, bottles: 5))
        XCTAssertEqual(l.title, "Total 780 ml")
        XCTAssertEqual(l.keys.map(\.label), ["Formula 480 ml", "Breast milk 300 ml"])
        XCTAssertEqual(StatsSelectionLegend.dayMilk(legendDay(breastFeeds: 1, breastMinutes: 20)).title, "Total 20 min breast")
        XCTAssertEqual(StatsSelectionLegend.dayMilk(legendDay()).title, "Nothing logged")
    }

    /// A tap on the selected bar clears it; a tap on another moves the selection.
    func testTappingTheSelectedBarAgainClearsIt() {
        XCTAssertEqual(StatsSelectionLegend.toggle(nil, tapped: "3|T"), "3|T")
        XCTAssertNil(StatsSelectionLegend.toggle("3|T", tapped: "3|T"))
        XCTAssertEqual(StatsSelectionLegend.toggle("3|T", tapped: "4|F"), "4|F")
        XCTAssertEqual(StatsSelectionLegend.toggle("3|T", tapped: nil), "3|T", "a tap outside the bars keeps it")
    }

    /// A Week or Month chart's x value is "index|letter": the tapped day comes from the index, without formatting every day's label.
    func testATappedLabelGivesItsDayIndex() {
        XCTAssertEqual(StatsSelectionLegend.dayIndex("3|T"), 3)
        XCTAssertEqual(StatsSelectionLegend.dayIndex("29|"), 29)
        XCTAssertEqual(StatsSelectionLegend.dayIndex("12|15"), 12)
        XCTAssertNil(StatsSelectionLegend.dayIndex("T"))
        XCTAssertNil(StatsSelectionLegend.dayIndex(""))
    }

    // MARK: LUL-156: Unified finished night-sleep rule (Rule A), edge cases & History parity

    func testLul156FinishedSleepTableMatchesRuleAInStatsAndHistory() {
        struct Case {
            let label: String
            let start: String
            let end: String
            let expectNight: Bool
        }
        let cases: [Case] = [
            // Row 1: evening catnap (35 min)
            Case(label: "18:40-19:15 catnap", start: "2026-12-14T18:40", end: "2026-12-14T19:15", expectNight: false),
            // Row 2: full overnight sleep
            Case(label: "19:00-06:30 full night", start: "2026-12-14T19:00", end: "2026-12-15T06:30", expectNight: true),
            // Row 4: afternoon into early evening (starts < 18:00, ends < 22:00)
            Case(label: "17:30-19:30 nap", start: "2026-12-14T17:30", end: "2026-12-14T19:30", expectNight: false),
            // Row 5: overlaps 22:00 core night
            Case(label: "21:50-22:20 overlaps 22:00", start: "2026-12-14T21:50", end: "2026-12-14T22:20", expectNight: true),
            // Row 7: early morning nap after 05:00
            Case(label: "05:30-06:15 morning nap", start: "2026-12-15T05:30", end: "2026-12-15T06:15", expectNight: false),
            // Row 8: 18:00 start boundary (90 min = night, 89 min = nap)
            Case(label: "18:00-19:30 exact 90 min", start: "2026-12-14T18:00", end: "2026-12-14T19:30", expectNight: true),
            Case(label: "18:00-19:29 89 min", start: "2026-12-14T18:00", end: "2026-12-14T19:29", expectNight: false),
            // Row 9: 17:59 start, 120 min (ends 19:59, before 22:00)
            Case(label: "17:59-19:59 120 min before 18:00", start: "2026-12-14T17:59", end: "2026-12-14T19:59", expectNight: false),
            // Updated Rule B follow-up: 19:15-20:15 (60 min, ends before 22:00) -> nap
            Case(label: "19:15-20:15 60 min evening nap", start: "2026-12-14T19:15", end: "2026-12-14T20:15", expectNight: false),
            // Exact core-night boundary cases
            Case(label: "21:00-22:00 ends at 22:00 boundary", start: "2026-12-14T21:00", end: "2026-12-14T22:00", expectNight: false),
            Case(label: "05:00-06:00 starts at 05:00 boundary", start: "2026-12-15T05:00", end: "2026-12-15T06:00", expectNight: false),
            Case(label: "04:59-05:15 overlaps 05:00 boundary", start: "2026-12-15T04:59", end: "2026-12-15T05:15", expectNight: true),
        ]

        for c in cases {
            let s = sleep(c.start, c.end)
            let dur = s.end!.timeIntervalSince(s.start)
            XCTAssertEqual(StatsEngine.isNight(start: s.start, end: s.end!, calendar: cal), c.expectNight, "StatsEngine.isNight: \(c.label)")
            XCTAssertEqual(HomeModel.isNightSleep(s, plan: nil, calendar: cal), c.expectNight, "HomeModel.isNightSleep: \(c.label)")

            let dayMidnight = cal.startOfDay(for: s.start)
            let w = StatsEngine.window(containing: s.start, boundary: .midnight, events: [s], calendar: cal)
            let stats = StatsEngine.day(w, events: [s], now: t("2026-12-16T12:00"), calendar: cal)
            if c.expectNight {
                XCTAssertEqual(stats.napCount, 0, "Stats napCount: \(c.label)")
                XCTAssertGreaterThan(stats.night, 0, "Stats night > 0: \(c.label)")
            } else {
                XCTAssertEqual(stats.napCount, 1, "Stats napCount: \(c.label)")
                XCTAssertEqual(stats.naps, dur, accuracy: 0.5, "Stats naps duration: \(c.label)")
                XCTAssertEqual(stats.night, 0, "Stats night == 0: \(c.label)")
            }

            let dayEvs = HistoryDay.events(on: dayMidnight, in: [s], calendar: cal)
            let counts = HistoryDay.counts(dayEvs, day: dayMidnight, allEvents: [s], plan: nil, calendar: cal)
            XCTAssertEqual(counts.contains("nap"), !c.expectNight, "History nap parity: \(c.label) -> \(counts)")
        }

        // Zero-duration and inverted sleeps never match core night overlap
        XCTAssertFalse(StatsEngine.isNight(start: t("2026-12-15T02:00"), end: t("2026-12-15T02:00"), calendar: cal), "zero-duration at 02:00")
        XCTAssertFalse(StatsEngine.isNight(start: t("2026-12-15T03:00"), end: t("2026-12-15T02:00"), calendar: cal), "inverted span")
    }

    func testLul156ContinuationSleepsCountAsNightInStatsUntilFiveAmOrDayStart() {
        // Row 3: 19:00-20:40 (100 min, night by A.2), then 21:00-21:45 (45 min, night by A.3 continuation)
        let first = sleep("2026-12-14T19:00", "2026-12-14T20:40")
        let cont = sleep("2026-12-14T21:00", "2026-12-14T21:45")
        // Row 6: 03:00-04:00 after a night sleep -> night
        let lateNight = sleep("2026-12-15T03:00", "2026-12-15T04:00")
        // Row 7: 05:30-06:15 -> nap (after 05:00 close)
        let morningNap = sleep("2026-12-15T05:30", "2026-12-15T06:15")
        let all = [first, cont, lateNight, morningNap]

        let d14 = StatsEngine.day(
            StatsEngine.window(containing: t("2026-12-14T12:00"), boundary: .midnight, events: all, calendar: cal),
            events: all, now: t("2026-12-16T12:00"), calendar: cal
        )
        XCTAssertEqual(d14.napCount, 0, "19:00-20:40 and 21:00-21:45 are both night")
        XCTAssertEqual(d14.night, (100 + 45) * 60, accuracy: 0.5)
        XCTAssertEqual(d14.naps, 0, accuracy: 0.5)

        let d15 = StatsEngine.day(
            StatsEngine.window(containing: t("2026-12-15T12:00"), boundary: .midnight, events: all, calendar: cal),
            events: all, now: t("2026-12-16T12:00"), calendar: cal
        )
        XCTAssertEqual(d15.napCount, 1, "only 05:30-06:15 is a nap")
        XCTAssertEqual(d15.night, 60 * 60, accuracy: 0.5, "03:00-04:00 is night")
        XCTAssertEqual(d15.naps, 45 * 60, accuracy: 0.5, "05:30-06:15 is nap")

        // Up for the day (day_start) at 20:50 breaks continuation -> 21:00-21:45 becomes a nap
        let broken = [first, dayStart("2026-12-14T20:50"), cont]
        let d14Broken = StatsEngine.day(
            StatsEngine.window(containing: t("2026-12-14T12:00"), boundary: .midnight, events: broken, calendar: cal),
            events: broken, now: t("2026-12-16T12:00"), calendar: cal
        )
        XCTAssertEqual(d14Broken.napCount, 1, "day_start at 20:50 stops continuation so 21:00-21:45 is a nap")
        XCTAssertEqual(d14Broken.night, 100 * 60, accuracy: 0.5)
        XCTAssertEqual(d14Broken.naps, 45 * 60, accuracy: 0.5)
    }

    func testLul156MultiNightIsolationAndRuleA1OverDayStart() {
        // Multi-night isolation: yesterday 19:00-06:30 followed by today's 08:00-09:00 morning nap and 18:40-19:15 catnap -> both today's sleeps are naps
        let yesterdayNight = sleep("2026-12-14T19:00", "2026-12-15T06:30")
        let morningNap = sleep("2026-12-15T08:00", "2026-12-15T09:00")
        let eveningCatnap = sleep("2026-12-15T18:40", "2026-12-15T19:15")
        let multi = [yesterdayNight, morningNap, eveningCatnap]
        let d15 = StatsEngine.day(
            StatsEngine.window(containing: t("2026-12-15T12:00"), boundary: .midnight, events: multi, calendar: cal),
            events: multi, now: t("2026-12-16T12:00"), calendar: cal
        )
        XCTAssertEqual(d15.napCount, 2, "morning nap and evening catnap are both naps")
        XCTAssertEqual(d15.naps, (60 + 35) * 60, accuracy: 0.5)
        XCTAssertEqual(d15.night, 6.5 * h, accuracy: 0.5, "midnight-06:30 portion of yesterday's night")
        let d15Mid = t("2026-12-15T00:00")
        XCTAssertEqual(HistoryDay.counts(HistoryDay.events(on: d15Mid, in: multi, calendar: cal), day: d15Mid, allEvents: multi, plan: nil, calendar: cal), "2 naps")
        XCTAssertFalse(HomeModel.make(events: multi, plan: nil, now: t("2026-12-15T19:15"), calendar: cal).isNight)

        // Rule A.1 vs dayStart: 19:00-04:30, dayStart 04:35, then 04:45-05:15 -> night by A.1 overlap, 0 night wakings in History since end >= 05:00
        let a1Events = [
            sleep("2026-12-14T19:00", "2026-12-15T04:30"),
            dayStart("2026-12-15T04:35"),
            sleep("2026-12-15T04:45", "2026-12-15T05:15"),
        ]
        let d15A1 = StatsEngine.day(
            StatsEngine.window(containing: t("2026-12-15T12:00"), boundary: .midnight, events: a1Events, calendar: cal),
            events: a1Events, now: t("2026-12-16T12:00"), calendar: cal
        )
        XCTAssertEqual(d15A1.napCount, 0, "04:45-05:15 still overlaps 22:00-05:00 (Rule A.1)")
        XCTAssertEqual(d15A1.night, (4.5 * 60 + 30) * 60, accuracy: 0.5)
        XCTAssertEqual(HistoryDay.nightWakings(on: d15Mid, in: a1Events, plan: nil, calendar: cal), 0, "04:30 ended by dayStart; 05:15 >= 05:00 morning close")
        XCTAssertEqual(HistoryDay.counts(HistoryDay.events(on: d15Mid, in: a1Events, calendar: cal), day: d15Mid, allEvents: a1Events, plan: nil, calendar: cal), "")
    }

    func testLul156OpenSleepsInStatsEngineDayAndDSTTransitions() {
        // Open sleep 18:45-nil: nap at 19:15, night at 20:00
        let open1845 = [sleep("2026-12-14T18:45", nil)]
        let w14 = StatsEngine.window(containing: t("2026-12-14T12:00"), boundary: .midnight, events: open1845, calendar: cal)
        let s1915 = StatsEngine.day(w14, events: open1845, now: t("2026-12-14T19:15"), calendar: cal)
        XCTAssertEqual(s1915.napCount, 1); XCTAssertEqual(s1915.naps, 30 * 60, accuracy: 0.5); XCTAssertEqual(s1915.night, 0)
        let s2000 = StatsEngine.day(w14, events: open1845, now: t("2026-12-14T20:00"), calendar: cal)
        XCTAssertEqual(s2000.napCount, 0); XCTAssertEqual(s2000.night, 75 * 60, accuracy: 0.5); XCTAssertEqual(s2000.naps, 0)

        // Open sleep 17:30-nil: nap at 21:59, night at 22:00
        let open1730 = [sleep("2026-12-14T17:30", nil)]
        let s2159 = StatsEngine.day(w14, events: open1730, now: t("2026-12-14T21:59"), calendar: cal)
        XCTAssertEqual(s2159.napCount, 1); XCTAssertEqual(s2159.night, 0)
        let s2200 = StatsEngine.day(w14, events: open1730, now: t("2026-12-14T22:00"), calendar: cal)
        XCTAssertEqual(s2200.napCount, 0); XCTAssertEqual(s2200.night, 270 * 60, accuracy: 0.5)

        // DST spring-forward (2026-03-08) and fall-back (2026-11-01) in America/Los_Angeles
        var la = Calendar(identifier: .gregorian); la.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        XCTAssertTrue(StatsEngine.isNight(start: t("2026-03-08T01:30", la), end: t("2026-03-08T03:30", la), calendar: la), "spring-forward core overlap")
        XCTAssertFalse(StatsEngine.isNight(start: t("2026-03-08T05:00", la), end: t("2026-03-08T06:00", la), calendar: la), "spring-forward 05:00 morning nap")
        let springOpen = [sleep("2026-03-08T18:45", nil, la)]
        XCTAssertFalse(HomeModel.make(events: springOpen, plan: nil, now: t("2026-03-08T19:59", la), calendar: la).isNight)
        XCTAssertTrue(HomeModel.make(events: springOpen, plan: nil, now: t("2026-03-08T20:00", la), calendar: la).isNight)

        XCTAssertTrue(StatsEngine.isNight(start: t("2026-10-31T21:50", la), end: t("2026-10-31T22:15", la), calendar: la), "fall-back core overlap")
        XCTAssertFalse(StatsEngine.isNight(start: t("2026-11-01T05:00", la), end: t("2026-11-01T06:00", la), calendar: la), "fall-back 05:00 morning nap")
        let fallOpen = [sleep("2026-11-01T17:30", nil, la)]
        XCTAssertFalse(HomeModel.make(events: fallOpen, plan: nil, now: t("2026-11-01T21:59", la), calendar: la).isNight)
        XCTAssertTrue(HomeModel.make(events: fallOpen, plan: nil, now: t("2026-11-01T22:00", la), calendar: la).isNight)
    }

    func testLul156NightSleepRuleDirectAPIs() {
        let first = sleep("2026-12-14T19:00", "2026-12-14T20:40")
        let cont = sleep("2026-12-14T21:00", "2026-12-14T21:45")
        let catnap = sleep("2026-12-14T18:40", "2026-12-14T19:15")
        XCTAssertFalse(NightSleepRule.isFinishedNight(catnap, in: [catnap], calendar: cal))
        XCTAssertTrue(NightSleepRule.isFinishedNight(first, in: [first, cont], calendar: cal))
        XCTAssertTrue(NightSleepRule.isFinishedNight(cont, in: [first, cont], calendar: cal))
        XCTAssertFalse(NightSleepRule.isFinishedNight(cont, in: [first, dayStart("2026-12-14T20:50"), cont], calendar: cal))
        XCTAssertEqual(NightSleepRule.morningClose(after: t("2026-12-14T19:00"), calendar: cal), t("2026-12-15T05:00"))
        XCTAssertEqual(NightSleepRule.morningClose(after: t("2026-12-15T03:00"), calendar: cal), t("2026-12-15T05:00"))

        // NIT 1: zero-duration & inverted spans return false for core-night overlap
        XCTAssertFalse(NightSleepRule.overlapsCoreNight(start: t("2026-12-15T02:00"), end: t("2026-12-15T02:00"), calendar: cal))
        XCTAssertFalse(NightSleepRule.overlapsCoreNight(start: t("2026-12-15T03:00"), end: t("2026-12-15T02:00"), calendar: cal))

        // NIT 2: an overlapping short sleep that started before the prior night ended is not a continuation
        let overlapped = sleep("2026-12-14T19:15", "2026-12-14T19:45")
        XCTAssertFalse(NightSleepRule.isFinishedNight(overlapped, in: [first, overlapped], calendar: cal))

        // Open sleep Rule B direct checks
        let open1800 = sleep("2026-12-14T18:00", nil)
        XCTAssertFalse(NightSleepRule.isOpenNight(open1800, now: t("2026-12-14T19:29"), calendar: cal))
        XCTAssertTrue(NightSleepRule.isOpenNight(open1800, now: t("2026-12-14T19:30"), calendar: cal))
        let open1845 = sleep("2026-12-14T18:45", nil)
        XCTAssertFalse(NightSleepRule.isOpenNight(open1845, now: t("2026-12-14T19:15"), calendar: cal))
        XCTAssertTrue(NightSleepRule.isOpenNight(open1845, now: t("2026-12-14T20:00"), calendar: cal))
        let open1915 = sleep("2026-12-14T19:15", nil)
        XCTAssertFalse(NightSleepRule.isOpenNight(open1915, now: t("2026-12-14T19:59"), calendar: cal))
        XCTAssertTrue(NightSleepRule.isOpenNight(open1915, now: t("2026-12-14T20:00"), calendar: cal))
        let open1730 = sleep("2026-12-14T17:30", nil)
        XCTAssertFalse(NightSleepRule.isOpenNight(open1730, now: t("2026-12-14T21:59"), calendar: cal))
        XCTAssertTrue(NightSleepRule.isOpenNight(open1730, now: t("2026-12-14T22:00"), calendar: cal))
        let open2000 = sleep("2026-12-14T20:00", nil)
        XCTAssertTrue(NightSleepRule.isOpenNight(open2000, now: t("2026-12-14T20:01"), calendar: cal))

        // DST direct checks on America/Los_Angeles (2026-03-08 spring forward, 2026-11-01 fall back)
        var la = Calendar(identifier: .gregorian); la.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        XCTAssertTrue(NightSleepRule.overlapsCoreNight(start: t("2026-03-08T01:30", la), end: t("2026-03-08T03:30", la), calendar: la))
        XCTAssertFalse(NightSleepRule.overlapsCoreNight(start: t("2026-03-08T05:00", la), end: t("2026-03-08T06:00", la), calendar: la))
        XCTAssertTrue(NightSleepRule.overlapsCoreNight(start: t("2026-11-01T00:30", la), end: t("2026-11-01T04:30", la), calendar: la))
        XCTAssertFalse(NightSleepRule.overlapsCoreNight(start: t("2026-11-01T05:00", la), end: t("2026-11-01T06:00", la), calendar: la))
        XCTAssertFalse(NightSleepRule.isOpenNight(sleep("2026-03-08T18:45", nil, la), now: t("2026-03-08T19:59", la), calendar: la))
        XCTAssertTrue(NightSleepRule.isOpenNight(sleep("2026-03-08T18:45", nil, la), now: t("2026-03-08T20:00", la), calendar: la))
        XCTAssertFalse(NightSleepRule.isOpenNight(sleep("2026-11-01T17:30", nil, la), now: t("2026-11-01T21:59", la), calendar: la))
        XCTAssertTrue(NightSleepRule.isOpenNight(sleep("2026-11-01T17:30", nil, la), now: t("2026-11-01T22:00", la), calendar: la))
    }

    // MARK: LUL-124: Sleep within 30 min of pre-5:00 night waking counts as night (parity with server)

    func testLul124PostPreFiveWakingSharedParityFixtures() {
        var ny = Calendar(identifier: .gregorian)
        ny.timeZone = TimeZone(identifier: "America/New_York")!

        func s1(_ end: String, deleted: Bool = false) -> EventDTO {
            EventDTO(id: "s1", type: EventKind.sleep, start: t("2026-12-07T20:00", ny), end: t("2026-12-08T\(end)", ny),
                     updatedAt: t("2026-12-08T04:52", ny), deleted: deleted)
        }
        func s2(_ start: String, _ end: String?, id: String = "s2") -> EventDTO {
            EventDTO(id: id, type: EventKind.sleep, start: t("2026-12-08T\(start)", ny), end: end.map { t("2026-12-08T\($0)", ny) },
                     updatedAt: t("2026-12-08T\(start)", ny))
        }
        let paidPlan = PlanDTO(
            rows: [PlanRow(id: "bed", kind: PlanKind.bedtime,
                           earliest: t("2026-12-07T19:15", ny), likely: t("2026-12-07T19:30", ny), latest: t("2026-12-07T19:45", ny))],
            dayStart: nil,
            createdAt: t("2026-12-07T14:00", ny)
        )

        struct Case {
            let label: String
            let events: [EventDTO]
            let candidate: EventDTO
            let expectNight: Bool
            let expectedNightMinOnDec8: Double
            let expectedNapMinOnDec8: Double
        }

        let c15 = s2("05:05", "07:00")
        let c30 = s2("05:20", "06:45")
        let c35 = s2("05:25", "06:45")
        let c30m1s = EventDTO(id: "s2", type: EventKind.sleep, start: t("2026-12-08T05:20", ny).addingTimeInterval(1),
                              end: t("2026-12-08T06:30", ny), updatedAt: t("2026-12-08T05:20", ny))
        let c500 = s2("05:15", "06:30")
        let c510 = s2("05:15", "06:30")
        let cDel = s2("05:05", "07:00")
        let cDs = s2("05:05", "07:00")
        let ds455 = EventDTO(id: "ds1", type: EventKind.dayStart, start: t("2026-12-08T04:55", ny), updatedAt: t("2026-12-08T04:55", ny))

        let cases: [Case] = [
            Case(label: "04:50 -> 05:05 (15 min) = night", events: [s1("04:50"), c15], candidate: c15,
                 expectNight: true, expectedNightMinOnDec8: 290 + 115, expectedNapMinOnDec8: 0),
            Case(label: "04:50 -> 05:20 (30 min inclusive) = night", events: [s1("04:50"), c30], candidate: c30,
                 expectNight: true, expectedNightMinOnDec8: 290 + 85, expectedNapMinOnDec8: 0),
            Case(label: "04:50 -> 05:25 (35 min) = nap", events: [s1("04:50"), c35], candidate: c35,
                 expectNight: false, expectedNightMinOnDec8: 290, expectedNapMinOnDec8: 80),
            Case(label: "04:50:00 -> 05:20:01 (30m01s) = nap", events: [s1("04:50"), c30m1s], candidate: c30m1s,
                 expectNight: false, expectedNightMinOnDec8: 290, expectedNapMinOnDec8: 70 - 1.0 / 60.0),
            Case(label: "05:00 -> 05:15 (waking >= 05:00) = nap", events: [s1("05:00"), c500], candidate: c500,
                 expectNight: false, expectedNightMinOnDec8: 300, expectedNapMinOnDec8: 75),
            Case(label: "05:10 -> 05:15 (5 min gap, waking >= 05:00) = nap", events: [s1("05:10"), c510], candidate: c510,
                 expectNight: false, expectedNightMinOnDec8: 310, expectedNapMinOnDec8: 75),
            Case(label: "deleted 04:50 waking -> 05:05 = nap", events: [s1("04:50", deleted: true), cDel], candidate: cDel,
                 expectNight: false, expectedNightMinOnDec8: 0, expectedNapMinOnDec8: 115),
            Case(label: "day_start 04:55 between 04:50 and 05:05 = nap", events: [s1("04:50"), ds455, cDs], candidate: cDs,
                 expectNight: false, expectedNightMinOnDec8: 290, expectedNapMinOnDec8: 115),
        ]

        let d8Window = StatsEngine.window(containing: t("2026-12-08T12:00", ny), boundary: .midnight, events: [], calendar: ny)
        let evalNow = t("2026-12-09T12:00", ny)

        for c in cases {
            XCTAssertEqual(NightSleepRule.isFinishedNight(c.candidate, in: c.events, calendar: ny), c.expectNight, "isFinishedNight: \(c.label)")
            XCTAssertEqual(NightSleepRule.isContinuation(startingAt: c.candidate.start, in: c.events, calendar: ny), c.expectNight, "isContinuation: \(c.label)")
            XCTAssertEqual(HomeModel.isNightSleep(c.candidate, plan: nil, events: c.events, now: evalNow, calendar: ny), c.expectNight, "free isNightSleep: \(c.label)")
            XCTAssertEqual(HomeModel.isNightSleep(c.candidate, plan: paidPlan, events: c.events, now: evalNow, calendar: ny), c.expectNight, "paid isNightSleep: \(c.label)")

            let openCand = EventDTO(id: c.candidate.id, type: EventKind.sleep, start: c.candidate.start, end: nil, updatedAt: c.candidate.start)
            let openEvents = Array(c.events.dropLast()) + [openCand]
            let openNow = c.candidate.start.addingTimeInterval(10 * 60)
            XCTAssertEqual(NightSleepRule.isOpenNight(openCand, in: openEvents, now: openNow, calendar: ny), c.expectNight, "isOpenNight: \(c.label)")
            XCTAssertEqual(HomeModel.isNightSleep(openCand, plan: paidPlan, events: openEvents, now: openNow, calendar: ny), c.expectNight, "paid open isNightSleep: \(c.label)")

            let stats = StatsEngine.day(d8Window, events: c.events, now: evalNow, calendar: ny)
            XCTAssertEqual(stats.napCount, c.expectNight ? 0 : 1, "Stats napCount: \(c.label)")
            XCTAssertEqual(stats.night, c.expectedNightMinOnDec8 * 60, accuracy: 1.5, "Stats night: \(c.label)")
            XCTAssertEqual(stats.naps, c.expectedNapMinOnDec8 * 60, accuracy: 1.5, "Stats naps: \(c.label)")
        }

        // Wake-to-wake boundary: 04:50 -> 05:05-07:00 ends the night at 07:00; 04:50 -> 05:25-06:45 ends the night at 04:50
        XCTAssertEqual(StatsEngine.wake(on: t("2026-12-08T12:00", ny), events: [s1("04:50"), c15], calendar: ny), t("2026-12-08T07:00", ny))
        XCTAssertEqual(StatsEngine.wake(on: t("2026-12-08T12:00", ny), events: [s1("04:50"), c35], calendar: ny), t("2026-12-08T04:50", ny))

        // No chaining past 05:00 & LUL-156 evening catnap stays intact on the same day
        let chainNight = s2("05:05", "05:25", id: "s2")
        let chainNap = s2("05:40", "06:30", id: "s3")
        let morningNap = s2("09:00", "10:00", id: "s4")
        let eveningCatnap = s2("18:40", "19:15", id: "s5")
        let fullDay = [s1("04:50"), chainNight, chainNap, morningNap, eveningCatnap]
        XCTAssertTrue(NightSleepRule.isFinishedNight(chainNight, in: fullDay, calendar: ny))
        XCTAssertFalse(NightSleepRule.isFinishedNight(chainNap, in: fullDay, calendar: ny), "must not chain after 05:25 >= 05:00")
        XCTAssertFalse(NightSleepRule.isFinishedNight(morningNap, in: fullDay, calendar: ny), "morning nap unaffected")
        XCTAssertFalse(NightSleepRule.isFinishedNight(eveningCatnap, in: fullDay, calendar: ny), "LUL-156 evening catnap stays a nap")
        let fullStats = StatsEngine.day(d8Window, events: fullDay, now: evalNow, calendar: ny)
        XCTAssertEqual(fullStats.napCount, 3)
        XCTAssertEqual(fullStats.night, (290 + 20) * 60, accuracy: 1.0)

        // Second pre-5:00 waking: 20:00-04:30, 04:35-04:50, 05:05-07:00 -> all night
        let s2nd = [s1("04:30"), s2("04:35", "04:50", id: "s1b"), c15]
        XCTAssertTrue(NightSleepRule.isFinishedNight(c15, in: s2nd, calendar: ny))
    }
}
