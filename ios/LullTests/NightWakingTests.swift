import XCTest
import SwiftData
@testable import Lull

/// A stir is a moment (Home stays asleep; "Stirred at 1:20 AM" with Back asleep), and at night the wake button is Night waking, or
/// Up for the day from 90 min before the morning window. `settled` and `day_start` are the events (ios/API.md).
@MainActor final class NightWakingTests: XCTestCase {
    var cal: Calendar = { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }()
    var clockNow: Date!
    var containers: [ModelContainer] = []
    override func setUp() async throws { Fmt.use24hOverride = false; clockNow = t(2, 10) }
    override func tearDown() async throws { Fmt.use24hOverride = nil }

    /// Times on the night of 11 → 12 December 2026: evening hours are the 11th, morning ones the 12th.
    func t(_ h: Int, _ m: Int = 0) -> Date {
        cal.date(from: DateComponents(year: 2026, month: 12, day: h >= 12 ? 11 : 12, hour: h, minute: m))!
    }
    func ev(_ type: String, _ start: Date, end: Date? = nil, payload: [String: JSONValue] = [:], id: String = UUID().uuidString) -> EventDTO {
        EventDTO(id: id, type: type, start: start, end: end, payload: payload, updatedAt: start)
    }
    func night(open: Bool = true) -> EventDTO { ev(EventKind.sleep, t(19, 30), end: open ? nil : t(2, 10), payload: ["location": "crib"], id: "night") }
    func home(_ events: [EventDTO], now: Date) -> HomeModel { HomeModel.make(events: events, plan: nil, now: now, calendar: cal) }

    // MARK: The events

    func testBackAsleepAndUpForTheDayHaveTheirOwnNamesAndIcons() {
        let settled = ev(EventKind.settled, t(1, 30), payload: ["sleepId": "night"])
        let up = ev(EventKind.dayStart, t(5, 10))
        XCTAssertEqual(EventText.title(settled), "Back asleep")
        XCTAssertEqual(EventText.title(up), "Up for the day")
        XCTAssertEqual(EventText.icon(up), "sun.max.fill")
        XCTAssertEqual(EventText.icon(settled), "moon.zzz")
        XCTAssertEqual(EventText.detail(settled), "")
        XCTAssertEqual(EventText.detail(up), "")
        XCTAssertEqual(HistoryDay.counts([settled, up], day: t(5, 0), allEvents: [settled, up], plan: nil, calendar: cal), "", "not in the day's counts")
    }

    // MARK: A stir is a moment

    func testAStirLeavesHomeAsleep() {
        let h = home([night(), ev(EventKind.stir, t(1, 20), payload: ["level": "stirring"])], now: t(1, 26))
        XCTAssertEqual(h.phase, .asleep, "a stir is a moment, not a mode")
        XCTAssertEqual(h.stirAt, t(1, 20))
        XCTAssertEqual(h.title, "Asleep")
    }

    func testTheStirLineNamesOneTwoOrManyStirs() {
        let s1 = ev(EventKind.stir, t(1, 20)), s2 = ev(EventKind.stir, t(1, 34)), s3 = ev(EventKind.stir, t(1, 48))
        XCTAssertEqual(StirLine.make(events: [night(), s1], now: t(1, 26), calendar: cal)?.text, "Stirred at 1:20 AM")
        XCTAssertEqual(StirLine.make(events: [night(), s1, s2], now: t(1, 40), calendar: cal)?.text, "Stirred at 1:20 and 1:34 AM")
        XCTAssertEqual(StirLine.make(events: [night(), s1, s2, s3], now: t(1, 50), calendar: cal)?.text, "Stirred 3 times, last at 1:48 AM")
        XCTAssertEqual(StirLine.make(events: [night(), s1, s2], now: t(1, 40), calendar: cal)?.lastStir, t(1, 34))
        let noon = ev(EventKind.stir, t(23, 50)), late = ev(EventKind.stir, t(0, 10))
        XCTAssertEqual(StirLine.make(events: [night(), noon, late], now: t(0, 20), calendar: cal)?.text, "Stirred at 11:50 PM and 12:10 AM")
    }

    func testTheStirLineGoesOnceHeIsBackAsleepAfterAnHourOrWhenSomethingElseIsLogged() {
        let s1 = ev(EventKind.stir, t(1, 20))
        XCTAssertNil(StirLine.make(events: [night(), s1, ev(EventKind.settled, t(1, 30))], now: t(1, 40), calendar: cal), "back asleep")
        XCTAssertNil(StirLine.make(events: [night(), s1], now: t(2, 21), calendar: cal), "after about an hour")
        XCTAssertNil(StirLine.make(events: [night(), s1, ev(EventKind.diaper, t(1, 25), payload: ["kind": "wet"])], now: t(1, 30), calendar: cal),
                     "a new event")
        XCTAssertNil(StirLine.make(events: [night(open: false), s1], now: t(2, 20), calendar: cal), "awake: no sleep to go back to")
        // a stir after the settle starts a new line
        XCTAssertEqual(StirLine.make(events: [night(), s1, ev(EventKind.settled, t(1, 30)), ev(EventKind.stir, t(1, 45))], now: t(1, 50),
                                     calendar: cal)?.text, "Stirred at 1:45 AM")
    }

    // MARK: Night waking and Up for the day

    func testTheWakeButtonIsAwakeNightWakingOrUpForTheDay() {
        XCTAssertEqual(WakeKind.of(home(home: [night()], now: t(2, 10)), now: t(2, 10)), .nightWaking)
        XCTAssertEqual(WakeKind.of(home(home: [night()], now: t(3, 29)), now: t(3, 29)), .nightWaking, "until 90 min before 5:00")
        XCTAssertEqual(WakeKind.of(home(home: [night()], now: t(3, 30)), now: t(3, 30)), .upForTheDay)
        let nap = ev(EventKind.sleep, t(13, 0))
        XCTAssertEqual(WakeKind.of(HomeModel.make(events: [nap], plan: nil, now: t(13, 30), calendar: cal), now: t(13, 30)), .awake, "a nap")
        XCTAssertEqual(WakeKind.nightWaking.title, "Night waking")
        XCTAssertEqual(WakeKind.upForTheDay.title, "Up for the day")
    }
    func home(home events: [EventDTO], now: Date) -> HomeModel { home(events, now: now) }

    func testAwakeLateAtNightOffersUpForTheDay() {
        let ended = ev(EventKind.sleep, t(19, 30), end: t(4, 40), id: "night")
        let h = home([ended], now: t(4, 55))
        XCTAssertTrue(h.isNight, "a night waking does not end the night")
        XCTAssertEqual(UpLine.text(h, now: t(4, 55), calendar: cal), "Awake since 4:40 AM. Up for good?")
        let early = ev(EventKind.sleep, t(19, 30), end: t(2, 10), id: "night")
        XCTAssertNil(UpLine.text(home([early], now: t(2, 25)), now: t(2, 25), calendar: cal), "not before the late window")
        XCTAssertNil(UpLine.text(home([night()], now: t(4, 0)), now: t(4, 0), calendar: cal), "asleep: the button says it")
    }

    func testUpForTheDayEndsTheNightAtOnce() {
        let ended = ev(EventKind.sleep, t(19, 30), end: t(4, 40), id: "night")
        XCTAssertTrue(home([ended], now: t(4, 50)).isNight)
        let h = home([ended, ev(EventKind.dayStart, t(4, 45))], now: t(4, 50))
        XCTAssertFalse(h.isNight, "the day starts at Up for the day, without waiting for the plan")
        XCTAssertNil(UpLine.text(h, now: t(4, 50), calendar: cal))
        // and with a plan whose night is still open
        var p = PlanDTO(rows: [], dayStart: nil, createdAt: t(19, 0)); p.night = NightDTO(sleepEventId: "night", startedAt: t(19, 30))
        XCTAssertTrue(HomeModel.make(events: [ended], plan: p, now: t(4, 50), calendar: cal).isNight)
        XCTAssertFalse(HomeModel.make(events: [ended, ev(EventKind.dayStart, t(4, 45))], plan: p, now: t(4, 50), calendar: cal).isNight)
    }

    // MARK: Logging

    func makeStore(offline: Bool = false) throws -> AppStore {
        let mock = MockAPIClient(clock: { self.clockNow }, seed: false)
        mock.calendar = cal; mock.offline = offline
        let c = try LullSchema.container(inMemory: true); containers.append(c)
        let session = SessionStore(useKeychain: false); session.token = "t1"
        let store = AppStore(api: mock, context: c.mainContext, session: session, clock: { self.clockNow }, calendar: cal)
        store.prefs = LogPrefs(defaults: UserDefaults(suiteName: "lull.night.\(UUID().uuidString)")!)
        return store
    }

    func testBackAsleepLogsASettleForTheSleepNotBeforeTheLastStir() throws {
        let store = try makeStore()
        clockNow = t(1, 26)
        let sleep = store.logSleep(start: t(19, 30), end: nil, location: "crib")
        store.logStir(sleepID: sleep.id, at: t(1, 20))
        let s = store.logSettled(at: t(1, 10))
        XCTAssertEqual(s.type, EventKind.settled)
        XCTAssertEqual(s.payload["sleepId"]?.stringValue, sleep.id)
        XCTAssertEqual(s.start, t(1, 20), "not before the last stir")
        XCTAssertEqual(store.logSettled(at: t(1, 40)).start, t(1, 26), "not after now")
        XCTAssertEqual(store.lastSaved?.text, "Back asleep saved")
    }

    func testUpForTheDayEndsTheSleepAndStartsTheDay() throws {
        let store = try makeStore()
        clockNow = t(4, 0)
        let sleep = store.logSleep(start: t(19, 30), end: nil, location: "crib")
        store.upForTheDay(at: t(3, 55))
        XCTAssertEqual(store.event(id: sleep.id)?.end, t(3, 55))
        let up = store.events.filter { $0.type == EventKind.dayStart }
        XCTAssertEqual(up.map(\.start), [t(3, 55)])
        XCTAssertFalse(store.home.isNight)
        // awake already: only the day starts
        let store2 = try makeStore()
        clockNow = t(4, 55)
        _ = store2.logSleep(start: t(19, 30), end: t(4, 40), location: "crib")
        store2.upForTheDay(at: t(4, 50))
        XCTAssertEqual(store2.events.filter { $0.type == EventKind.dayStart }.map(\.start), [t(4, 50)])
        XCTAssertEqual(store2.events.filter { $0.type == EventKind.sleep }.count, 1)
    }

    func testTheWakeNotificationsButtonIsUpForTheDayNearTheMorningLikeTheButton() async throws {
        // 2:10, a night waking: Wake now only ends the sleep
        let early = try makeStore(offline: true)
        clockNow = t(2, 10)
        let s1 = early.logSleep(start: t(19, 30), end: nil, location: "crib")
        await early.handleNotificationAction("WAKING_NOW", category: NudgeCategory.wake, userInfo: ["sleepId": s1.id])
        XCTAssertEqual(early.event(id: s1.id)?.end, t(2, 10))
        XCTAssertTrue(early.events.filter { $0.type == EventKind.dayStart }.isEmpty, "a night waking does not start the day")
        // 3:40, inside the 90 min before 5:00: it is Up for the day, the sleep ended and the day started
        let late = try makeStore(offline: true)
        clockNow = t(3, 40)
        let s2 = late.logSleep(start: t(19, 30), end: nil, location: "crib")
        XCTAssertEqual(WakeKind.of(late.home, now: late.now), .upForTheDay)
        await late.handleNotificationAction("WAKING_NOW", category: NudgeCategory.wake, userInfo: ["sleepId": s2.id])
        XCTAssertEqual(late.event(id: s2.id)?.end, t(3, 40))
        XCTAssertEqual(late.events.filter { $0.type == EventKind.dayStart }.map(\.start), [t(3, 40)])
        XCTAssertFalse(late.home.isNight)
        XCTAssertEqual(late.events.filter { $0.type == EventKind.decision }.first?.payload["choice"]?.stringValue, "waking_now")
        // a nudge about another sleep still does nothing
        let other = try makeStore(offline: true)
        _ = other.logSleep(start: t(19, 30), end: nil, location: "crib")
        await other.handleNotificationAction("WAKING_NOW", category: NudgeCategory.wake, userInfo: ["sleepId": "some-other-sleep"])
        XCTAssertNotNil(other.home.openSleep)
        XCTAssertTrue(other.events.filter { $0.type == EventKind.dayStart }.isEmpty)
    }
}
