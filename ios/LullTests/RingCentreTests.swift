import SwiftUI
import XCTest
@testable import Lull

/// The ring's centre: within 60 minutes of the next event it counts down ("Nap in 18 min", "Bedtime in 42 min", "Wake in 25 min");
/// otherwise it shows the elapsed time as before. Past a nap's or bedtime's ideal time, "Nap now" counts down to its down-by (LUL-50), then
/// "Nap overdue" counts up. Whole minutes only.
@MainActor final class RingCentreTests: XCTestCase {
    var cal: Calendar = { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }()
    var harness: LayoutHarness?
    func t(_ h: Int, _ m: Int = 0, _ s: Int = 0) -> Date { cal.date(from: DateComponents(year: 2026, month: 12, day: 11, hour: h, minute: m, second: s))! }

    func sleep(_ id: String, _ s: Date, _ e: Date?) -> EventDTO { EventDTO(id: id, type: EventKind.sleep, start: s, end: e, updatedAt: s) }
    /// Nap 2 (ideal down 2:55, should wake 3:45) and bedtime (ideal down 7:00 PM; the morning should-wake 6:50 AM).
    func plan() -> PlanDTO {
        let n2 = PlanRow(id: "n2", kind: PlanKind.nap, earliest: t(14, 40), likely: t(15, 5), latest: t(15, 10),
                         gradient: Gradient(cueFrom: t(14, 35), idealDown: t(14, 55), mustDownBy: t(15, 10), canWakeFrom: t(15, 30), shouldWakeBy: t(15, 45), mustWakeBy: t(16, 0)))
        let bed = PlanRow(id: "bed", kind: PlanKind.bedtime, earliest: t(18, 45), likely: t(19, 5), latest: t(19, 20),
                          gradient: Gradient(cueFrom: t(18, 40), idealDown: t(19), mustDownBy: t(19, 20), canWakeFrom: t(30, 30), shouldWakeBy: t(30, 50), mustWakeBy: t(31)))
        return PlanDTO(rows: [n2, bed], dayStart: t(7, 5), createdAt: t(7))
    }
    func centre(_ ev: [EventDTO], now: Date, plan p: PlanDTO? = nil) -> RingCentre {
        let p = p ?? plan()
        return RingCentre(home: HomeModel.make(events: ev, plan: p, now: now, calendar: cal), plan: p, now: now, calendar: cal)
    }
    func shows(_ ev: [EventDTO], now: Date, plan p: PlanDTO? = nil) -> Bool {
        let p = p ?? plan()
        return RingCentre.showsZoneBar(home: HomeModel.make(events: ev, plan: p, now: now, calendar: cal), plan: p, now: now)
    }
    func stir(_ at: Date) -> EventDTO { EventDTO(id: "st", type: EventKind.stir, start: at, end: nil, payload: ["level": "stirring"], updatedAt: at) }
    func triple(_ c: RingCentre) -> String { "\(c.label) \(c.seconds.map { Int($0 / 60) } ?? -1) \(c.isCountdown)" }
    override func setUp() { Fmt.use24hOverride = false }
    override func tearDown() async throws {
        Fmt.use24hOverride = nil
        if let h = harness { await h.close() }
        harness = nil
    }
    func napped() -> [EventDTO] { [sleep("s1", t(8, 56), t(9, 50)), sleep("s2", t(11, 4), t(12, 38))] }

    func testWithinAnHourOfTheNextNapItCountsDown() {
        let c = centre(napped(), now: t(14, 37))
        XCTAssertEqual(triple(c), "Nap in 18 true")
        // LUL-70: the pill under the number is the awake time (the window's times stay in the zone bar), and VoiceOver reads it after
        // the countdown
        XCTAssertEqual(c.chip, "☀ Awake 1h 59m"); XCTAssertTrue(c.chipIsElapsed)
        XCTAssertEqual(c.spoken, "Nap in 18 minutes. Awake for 1 hour 59 minutes.")
    }

    func testWithinAnHourOfBedtimeItCountsDownToBedtime() {
        // after the last nap (it ended 4:05): bedtime at 7:00 is 42 minutes away at 6:18
        let ev = napped() + [sleep("s3", t(14, 55), t(16, 5))]
        let c = centre(ev, now: t(18, 18))
        XCTAssertEqual(c.label, "Bedtime in"); XCTAssertEqual(c.seconds, 42 * 60); XCTAssertTrue(c.isCountdown)
        XCTAssertEqual(c.chip, "☀ Awake 2h 13m", "LUL-70: the awake time since 4:05")
    }

    func testMoreThanAnHourAwayItShowsTheElapsedTime() {
        let c = centre(napped(), now: t(13, 50))   // 65 minutes before 2:55
        XCTAssertFalse(c.isCountdown)
        XCTAssertEqual(c.label, "Awake for"); XCTAssertEqual(c.seconds, 72 * 60, "since 12:38")
        XCTAssertNil(c.chip, "no countdown: the usual chip")
        XCTAssertEqual(centre(napped(), now: t(13, 55)).label, "Nap in", "exactly 60 minutes: counting")
    }

    /// The ideal 2:55 has passed with no sleep: "Nap now" counting down to the down-by 3:10 (LUL-50), never a negative countdown to 2:55.
    func testPastTheIdealTimeItCountsDownToTheDownByNotANegativeCountdown() {
        let c = centre(napped(), now: t(15, 2))
        XCTAssertTrue(c.isCountdown)
        XCTAssertEqual(c.label, "Nap now"); XCTAssertTrue(c.isDue)
        XCTAssertTrue(c.showsElapsedWord); XCTAssertEqual(c.elapsedLabel, "Put down within", "LUL-132 (LUL-70 #10): the number says what it counts")
        XCTAssertEqual(c.seconds, 8 * 60)
    }

    // MARK: LUL-50: between the ideal time and the down-by, count down to the down-by (as the Watch, the widgets and the Live Activity)

    /// Nap 2 (ideal 2:55, down by 3:10) and bedtime (ideal 7:00, down by 7:20) across every state of the centre.
    func testLul50BeforeTheCueItShowsTheAwakeTime() {
        let c = centre(napped(), now: t(13, 50))
        XCTAssertEqual(c.label, "Awake for"); XCTAssertFalse(c.isCountdown); XCTAssertFalse(c.isDue)
        XCTAssertEqual(c.seconds, 72 * 60, "since 12:38")
    }

    func testLul50FromTheCueToTheIdealTimeItCountsDownToTheIdealTime() {
        let c = centre(napped(), now: t(14, 37))
        XCTAssertEqual(c.label, "Nap in"); XCTAssertTrue(c.isCountdown); XCTAssertFalse(c.isDue)
        XCTAssertEqual(c.seconds, 18 * 60)
        XCTAssertEqual(c.chip, "☀ Awake 1h 59m", "LUL-70: the awake time; the window's times are in the zone bar")
        let bed = centre(napped() + [sleep("s3", t(14, 55), t(16, 5))], now: t(18, 18))
        XCTAssertEqual(bed.label, "Bedtime in"); XCTAssertEqual(bed.seconds, 42 * 60); XCTAssertEqual(bed.chip, "☀ Awake 2h 13m")
    }

    /// The fix: "Nap now" counting down to the down-by in the due (sand) accent. LUL-132 (LUL-70 #10): under it "Put down within" (the number is
    /// not the awake time), and the pill is the awake time ("☀ Awake 2h 24m"); the down-by stays in the zone bar.
    func testLul50BetweenTheIdealTimeAndTheDownByANapCountsDownToTheDownBy() {
        let c = centre(napped(), now: t(15, 2))
        XCTAssertEqual(c.label, "Nap now")
        XCTAssertTrue(c.isCountdown); XCTAssertTrue(c.isDue); XCTAssertFalse(c.isOverdue)
        XCTAssertTrue(c.showsElapsedWord); XCTAssertEqual(c.elapsedLabel, "Put down within")
        XCTAssertEqual(c.tone, .due)
        XCTAssertEqual(c.seconds, 8 * 60, "to the down-by 3:10")
        XCTAssertEqual(c.chip, "☀ Awake 2h 24m"); XCTAssertTrue(c.chipIsElapsed); XCTAssertEqual(c.chipSpoken, "Awake for 2 hours 24 minutes")
        XCTAssertEqual(c.spoken, "Nap now. Put down within 8 minutes, by 3:10. Awake for 2 hours 24 minutes.")
        XCTAssertEqual(DayRingCenter.titleLabel(c, home: HomeModel.make(events: napped(), plan: plan(), now: t(15, 2), calendar: cal)), "Nap now")
        XCTAssertTrue(DayRingCenter.chipHiddenFromVoiceOver(c), "the countdown reads the chip")
    }

    func testLul50BetweenTheIdealTimeAndTheDownByBedtimeCountsDownToTheDownBy() {
        let ev = napped() + [sleep("s3", t(14, 55), t(16, 5))]
        let c = centre(ev, now: t(19, 5))
        XCTAssertEqual(c.label, "Bedtime now")
        XCTAssertTrue(c.isCountdown); XCTAssertTrue(c.isDue); XCTAssertTrue(c.showsElapsedWord); XCTAssertFalse(c.isOverdue)
        XCTAssertEqual(c.elapsedLabel, "Put down within")
        XCTAssertEqual(c.seconds, 15 * 60, "to the down-by 7:20")
        XCTAssertEqual(c.chip, "☀ Awake 3h 00m", "awake since 4:05")
        XCTAssertEqual(c.spoken, "Bedtime now. Put down within 15 minutes, by 7:20. Awake for 3 hours.")
    }

    /// Whole minutes rounded up, as `countdown(to:now:)`: never "0 min" before the down-by.
    func testLul50TheCountdownToTheDownByRoundsUpToWholeMinutes() {
        XCTAssertEqual(centre(napped(), now: t(14, 55, 50)).seconds, 15 * 60, "14 min 10 s left: 15 min")
        let last = centre(napped(), now: t(15, 9, 50))
        XCTAssertEqual(last.label, "Nap now"); XCTAssertTrue(last.isCountdown)
        XCTAssertEqual(last.seconds, 60, "10 s left: 1 min, never 0")
        XCTAssertEqual(centre(napped(), now: t(14, 55)).seconds, 15 * 60, "at the ideal time: the whole window")
    }

    /// A down-by more than an hour after the ideal time still counts down (no 60-minute cap).
    func testLul50AWindowLongerThanAnHourStillCountsDown() {
        let n2 = PlanRow(id: "n2", kind: PlanKind.nap, earliest: t(14, 40), likely: t(14, 55), latest: t(16, 0),
                         gradient: Gradient(cueFrom: t(14, 35), idealDown: t(14, 55), mustDownBy: t(16, 0), shouldWakeBy: t(16, 45), mustWakeBy: t(17, 0)))
        let p = PlanDTO(rows: [n2], dayStart: t(7, 5), createdAt: t(7))
        let c = centre(napped(), now: t(14, 55), plan: p)
        XCTAssertEqual(c.label, "Nap now"); XCTAssertTrue(c.isCountdown); XCTAssertTrue(c.showsElapsedWord)
        XCTAssertEqual(c.seconds, 65 * 60)
        XCTAssertEqual(c.spoken, "Nap now. Put down within 1 hour 5 minutes, by 4:00. Awake for 2 hours 17 minutes.")
    }

    /// No down-by in the plan: "Nap now" over the awake time until 15 minutes past the ideal time (no invented down-by).
    func testLul50WithoutADownByItFallsBackToTheAwakeTime() {
        let n2 = PlanRow(id: "n2", kind: PlanKind.nap, earliest: t(14, 40), likely: t(14, 55), latest: t(15, 40),
                         gradient: Gradient(cueFrom: t(14, 35), idealDown: t(14, 55), shouldWakeBy: t(15, 45)))
        let p = PlanDTO(rows: [n2], dayStart: t(7, 5), createdAt: t(7))
        let c = centre(napped(), now: t(15, 2), plan: p)
        XCTAssertEqual(c.label, "Nap now")
        XCTAssertFalse(c.isCountdown); XCTAssertTrue(c.isDue); XCTAssertTrue(c.showsElapsedWord)
        XCTAssertEqual(c.elapsedLabel, "Awake for"); XCTAssertEqual(c.seconds, (2 * 60 + 24) * 60, "since 12:38")
        XCTAssertNil(c.chip)
        XCTAssertEqual(c.spoken, "Nap now. Awake for 2 h 24 min")
    }

    /// At the down-by it turns into the warm amber stopwatch, counting up from the ideal time.
    func testLul50AtTheDownByItFlipsToOverdue() {
        let nap = centre(napped(), now: t(15, 10))
        XCTAssertEqual(nap.label, "Nap overdue"); XCTAssertTrue(nap.isOverdue); XCTAssertEqual(nap.tone, .overdue)
        XCTAssertFalse(nap.isCountdown); XCTAssertEqual(nap.seconds, 15 * 60, "since the ideal 2:55")
        let ev = napped() + [sleep("s3", t(14, 55), t(16, 5))]
        let bed = centre(ev, now: t(19, 20))
        XCTAssertEqual(bed.label, "Bedtime overdue"); XCTAssertTrue(bed.isOverdue); XCTAssertEqual(bed.seconds, 20 * 60, "since 7:00")
    }

    func testAsleepItCountsDownToTheShouldWakeTime() {
        let ev = napped() + [sleep("s3", t(14, 55), nil)]
        let c = centre(ev, now: t(15, 20))
        XCTAssertEqual(triple(c), "Wake in 25 true")
        XCTAssertEqual(c.chip, "☾ Asleep 25m", "LUL-70: the asleep time; the must-wake is in the zone bar")
        XCTAssertEqual(c.spoken, "Wake in 25 minutes. Asleep for 25 minutes.")
        let early = centre(ev, now: t(14, 59))   // 46 minutes to 3:45
        XCTAssertEqual(early.label, "Wake in")
        XCTAssertEqual(centre(ev, now: t(15, 50)).label, "Asleep for", "past should-wake: elapsed again")
    }

    func testByNightItCountsDownToTheMorningOnlyInItsLastHour() {
        let ev = [sleep("n1", t(19, 10), t(23, 40)), sleep("n2", t(24, 5), nil)]
        let p = PlanDTO(rows: [plan().rows[1]], dayStart: t(7, 5), createdAt: t(19))
        let mid = centre(ev, now: t(26, 14), plan: p)
        XCTAssertEqual(mid.label, "Asleep for"); XCTAssertFalse(mid.isCountdown)
        let late = centre(ev, now: t(30, 20), plan: p)   // 6:20 AM, should wake 6:50
        XCTAssertEqual(triple(late), "Wake in 30 true")
        XCTAssertEqual(late.chip, "☾ Asleep 6h 15m", "LUL-70: asleep since 12:05")
    }

    // MARK: Past must-wake: the coral stopwatch

    /// Asleep past the must-wake time: "Must wake", counting up from it in coral, with the time it was due and how long asleep; for 2 hours
    /// (`LiveActivityProjection.morningOverrun`), or until awake.
    func testPastMustWakeTheCentreCountsUpHowLate() throws {
        let ev = napped() + [sleep("s3", t(14, 55), nil)]
        let c = centre(ev, now: t(16, 20))
        XCTAssertEqual(c.label, "Must wake"); XCTAssertEqual(c.tone, .overdue)
        XCTAssertEqual(c.seconds, 20 * 60, "since the must-wake 4:00")
        XCTAssertFalse(c.isCountdown); XCTAssertFalse(c.showsElapsedWord); XCTAssertFalse(c.hidesChip)
        XCTAssertEqual(c.chip, "was due 4:00 · asleep 1h 25m")
        XCTAssertEqual(c.spoken, "Must wake, 20 minutes late, was due 4:00, asleep for 1 hour 25 minutes")
        XCTAssertEqual(centre(ev, now: t(15, 59)).label, "Asleep for", "before the must-wake: as before")
        XCTAssertEqual(centre(ev, now: t(17, 59)).label, "Must wake")
        XCTAssertEqual(centre(ev, now: t(18)).label, "Asleep for", "2 hours past it: gone")
        let o = try XCTUnwrap(OverdueWake.find(home: HomeModel.make(events: ev, plan: plan(), now: t(16, 20), calendar: cal), plan: plan(), now: t(16, 20)))
        XCTAssertEqual(o.mustWakeBy, t(16)); XCTAssertEqual(o.end, t(18))
        XCTAssertNil(OverdueWake.find(home: HomeModel.make(events: napped(), plan: plan(), now: t(16, 20), calendar: cal), plan: plan(), now: t(16, 20)),
                     "awake: nothing to wake")
    }

    func testTheMorningPastMustWakeIsMustWakeToo() {
        let ev = [sleep("n1", t(19, 10), t(23, 40)), sleep("n2", t(24, 5), nil)]
        let p = PlanDTO(rows: [plan().rows[1]], dayStart: t(7, 5), createdAt: t(19))
        let c = centre(ev, now: t(31, 10), plan: p)
        XCTAssertEqual(c.label, "Must wake"); XCTAssertEqual(c.seconds, 10 * 60)
        XCTAssertEqual(c.chip, "was due 7:00 · asleep 7h 5m")
    }

    /// The tones: lavender countdown, sand due, coral overdue, else the plain elapsed time.
    func testTheTones() {
        XCTAssertEqual(centre(napped(), now: t(14, 37)).tone, .countdown)
        XCTAssertEqual(centre(napped(), now: t(15, 2)).tone, .due)
        XCTAssertEqual(centre(napped(), now: t(13, 50)).tone, .normal)
        XCTAssertEqual(centre(napped(), now: t(15, 20)).tone, .overdue)
    }

    func testWholeMinutesRoundedUpSoItNeverSaysZeroBeforeTheTime() {
        let c = centre(napped(), now: t(14, 36, 30))   // 18 min 30 s left
        XCTAssertEqual(c.seconds, 19 * 60)
        XCTAssertEqual(centre(napped(), now: t(14, 54, 45)).seconds, 60, "15 s left: 1 min")
    }

    func testWithNoPlanItIsTheElapsedTime() {
        let none = centre(napped(), now: t(14, 37), plan: PlanDTO(rows: [], dayStart: t(7, 5), createdAt: t(7)))
        XCTAssertFalse(none.isCountdown); XCTAssertEqual(none.label, "Awake for")
    }

    // MARK: Stirring is asleep

    func testStirringCountsDownToTheWakeWithinTheHour() {
        let c = centre(napped() + [sleep("s3", t(14, 55), nil), stir(t(15, 10))], now: t(15, 20))
        XCTAssertEqual(triple(c), "Wake in 25 true")
        XCTAssertEqual(c.chip, "☾ Asleep 25m", "stirring is asleep")
    }

    func testStirringFarFromAnyEventSaysAsleepForSinceTheSleepBegan() {
        let p = PlanDTO(rows: [plan().rows[1]], dayStart: t(7, 5), createdAt: t(19))
        let c = centre([sleep("n1", t(19, 10), t(23, 40)), sleep("n2", t(24, 5), nil), stir(t(26, 0))], now: t(26, 14), plan: p)
        XCTAssertEqual(triple(c), "Asleep for 129 false", "never 'Stirring at': the time since 12:05, still counting")
        XCTAssertNotEqual(HomeModel.make(events: [sleep("n2", t(24, 5), nil), stir(t(26, 0))], plan: p, now: t(26, 14), calendar: cal).centerLabel, "Stirring at")
    }

    // MARK: The dream feed

    func dreamFeedPlan() -> PlanDTO {
        let df = PlanRow(id: "df", kind: PlanKind.dreamFeed, earliest: t(22), likely: t(22, 30), latest: t(23))
        return PlanDTO(rows: [df, plan().rows[1]], dayStart: t(7, 5), createdAt: t(19))
    }

    func testAsleepTheDreamFeedCountsDownWithinTheHour() {
        let ev = [sleep("n1", t(19, 10), nil)]
        let c = centre(ev, now: t(22, 10), plan: dreamFeedPlan())
        XCTAssertEqual(triple(c), "Dream feed in 20 true")
        XCTAssertEqual(c.spoken, "Dream feed in 20 minutes")
        XCTAssertEqual(triple(centre(ev + [stir(t(22, 5))], now: t(22, 10), plan: dreamFeedPlan())), "Dream feed in 20 true", "stirring too")
        XCTAssertEqual(triple(centre(ev, now: t(21, 20), plan: dreamFeedPlan())), "Asleep for 130 false", "70 minutes before it")
        XCTAssertEqual(centre(ev, now: t(22, 40), plan: dreamFeedPlan()).label, "Asleep for", "once its time has passed")
    }

    // MARK: The zone bar shows only within the hour

    func testTheZoneBarShowsOnlyWhenItsEventIsWithinTheHour() {
        XCTAssertFalse(shows(napped(), now: t(13, 50)), "65 minutes before the ideal 2:55")
        XCTAssertTrue(shows(napped(), now: t(13, 55)), "60 minutes")
        XCTAssertTrue(shows(napped(), now: t(15, 2)), "past the ideal time, still in the window")
        let asleep = napped() + [sleep("s3", t(14, 55), nil)]
        XCTAssertTrue(shows(asleep, now: t(14, 59)), "46 minutes before should-wake")
        XCTAssertTrue(shows(asleep + [stir(t(15, 10))], now: t(15, 20)), "stirring before the wake")
        let p = PlanDTO(rows: [plan().rows[1]], dayStart: t(7, 5), createdAt: t(19))
        XCTAssertFalse(shows([sleep("n1", t(19, 10), t(23, 40)), sleep("n2", t(24, 5), nil)], now: t(26, 14), plan: p), "the middle of the night")
        XCTAssertTrue(shows([sleep("n1", t(19, 10), t(23, 40)), sleep("n2", t(24, 5), nil)], now: t(30, 20), plan: p), "its last hour")
    }

    func testWithoutTheBarItsRoomIsNotKeptAndTheRingIsCentred() {
        // the bar's room is no longer kept while it is hidden: the ring is centred in the space between the chip and the status box
        XCTAssertEqual(HomeFit.zoneBarHeight(shown: true, measured: 96), 96)
        XCTAssertEqual(HomeFit.zoneBarHeight(shown: false, measured: 96), 0, "hidden (or no window today): no room kept")
    }
}

// MARK: LUL-46: the night's morning bar shows from an hour before can wake

extension RingCentreTests {
    /// Bedtime 7:00 PM; the morning: can wake 5:30, ideal 6:45, should wake 7:30 (`legacy`: can wake only, a cached bedtime).
    func morningPlan(legacy: Bool = false) -> PlanDTO {
        let g = legacy ? Gradient(cueFrom: t(18, 40), idealDown: t(19), mustDownBy: t(19, 20), canWakeFrom: t(29, 30))
            : Gradient(cueFrom: t(18, 40), idealDown: t(19), mustDownBy: t(19, 20), canWakeFrom: t(29, 30), shouldWakeBy: t(30, 45), mustWakeBy: t(31, 30))
        return PlanDTO(rows: [PlanRow(id: "bedtime", kind: PlanKind.bedtime, earliest: t(18, 45), likely: t(19), latest: t(19, 20), gradient: g, sleepEventId: "n1")],
                       dayStart: t(7, 5), createdAt: t(19))
    }

    func testTheNightBarShowsFromAnHourBeforeCanWakeAndStaysThroughTheMorning() {
        let ev = [sleep("n1", t(19, 10), nil)], p = morningPlan()
        XCTAssertFalse(shows(ev, now: t(26), plan: p), "2:00 AM: the calm night")
        XCTAssertFalse(shows(ev, now: t(28, 29), plan: p), "4:29 AM: 61 minutes before can wake")
        XCTAssertTrue(shows(ev, now: t(28, 30), plan: p), "4:30 AM: an hour before can wake")
        XCTAssertTrue(shows(ev, now: t(29, 30), plan: p), "5:30 AM: can wake")
        XCTAssertTrue(shows(ev, now: t(30, 15), plan: p), "6:15 AM: in the morning zone")
        XCTAssertTrue(shows(ev, now: t(31, 40), plan: p), "7:40 AM: past should wake, still shown")
    }

    func testALegacyBedtimeWithOnlyCanWakeIsNotShownAllNight() {
        let ev = [sleep("n1", t(19, 10), nil)], p = morningPlan(legacy: true)
        XCTAssertFalse(shows(ev, now: t(26), plan: p), "2:00 AM: hidden, not on all night")
        XCTAssertTrue(shows(ev, now: t(28, 35), plan: p), "4:35 AM")
        XCTAssertTrue(shows(ev, now: t(29, 35), plan: p), "5:35 AM")
    }

    func testAfterAnOvernightFeedTheResettleKeepsTheMorningBarRule() {
        let ev = [sleep("n1", t(19, 10), t(26, 40)), sleep("n2", t(27, 5), nil)], p = morningPlan()
        XCTAssertFalse(shows(ev, now: t(27, 30), plan: p), "3:30 AM")
        XCTAssertTrue(shows(ev, now: t(28, 35), plan: p), "4:35 AM")
    }
}

// MARK: LUL-70: every number in the centre says what it counts; the pill shows what the number does not

extension RingCentreTests {
    func bottle(_ id: String, _ at: Date) -> EventDTO { EventDTO(id: id, type: EventKind.bottle, start: at, end: at, payload: ["takenMl": 120], updatedAt: at) }
    /// A feed the plan says is due now (`isDueNow`), shown at `now`.
    func dueFeed(_ likely: Date, now: Date, dream: Bool = false) -> FeedPrediction {
        FeedPrediction(id: dream ? "df" : "f", method: .bottle, earliest: likely.addingTimeInterval(-900), likely: likely, latest: likely.addingTimeInterval(900),
                       isDueNow: true, at: now, isDreamFeed: dream)
    }
    func centre(_ ev: [EventDTO], now: Date, feeds: [FeedPrediction], plan p: PlanDTO? = nil) -> RingCentre {
        let p = p ?? plan()
        return RingCentre(home: HomeModel.make(events: ev, plan: p, now: now, calendar: cal), plan: p, now: now, calendar: cal, feeds: feeds)
    }

    /// #8: "Feed now" over the time since the last feed began, named "Since last feed"; the pill is the awake time.
    func testLul70FeedNowCountsSinceTheLastFeedAndThePillIsTheAwakeTime() {
        let now = t(13, 13)   // awake since 12:38; nap 2 at 2:55 is more than an hour away
        let c = centre(napped() + [bottle("b", t(10, 3))], now: now, feeds: [dueFeed(t(13), now: now)])
        XCTAssertEqual(c.label, "Feed now"); XCTAssertTrue(c.isDue); XCTAssertFalse(c.isCountdown)
        XCTAssertEqual(c.seconds, (3 * 60 + 10) * 60, "since the 10:03 bottle began")
        XCTAssertTrue(c.showsElapsedWord); XCTAssertEqual(c.elapsedLabel, "Since last feed")
        XCTAssertEqual(c.chip, "☀ Awake 35m"); XCTAssertTrue(c.chipIsElapsed)
        // VoiceOver: one sentence on the number, the pill read with it (not a second time)
        XCTAssertEqual(c.spoken, "Feed now. 3 hours 10 minutes since last feed. Awake 35 minutes.")
        XCTAssertTrue(DayRingCenter.chipHiddenFromVoiceOver(c))
        XCTAssertEqual(DayRingCenter.titleLabel(c, home: HomeModel.make(events: napped(), plan: plan(), now: now, calendar: cal)), "Feed now")
    }

    /// #8 with no feed logged today (none, or only yesterday's): the awake time, named "Awake for", and the usual pill.
    func testLul70FeedNowWithNoFeedTodayFallsBackToTheAwakeTimeAndTheUsualPill() {
        let now = t(13, 13)
        for ev in [napped(), napped() + [bottle("y", t(13, 13).addingTimeInterval(-18 * 3600))]] {
            let c = centre(ev, now: now, feeds: [dueFeed(t(13), now: now)])
            XCTAssertEqual(c.label, "Feed now"); XCTAssertTrue(c.isDue)
            XCTAssertEqual(c.seconds, 35 * 60, "the awake time")
            XCTAssertTrue(c.showsElapsedWord); XCTAssertEqual(c.elapsedLabel, "Awake for")
            XCTAssertNil(c.chip, "the usual pill"); XCTAssertFalse(c.chipIsElapsed)
            XCTAssertFalse(DayRingCenter.chipHiddenFromVoiceOver(c), "the usual pill is read on its own")
            XCTAssertEqual(c.spoken, "Feed now. Awake for 35 min")
        }
    }

    /// #8 for the dream feed, asleep at night: the pill is the asleep time.
    func testLul70DreamFeedNowCountsSinceTheLastFeedAndThePillIsTheAsleepTime() {
        let now = t(22, 35)
        let ev = napped() + [sleep("s3", t(14, 55), t(16, 5)), bottle("b", t(18, 30)), sleep("n1", t(19, 23), nil)]
        let p = PlanDTO(rows: [plan().rows[1]], dayStart: t(7, 5), createdAt: t(19))   // the evening's plan: bedtime and the morning
        let h = HomeModel.make(events: ev, plan: p, now: now, calendar: cal)
        XCTAssertTrue(h.isNight)
        let c = RingCentre(home: h, plan: p, now: now, calendar: cal, feeds: [dueFeed(t(22, 30), now: now, dream: true)])
        XCTAssertEqual(c.label, "Dream feed now"); XCTAssertTrue(c.isDue)
        XCTAssertEqual(c.seconds, (4 * 60 + 5) * 60, "since the 6:30 PM bottle")
        XCTAssertEqual(c.elapsedLabel, "Since last feed"); XCTAssertTrue(c.showsElapsedWord)
        XCTAssertEqual(c.chip, "☾ Asleep 3h 12m")
        XCTAssertEqual(c.spoken, "Dream feed now. 4 hours 5 minutes since last feed. Asleep 3 hours 12 minutes.")
    }

    /// #9: "Must wake" splits like the other late states ("Must wake" / "overdue by" / "20 min"); its pill and VoiceOver are unchanged.
    func testLul70MustWakeShowsOverdueBy() {
        let c = centre(napped() + [sleep("s3", t(14, 55), nil)], now: t(16, 20))
        XCTAssertEqual(c.label, "Must wake"); XCTAssertTrue(c.isOverdue)
        let header = DayRingCenter.displayHeader(for: c.label)
        XCTAssertEqual(header.title, "Must wake"); XCTAssertEqual(header.subtitle, "overdue by")
        XCTAssertEqual(c.chip, "was due 4:00 · asleep 1h 25m"); XCTAssertFalse(c.chipIsElapsed)
        XCTAssertEqual(c.spoken, "Must wake, 20 minutes late, was due 4:00, asleep for 1 hour 25 minutes")
    }

    /// #10 (LUL-132): "Nap now" before the down-by: "Put down within" over the countdown, the awake time in the pill.
    func testLul70NapNowBeforeTheDownBySaysPutDownWithinAndThePillIsTheAwakeTime() {
        let c = centre(napped(), now: t(14, 58))
        XCTAssertEqual(c.label, "Nap now"); XCTAssertTrue(c.isCountdown); XCTAssertTrue(c.isDue)
        XCTAssertEqual(c.seconds, 12 * 60, "to the down-by 3:10")
        XCTAssertTrue(c.showsElapsedWord); XCTAssertEqual(c.elapsedLabel, "Put down within")
        XCTAssertEqual(c.chip, "☀ Awake 2h 20m"); XCTAssertEqual(c.chipShort, "☀ 2h 20m", "the shorter pill for the largest text")
        XCTAssertEqual(c.spoken, "Nap now. Put down within 12 minutes, by 3:10. Awake for 2 hours 20 minutes.")
        XCTAssertTrue(DayRingCenter.chipHiddenFromVoiceOver(c), "read with the countdown")
    }

    /// The pill's own text: "☀ Awake 2h 05m", "☾ Asleep 42m", nothing when nothing says when the day began.
    func testLul70TheElapsedChip() {
        XCTAssertEqual(RingCentre.elapsedChip(home: HomeModel.make(events: napped(), plan: plan(), now: t(14, 43), calendar: cal), now: t(14, 43)), "☀ Awake 2h 05m")
        let asleep = HomeModel.make(events: [sleep("s", t(11, 4), nil)], plan: plan(), now: t(11, 46), calendar: cal)
        XCTAssertEqual(RingCentre.elapsedChip(home: asleep, now: t(11, 46)), "☾ Asleep 42m")
        XCTAssertNil(RingCentre.elapsedChip(home: HomeModel.make(events: [], plan: nil, now: t(14), calendar: cal), now: t(14)))
    }

    /// M4-2 (LUL-70): "Feed now" builds `elapsedLabel == "Since last feed"` (`showsElapsedWord == true`) and renders `stateElapsed` visibly on `DayRingCenter`.
    func testFeedNowRendersVisibleSinceLastFeedElapsedLabel() async throws {
        let now = t(13, 13)   // awake since 12:38; nap 2 at 2:55 is > 1 h away; 13:00 feed is due now (< 15 min overdue)
        let ev = napped() + [bottle("b", t(10, 3))]
        var feedRow = PlanRow(id: "f", kind: PlanKind.feed, earliest: t(12, 45), likely: t(13, 0), latest: t(13, 15))
        feedRow.method = "bottle"
        feedRow.dueNow = true
        var duePlan = plan()
        duePlan.rows.append(feedRow)
        let home = HomeModel.make(events: ev, plan: duePlan, now: now, calendar: cal)
        let ring = DayRingModel.make(events: ev, plan: duePlan, now: now, calendar: cal, home: home, feedPaused: false, planIsStale: false)
        XCTAssertEqual(ring.predictedFeeds.first?.isDueNow, true, "due feed is present on the ring")

        let centre = RingCentre(home: home, plan: duePlan, now: now, calendar: cal, feeds: ring.predictedFeeds)
        XCTAssertEqual(centre.label, "Feed now")
        XCTAssertTrue(centre.showsElapsedWord, "LUL-70: due feed shows its elapsed qualifier")
        XCTAssertEqual(centre.elapsedLabel, "Since last feed", "LUL-70: due feed names the timer 'Since last feed'")

        let view = DayRingCenter(home: home, ring: ring, palette: .day, now: now, stale: false, metrics: RingMetrics(side: 362), calendar: cal, plan: duePlan)
        let h = try LayoutHarness(view, device: .iPhone17Pro, typeSize: .large)
        harness = h
        let settled = await h.settle(["stateTitle.text", "stateElapsed", "stateTimer"])
        XCTAssertTrue(settled, "DayRingCenter settled with stateElapsed: \(h.frames.keys.sorted())")
        let elapsedFrame = h.frame("stateElapsed")
        await h.close()
        harness = nil
        XCTAssertGreaterThan(elapsedFrame.width, 20, "stateElapsed renders visibly wide: \(elapsedFrame)")
        XCTAssertGreaterThan(elapsedFrame.height, 8, "stateElapsed renders visibly tall: \(elapsedFrame)")
    }
}
