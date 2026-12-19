import XCTest
import SwiftData
import SwiftUI
@testable import Lull

/// LUL-8: the calm App Store rating prompt. A pure gate (windows, eligibility, the 2-prompt cap, every hard suppression), the
/// persisted state, and the coordinator that waits 11 s after a qualifying log and asks StoreKit only if the gate still says yes.
@MainActor final class RatingPromptGateTests: XCTestCase {
    var cal: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "America/New_York")!
        return c
    }()

    /// 2026-12-<day> hh:mm local time.
    func at(_ h: Int, _ m: Int, _ s: Int = 0, day: Int = 17) -> Date {
        cal.date(from: DateComponents(year: 2026, month: 12, day: day, hour: h, minute: m, second: s))!
    }

    func days(_ n: Int) -> Set<String> { Set((1...max(1, n)).prefix(n).map { String(format: "2026-12-%02d", $0) }) }

    func state(days n: Int = 5) -> RatingPromptState {
        var s = RatingPromptState()
        s.activeCalendarDays = days(n)
        return s
    }

    func input(now: Date, trigger: RatingTrigger = .bedtimePutDown, state: RatingPromptState? = nil, version: String? = "1.1",
               events: Int = 15, nights: Int = 2, flags: RatingSuppressionFlags = RatingSuppressionFlags()) -> RatingPromptInput {
        RatingPromptInput(now: now, calendar: cal, trigger: trigger, currentAppVersion: version, state: state ?? self.state(),
                          totalLoggedEvents: events, completedNights: nights, suppressionFlags: flags)
    }

    func decide(_ i: RatingPromptInput) -> RatingPromptDecision { RatingPromptGate.evaluate(i) }

    // MARK: 1. Trigger time windows

    func testBedtimePutDownWindowIsSevenToTenThirtyPM() {
        XCTAssertEqual(decide(input(now: at(18, 59))), .suppressed(.outsideCalmWindow))
        XCTAssertEqual(decide(input(now: at(19, 0))), .eligible)
        XCTAssertEqual(decide(input(now: at(21, 15))), .eligible)
        XCTAssertEqual(decide(input(now: at(22, 30))), .eligible)
        XCTAssertEqual(decide(input(now: at(22, 30, 59))), .eligible, "the whole 22:30 minute")
        XCTAssertEqual(decide(input(now: at(22, 31))), .suppressed(.outsideCalmWindow))
    }

    func testCalmMorningWakeWindowIsSevenToTenThirtyAMAndNeverEarly() {
        let t = RatingTrigger.calmMorningWake
        XCTAssertEqual(decide(input(now: at(5, 15), trigger: t)), .suppressed(.outsideCalmWindow), "never before 5:30")
        XCTAssertEqual(decide(input(now: at(6, 59), trigger: t)), .suppressed(.outsideCalmWindow), "early wake 5:30–6:59")
        XCTAssertEqual(decide(input(now: at(7, 0), trigger: t)), .eligible)
        XCTAssertEqual(decide(input(now: at(8, 30), trigger: t)), .eligible)
        XCTAssertEqual(decide(input(now: at(10, 30), trigger: t)), .eligible)
        XCTAssertEqual(decide(input(now: at(10, 31), trigger: t)), .suppressed(.outsideCalmWindow))
    }

    func testOvernightIsAlwaysSuppressedWhateverTheTrigger() {
        for (h, m) in [(22, 31), (23, 59), (0, 0), (3, 0), (5, 29), (5, 30), (6, 59)] {
            for t in [RatingTrigger.bedtimePutDown, .calmMorningWake] {
                XCTAssertEqual(decide(input(now: at(h, m), trigger: t)), .suppressed(.outsideCalmWindow), "\(h):\(m) \(t)")
            }
        }
    }

    func testTheWindowFollowsTheGivenCalendarsTimeZone() {
        var tokyo = Calendar(identifier: .gregorian); tokyo.timeZone = TimeZone(identifier: "Asia/Tokyo")!
        // 21:15 in New York is 11:15 the next morning in Tokyo
        var i = input(now: at(21, 15)); i.calendar = tokyo
        XCTAssertEqual(decide(i), .suppressed(.outsideCalmWindow))
    }

    // MARK: 2. Eligibility thresholds (prompt #1)

    func testPromptOneNeedsFiveActiveDays() {
        XCTAssertEqual(decide(input(now: at(20, 0), state: state(days: 4))), .suppressed(.notEnoughActiveDays))
        XCTAssertEqual(decide(input(now: at(20, 0), state: state(days: 5))), .eligible)
    }

    func testActiveDaysAreTheUnionOfRecordedDaysAndEventDays() {
        var i = input(now: at(20, 0), state: state(days: 3))   // 12-01, 12-02, 12-03
        i.eventDays = ["2026-12-03", "2026-12-10"]                // one shared: 4 distinct days
        XCTAssertEqual(decide(i), .suppressed(.notEnoughActiveDays))
        i.eventDays = ["2026-12-03", "2026-12-10", "2026-12-11"]  // 5 distinct days
        XCTAssertEqual(decide(i), .eligible)
    }

    func testPromptOneNeedsFifteenLoggedEvents() {
        XCTAssertEqual(decide(input(now: at(20, 0), events: 14)), .suppressed(.notEnoughEvents))
        XCTAssertEqual(decide(input(now: at(20, 0), events: 15)), .eligible)
    }

    func testPromptOneNeedsTwoCompletedNights() {
        XCTAssertEqual(decide(input(now: at(20, 0), nights: 1)), .suppressed(.notEnoughNights))
        XCTAssertEqual(decide(input(now: at(20, 0), nights: 2)), .eligible)
    }

    func sleep(_ start: Date, _ end: Date?, deleted: Bool = false) -> EventDTO {
        var e = EventDTO(type: EventKind.sleep, start: start, end: end, payload: [:], source: "tap", updatedAt: start)
        if deleted { e.deletedAt = start }
        return e
    }

    func testCompletedNightsCountsFinishedOvernightSleepsOfFourHoursOrMore() {
        let events = [
            sleep(at(19, 30, day: 14), at(6, 30, day: 15)),               // a night: counts
            sleep(at(20, 0, day: 15), at(5, 0, day: 16)),                 // a night: counts
            sleep(at(0, 30, day: 16), at(4, 30, day: 16)),                // exactly 4 h, overnight: counts
            sleep(at(13, 0, day: 16), at(15, 0, day: 16)),                // a nap
            sleep(at(10, 0, day: 16), at(14, 30, day: 16)),               // a long daytime nap (4.5 h, not overnight)
            sleep(at(1, 0, day: 17), at(3, 0, day: 17)),                  // overnight but short (2 h)
            sleep(at(19, 0, day: 16), at(6, 0, day: 17), deleted: true),  // deleted
            sleep(at(19, 0, day: 17), nil),                               // still going
            EventDTO(type: EventKind.bottle, start: at(1, 0, day: 16), end: at(5, 30, day: 16), payload: [:], source: "tap", updatedAt: at(1, 0)),
        ]
        XCTAssertEqual(RatingPromptGate.completedNights(events: events, calendar: cal), 3)
    }

    func testLoggedEventsAndEventDaysSkipDeletedEventsAndDecisions() {
        var gone = EventDTO(type: EventKind.diaper, start: at(9, 0, day: 3), payload: [:], source: "tap", updatedAt: at(9, 0))
        gone.deletedAt = at(9, 1)
        let events = [
            EventDTO(type: EventKind.diaper, start: at(9, 0, day: 1), payload: [:], source: "tap", updatedAt: at(9, 0)),
            EventDTO(type: EventKind.bottle, start: at(23, 30, day: 1), payload: [:], source: "chat", updatedAt: at(9, 0)),
            EventDTO(type: EventKind.decision, start: at(9, 0, day: 2), payload: [:], source: "model", updatedAt: at(9, 0)),
            gone,
        ]
        XCTAssertEqual(RatingPromptGate.totalLoggedEvents(events: events), 2)
        XCTAssertEqual(RatingPromptGate.eventDays(events: events, calendar: cal), ["2026-12-01"])
    }

    // MARK: 3. Two prompts at most, spaced and on a newer version

    func testRecordingPromptOneSetsCountDateAndVersion() {
        var s = state()
        XCTAssertEqual(decide(input(now: at(20, 0), state: s)), .eligible)
        s.recordPrompt(at: at(20, 0), version: "1.1")
        XCTAssertEqual(s.promptCount, 1)
        XCTAssertEqual(s.lastPromptAt, at(20, 0))
        XCTAssertEqual(s.lastPromptVersion, "1.1")
    }

    func promptedOnce() -> RatingPromptState {
        var s = state()
        s.recordPrompt(at: at(20, 0), version: "1.1")
        return s
    }

    func testPromptTwoWaitsFiftyDaysAndANewerVersion() {
        let s = promptedOnce()
        let first = at(20, 0)
        func later(_ d: Int) -> Date { cal.date(byAdding: .day, value: d, to: first)! }
        XCTAssertEqual(decide(input(now: later(49), state: s, version: "1.2")), .suppressed(.secondPromptCooldown))
        XCTAssertEqual(decide(input(now: later(60), state: s, version: "1.1")), .suppressed(.sameAppVersion))
        XCTAssertEqual(decide(input(now: later(50), state: s, version: "1.2")), .eligible)
        XCTAssertEqual(decide(input(now: later(50), state: s, version: "1.0")), .suppressed(.sameAppVersion), "never an older build")
        XCTAssertEqual(decide(input(now: later(50), state: s, version: "1.10")), .eligible, "numeric: 1.10 is newer than 1.1")
        XCTAssertEqual(decide(input(now: later(50), state: s, version: nil)), .suppressed(.sameAppVersion))
    }

    func testPromptTwoDoesNotNeedTheFirstThresholdsAgain() {
        let s = promptedOnce()
        let now = cal.date(byAdding: .day, value: 50, to: at(20, 0))!
        XCTAssertEqual(decide(input(now: now, state: s, version: "1.2", events: 0, nights: 0)), .eligible)
    }

    func testPromptThreeIsAlwaysSuppressed() {
        var s = promptedOnce()
        s.recordPrompt(at: cal.date(byAdding: .day, value: 50, to: at(20, 0))!, version: "1.2")
        XCTAssertEqual(s.promptCount, 2)
        let yearLater = cal.date(byAdding: .year, value: 1, to: at(20, 0))!
        XCTAssertEqual(decide(input(now: yearLater, state: s, version: "2.0")), .suppressed(.lifetimeCapReached))
        XCTAssertEqual(decide(input(now: at(3, 0), state: s, version: "2.0")), .suppressed(.lifetimeCapReached), "the cap wins over the window")
    }

    // MARK: 4. Hard suppressions (each one alone; none increments promptCount)

    /// The coordinator, fed `flags` and `state`, fired at a calm 20:00: nothing is asked and the count stays.
    func assertSuppressed(_ reason: RatingSuppressionReason, now: Date? = nil, state s: RatingPromptState? = nil,
                          flags: RatingSuppressionFlags = RatingSuppressionFlags(), file: StaticString = #filePath, line: UInt = #line) async {
        let now = now ?? at(20, 0)
        XCTAssertEqual(decide(input(now: now, state: s, flags: flags)), .suppressed(reason), file: file, line: line)
        let h = Harness(test: self, now: now)
        if let s { h.store.state = s }
        h.flags = flags
        h.coordinator.logged(.bedtimePutDown)
        await h.fireDelay()
        XCTAssertEqual(h.reviews, 0, "\(reason): no review", file: file, line: line)
        XCTAssertEqual(h.store.state.promptCount, s?.promptCount ?? 0, "\(reason): the count stays", file: file, line: line)
        await h.telemetry.drain()
        XCTAssertEqual(h.sent, [], file: file, line: line)
    }

    func testUndoCapsuleVisibleSuppresses() async {
        var f = RatingSuppressionFlags(); f.undoCapsuleVisible = true
        await assertSuppressed(.undoCapsuleVisible, flags: f)
    }

    func testAnUndoInTheLastTenMinutesSuppresses() async {
        var s = state(); s.lastUndoAt = at(19, 50, 1)
        await assertSuppressed(.recentUndo, state: s)
        s.lastUndoAt = at(19, 49, 59)
        XCTAssertEqual(decide(input(now: at(20, 0), state: s)), .eligible, "10 min + 1 s later")
    }

    func testAnErrorOrCrashInTheLast48HoursSuppresses() async {
        var s = state(); s.lastErrorAt = at(20, 0, 1, day: 15)
        await assertSuppressed(.recentError, state: s)
        s.lastErrorAt = at(19, 59, 59, day: 15)
        XCTAssertEqual(decide(input(now: at(20, 0), state: s)), .eligible, "48 h + 1 s later")
    }

    func testOfflineStaleAndReplanNoteSuppress() async {
        var f = RatingSuppressionFlags(); f.offline = true
        await assertSuppressed(.offline, flags: f)
        f = RatingSuppressionFlags(); f.planStale = true
        await assertSuppressed(.planStale, flags: f)
        f = RatingSuppressionFlags(); f.replanNote = true
        await assertSuppressed(.replanNote, flags: f)
    }

    func testOverdueSleepSuppresses() async {
        var f = RatingSuppressionFlags(); f.overdue = true
        await assertSuppressed(.overdue, flags: f)
    }

    func testAStirInTheLastTwoHoursSuppresses() async {
        var f = RatingSuppressionFlags(); f.lastStirAt = at(18, 0, 1)
        await assertSuppressed(.recentStir, flags: f)
        f.lastStirAt = at(17, 59, 59)
        XCTAssertEqual(decide(input(now: at(20, 0), flags: f)), .eligible, "2 h + 1 s later")
    }

    func testASickStatusInTheLastDaySuppresses() async {
        var f = RatingSuppressionFlags(); f.lastSickAt = at(21, 0, day: 16)
        await assertSuppressed(.sick, flags: f)
        f.lastSickAt = at(19, 59, day: 16)
        XCTAssertEqual(decide(input(now: at(20, 0), flags: f)), .eligible)
    }

    func testARunningFeedTimerSuppresses() async {
        var f = RatingSuppressionFlags(); f.feedRunning = true
        await assertSuppressed(.feedRunning, flags: f)
    }

    func testASheetAnotherTabOrAnInactiveSceneSuppresses() async {
        var f = RatingSuppressionFlags(); f.modalPresented = true
        await assertSuppressed(.modalPresented, flags: f)
        f = RatingSuppressionFlags(); f.onHome = false
        await assertSuppressed(.notOnHome, flags: f)
        f = RatingSuppressionFlags(); f.sceneActive = false
        await assertSuppressed(.sceneInactive, flags: f)
    }

    func testBillingTensionSuppresses() async {
        var f = RatingSuppressionFlags(); f.billingGrace = true
        await assertSuppressed(.billingGrace, flags: f)
        f = RatingSuppressionFlags(); f.transitionGrace = true
        await assertSuppressed(.transitionGrace, flags: f)
        f = RatingSuppressionFlags(); f.byokKeyNeeded = true
        await assertSuppressed(.byokKeyNeeded, flags: f)
        f = RatingSuppressionFlags(); f.trialEndsAt = at(20, 0, day: 18)
        await assertSuppressed(.trialEndingSoon, flags: f)
        f.trialEndsAt = at(20, 0, 1, day: 18)
        XCTAssertEqual(decide(input(now: at(20, 0), flags: f)), .eligible, "a trial with more than 24 h left")
    }

    func testLiveFlagsFromTheBillingStatus() {
        let now = at(20, 0)
        XCTAssertEqual(RatingSuppressionFlags.billing(nil, now: now), RatingSuppressionFlags())
        var grace = BillingStatusDTO.sample(tier: .standard, status: .gracePeriod)
        XCTAssertTrue(RatingSuppressionFlags.billing(grace, now: now).billingGrace)
        grace = .sample(tier: .standard, showBillingGraceBanner: true)
        XCTAssertTrue(RatingSuppressionFlags.billing(grace, now: now).billingGrace)
        let transition = BillingStatusDTO.sample(tier: .standard, status: .transitionGrace, showTransitionGraceBanner: true)
        XCTAssertTrue(RatingSuppressionFlags.billing(transition, now: now).transitionGrace)
        var byok = BillingStatusDTO.sample(tier: .byok); byok.byokKeyNeeded = true
        XCTAssertTrue(RatingSuppressionFlags.billing(byok, now: now).byokKeyNeeded)
        var trial = BillingStatusDTO.sample(tier: .standard, status: .trial); trial.currentPeriodEnd = at(9, 0, day: 18)
        XCTAssertEqual(RatingSuppressionFlags.billing(trial, now: now).trialEndsAt, at(9, 0, day: 18))
        let active = BillingStatusDTO.sample(tier: .standard)
        XCTAssertNil(RatingSuppressionFlags.billing(active, now: now).trialEndsAt, "only a trial's end counts")
    }

    // MARK: Live inputs from the store

    func testLiveFlagsFromTheStoreSeeStirsSicknessAndARunningFeed() throws {
        let now = at(20, 0)
        let h = try StoreHarness(test: self, now: now)
        XCTAssertNil(RatingPromptGate.liveFlags(store: h.store, billing: nil, now: now).lastStirAt)
        h.store.log(EventKind.stir, start: at(19, 0))
        h.store.log(EventKind.status, start: at(8, 0), payload: ["kind": .string("sick")])
        h.store.log(EventKind.status, start: at(9, 0), payload: ["kind": .string("teething")])
        var f = RatingPromptGate.liveFlags(store: h.store, billing: nil, now: now)
        XCTAssertEqual(f.lastStirAt, at(19, 0))
        XCTAssertEqual(f.lastSickAt, at(8, 0))
        XCTAssertFalse(f.feedRunning)
        _ = h.store.startFeed(side: "left", at: at(19, 55))
        f = RatingPromptGate.liveFlags(store: h.store, billing: nil, now: now)
        XCTAssertTrue(f.feedRunning)
    }

    func testTheUndoCapsuleCountsOnlyWhileItShows() throws {
        let h = try StoreHarness(test: self, now: at(20, 0))
        h.store.logDiaper(kind: "wet", at: at(20, 0))
        XCTAssertTrue(RatingPromptGate.liveFlags(store: h.store, billing: nil, now: at(20, 0, 5)).undoCapsuleVisible)
        XCTAssertFalse(RatingPromptGate.liveFlags(store: h.store, billing: nil, now: at(20, 0, 11)).undoCapsuleVisible,
                       "gone after AppStore.savedLineSeconds")
    }

    // MARK: 5. The post-log delay and its cancellations

    func testTheDelayIsElevenSecondsPastTheUndoCapsule() {
        XCTAssertEqual(RatingPromptGate.postLogDelay, 11)
        XCTAssertGreaterThan(RatingPromptGate.postLogDelay, AppStore.savedLineSeconds)
    }

    func testAfterTheDelayAnEligibleParentIsAskedOnceAndItIsRecorded() async {
        let h = Harness(test: self, now: at(20, 0))
        h.coordinator.logged(.bedtimePutDown)
        await h.waitForSleep()
        XCTAssertEqual(h.sleeper.requested, [11])
        XCTAssertEqual(h.reviews, 0, "nothing before the delay")
        h.now = at(20, 0, 11)
        await h.fireDelay()
        XCTAssertEqual(h.reviews, 1)
        XCTAssertEqual(h.store.state.promptCount, 1)
        XCTAssertEqual(h.store.state.lastPromptAt, at(20, 0, 11))
        XCTAssertEqual(h.store.state.lastPromptVersion, "1.1")
        await h.telemetry.drain()
        XCTAssertEqual(h.sent.map(\.event), ["rating_prompt_shown"])
        XCTAssertEqual(h.sent.first?.properties, [:])

        // a second calm log the same evening: suppressed by the cadence, no second review
        h.coordinator.logged(.bedtimePutDown)
        await h.fireDelay()
        XCTAssertEqual(h.reviews, 1)
        XCTAssertEqual(RatingPromptStore(defaults: h.defaults).state.promptCount, 1, "persisted")
    }

    func testANewTriggerDuringTheWaitRestartsItAndAsksOnlyOnce() async {
        let h = Harness(test: self, now: at(7, 30))
        h.coordinator.logged(.calmMorningWake)
        await h.waitForSleep()
        h.coordinator.logged(.calmMorningWake)
        await h.waitForSleep(count: 2)
        h.now = at(7, 30, 11)
        await h.fireDelay()
        XCTAssertEqual(h.reviews, 1)
    }

    /// The window is checked when the entry is logged too: 18:59:52 is before bedtime even if 11 s later is not.
    func testALogJustBeforeTheWindowNeverPromptsWhenTheWaitEndsInsideIt() async {
        for (trigger, logged, fired) in [(RatingTrigger.bedtimePutDown, at(18, 59, 52), at(19, 0, 3)),
                                         (.calmMorningWake, at(6, 59, 52), at(7, 0, 3))] {
            let h = Harness(test: self, now: logged)
            h.coordinator.logged(trigger)
            XCTAssertNil(h.coordinator.pending, "\(trigger): nothing is scheduled")
            h.now = fired
            await h.fireDelay()
            XCTAssertEqual(h.reviews, 0, "\(trigger)")
            XCTAssertEqual(h.store.state.promptCount, 0)
        }
    }

    func testIsInWindow() {
        XCTAssertFalse(RatingPromptGate.isInWindow(trigger: .bedtimePutDown, now: at(18, 59, 52), calendar: cal))
        XCTAssertTrue(RatingPromptGate.isInWindow(trigger: .bedtimePutDown, now: at(19, 0), calendar: cal))
        XCTAssertFalse(RatingPromptGate.isInWindow(trigger: .calmMorningWake, now: at(6, 59, 52), calendar: cal))
        XCTAssertTrue(RatingPromptGate.isInWindow(trigger: .calmMorningWake, now: at(10, 30, 59), calendar: cal))
    }

    func testTheGateIsCheckedAgainAfterTheDelay() async {
        // 22:30:55 is in the window; 11 s later it is 22:31:06 and it is not
        let h = Harness(test: self, now: at(22, 30, 55))
        h.coordinator.logged(.bedtimePutDown)
        await h.waitForSleep()
        h.now = at(22, 31, 6)
        await h.fireDelay()
        XCTAssertEqual(h.reviews, 0)
    }

    func testUndoDuringTheWaitCancelsAndStampsLastUndo() async {
        let h = Harness(test: self, now: at(20, 0))
        h.coordinator.logged(.bedtimePutDown)
        await h.waitForSleep()
        h.now = at(20, 0, 4)
        h.coordinator.undone()
        XCTAssertNil(h.coordinator.pending)
        XCTAssertEqual(h.store.state.lastUndoAt, at(20, 0, 4))
        await h.fireDelay()
        XCTAssertEqual(h.reviews, 0)
    }

    func testATabChangeASheetAStirOrTheBackgroundCancels() async {
        let cancels: [(String, (RatingPromptCoordinator) -> Void)] = [
            ("tab", { $0.setOnHome(false) }),
            ("sheet", { $0.presentationChanged(open: true) }),
            ("stir", { $0.cancel() }),
            ("background", { $0.scenePhaseChanged(.background) }),
            ("inactive", { $0.scenePhaseChanged(.inactive) }),
        ]
        for (name, cancel) in cancels {
            let h = Harness(test: self, now: at(20, 0))
            h.coordinator.logged(.bedtimePutDown)
            await h.waitForSleep()
            cancel(h.coordinator)
            XCTAssertNil(h.coordinator.pending, name)
            // even if everything is calm again when the old wait ends, nothing is asked
            h.coordinator.setOnHome(true); h.coordinator.presentationChanged(open: false); h.coordinator.scenePhaseChanged(.active)
            await h.fireDelay()
            XCTAssertEqual(h.reviews, 0, name)
        }
    }

    func testTheSheetOrModalStateIsReadWhenTheDelayEnds() async {
        let h = Harness(test: self, now: at(20, 0))
        h.coordinator.logged(.bedtimePutDown)
        await h.waitForSleep()
        h.modal = true   // a popover from Home that RootView does not know about
        await h.fireDelay()
        XCTAssertEqual(h.reviews, 0)
    }

    func testNothingIsScheduledWithoutAReviewAction() async {
        let h = Harness(test: self, now: at(20, 0))
        h.coordinator.review = nil
        h.coordinator.logged(.bedtimePutDown)
        XCTAssertNil(h.coordinator.pending)
        XCTAssertEqual(h.store.state.promptCount, 0)
    }

    func testTheSystemReviewIsNeverUsedInMockOrUnderTests() {
        XCTAssertFalse(RatingPromptCoordinator.allowsSystemReview(isMock: true, environment: [:]))
        XCTAssertFalse(RatingPromptCoordinator.allowsSystemReview(isMock: false, environment: ["XCTestConfigurationFilePath": "/x"]))
        XCTAssertFalse(RatingPromptCoordinator.allowsSystemReview(isMock: false, environment: ["LULL_MOCK": "1"]))
        XCTAssertTrue(RatingPromptCoordinator.allowsSystemReview(isMock: false, environment: [:]))
    }

    // MARK: Persistence, active days and the crash marker

    func testStatePersistsInUserDefaults() {
        let d = UserDefaults(suiteName: "lull.rating.\(UUID().uuidString)")!
        let a = RatingPromptStore(defaults: d)
        XCTAssertEqual(a.state, RatingPromptState())
        var s = state(); s.recordPrompt(at: at(20, 0), version: "1.1"); s.lastErrorAt = at(1, 0)
        a.state = s
        XCTAssertEqual(RatingPromptStore(defaults: d).state, s)
    }

    func testActiveDaysAreRecordedOnForegroundAndLogAndKeptCompact() {
        let h = Harness(test: self, now: at(20, 0))
        h.store.state = RatingPromptState()
        h.coordinator.scenePhaseChanged(.active)
        h.coordinator.logged(.bedtimePutDown)
        XCTAssertEqual(h.store.state.activeCalendarDays, ["2026-12-17"])
        var s = RatingPromptState()
        for d in 0..<100 { s.recordActiveDay(cal.date(byAdding: .day, value: d, to: at(12, 0, day: 1))!, calendar: cal) }
        XCTAssertEqual(s.activeCalendarDays.count, RatingPromptState.maxKeptDays)
        XCTAssertTrue(s.activeCalendarDays.contains(RatingPromptGate.dayKey(cal.date(byAdding: .day, value: 99, to: at(12, 0, day: 1))!, calendar: cal)),
                      "the newest days are kept")
    }

    /// Launches of one app, sharing their defaults: each `Harness` is a new process.
    func launches(_ d: UserDefaults, at times: Date...) -> [Harness] { times.map { Harness(test: self, now: $0, defaults: d) } }

    /// A silent sync push (a co-parent logged) wakes the process in the background with no active scene. When iOS later
    /// evicts it, that is not a crash: the next launch must not stamp an error.
    func testABackgroundLaunchThatIsEvictedIsNotACrash() {
        let d = UserDefaults(suiteName: "lull.rating.\(UUID().uuidString)")!
        let h = launches(d, at: at(3, 0, day: 16), at(9, 0, day: 16))
        h[0].coordinator.launched()            // background launch: the scene never becomes active
        h[1].coordinator.launched()            // after an eviction
        XCTAssertNil(h[1].store.state.lastErrorAt)
    }

    func testDyingWhileInTheForegroundStampsAnErrorOnTheNextLaunch() {
        let d = UserDefaults(suiteName: "lull.rating.\(UUID().uuidString)")!
        let h = launches(d, at: at(9, 0, day: 16), at(9, 5, day: 16), at(9, 10, day: 16))
        h[0].coordinator.launched()
        XCTAssertNil(h[0].store.state.lastErrorAt, "a first launch is clean")
        h[0].coordinator.scenePhaseChanged(.active)
        // the app dies while active: the marker is still set
        h[1].coordinator.launched()
        XCTAssertEqual(h[1].store.state.lastErrorAt, at(9, 5, day: 16))
        // the stamp is taken once: a background launch after it does not stamp again
        h[2].coordinator.launched()
        XCTAssertEqual(h[2].store.state.lastErrorAt, at(9, 5, day: 16))
    }

    func testLeavingTheForegroundIsACleanExit() {
        for phase in [ScenePhase.inactive, .background] {
            let d = UserDefaults(suiteName: "lull.rating.\(UUID().uuidString)")!
            let h = launches(d, at: at(9, 0, day: 16), at(20, 0))
            h[0].coordinator.launched()
            h[0].coordinator.scenePhaseChanged(.active)
            h[0].coordinator.scenePhaseChanged(phase)
            h[1].coordinator.launched()
            XCTAssertNil(h[1].store.state.lastErrorAt, "\(phase)")
        }
    }

    func testErrorsAreStamped() {
        let h = Harness(test: self, now: at(20, 0))
        h.coordinator.errorOccurred()
        XCTAssertEqual(h.store.state.lastErrorAt, at(20, 0))
    }

    // MARK: The store's hooks

    func testTheStoreTriggersOnAPutDownAndOnAMorningWake() throws {
        let h = try StoreHarness(test: self, now: at(20, 0))
        h.store.ratingPrompt = h.coordinator
        _ = h.store.confirm(SleepConfirm.asleep(now: at(20, 0), location: "crib"))
        XCTAssertEqual(h.triggers, [.bedtimePutDown])
        h.store.logDiaper(kind: "wet", at: at(20, 1))
        XCTAssertEqual(h.triggers, [.bedtimePutDown], "a diaper is not a trigger")
        h.now = at(7, 0, day: 18)
        let open = try XCTUnwrap(h.store.home.openSleep)
        _ = h.store.confirm(try XCTUnwrap(SleepConfirm.awake(sleep: open, now: at(7, 0, day: 18))))
        XCTAssertEqual(h.triggers, [.bedtimePutDown, .calmMorningWake], "an overnight sleep ended")
        h.store.upForTheDay(at: at(7, 5, day: 18))
        XCTAssertEqual(h.triggers.last, .calmMorningWake)
    }

    func testEndingADaytimeNapIsNotAMorningWake() throws {
        let h = try StoreHarness(test: self, now: at(8, 0))
        h.store.ratingPrompt = h.coordinator
        _ = h.store.confirm(SleepConfirm.asleep(now: at(8, 0), location: "crib"))
        h.triggers = []
        h.now = at(9, 30)
        let open = try XCTUnwrap(h.store.home.openSleep)
        _ = h.store.confirm(try XCTUnwrap(SleepConfirm.awake(sleep: open, now: at(9, 30))))
        XCTAssertEqual(h.triggers, [])
    }

    func testTheStoreStampsUndoAndErrors() throws {
        let h = try StoreHarness(test: self, now: at(20, 0))
        h.store.ratingPrompt = h.coordinator
        h.store.logDiaper(kind: "wet", at: at(20, 0))
        h.now = at(20, 0, 3)
        h.store.undoLastSaved()
        XCTAssertEqual(h.ratingStore.state.lastUndoAt, at(20, 0, 3))
        h.now = at(20, 1)
        h.store.lastError = "Could not save that. Try again."
        XCTAssertEqual(h.ratingStore.state.lastErrorAt, at(20, 1))
    }

    func testAStirCancelsAWait() async throws {
        let h = try StoreHarness(test: self, now: at(20, 0))
        h.store.ratingPrompt = h.coordinator
        h.coordinator.review = {}
        h.coordinator.logged(.bedtimePutDown)
        XCTAssertNotNil(h.coordinator.pending)
        _ = h.store.logStir(sleepID: nil)
        XCTAssertNil(h.coordinator.pending)
    }
}

/// A sleep that only ends when the test says so.
@MainActor final class ManualSleeper {
    var requested: [TimeInterval] = []
    private var waiting: [CheckedContinuation<Void, Never>] = []
    func sleep(_ s: TimeInterval) async throws {
        requested.append(s)
        await withCheckedContinuation { waiting.append($0) }
    }
    var waiters: Int { waiting.count }
    func fire() { let w = waiting; waiting = []; w.forEach { $0.resume() } }
}

/// A coordinator with a fixed clock, a manual sleep, a counted review and a recording telemetry, fed calm and eligible inputs.
@MainActor final class Harness {
    let defaults: UserDefaults
    let store: RatingPromptStore
    let sleeper = ManualSleeper()
    var now: Date
    var reviews = 0
    var sent: [TelemetryPayload] = []
    var flags = RatingSuppressionFlags()
    var modal = false
    let telemetry: Telemetry
    let coordinator: RatingPromptCoordinator

    init(test: RatingPromptGateTests, now: Date, defaults: UserDefaults? = nil) {
        self.now = now
        self.defaults = defaults ?? UserDefaults(suiteName: "lull.rating.\(UUID().uuidString)")!
        store = RatingPromptStore(defaults: self.defaults)
        var s = store.state
        if s.activeCalendarDays.isEmpty { s.activeCalendarDays = test.days(5) }
        store.state = s
        let t = Telemetry(defaults: self.defaults, enabled: true, appVersion: "1.1 (1)", osVersion: "iOS 26.2") { _ in }
        telemetry = t
        let sleeper = self.sleeper
        coordinator = RatingPromptCoordinator(store: store, clock: { Date() }, calendar: test.cal, appVersion: "1.1",
                                              sleep: { try await sleeper.sleep($0) }, telemetry: t)
        coordinator.clock = { [unowned self] in self.now }
        t.configure(enabled: true) { [weak self] p in self?.sent.append(p) }
        coordinator.inputs = { [unowned self] in
            RatingPromptLiveInputs(eventDays: [], totalLoggedEvents: 15, completedNights: 2, flags: self.flags)
        }
        coordinator.isModalPresented = { [unowned self] in self.modal }
        coordinator.review = { [unowned self] in self.reviews += 1 }
    }

    func waitForSleep(count: Int = 1) async {
        for _ in 0..<200 where sleeper.requested.count < count { await Task.yield() }
    }

    /// Ends the wait (if one is running) and lets the coordinator finish.
    func fireDelay() async {
        let task = coordinator.pending
        // a running wait may not have reached its sleep yet: let it get there before ending it
        if task != nil { for _ in 0..<200 where sleeper.waiters == 0 { await Task.yield() } }
        sleeper.fire()
        await task?.value
        for _ in 0..<20 { await Task.yield() }
    }
}

/// A real store (in memory) wired to a coordinator that only records its triggers.
@MainActor final class StoreHarness {
    final class Clock { var now: Date; init(_ d: Date) { now = d } }
    let clock: Clock
    var now: Date { get { clock.now } set { clock.now = newValue } }
    /// Kept for the whole run: the store's background flush can outlive a test, and a freed in-memory container traps in SwiftData.
    static var containers: [ModelContainer] = []
    let container: ModelContainer
    let store: AppStore
    let ratingStore: RatingPromptStore
    let coordinator: RatingPromptCoordinator
    var triggers: [RatingTrigger] = []

    init(test: RatingPromptGateTests, now: Date) throws {
        let clock = Clock(now)
        self.clock = clock
        container = try LullSchema.container(inMemory: true)
        Self.containers.append(container)
        let session = SessionStore(useKeychain: false); session.token = "t1"
        let mock = MockAPIClient(clock: { clock.now }, seed: false)
        store = AppStore(api: mock, context: container.mainContext, session: session, clock: { clock.now }, calendar: test.cal)
        ratingStore = RatingPromptStore(defaults: UserDefaults(suiteName: "lull.rating.\(UUID().uuidString)")!)
        coordinator = RatingPromptCoordinator(store: ratingStore, clock: { clock.now }, calendar: test.cal, appVersion: "1.1",
                                              sleep: { _ in try await Task.sleep(for: .seconds(3600)) },
                                              telemetry: Telemetry(defaults: .standard, enabled: false) { _ in })
        coordinator.onTrigger = { [unowned self] in self.triggers.append($0) }
    }
}
