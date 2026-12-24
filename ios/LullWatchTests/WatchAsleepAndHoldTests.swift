import XCTest
@testable import LullWatch

/// LUL-38: the asleep state matches the iPhone's RingCentre (no put-down limit ever read as a wake time; the dream feed while asleep),
/// the 2-second hold-to-confirm state machine, and the Now pane fit with the new corner clearance.
final class WatchAsleepAndHoldTests: XCTestCase {
    let now = Fixture.now
    let sid = "0a0a0a0a-0000-4000-8000-0000000000b1"
    func at(_ minutes: Double) -> Date { now.addingTimeInterval(minutes * 60) }

    private func bedtimeRow(latest: Double = -165, hardLimit: Double = -135, gradient: Gradient? = nil) -> PlanRow {
        PlanRow(id: "bed", kind: PlanKind.bedtime, earliest: at(-195), likely: at(-180), latest: at(latest), hardLimit: at(hardLimit), why: nil,
                gradient: gradient, sleepEventId: sid, confidence: nil, volumeMl: nil)
    }
    private func dreamRow(_ minutes: Double) -> PlanRow {
        PlanRow(id: "dream", kind: PlanKind.dreamFeed, earliest: at(minutes - 15), likely: at(minutes), latest: at(minutes + 30), hardLimit: nil, why: nil,
                gradient: nil, sleepEventId: nil, confidence: nil, volumeMl: nil)
    }
    private func asleep(rows: [PlanRow], startedMinutesAgo: Double = 120, dreamFeedOn: Bool = true) -> WatchNowState {
        let sleep = Fixture.sleep(open: true, start: at(-startedMinutesAgo), id: sid)
        // the night's sleep (LUL-49: a dream feed shows only in the night's sleep)
        let night = NightDTO(sleepEventId: sid, startedAt: at(-startedMinutesAgo), endedAt: nil)
        return WatchNowState.compute(events: [sleep], plan: PlanDTO(rows: rows, night: night), now: now, dreamFeedOn: dreamFeedOn)
    }
    private func wakeRow(should: Double? = nil, must: Double? = nil) -> PlanRow {
        bedtimeRow(gradient: Gradient(shouldWakeBy: should.map(at), mustWakeBy: must.map(at)))
    }

    // MARK: bedtime regression

    func testBedtimeWithOnlyPutDownLimitsIsAsleepForWithNoWakeTarget() {
        let sleep = Fixture.sleep(open: true, start: at(-120), id: sid)
        let s = WatchNowState.compute(events: [sleep], plan: PlanDTO(rows: [bedtimeRow()]), now: now)
        XCTAssertEqual(s.phaseLabel, "Asleep for"); XCTAssertEqual(s.tint, .lavender); XCTAssertEqual(s.symbol, "moon.zzz.fill")
        XCTAssertFalse(s.isOverdue); XCTAssertNil(s.subline); XCTAssertEqual(s.track, .solid); XCTAssertEqual(s.clock, .countUp(from: sleep.startAt))
        let c = s.complication(now: now)
        XCTAssertEqual(c.tint, .asleep); XCTAssertNil(c.trackEnd); XCTAssertEqual(c.phaseLabel, "Asleep"); XCTAssertEqual(c.phaseIcon, "moon.zzz.fill")
    }

    // MARK: wake transitions

    func testWakeMoreThanAnHourAwayIsAsleepForWithTheWakeSubline() {
        let s = asleep(rows: [wakeRow(should: 180)])
        XCTAssertEqual(s.phaseLabel, "Asleep for"); XCTAssertEqual(s.tint, .lavender); XCTAssertEqual(s.clock, .countUp(from: at(-120)))
        XCTAssertEqual(s.subline, "wake by " + WatchFmt.short(at(180)))
        XCTAssertEqual(s.track, .progress(at(-120)...at(180)))
    }

    func testWakeWithinTheHourCountsDown() {
        let s = asleep(rows: [wakeRow(should: 45)])
        XCTAssertEqual(s.phaseLabel, "Wake in"); XCTAssertEqual(s.clock, .countDown(to: at(45))); XCTAssertEqual(s.tint, .lavender)
        XCTAssertEqual(asleep(rows: [wakeRow(should: 60)]).phaseLabel, "Wake in", "exactly an hour is within it")
        XCTAssertEqual(asleep(rows: [wakeRow(should: 61)]).phaseLabel, "Asleep for")
    }

    func testShouldWakeReachedIsTimeToWake() {
        let s = asleep(rows: [wakeRow(should: -5, must: 25)])
        XCTAssertEqual(s.phaseLabel, "Time to wake"); XCTAssertEqual(s.tint, .sand); XCTAssertFalse(s.isOverdue)
        // LUL-54: counts down to the must-wake, as the Live Activity does (it counted up from the put-down)
        XCTAssertEqual(s.clock, .countDown(to: at(25))); XCTAssertEqual(s.subline, "wake by " + WatchFmt.short(at(25)))
        // LUL-54 (P&D option B): the bar runs from the ideal wake to the must-wake, as on the Lock Screen (it ran from the put-down)
        XCTAssertEqual(s.track, .progress(at(-5)...at(25)))
    }

    /// LUL-54 (P&D option B): in "Time to wake" the bar spans the should-wake (ideal) → the must-wake, the Lock Screen card's window for this phase.
    func testTimeToWakeBarRunsFromTheIdealWakeToTheMustWake() {
        let s = asleep(rows: [wakeRow(should: -5, must: 25)])
        XCTAssertEqual(s.track, .progress(at(-5)...at(25)))
        XCTAssertEqual(s.track.lowerBound, at(-5), "the countdown text's range starts with the bar's")
        let c = s.complication(now: now)
        XCTAssertEqual(c.trackStart, at(-5)); XCTAssertEqual(c.trackEnd, at(25))
        // it fills as the Lock Screen bar does (ProgressView(timerInterval:, countsDown: false)): a sixth in at should + 5, full at the must-wake
        guard case .progress(let range) = s.track else { return XCTFail("a bar") }
        XCTAssertEqual(LullZoneBar.filled(range, at: now), 5.0 / 30.0, accuracy: 0.0001)
        XCTAssertEqual(LullZoneBar.filled(range, at: at(-5)), 0)
        XCTAssertEqual(LullZoneBar.filled(range, at: at(25)), 1)
        XCTAssertEqual(LullZoneBar.filled(range, at: at(40)), 1, "never past the end")
        // at the must-wake the handover to Wake now is unchanged: a solid overdue bar
        let late = asleep(rows: [wakeRow(should: -30, must: 0)])
        XCTAssertEqual(late.phaseLabel, "Wake now"); XCTAssertEqual(late.track, .solid)
    }

    /// LUL-54: an ideal wake at or after the must-wake (bad data) draws an empty bar, with no division by zero and no reversed range.
    func testTimeToWakeBarIsEmptyForBadData() {
        let same = WatchNowState.timeToWakeTrack(idealWake: at(10), mustWake: at(10))
        let reversed = WatchNowState.timeToWakeTrack(idealWake: at(10), mustWake: at(5))
        for (name, track) in [("same", same), ("reversed", reversed)] {
            guard case .progress(let range) = track else { XCTFail("\(name): an empty bar, not a solid one"); continue }
            XCTAssertEqual(range.lowerBound, range.upperBound, name)
            XCTAssertEqual(LullZoneBar.filled(range, at: now), 0, name)
            XCTAssertEqual(LullZoneBar.filled(range, at: at(30)), 0, "\(name): empty, never full")
        }
        XCTAssertEqual(WatchNowState.timeToWakeTrack(idealWake: at(-5), mustWake: at(25)), .progress(at(-5)...at(25)))
        XCTAssertEqual(WatchNowState.timeToWakeTrack(idealWake: at(-5), mustWake: nil), .solid, "no must-wake: solid, as before")
    }

    /// LUL-54: before the ideal wake nothing changes: the "Wake in" bar still runs from the put-down to the ideal wake.
    func testBeforeTheIdealWakeTheBarStillRunsFromThePutDown() {
        let s = asleep(rows: [wakeRow(should: 45, must: 75)])
        XCTAssertEqual(s.phaseLabel, "Wake in")
        XCTAssertEqual(s.track, .progress(at(-120)...at(45)))
        let far = asleep(rows: [wakeRow(should: 180, must: 210)])
        XCTAssertEqual(far.phaseLabel, "Asleep for")
        XCTAssertEqual(far.track, .progress(at(-120)...at(180)))
    }

    /// LUL-54: "Time to wake" counts down to the must-wake on the Watch too (Live Activity parity); with no must-wake it counts up from the put-down.
    func testTimeToWakeCountsDownToMustWakeBy() {
        let s = asleep(rows: [wakeRow(should: -5, must: 25)])
        XCTAssertEqual(s.phaseLabel, "Time to wake"); XCTAssertEqual(s.tint, .sand)
        XCTAssertEqual(s.clock, .countDown(to: at(25)))
        XCTAssertEqual(s.complication(now: now).targetDate, at(25), "the complication's timer runs to the must-wake")
        XCTAssertEqual(WatchBabySummary.text(s, now: now), "Time to wake 25m")
        let noMust = asleep(rows: [wakeRow(should: -5)])
        XCTAssertEqual(noMust.phaseLabel, "Time to wake")
        XCTAssertEqual(noMust.clock, .countUp(from: at(-120)), "no must-wake: how long it has slept")
        XCTAssertEqual(noMust.track, .solid)
    }

    func testMustWakeReachedIsWakeNowCountingUpFromIt() {
        let s = asleep(rows: [wakeRow(should: -20, must: -10)])
        XCTAssertEqual(s.phaseLabel, "Wake now"); XCTAssertEqual(s.tint, .overdue); XCTAssertTrue(s.isOverdue)
        XCTAssertEqual(s.clock, .countUp(from: at(-10))); XCTAssertEqual(s.track, .solid); XCTAssertEqual(s.symbol, "sun.horizon.fill")
        XCTAssertEqual(s.complication(now: now).tint, .overdue)
    }

    func testAStaleWakeAtOrBeforeTheSleepStartIsIgnored() {
        let s = asleep(rows: [wakeRow(should: -130, must: -120)])
        XCTAssertEqual(s.phaseLabel, "Asleep for"); XCTAssertNil(s.subline)
    }

    func testNightSleepFallsBackToTheBedtimeRowsMorning() {
        var own = bedtimeRow(); own.sleepEventId = "other"
        let morning = bedtimeRow(gradient: Gradient(shouldWakeBy: at(600)))
        let sleep = Fixture.sleep(open: true, start: at(-30), id: "night-waking")
        let s = WatchNowState.compute(events: [sleep], plan: PlanDTO(rows: [morning]), now: now)
        XCTAssertEqual(s.subline, "wake by " + WatchFmt.short(at(600)), "no row of its own: the bedtime row's morning")
        XCTAssertEqual(s.phaseLabel, "Asleep for")
    }

    func testAnOfflineDaytimeNapNeverBorrowsTonightsBedtimeWake() {
        // no row of its own (row == nil); tonight's bedtime row starts hours ahead, the night is not open
        let tonight = PlanRow(id: "bed", kind: PlanKind.bedtime, earliest: at(300), likely: at(330), latest: at(360), hardLimit: nil, why: nil,
                              gradient: Gradient(shouldWakeBy: at(900)), sleepEventId: nil, confidence: nil, volumeMl: nil)
        let nap = Fixture.sleep(open: true, start: at(-40), id: "offline-nap")
        let s = WatchNowState.compute(events: [nap], plan: PlanDTO(rows: [tonight]), now: now)
        XCTAssertEqual(s.phaseLabel, "Asleep for"); XCTAssertNil(s.subline); XCTAssertEqual(s.track, .solid)
    }

    func testTheMorningOverrunEndsTheWake() {
        let row = wakeRow(should: -200, must: -121)   // 2h01m past the must-wake
        let s = asleep(rows: [row], startedMinutesAgo: 600)
        XCTAssertEqual(s.phaseLabel, "Asleep for"); XCTAssertNil(s.subline); XCTAssertFalse(s.isOverdue)
        XCTAssertEqual(asleep(rows: [wakeRow(should: -200, must: -119)], startedMinutesAgo: 600).phaseLabel, "Wake now", "still inside the overrun")
        XCTAssertEqual(asleep(rows: [wakeRow(should: -121)], startedMinutesAgo: 600).phaseLabel, "Asleep for", "no must: the should-wake expires too")
    }

    // MARK: switcher summary while asleep

    func testTheSwitcherSummaryForEveryAsleepState() {
        func text(_ rows: [PlanRow], _ ago: Double = 135) -> String { WatchBabySummary.text(asleep(rows: rows, startedMinutesAgo: ago), now: now) }
        XCTAssertEqual(text([wakeRow(should: 240)]), "Asleep 2h 15m")
        XCTAssertEqual(text([wakeRow(should: 25)]), "Wake in 25m")
        XCTAssertEqual(text([dreamRow(18)]), "Dream feed in 18m")
        // LUL-54: "Time to wake" now counts down to the must-wake
        XCTAssertEqual(text([wakeRow(should: -5, must: 25)]), "Time to wake 25m", "Time to wake: the time left to the must-wake")
        XCTAssertEqual(text([wakeRow(should: -5)]), "Asleep 2h 15m", "Time to wake with no must-wake: how long it has slept")
        XCTAssertEqual(text([wakeRow(should: -20, must: -10)]), "Wake now 10m", "minutes since the must-wake, not the sleep length")
        XCTAssertEqual(text([dreamRow(-20)]), "Dream feed overdue 20m")
        XCTAssertEqual(text([dreamRow(-5)]), "Asleep 2h 15m", "Dream feed now")
    }

    // MARK: dream feed while asleep

    func testDreamFeedWithinTheHourCountsDownWhileAsleep() {
        let s = asleep(rows: [wakeRow(should: 300), dreamRow(40)])
        XCTAssertEqual(s.mode, .asleep); XCTAssertEqual(s.phaseLabel, "Dream feed in"); XCTAssertEqual(s.clock, .countDown(to: at(40)))
        XCTAssertEqual(s.subline, "dream feed " + WatchFmt.short(at(40))); XCTAssertEqual(s.symbol, "drop.fill"); XCTAssertEqual(s.openSleepId, sid)
        let c = s.complication(now: now)
        XCTAssertEqual(c.tint, .feeding); XCTAssertEqual(c.phaseIcon, "drop.fill"); XCTAssertEqual(c.phaseLabel, "Feed")
        XCTAssertEqual(WatchQuickLog.primary(for: s), .wokeUp, "the primary stays Woke up")
    }

    func testDreamFeedMoreThanAnHourAwayKeepsAsleepForWithItsSubline() {
        let s = asleep(rows: [dreamRow(120)])
        XCTAssertEqual(s.phaseLabel, "Asleep for"); XCTAssertEqual(s.tint, .lavender); XCTAssertEqual(s.clock, .countUp(from: at(-120)))
        XCTAssertEqual(s.subline, "dream feed " + WatchFmt.short(at(120))); XCTAssertEqual(s.track, .progress(at(-120)...at(120)))
        XCTAssertEqual(s.complication(now: now).tint, .asleep)
    }

    func testDreamFeedSooneThanTheWakeWinsAndATieGoesToTheWake() {
        XCTAssertEqual(asleep(rows: [wakeRow(should: 50), dreamRow(20)]).phaseLabel, "Dream feed in")
        XCTAssertEqual(asleep(rows: [wakeRow(should: 20), dreamRow(50)]).phaseLabel, "Wake in")
        XCTAssertEqual(asleep(rows: [wakeRow(should: 30), dreamRow(30)]).phaseLabel, "Wake in", "a tie goes to the wake")
    }

    func testDreamFeedDueAndOverdue() {
        let due = asleep(rows: [dreamRow(-5)])
        XCTAssertEqual(due.mode, .asleep); XCTAssertEqual(due.phaseLabel, "Dream feed now"); XCTAssertEqual(due.tint, .sand); XCTAssertFalse(due.isOverdue)
        XCTAssertEqual(due.complication(now: now).phaseLabel, "Feed")
        let late = asleep(rows: [dreamRow(-20)])
        XCTAssertEqual(late.phaseLabel, "Dream feed overdue"); XCTAssertEqual(late.tint, .overdue); XCTAssertTrue(late.isOverdue)
        XCTAssertEqual(late.clock, .countUp(from: at(-20))); XCTAssertEqual(late.complication(now: now).tint, .overdue)
        XCTAssertEqual(late.complication(now: now).phaseLabel, "Overdue")
    }

    func testDreamFeedOffOrLoggedIsIgnored() {
        let off = asleep(rows: [dreamRow(30)], dreamFeedOn: false)
        XCTAssertEqual(off.phaseLabel, "Asleep for"); XCTAssertNil(off.subline)
        let past = asleep(rows: [dreamRow(-200)])
        XCTAssertEqual(past.phaseLabel, "Asleep for"); XCTAssertNil(past.subline, "past its window")
    }

    func testMustWakeBeatsADueDreamFeed() {
        XCTAssertEqual(asleep(rows: [wakeRow(should: -20, must: -10), dreamRow(-5)]).phaseLabel, "Wake now")
        XCTAssertEqual(asleep(rows: [wakeRow(should: -2, must: 20), dreamRow(-5)]).phaseLabel, "Time to wake")
    }

    // MARK: hold to confirm (callback-order independent)

    func testPressStartsAndProgressAdvances() {
        var h = HoldToConfirmState()
        XCTAssertEqual(h.progress(at: now), 0)
        XCTAssertEqual(h.press(at: now, dimmed: false), .started); XCTAssertTrue(h.isHolding)
        XCTAssertEqual(h.progress(at: now.addingTimeInterval(1)), 0.5, accuracy: 0.0001)
        XCTAssertEqual(h.progress(at: now.addingTimeInterval(5)), 1)
        XCTAssertEqual(h.press(at: now.addingTimeInterval(0.1), dimmed: false), .none, "already holding")
        XCTAssertEqual(HoldToConfirmState.holdDuration, 2.0)
    }

    func testOrder1PressingEndedJustBeforePerformFiresOnceAndClearsTheHint() {
        var h = HoldToConfirmState()
        _ = h.press(at: now, dimmed: false)
        h.pressingEnded(at: now.addingTimeInterval(1.99))
        XCTAssertFalse(h.showsHint(at: now.addingTimeInterval(1.99)), "no flicker of the cue")
        XCTAssertEqual(h.gesturePerformed(), .completed)
        XCTAssertEqual(h.gesturePerformed(), .none, "exactly once"); XCTAssertNil(h.hintUntil); XCTAssertFalse(h.isHolding)
    }

    func testOrder2PerformThenPressingEndedFiresOnce() {
        var h = HoldToConfirmState()
        _ = h.press(at: now, dimmed: false)
        XCTAssertEqual(h.gesturePerformed(), .completed)
        h.pressingEnded(at: now.addingTimeInterval(2.01))
        XCTAssertEqual(h.gesturePerformed(), .none); XCTAssertNil(h.hintUntil); XCTAssertEqual(h.progress(at: now.addingTimeInterval(2.01)), 0)
    }

    func testOrder3CancelThenStrayPerformDoesNotFire() {
        var h = HoldToConfirmState()
        _ = h.press(at: now, dimmed: false)
        h.cancel()
        XCTAssertEqual(h.gesturePerformed(), .none); XCTAssertFalse(h.isHolding); XCTAssertFalse(h.isArmed)
    }

    func testOrder4EarlyEndDoesNotFireAndShowsTheHintForTwelveTenths() {
        var h = HoldToConfirmState()
        _ = h.press(at: now, dimmed: false)
        let lift = now.addingTimeInterval(0.4)
        h.pressingEnded(at: lift)
        XCTAssertFalse(h.isHolding); XCTAssertEqual(h.progress(at: lift), 0); XCTAssertEqual(HoldToConfirmState.hintText, "Hold 2s")
        XCTAssertTrue(h.showsHint(at: lift.addingTimeInterval(1.19))); XCTAssertFalse(h.showsHint(at: lift.addingTimeInterval(1.2)))
        XCTAssertEqual(h.gesturePerformed(), .none, "a perform that was never earned")
        h.expireHint(at: lift.addingTimeInterval(1.3)); XCTAssertNil(h.hintUntil)
    }

    func testNextPressClearsTheHintAndRearms() {
        var h = HoldToConfirmState()
        _ = h.press(at: now, dimmed: false); h.pressingEnded(at: now.addingTimeInterval(0.2))
        XCTAssertTrue(h.showsHint(at: now.addingTimeInterval(0.5)))
        XCTAssertEqual(h.press(at: now.addingTimeInterval(0.5), dimmed: false), .started)
        XCTAssertFalse(h.showsHint(at: now.addingTimeInterval(0.5)))
        XCTAssertEqual(h.gesturePerformed(), .completed, "the second press confirms once")
    }

    func testDimmedIgnoresPressAndNeverConfirms() {
        var h = HoldToConfirmState()
        XCTAssertEqual(h.press(at: now, dimmed: true), .none); XCTAssertFalse(h.isHolding)
        XCTAssertEqual(h.gesturePerformed(), .none)
    }

    // MARK: layout

    func testNowPaneStillFitsWithoutScrollingOn42And46And49mm() {
        for (h, compact) in [(CGFloat(223), true), (248, false), (251, false)] {
            XCTAssertLessThanOrEqual(NowLayout.totalHeight(screenHeight: h, compact: compact), h, "screen height \(h)")
        }
        XCTAssertEqual(WatchHero.headerRowHeight(compact: true), 38); XCTAssertEqual(WatchHero.headerRowHeight(compact: false), 42)
        XCTAssertEqual(NowLayout.headerLeading(compact: true), 8); XCTAssertEqual(NowLayout.headerLeading(compact: false), 8)
        XCTAssertEqual(NowLayout.headerTop(compact: true), 25); XCTAssertEqual(NowLayout.headerTop(compact: false), 28)
        XCTAssertEqual(WatchHero.titleSize(compact: true), 17); XCTAssertEqual(WatchHero.detailSize(compact: true), 13)
        XCTAssertEqual(WatchHero.titleSize(compact: false), 19); XCTAssertEqual(WatchHero.detailSize(compact: false), 14)
    }

    func testCalmStackHeroUsesTwoCleanSizesAcrossCompactAndStandard() {
        XCTAssertGreaterThan(WatchHero.titleSize(compact: true), WatchHero.detailSize(compact: true))
        XCTAssertGreaterThan(WatchHero.titleSize(compact: false), WatchHero.titleSize(compact: true))
        XCTAssertGreaterThan(WatchHero.heroHeight(compact: false), WatchHero.heroHeight(compact: true))
    }
}
