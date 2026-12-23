import XCTest
import SwiftData
@testable import Lull

/// LUL-110 round 4: the unlogged-sleep line and the ring's "Awake for" count from the same last wake (the app's own log).
/// The server's `likelyUnloggedSleep` only decides whether the line shows; the time shown is the app's awake-since, else the server's.
@MainActor final class Lul110WakeSourceTests: XCTestCase {
    var cal: Calendar = { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; c.locale = Locale(identifier: "en_US"); return c }()   // locale pinned: the weekday and date words must not follow the machine
    var containers: [ModelContainer] = []
    override func tearDown() { Fmt.use24hOverride = nil }

    private func at(_ h: Int, _ m: Int, day: Int = 8) -> Date { cal.date(from: DateComponents(year: 2026, month: 12, day: day, hour: h, minute: m))! }
    private func makeStore() throws -> AppStore {
        let now = at(14, 10)
        let c = try LullSchema.container(inMemory: true); containers.append(c)
        let session = SessionStore(useKeychain: false); session.token = "t1"
        let mock = MockAPIClient(clock: { now }, seed: false)
        return AppStore(api: mock, context: c.mainContext, session: session, clock: { now }, calendar: cal)
    }
    private func hint(_ store: AppStore, _ t: Date) {
        var plan = PlanDTO(rows: []); plan.likelyUnloggedSleep = LikelyUnloggedSleepDTO(lastWakeAt: t)
        store.applyPlanUpdate(PlanUpdate(plan: plan, statusLine: nil))
    }
    private func shownSince(_ store: AppStore) -> Date? {
        if case .unloggedSleep(let t) = store.planNotice { return t }
        return nil
    }

    func testAPlainLastSleepEndShowsTheRingsAwakeSince() throws {
        let store = try makeStore()
        store.log(EventKind.sleep, start: at(9, 5), end: at(9, 50))
        hint(store, at(9, 50))
        XCTAssertEqual(shownSince(store), at(9, 50))
        XCTAssertEqual(shownSince(store), store.home.since)
    }
    /// A morning logged after the last sleep: both the ring and the LUL-110 line count from the later `day_start` (LUL-126).
    func testADayStartAfterTheLastSleepShowsTheRingsAwakeSince() throws {
        let store = try makeStore()
        store.log(EventKind.sleep, start: at(6, 20), end: at(7, 25))
        store.log(EventKind.dayStart, start: at(8, 5))
        hint(store, at(8, 5))
        XCTAssertEqual(store.home.since, at(8, 5))
        XCTAssertEqual(shownSince(store), at(8, 5))
    }
    func testASleepLoggedHereButNotInThePlanStillHidesTheLine() throws {
        let store = try makeStore()
        store.log(EventKind.sleep, start: at(7, 0), end: at(7, 45))
        hint(store, at(7, 45))
        XCTAssertNotNil(store.planNotice)
        store.log(EventKind.sleep, start: at(10, 15), end: at(11, 0))
        XCTAssertNil(store.planNotice)
    }
    func testTheServersWakeDiffersFromTheLocalLogTheLocalTimeShows() throws {
        let store = try makeStore()
        store.log(EventKind.sleep, start: at(5, 30), end: at(6, 55))
        hint(store, at(9, 35))
        XCTAssertEqual(shownSince(store), at(6, 55))
        Fmt.use24hOverride = false
        XCTAssertEqual(store.planNotice?.text(calendar: cal, now: at(14, 10)), "No sleep logged since 6:55 AM. Log a nap ›")
        XCTAssertEqual(store.planNotice?.accessibilityLabel(calendar: cal, now: at(14, 10)), "No sleep logged since 6:55 AM")
    }
    func testNoLocalWakeShowsTheServersTime() throws {
        let store = try makeStore()
        hint(store, at(9, 35))
        XCTAssertFalse(store.home.sinceKnown)
        XCTAssertEqual(shownSince(store), at(9, 35))
    }
    func testADeletedLocalSleepDoesNotSetTheTime() throws {
        let store = try makeStore()
        store.log(EventKind.sleep, start: at(5, 30), end: at(6, 55))
        let e = store.log(EventKind.sleep, start: at(7, 10), end: at(7, 40))
        hint(store, at(9, 35))
        XCTAssertTrue(store.delete(id: e.id))
        XCTAssertEqual(shownSince(store), at(6, 55))
    }
    func testYesterdayAtStillReadsFromTheLocalWake() throws {
        let store = try makeStore()
        store.log(EventKind.sleep, start: at(19, 15, day: 7), end: at(20, 25, day: 7))
        hint(store, at(21, 5, day: 7))
        Fmt.use24hOverride = false
        XCTAssertEqual(store.planNotice?.text(calendar: cal, now: at(14, 10)), "No sleep logged since yesterday at 8:25 PM. Log a sleep ›")
    }
    /// The server's age-out still decides whether the line shows, whatever the local log says.
    func testTheServersAgeOutStillHidesTheLine() throws {
        let store = try makeStore()
        store.log(EventKind.sleep, start: at(5, 30), end: at(6, 55))
        hint(store, at(14, 10).addingTimeInterval(-25 * 3600))
        XCTAssertNil(store.planNotice)
    }
    // MARK: round 5

    /// The example: the last sleep ended the day before yesterday at 8:00 PM, nothing logged since locally, server hint at 7:00 today.
    func testADayBeforeYesterdayWakeNamesItsWeekday() throws {
        let store = try makeStore()
        store.log(EventKind.sleep, start: at(18, 30, day: 6), end: at(20, 0, day: 6))
        hint(store, at(7, 0))
        XCTAssertEqual(shownSince(store), at(20, 0, day: 6))
        Fmt.use24hOverride = false
        let n = try XCTUnwrap(store.planNotice)
        XCTAssertEqual(n.text(calendar: cal, now: at(14, 10)), "No sleep logged since Sun at 8:00 PM. Log a sleep ›")
        XCTAssertEqual(n.accessibilityLabel(calendar: cal, now: at(14, 10)), "No sleep logged since Sun at 8:00 PM")
    }
    /// 60 s tolerance: within it the server's time stays, beyond it the local one shows.
    func testALocalWake30SecondsFromTheServersShowsTheServersTime() throws {
        let store = try makeStore()
        store.log(EventKind.sleep, start: at(8, 0), end: at(9, 0).addingTimeInterval(-30))
        hint(store, at(9, 0))
        XCTAssertEqual(shownSince(store), at(9, 0))
    }
    func testALocalWake61SecondsFromTheServersShowsTheLocalTime() throws {
        let store = try makeStore()
        store.log(EventKind.sleep, start: at(8, 0), end: at(9, 0).addingTimeInterval(-61))
        hint(store, at(9, 0))
        XCTAssertEqual(shownSince(store), at(9, 0).addingTimeInterval(-61))
    }
    /// With no sleep ended here, the plan's dayStart is the ring's awake-since, so it is the line's time.
    func testThePlansDayStartIsTheSourceWhenNoSleepEndedHere() throws {
        let store = try makeStore()
        var plan = PlanDTO(rows: [], dayStart: at(6, 30))
        plan.likelyUnloggedSleep = LikelyUnloggedSleepDTO(lastWakeAt: at(9, 35))
        store.applyPlanUpdate(PlanUpdate(plan: plan, statusLine: nil))
        XCTAssertEqual(store.home.since, at(6, 30))
        XCTAssertEqual(shownSince(store), at(6, 30))
    }
    /// A dayStart after now is not a wake yet (since <= now): the server's lastWakeAt shows.
    func testAFuturePlanDayStartFallsBackToTheServersWake() throws {
        let store = try makeStore()
        var plan = PlanDTO(rows: [], dayStart: at(16, 0))
        plan.likelyUnloggedSleep = LikelyUnloggedSleepDTO(lastWakeAt: at(9, 35))
        store.applyPlanUpdate(PlanUpdate(plan: plan, statusLine: nil))
        XCTAssertGreaterThan(store.home.since, at(14, 10))
        XCTAssertEqual(shownSince(store), at(9, 35))
    }

    /// The mock behind LULL_UNLOGGED_SLEEP=1: the last sleep left in its log ends at the plan's `lastWakeAt`, so the ring and the line agree.
    func testTheMocksLogEndsAtTheWakeItSaysInThePlan() {
        let now = at(14, 10), t = now.addingTimeInterval(-5.5 * 3600)
        let mock = MockAPIClient(clock: { now })
        mock.dropSleeps(endingAfter: t); mock.logWake(at: t)
        let ends = mock.events.values.filter { $0.type == EventKind.sleep }.compactMap(\.endAt)
        XCTAssertEqual(ends.max(), t)
        XCTAssertFalse(mock.events.values.contains { $0.type == EventKind.sleep && $0.endAt == nil })
    }

    // MARK: LUL-126: last wake counts from a later `day_start` across Home, LUL-110, Live Activity, Widget and Watch

    private func makeStore(now: Date) throws -> AppStore {
        let c = try LullSchema.container(inMemory: true); containers.append(c)
        let session = SessionStore(useKeychain: false); session.token = "t1"
        let mock = MockAPIClient(clock: { now }, seed: false)
        return AppStore(api: mock, context: c.mainContext, session: session, clock: { now }, calendar: cal)
    }

    private func assertAllFourSurfacesCountFrom(_ expected: Date, events: [EventDTO], now: Date, store: AppStore,
                                                file: StaticString = #filePath, line: UInt = #line) throws {
        let nap = PlanRow(id: "nap-1", kind: PlanKind.nap, earliest: now.addingTimeInterval(20 * 60),
                          likely: now.addingTimeInterval(35 * 60), latest: now.addingTimeInterval(50 * 60),
                          gradient: Gradient(cueFrom: now.addingTimeInterval(20 * 60), idealDown: now.addingTimeInterval(35 * 60),
                                             mustDownBy: now.addingTimeInterval(50 * 60)))
        let plan = PlanDTO(rows: [nap], dayStart: nil, createdAt: at(4, 0))

        // 1. Home ring ("Awake for" / `since`)
        let home = HomeModel.make(events: events, plan: plan, now: now, calendar: cal)
        XCTAssertEqual(home.phase, .awake, file: file, line: line)
        XCTAssertTrue(home.sinceKnown, file: file, line: line)
        XCTAssertEqual(home.since, expected, "Home ring should count from expected wake", file: file, line: line)

        // 2. Live Activity projection (`lastWake` + `awakeSinceAt`)
        XCTAssertEqual(LiveActivityProjection.lastWake(events, now: now), expected, "LiveActivityProjection.lastWake", file: file, line: line)
        let laInput = LiveActivityProjection.Input(babyName: "Milo", colorIndex: 0, babyCount: 1, dreamFeedOn: false,
                                                   plan: plan, events: events, now: now, isNight: false, nightStartedAt: nil)
        let laState = try XCTUnwrap(LiveActivityProjection.project(laInput), file: file, line: line)
        XCTAssertEqual(laState.awakeSinceAt, floor(expected.timeIntervalSince1970), "Live Activity awakeSinceAt", file: file, line: line)

        // 3. Widget snapshot + Watch ring / complication snapshot
        let baby = BabyDTO(id: "9b1d2c3e-0000-4000-8000-0000000000b1", name: "Milo", birthDate: nil, dueDate: nil, feedingTypes: [])
        let widget = WidgetSnapshotBuilder.baby(info: baby, colorIndex: 0, events: events, plan: plan, now: now, calendar: cal)
        XCTAssertEqual(widget.startedAt, floor(expected.timeIntervalSince1970), "WidgetSnapshotBuilder startedAt", file: file, line: line)

        let watchPlain = WatchNowState.compute(events: events, plan: nil, now: now)
        XCTAssertEqual(watchPlain.clock, .countUp(from: expected), "Watch ring awake count-up", file: file, line: line)
        let watchSoon = WatchNowState.compute(events: events, plan: plan, now: now)
        XCTAssertEqual(watchSoon.elapsedSince, expected, "Watch elapsedSince", file: file, line: line)
        let comp = try XCTUnwrap(ComplicationPayloadBuilder.entry(.init(id: baby.id, name: "Milo", events: events, plan: plan),
                                                                  now: now, isFree: false), file: file, line: line)
        XCTAssertEqual(comp.snapshot.elapsedSince, expected, "Watch complication snapshot elapsedSince", file: file, line: line)

        // 4. LUL-110 "No sleep logged since …" line
        XCTAssertEqual(store.home.since, expected, "AppStore home.since", file: file, line: line)
        XCTAssertEqual(shownSince(store), expected, "LUL-110 line since", file: file, line: line)
    }

    func testLul126LaterDayStartMovesLastWakeOnAllFourSurfaces() throws {
        let now = at(12, 30)
        let sleepEnd = at(5, 10)
        let dayStart = at(6, 30)   // 80 min later
        let store = try makeStore(now: now)
        let s = store.log(EventKind.sleep, start: at(20, 0, day: 7), end: sleepEnd)
        let d = store.log(EventKind.dayStart, start: dayStart, end: dayStart)
        hint(store, sleepEnd)   // even if server hint still names 5:10 AM before re-plan, local wake is 6:30 AM
        try assertAllFourSurfacesCountFrom(dayStart, events: [s, d], now: now, store: store)
        Fmt.use24hOverride = false
        XCTAssertEqual(store.planNotice?.accessibilityLabel(calendar: cal, now: now), "No sleep logged since 6:30 AM")
    }

    func testLul126WithoutDayStartCountsFromSleepEndUnchanged() throws {
        let now = at(12, 30)
        let sleepEnd = at(5, 10)
        let store = try makeStore(now: now)
        let s = store.log(EventKind.sleep, start: at(20, 0, day: 7), end: sleepEnd)
        hint(store, sleepEnd)
        try assertAllFourSurfacesCountFrom(sleepEnd, events: [s], now: now, store: store)
    }

    func testLul126DayStartBeforeSleepEndCountsFromSleepEnd() throws {
        let now = at(12, 30)
        let earlyDayStart = at(4, 30)
        let sleepEnd = at(5, 10)
        let store = try makeStore(now: now)
        let d = store.log(EventKind.dayStart, start: earlyDayStart, end: earlyDayStart)
        let s = store.log(EventKind.sleep, start: at(4, 40), end: sleepEnd)
        hint(store, sleepEnd)
        try assertAllFourSurfacesCountFrom(sleepEnd, events: [d, s], now: now, store: store)
    }

    func testLul126DeletedDayStartAfterSleepEndIsIgnored() throws {
        let now = at(12, 30)
        let sleepEnd = at(5, 10)
        let dayStart = at(6, 30)
        let store = try makeStore(now: now)
        let s = store.log(EventKind.sleep, start: at(20, 0, day: 7), end: sleepEnd)
        var d = store.log(EventKind.dayStart, start: dayStart, end: dayStart)
        XCTAssertTrue(store.delete(id: d.id))
        d.deletedAt = at(6, 35)
        hint(store, dayStart)   // even if server hint was stale at 6:30, deleted local day_start falls back to 5:10
        try assertAllFourSurfacesCountFrom(sleepEnd, events: [s, d], now: now, store: store)
    }

    func testLul126FutureDayStartIsIgnoredAndLul156NightRuleIsUnchanged() throws {
        let now = at(12, 30)
        let sleepEnd = at(5, 10)
        let futureDayStart = at(13, 0)
        let s = EventDTO(id: "s1", type: EventKind.sleep, start: at(20, 0, day: 7), end: sleepEnd, updatedAt: sleepEnd)
        let future = EventDTO(id: "d-future", type: EventKind.dayStart, start: futureDayStart, end: futureDayStart, updatedAt: now)
        XCTAssertEqual(HomeModel.make(events: [s, future], plan: nil, now: now, calendar: cal).since, sleepEnd)
        XCTAssertEqual(LiveActivityProjection.lastWake([s, future], now: now), sleepEnd)
        // LUL-156 free-tier NightSleepRule classification stays untouched
        let shortEvening = EventDTO(id: "se", type: EventKind.sleep, start: at(18, 30), end: at(19, 15), updatedAt: at(19, 15))
        XCTAssertFalse(NightSleepRule.isFinishedNight(shortEvening, in: [shortEvening], calendar: cal))
        let longEvening = EventDTO(id: "le", type: EventKind.sleep, start: at(18, 30), end: at(20, 0), updatedAt: at(20, 0))
        XCTAssertTrue(NightSleepRule.isFinishedNight(longEvening, in: [longEvening], calendar: cal))
    }
}
