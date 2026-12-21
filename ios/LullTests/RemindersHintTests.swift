import XCTest
@preconcurrency import UserNotifications
@testable import Lull

/// LUL-108: the "Turn on reminders" hint's rules and its buttons.
@MainActor final class RemindersHintTests: XCTestCase {
    var cal: Calendar = { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "Europe/Amsterdam")!; return c }()
    func t(_ h: Int, _ m: Int = 0, day: Int = 8) -> Date { cal.date(from: DateComponents(year: 2026, month: 12, day: day, hour: h, minute: m))! }
    var now: Date { t(14, 10) }

    func plan(mustWake: Date? = nil, mustDown: Date? = nil, shouldWake: Date? = nil, bedtime: Date? = nil) -> PlanDTO {
        let nap = PlanRow(id: "n", kind: PlanKind.nap, earliest: t(14), likely: t(14, 30), latest: t(15),
                          gradient: Gradient(mustDownBy: mustDown, shouldWakeBy: shouldWake, mustWakeBy: mustWake))
        var rows = [nap]
        if let b = bedtime { rows.append(PlanRow(id: "b", kind: PlanKind.bedtime, earliest: b, likely: b, latest: b)) }
        return PlanDTO(rows: rows, dayStart: t(7), createdAt: t(7))
    }
    func decide(_ p: PlanDTO?, auth: UNAuthorizationStatus = .denied, state: RemindersHint.State = .init(), at: Date? = nil,
                onboarding: Bool = false, higher: Bool = false) -> RemindersHint.Decision {
        RemindersHint.decide(now: at ?? now, auth: auth, plan: p, state: state, onboardingSession: onboarding, higherPriorityShowing: higher)
    }

    // MARK: show / hide
    func testShowsWhenOffAndALimitIsWithinThreeHours() {
        XCTAssertEqual(decide(plan(mustDown: t(15))), .standard)
        XCTAssertEqual(decide(plan(), auth: .notDetermined) , .hidden, "no limit at all: nothing to remind about")
        XCTAssertEqual(decide(plan(bedtime: t(16, 30)), auth: .notDetermined), .standard, "a bedtime in 3 h counts, and so does not-asked-yet")
        XCTAssertEqual(decide(plan(shouldWake: t(16))), .standard)
    }
    func testHiddenWhenTheLimitIsThreeHoursOrMoreAway() {
        XCTAssertEqual(decide(plan(mustDown: now.addingTimeInterval(3 * 3600))), .hidden)
        XCTAssertEqual(decide(plan(mustDown: now.addingTimeInterval(3 * 3600 - 1))), .standard)
    }
    func testHiddenWhenPermissionIsOn() {
        for s in [UNAuthorizationStatus.authorized, .provisional, .ephemeral] { XCTAssertEqual(decide(plan(mustDown: t(15)), auth: s), .hidden) }
    }
    func testHiddenInTheOnboardingSession() { XCTAssertEqual(decide(plan(mustDown: t(15)), onboarding: true), .hidden) }
    func testHiddenWhileAHigherPriorityCardShows() { XCTAssertEqual(decide(plan(mustDown: t(15)), higher: true), .hidden) }
    func testHiddenWithoutAPlan() { XCTAssertEqual(decide(nil), .hidden) }

    // MARK: Not now
    func testSevenDayHideAfterTheFirstNotNow() {
        let s = RemindersHint.State(notNowCount: 1, lastNotNow: now)
        let six = now.addingTimeInterval(6 * 86400 + 23 * 3600)
        XCTAssertEqual(decide(plan(mustDown: six.addingTimeInterval(3600)), state: s, at: six), .hidden, "6 d 23 h")
        let seven = now.addingTimeInterval(7 * 86400)
        XCTAssertEqual(decide(plan(mustDown: seven.addingTimeInterval(3600)), state: s, at: seven), .standard, "7 d")
    }
    func testMissedLimitShowsEarlyOnceWithTheLimitsTime() {
        let s = RemindersHint.State(notNowCount: 1, lastNotNow: t(13))
        let p = plan(mustWake: t(14))
        XCTAssertEqual(decide(p, state: s), .missed(.init(kind: .wakeBy, date: t(14))))
        let d = plan(mustDown: t(14, 5))
        XCTAssertEqual(decide(d, state: s), .missed(.init(kind: .downBy, date: t(14, 5))))
    }
    func testMissedLimitBeforeTheNotNowDoesNotCount() {
        let s = RemindersHint.State(notNowCount: 1, lastNotNow: t(14, 5))
        XCTAssertEqual(decide(plan(mustWake: t(14)), state: s), .hidden)
    }
    func testMissedLimitShowsOnceOnly() {
        var s = RemindersHint.State(notNowCount: 1, lastNotNow: t(13))
        s.missedShownFor = t(14)
        XCTAssertEqual(decide(plan(mustWake: t(14)), state: s), .missed(.init(kind: .wakeBy, date: t(14))), "still the same card until answered")
        s.missedShownFor = t(11)
        XCTAssertEqual(decide(plan(mustWake: t(14)), state: s), .hidden, "a second, different missed limit does not re-show")
    }
    func testNeverAfterTheSecondNotNow() {
        let s = RemindersHint.State(notNowCount: 2, lastNotNow: t(13))
        XCTAssertEqual(decide(plan(mustWake: t(14), mustDown: t(15)), state: s), .hidden)
        XCTAssertEqual(decide(plan(mustDown: t(40, day: 20)), state: s, at: now.addingTimeInterval(30 * 86400)), .hidden)
    }

    // MARK: the model
    final class Spy {
        var auth: UNAuthorizationStatus = .notDetermined
        var grant = true
        var requested = 0, registered = 0, opened = 0
    }
    func model(_ spy: Spy, defaults: UserDefaults? = nil, clock: @escaping () -> Date = { Date(timeIntervalSince1970: 1_800_000_000) }) -> RemindersHintModel {
        RemindersHintModel(defaults: defaults ?? UserDefaults(suiteName: "lull.test.reminders.\(UUID().uuidString)")!, clock: clock,
                           authStatus: { spy.auth },
                           requestPermission: { spy.requested += 1; if spy.grant { spy.auth = .authorized }; return spy.grant },
                           registerForPush: { spy.registered += 1 }, openSettings: { spy.opened += 1 })
    }
    func testTurnOnNotDeterminedAsksTheSystem() async {
        let spy = Spy(); let m = model(spy); await m.refresh()
        await m.turnOn()
        XCTAssertEqual(spy.requested, 1); XCTAssertEqual(spy.opened, 0)
    }
    func testTurnOnDeniedOpensSettings() async {
        let spy = Spy(); spy.auth = .denied; let m = model(spy); await m.refresh()
        await m.turnOn()
        XCTAssertEqual(spy.opened, 1); XCTAssertEqual(spy.requested, 0); XCTAssertEqual(spy.registered, 0)
    }
    func testGrantRegistersTheTokenAndHidesForGood() async {
        let spy = Spy(); let m = model(spy); await m.refresh()
        await m.turnOn()
        XCTAssertEqual(spy.registered, 1)
        XCTAssertTrue(m.state.granted)
        spy.auth = .denied; await m.refresh()   // even if it is later turned off again
        XCTAssertEqual(m.decision(plan: plan(mustDown: t(15)), onboardingSession: false, higherPriorityShowing: false), .hidden)
    }
    func testRefusedPromptKeepsTheHintAndDoesNotRegister() async {
        let spy = Spy(); spy.grant = false; let m = model(spy); await m.refresh()
        spy.auth = .denied
        await m.turnOn()
        XCTAssertEqual(spy.registered, 0); XCTAssertFalse(m.state.granted)
    }
    func testComingBackFromSettingsWithPermissionRegistersAndHides() async {
        let spy = Spy(); spy.auth = .denied; let m = model(spy); await m.refresh()
        await m.turnOn()
        spy.auth = .authorized          // the person flipped it in iOS Settings
        await m.refresh()               // the app became active
        XCTAssertEqual(spy.registered, 1)
        XCTAssertEqual(m.decision(plan: plan(mustDown: t(15)), onboardingSession: false, higherPriorityShowing: false), .hidden)
    }
    func testNotNowIsRememberedPerPhoneAcrossLaunches() async {
        let spy = Spy(); spy.auth = .denied
        let d = UserDefaults(suiteName: "lull.test.reminders.\(UUID().uuidString)")!
        let at = now
        let m = model(spy, defaults: d, clock: { at }); await m.refresh()
        m.notNow()
        XCTAssertEqual(m.state.notNowCount, 1)
        let again = model(spy, defaults: d, clock: { at }); await again.refresh()
        XCTAssertEqual(again.state.notNowCount, 1); XCTAssertEqual(again.state.lastNotNow, at)
        XCTAssertEqual(again.decision(plan: plan(mustDown: t(15)), onboardingSession: false, higherPriorityShowing: false), .hidden)
    }
    func testShowingTheMissedCardIsRecorded() async {
        let spy = Spy(); spy.auth = .denied; let m = model(spy, clock: { self.t(13) }); await m.refresh()
        m.notNow()
        let l = RemindersHint.Limit(kind: .wakeBy, date: t(14))
        m.shown(.missed(l))
        XCTAssertEqual(m.state.missedShownFor, t(14))
    }
}
