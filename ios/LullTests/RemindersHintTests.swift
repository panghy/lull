import SwiftData
import SwiftUI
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
    func asleepSince(_ d: Date) -> EventDTO { EventDTO(id: "up", type: EventKind.sleep, start: d, end: nil, payload: [:], updatedAt: d) }
    func decide(_ p: PlanDTO?, auth: UNAuthorizationStatus = .denied, state: RemindersHint.State = .init(), at: Date? = nil,
                onboarding: Bool = false, others: RemindersHint.Others = .none, events: [EventDTO] = [], systemPrompt: Bool = false, planFresh: Bool = true) -> RemindersHint.Decision {
        RemindersHint.decide(now: at ?? now, auth: auth, plan: p, state: state, onboardingSession: onboarding, others: others, events: events, systemPrompt: systemPrompt, planFresh: planFresh)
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
    func testHiddenWhileAHigherPriorityCardShows() { XCTAssertEqual(decide(plan(mustDown: t(15)), others: .init(question: true)), .hidden) }
    func testHiddenWithoutAPlan() { XCTAssertEqual(decide(nil), .hidden) }

    // MARK: one notice card at a time (LUL-108 r2, A)
    /// Every card in Home's notice stack, one at a time: each one alone hides the hint.
    func testHiddenWhileAnyOtherCardShows() {
        let p = plan(mustDown: t(15))
        let each: [(String, RemindersHint.Others)] = [
            ("decision", .init(decision: true)), ("question", .init(question: true)), ("pronoun", .init(pronoun: true)),
            ("doctor", .init(doctor: true)), ("planNote", .init(planNote: true)), ("babyNotice", .init(babyNotice: true)),
            ("lastError", .init(lastError: true)), ("billingBanner", .init(billingBanner: true)), ("freePill", .init(freePill: true)),
            ("bottleCard", .init(bottleCard: true))]
        for (name, o) in each {
            XCTAssertTrue(o.any, name)
            XCTAssertEqual(decide(p, others: o), .hidden, "\(name) showing: the hint yields")
        }
        XCTAssertFalse(RemindersHint.Others.none.any)
        XCTAssertEqual(decide(p, others: .none), .standard, "nothing else showing: the hint shows")
    }
    func testTheMissedWordingYieldsToo() {
        let s = RemindersHint.State(notNowCount: 1, lastNotNow: t(13, day: 7))
        XCTAssertEqual(decide(plan(mustWake: t(14)), state: s, others: .init(pronoun: true)), .hidden)
    }

    // MARK: full or compact, by the room under the ring (B)
    func testFormFollowsTheMeasuredRoom() {
        XCTAssertEqual(RemindersHint.form(available: 120, fullHeight: 120), .full, "exactly fits")
        XCTAssertEqual(RemindersHint.form(available: 119.5, fullHeight: 120), .compact)
        XCTAssertEqual(RemindersHint.form(available: 300, fullHeight: 120), .full)
        XCTAssertEqual(RemindersHint.form(available: 0, fullHeight: 120), .compact, "no room (AX sizes): compact")
    }
    func testRoomUnderTheCentredRing() {
        // page 600, ring 300: 150 below the ring, less the 12 pt gap
        XCTAssertEqual(RemindersHint.availableBelowRing(pageHeight: 600, ringHeight: 300), 150 - RemindersHint.gapBelowRing)
        XCTAssertEqual(RemindersHint.availableBelowRing(pageHeight: 300, ringHeight: 300), 0)
        XCTAssertEqual(RemindersHint.availableBelowRing(pageHeight: 200, ringHeight: 300), 0, "a ring that does not fit: no room")
        XCTAssertEqual(RemindersHint.availableBelowRing(pageHeight: 310, ringHeight: 300), 0, "5 pt each side is less than the gap")
    }

    // MARK: Turn on contrast (C)
    func luminance(_ c: Color) -> Double {
        let u = UIColor(c); var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        u.getRed(&r, green: &g, blue: &b, alpha: &a)
        func lin(_ v: CGFloat) -> Double { let x = Double(v); return x <= 0.03928 ? x / 12.92 : pow((x + 0.055) / 1.055, 2.4) }
        return 0.2126 * lin(r) + 0.7152 * lin(g) + 0.0722 * lin(b)
    }
    func contrast(_ a: Color, _ b: Color) -> Double { let x = luminance(a), y = luminance(b); return (max(x, y) + 0.05) / (min(x, y) + 0.05) }
    func testTurnOnTextIsReadableOnTheAccentPill() {
        for (name, p) in [("awake", TintPalette.awake), ("asleep", .asleep), ("night", .night)] {
            let ratio = contrast(RemindersHintCard.turnOnForeground(p), p.accent)
            XCTAssertGreaterThanOrEqual(ratio, 4.5, "\(name): Turn on on the accent is \(ratio):1")
            XCTAssertEqual(luminance(RemindersHintCard.turnOnForeground(p)), luminance(p.onAccent), accuracy: 0.0001, "\(name): the + button's on-accent colour")
        }
    }

    // MARK: Not now
    func testSevenDayHideAfterTheFirstNotNow() {
        let s = RemindersHint.State(notNowCount: 1, lastNotNow: now)
        let six = now.addingTimeInterval(6 * 86400 + 23 * 3600)
        XCTAssertEqual(decide(plan(mustDown: six.addingTimeInterval(3600)), state: s, at: six), .hidden, "6 d 23 h")
        let seven = now.addingTimeInterval(7 * 86400)
        XCTAssertEqual(decide(plan(mustDown: seven.addingTimeInterval(3600)), state: s, at: seven), .standard, "7 d")
    }
    func testMissedLimitShowsEarlyOnceWithTheLimitsTime() {
        let s = RemindersHint.State(notNowCount: 1, lastNotNow: t(13, day: 7))
        let p = plan(mustWake: t(14))
        XCTAssertEqual(decide(p, state: s, events: [asleepSince(t(12))]), .missed(.init(kind: .wakeBy, date: t(14))))
        let d = plan(mustDown: t(14, 5))
        XCTAssertEqual(decide(d, state: s), .missed(.init(kind: .downBy, date: t(14, 5))))
    }
    func testMissedLimitBeforeTheNotNowDoesNotCount() {
        let s = RemindersHint.State(notNowCount: 1, lastNotNow: t(14, 5, day: 7))
        XCTAssertEqual(decide(plan(mustWake: t(14, day: 7)), state: s, events: [asleepSince(t(12, day: 7))]), .hidden, "the limit was before the Not now")
    }
    func testMissedLimitShowsOnceOnly() {
        var s = RemindersHint.State(notNowCount: 1, lastNotNow: t(13, day: 7))
        s.missedShownFor = t(14)
        let up = [asleepSince(t(12))]
        XCTAssertEqual(decide(plan(mustWake: t(14)), state: s, events: up), .missed(.init(kind: .wakeBy, date: t(14))), "still the same card until answered")
        s.missedShownFor = t(11)
        XCTAssertEqual(decide(plan(mustWake: t(14)), state: s, events: up), .hidden, "a second, different missed limit does not re-show")
    }
    func testNeverAfterTheSecondNotNow() {
        let s = RemindersHint.State(notNowCount: 2, lastNotNow: t(13, day: 7))
        XCTAssertEqual(decide(plan(mustWake: t(14), mustDown: t(15)), state: s), .hidden)
        let later = now.addingTimeInterval(30 * 86400)
        XCTAssertEqual(decide(plan(mustDown: later.addingTimeInterval(3600)), state: s, at: later), .hidden, "a limit an hour after the 30-day now: still never")
    }

    // MARK: LUL-108 r2 review addendum
    func sleep(_ id: String, _ start: Date, _ end: Date?) -> EventDTO {
        EventDTO(id: id, type: EventKind.sleep, start: start, end: end, payload: [:], updatedAt: start)
    }
    // 1) a missed reminder is a limit that really went unanswered
    func testAStartedNapHasNoMissedMustDown() {
        let s = RemindersHint.State(notNowCount: 1, lastNotNow: t(13, day: 7))
        var p = plan(mustDown: t(14, 5)); p.rows[0].sleepEventId = "s1"
        XCTAssertEqual(decide(p, state: s, events: [sleep("s1", t(13, 50), nil)]), .hidden, "the row has its sleep: the server sent no must-down")
        let q = plan(mustDown: t(14, 5))
        XCTAssertEqual(decide(q, state: s, events: [sleep("s2", t(13, 55), t(14, 30))]), .hidden, "a sleep started before the limit, unlinked")
    }
    func testAGenuinelyMissedMustDownShows() {
        let s = RemindersHint.State(notNowCount: 1, lastNotNow: t(13, day: 7))
        XCTAssertEqual(decide(plan(mustDown: t(14, 5)), state: s, events: []), .missed(.init(kind: .downBy, date: t(14, 5))))
        XCTAssertEqual(decide(plan(mustDown: t(14, 5)), state: s, events: [sleep("old", t(9), t(10))]), .missed(.init(kind: .downBy, date: t(14, 5))),
                       "this morning's nap is not this nap")
    }
    func testASleepThatEndedBeforeMustWakeIsNotMissed() {
        let s = RemindersHint.State(notNowCount: 1, lastNotNow: t(13, day: 7))
        XCTAssertEqual(decide(plan(mustWake: t(14)), state: s, events: [sleep("s", t(12, 30), t(13, 40))]), .hidden)
        XCTAssertEqual(decide(plan(mustWake: t(14)), state: s, events: [sleep("s", t(12, 30), nil)]), .missed(.init(kind: .wakeBy, date: t(14))),
                       "still asleep at must-wake: missed")
        XCTAssertEqual(decide(plan(mustWake: t(14)), state: s, events: []), .hidden, "no sleep at all: nothing to wake")
    }
    func testTheMocksDefaultPlanShowsNoFalseMissedCard() {
        let mock = MockAPIClient(clock: { self.now })
        let p = mock.plan
        let s = RemindersHint.State(notNowCount: 1, lastNotNow: now.addingTimeInterval(-30 * 3600))
        for row in p.rows where row.sleepEventId != nil { XCTAssertNotNil(row.sleepEventId) }
        // at 14:10 nothing has passed since the Not now yet unanswered, except what really did
        let at = now
        let d = RemindersHint.decide(now: at, auth: .denied, plan: p, state: s, onboardingSession: false, events: Array(mock.events.values))
        if case .missed(let l) = d { XCTFail("a false missed card for \(l)") }
    }
    // 2) VoiceOver on the full card: one element, two actions
    func testFullCardVoiceOverWords() {
        XCTAssertEqual(RemindersHint.fullCardLabel(title: "Turn on reminders", body: "Get a nudge."), "Turn on reminders. Get a nudge.")
        XCTAssertEqual(RemindersHint.actionNames(.notDetermined), ["Turn on reminders", "Not now"])
        XCTAssertEqual(RemindersHint.actionNames(.denied), ["Turn on reminders in Settings", "Not now"], "the action says where it goes")
        XCTAssertNil(RemindersHint.turnOnHint(.denied), "no element hint: the action name says it")
    }
    func testNotNowHintSaysWhatReallyHappens() {
        XCTAssertEqual(RemindersHint.notNowHint(count: 0), "Hides this reminder for a week")
        XCTAssertEqual(RemindersHint.notNowHint(count: 1), "Hides this reminder")
    }
    // r3 MUST 1: no false "missed" card from a cached plan
    func testMissedIsHiddenUntilThePlanIsFreshFromThisForeground() {
        let s = RemindersHint.State(notNowCount: 1, lastNotNow: t(13, day: 7))
        let p = plan(mustDown: t(14, 5))
        XCTAssertEqual(decide(p, state: s, events: [], planFresh: false), .hidden, "cached plan, no pull yet")
        XCTAssertEqual(decide(p, state: s, events: [], planFresh: true), .missed(.init(kind: .downBy, date: t(14, 5))))
        XCTAssertEqual(decide(p, state: s, events: [sleep("partner", t(13, 58), nil)], planFresh: true), .hidden, "after the pull, the partner's sleep")
        XCTAssertEqual(decide(plan(mustDown: t(15)), planFresh: false), .standard, "the plain hint does not wait for the pull")
    }
    func testAHiddenMissedDecisionIsNotRecorded() async {
        let spy = Spy(); spy.auth = .denied; let m = model(spy, clock: { self.t(14, 10) }); await m.refresh()
        m.notNow()
        let d = m.decision(plan: plan(mustDown: t(14, 5)), events: [], onboardingSession: false, others: .none, planFresh: false)
        XCTAssertEqual(d, .hidden); m.shown(d)
        XCTAssertNil(m.state.missedShownFor)
    }
    // r3 SHOULD 4: a sleep running at the must-down limit answers it, however early it began
    func testASleepRunningAtMustDownIsAnswered() {
        let s = RemindersHint.State(notNowCount: 1, lastNotNow: t(13, day: 7))
        XCTAssertEqual(decide(plan(mustDown: t(14, 5)), state: s, events: [sleep("long", t(11), nil)]), .hidden, "running since 11:00")
        XCTAssertEqual(decide(plan(mustDown: t(14, 5)), state: s, events: [sleep("long", t(11), t(14, 30))]), .hidden)
        XCTAssertEqual(decide(plan(mustDown: t(14, 5)), state: s, events: [sleep("old", t(11), t(13, 30))]), .missed(.init(kind: .downBy, date: t(14, 5))),
                       "ended before the limit: not running at it")
    }
    // r3 nit 8: a refusal at the system prompt is a Not now
    func testARefusalAtTheSystemPromptRecordsNotNow() async {
        let spy = Spy(); spy.grant = false; let m = model(spy); await m.refresh()
        await m.turnOn()
        XCTAssertEqual(m.state.notNowCount, 1); XCTAssertEqual(m.state.lastNotNow, now)
        XCTAssertEqual(m.decision(plan: plan(mustDown: t(15)), onboardingSession: false, others: .none), .hidden, "quiet for 24 h")
    }
    // 4) not before Home's own prompt, not right after a system prompt
    func testHiddenWhileTheSystemPromptIsPendingOrJustAnswered() {
        XCTAssertEqual(decide(plan(mustDown: t(15)), auth: .notDetermined, systemPrompt: true), .hidden)
        XCTAssertEqual(decide(plan(mustDown: t(15)), auth: .notDetermined, systemPrompt: false), .standard)
    }
    func testTheHintsOwnPromptAnsweredHidesItForTheSession() async {
        let spy = Spy(); spy.grant = false; let m = model(spy); await m.refresh()
        XCTAssertEqual(m.decision(plan: plan(mustDown: t(15)), onboardingSession: false, others: .none), .standard)
        await m.turnOn()
        spy.auth = .denied; await m.refresh()
        XCTAssertEqual(m.decision(plan: plan(mustDown: t(15)), onboardingSession: false, others: .none), .hidden, "denied a moment ago: not again this session")
    }
    func testHomesPromptAnsweredThisLaunchHidesIt() async throws {
        let store = try await memoryStore()
        XCTAssertFalse(store.promptedThisLaunch)
        store.markNotificationPromptDone()
        XCTAssertTrue(store.promptedThisLaunch)
        XCTAssertTrue(store.shouldAskForNotifications(status: .notDetermined) == false, "asked once")
    }
    // 5) one rule for granted: ever seen on
    func testSeenOnAtFirstReadLatchesGranted() async {
        let spy = Spy(); spy.auth = .authorized; let m = model(spy); await m.refresh()
        XCTAssertTrue(m.state.granted, "nil to on")
        spy.auth = .denied; await m.refresh()
        XCTAssertEqual(m.decision(plan: plan(mustDown: t(15)), onboardingSession: false, others: .none), .hidden, "never again")
        XCTAssertEqual(spy.registered, 0, "nothing to register for: the launch did it")
    }
    func testOffToOnLatchesAndRegisters() async {
        let spy = Spy(); spy.auth = .denied; let m = model(spy); await m.refresh()
        spy.auth = .provisional; await m.refresh()
        XCTAssertTrue(m.state.granted); XCTAssertEqual(spy.registered, 1)
    }
    // 6) Turn on reads the permission first
    func testTurnOnReadsThePermissionAgain() async {
        let spy = Spy(); let m = model(spy); await m.refresh()   // notDetermined
        spy.auth = .denied                                       // turned off in Settings since
        await m.turnOn()
        XCTAssertEqual(spy.opened, 1); XCTAssertEqual(spy.requested, 0, "the system would not ask again")
    }
    // 7) sign-out
    func testSignOutForgetsOnboardedThisLaunch() async throws {
        let store = try await memoryStore()
        store.finishOnboarding()
        XCTAssertTrue(store.onboardedThisLaunch)
        store.wipeLocal()
        XCTAssertFalse(store.onboardedThisLaunch)
    }
    // 8) the 24 h quiet period
    func testNoEarlyReShowInTheFirst24Hours() {
        let s = RemindersHint.State(notNowCount: 1, lastNotNow: t(14))
        let p = plan(mustWake: t(17))
        let evs = [sleep("s", t(15), nil)]
        XCTAssertEqual(decide(p, state: s, at: t(18), events: evs), .hidden, "Not now at 2 PM, a must-wake missed at 5 PM: quiet")
        let next = plan(mustWake: t(15, day: 9))
        XCTAssertEqual(decide(next, state: s, at: t(16, day: 9), events: [sleep("s2", t(13, 30, day: 9), nil)]),
                       .missed(.init(kind: .wakeBy, date: t(15, day: 9))), "missed the next day at 3 PM: the one re-show")
    }
    func testAMissedLimitJustInsideTheQuietPeriodNeverCounts() {
        let s = RemindersHint.State(notNowCount: 1, lastNotNow: t(14))
        let p = plan(mustWake: t(13, 59, day: 9))
        XCTAssertEqual(decide(p, state: s, at: t(16, day: 9), events: [sleep("s", t(12, day: 9), nil)]), .hidden)
    }
    func memoryStore() async throws -> AppStore {
        let c = try LullSchema.container(inMemory: true)
        Self.containers.append(c)
        let session = SessionStore(useKeychain: false); session.token = "mock-token"
        return AppStore(api: MockAPIClient(clock: { self.now }), context: c.mainContext, session: session, clock: { self.now })
    }
    static var containers: [ModelContainer] = []

    // MARK: the compact sheet's buttons are the card's
    func testTheSheetsTurnOnDoesWhatTheCardsDoes() async {
        let spy = Spy(); let m = model(spy); await m.refresh()
        var closed = 0
        await m.actions(done: { closed += 1 }).turnOn()
        XCTAssertEqual(spy.requested, 1, "asks the system, as the card's Turn on"); XCTAssertEqual(spy.registered, 1); XCTAssertTrue(m.state.granted)
        XCTAssertEqual(closed, 1, "the sheet closes")
        let spy2 = Spy(); spy2.auth = .denied; let m2 = model(spy2); await m2.refresh()
        await m2.actions().turnOn()
        XCTAssertEqual(spy2.opened, 1, "denied: opens iOS Settings")
    }
    func testTheSheetsNotNowDoesWhatTheCardsDoes() async {
        let spy = Spy(); spy.auth = .denied; let at = now; let m = model(spy, clock: { at }); await m.refresh()
        var closed = 0
        m.actions(done: { closed += 1 }).notNow()
        XCTAssertEqual(m.state.notNowCount, 1); XCTAssertEqual(m.state.lastNotNow, at); XCTAssertEqual(closed, 1)
    }

    // MARK: the model
    final class Spy {
        var auth: UNAuthorizationStatus = .notDetermined
        var grant = true
        var requested = 0, registered = 0, opened = 0
    }
    func model(_ spy: Spy, defaults: UserDefaults? = nil, clock: (() -> Date)? = nil) -> RemindersHintModel {
        RemindersHintModel(defaults: defaults ?? UserDefaults(suiteName: "lull.test.reminders.\(UUID().uuidString)")!, clock: clock ?? { self.now },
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
        XCTAssertEqual(m.decision(plan: plan(mustDown: t(15)), onboardingSession: false, others: .none), .hidden)
    }
    func testRefusedPromptDoesNotRegisterAndTheNextTurnOnOpensSettings() async {
        let spy = Spy(); spy.grant = false; let m = model(spy); await m.refresh()
        spy.auth = .denied
        await m.turnOn()
        XCTAssertEqual(spy.registered, 0); XCTAssertFalse(m.state.granted)
        XCTAssertEqual(spy.opened, 1, "denied now: Turn on links to Settings")
    }
    func testComingBackFromSettingsWithPermissionRegistersAndHides() async {
        let spy = Spy(); spy.auth = .denied; let m = model(spy); await m.refresh()
        await m.turnOn()
        spy.auth = .authorized          // the person flipped it in iOS Settings
        await m.refresh()               // the app became active
        XCTAssertEqual(spy.registered, 1)
        XCTAssertEqual(m.decision(plan: plan(mustDown: t(15)), onboardingSession: false, others: .none), .hidden)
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
        XCTAssertEqual(again.decision(plan: plan(mustDown: t(15)), onboardingSession: false, others: .none), .hidden)
    }
    func testShowingTheMissedCardIsRecorded() async {
        let spy = Spy(); spy.auth = .denied; let m = model(spy, clock: { self.t(13) }); await m.refresh()
        m.notNow()
        let l = RemindersHint.Limit(kind: .wakeBy, date: t(14))
        m.shown(.missed(l))
        XCTAssertEqual(m.state.missedShownFor, t(14))
    }
}
