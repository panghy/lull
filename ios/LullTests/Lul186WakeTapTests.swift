import XCTest
import SwiftData
@testable import Lull

/// LUL-186: the Home timeline's "Woke up" row opens one Woke up card that moves every event behind the wake-up together (the
/// `day_start` and the night sleep's end that Up for the day writes at the same minute), so the list, the ring and the plan all move.
/// Case a: a live `day_start` within 60 s of the row's time. Case b: only an ended sleep ending within 60 s. Case c: only the plan's
/// day start (tappable by day; a plain row at night).
@MainActor final class Lul186WakeTapTests: XCTestCase {
    var cal: Calendar = { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }()
    let baby = BabyRef(name: "Arden", pronoun: .he)
    static var containers: [ModelContainer] = []
    var clockNow = Date()

    override func setUp() { Fmt.use24hOverride = false }
    override func tearDown() { Fmt.use24hOverride = nil }

    func t(_ h: Int, _ m: Int = 0, _ s: Int = 0, day: Int = 11) -> Date {
        cal.date(from: DateComponents(year: 2026, month: 12, day: day, hour: h, minute: m, second: s))!
    }

    func sleep(_ id: String, _ start: Date, _ end: Date?, deleted: Bool = false) -> EventDTO {
        EventDTO(id: id, type: EventKind.sleep, start: start, end: end, payload: ["location": "crib"], updatedAt: end ?? start, deleted: deleted)
    }

    func dayStart(_ id: String, _ at: Date, deleted: Bool = false) -> EventDTO {
        EventDTO(id: id, type: EventKind.dayStart, start: at, end: at, payload: [:], updatedAt: at, deleted: deleted)
    }

    /// The day's plan: up at `wake`, a nap at 2:55 PM, bedtime at 7 PM.
    func plan(wake: Date?, bedtime: Date? = nil) -> PlanDTO {
        let nap = PlanRow(id: "n2", kind: PlanKind.nap, earliest: t(14, 40), likely: t(14, 55), latest: t(15, 10), why: "Wake window.")
        let bed = bedtime ?? t(19, 0)
        let bedRow = PlanRow(id: "bed", kind: PlanKind.bedtime, earliest: bed.addingTimeInterval(-900), likely: bed, latest: bed.addingTimeInterval(1200),
                             why: "Bedtime.")
        return PlanDTO(rows: [nap, bedRow], dayStart: wake, createdAt: t(6, 0))
    }

    func wakeRow(_ sections: [TodayTimeline.Section], in id: TodayTimeline.Section.ID? = nil) -> TodayTimeline.Entry? {
        sections.filter { id == nil || $0.id == id }.flatMap(\.entries).first { $0.id == "wake" }
    }

    func makeStore() throws -> AppStore {
        let mock = MockAPIClient(clock: { self.clockNow }, seed: false)
        mock.calendar = cal
        let c = try LullSchema.container(inMemory: true); Self.containers.append(c)
        let session = SessionStore(useKeychain: false); session.token = "t1"
        let store = AppStore(api: mock, context: c.mainContext, session: session, clock: { self.clockNow }, calendar: cal)
        store.prefs = LogPrefs(defaults: UserDefaults(suiteName: "lull.lul186.\(UUID().uuidString)")!)
        return store
    }

    /// The store's Woke up row, as the timeline draws it.
    func storeWakeRow(_ store: AppStore) -> TodayTimeline.Entry? {
        wakeRow(TodayTimeline.sections(events: store.events, plan: store.plan, now: store.now, calendar: cal, baby: baby))
    }

    func wakeTarget(_ store: AppStore, file: StaticString = #filePath, line: UInt = #line) throws -> WakeUpTarget {
        let row = try XCTUnwrap(storeWakeRow(store), "the Woke up row", file: file, line: line)
        return try XCTUnwrap(row.tapTarget?.wakeUp, "the row opens the Woke up card", file: file, line: line)
    }

    // MARK: 1. Case a

    func testCaseADayStartAtTheRowsTimeGivesATappableRowWithTheHint() throws {
        let events = [dayStart("ds", t(7, 5)), sleep("nap1", t(9, 0), t(10, 0))]
        let s = TodayTimeline.sections(events: events, plan: plan(wake: t(7, 5)), now: t(13, 20), calendar: cal, baby: baby)
        let wake = try XCTUnwrap(wakeRow(s, in: .earlier))
        XCTAssertEqual(wake.title, "Woke up"); XCTAssertEqual(wake.detail, "7:05 AM")
        XCTAssertEqual(wake.tapTarget, .wakeUp(dayStartID: "ds", sleepIDs: [], at: t(7, 5)))
        XCTAssertTrue(wake.isTappable)
        XCTAssertEqual(wake.eventIDs, [], "the card opens from the tap target, not the plain editor")
        XCTAssertEqual(wake.accessibilityHint, "Opens the wake-up time to change it")
        XCTAssertEqual(wake.symbol, .wake)
        XCTAssertEqual(s.first { $0.id == .earlier }?.entries.last?.id, "wake", "still last among equals")
        // the card's words
        XCTAssertEqual(WakeUpText.title(baby), "When did Arden wake up?")
        XCTAssertEqual(WakeUpText.title(.they), "When did they wake up?")
        XCTAssertEqual(WakeUpText.title(BabyRef(name: nil, pronoun: .she)), "When did she wake up?")
        XCTAssertEqual(WakeUpText.hint, "Lull re-plans the day from this time.")
        XCTAssertEqual(WakeUpText.saved, "Wake-up saved")
        XCTAssertEqual(WakeUpText.action(t(6, 40), calendar: cal), "Save · 6:40 AM")
    }

    // MARK: 2. The Up for the day pair

    func testTheUpForTheDayPairGivesBothIDs() throws {
        let events = [sleep("night", t(19, 30, day: 10), t(7, 5)), dayStart("ds", t(7, 5))]
        let s = TodayTimeline.sections(events: events, plan: plan(wake: t(7, 5)), now: t(13, 20), calendar: cal, baby: baby)
        let wake = try XCTUnwrap(wakeRow(s))
        XCTAssertEqual(wake.tapTarget, .wakeUp(dayStartID: "ds", sleepIDs: ["night"], at: t(7, 5)))
        XCTAssertEqual(wake.accessibilityHint, "Opens the wake-up time to change it")
        // a sleep ending 30 s off (the minute Up for the day rounded to) is still part of the pair
        let close = [sleep("night", t(19, 30, day: 10), t(7, 5, 30)), dayStart("ds", t(7, 5))]
        let s2 = TodayTimeline.sections(events: close, plan: plan(wake: t(7, 5)), now: t(13, 20), calendar: cal, baby: baby)
        XCTAssertEqual(wakeRow(s2)?.tapTarget, .wakeUp(dayStartID: "ds", sleepIDs: ["night"], at: t(7, 5)))
        // two day_starts within 60 s: the latest, deterministically
        let two = [dayStart("ds-a", t(7, 4, 30)), dayStart("ds-b", t(7, 5, 30))]
        let s3 = TodayTimeline.sections(events: two, plan: plan(wake: t(7, 5)), now: t(13, 20), calendar: cal, baby: baby)
        XCTAssertEqual(wakeRow(s3)?.tapTarget, .wakeUp(dayStartID: "ds-b", sleepIDs: [], at: t(7, 5)))
    }

    // MARK: 3. Case b

    func testCaseBOnlyAnEndedNightSleepGivesItsSleepID() throws {
        let events = [sleep("night", t(19, 30, day: 10), t(7, 5))]
        let withPlan = TodayTimeline.sections(events: events, plan: plan(wake: t(7, 5)), now: t(13, 20), calendar: cal, baby: baby)
        XCTAssertEqual(wakeRow(withPlan)?.tapTarget, .wakeUp(dayStartID: nil, sleepIDs: ["night"], at: t(7, 5)))
        XCTAssertEqual(wakeRow(withPlan)?.accessibilityHint, "Opens the wake-up time to change it")
        // no plan (the free tier): the row's time is the sleep's end, and the sleep is behind it
        let noPlan = TodayTimeline.sections(events: events, plan: nil, now: t(13, 20), calendar: cal, baby: baby)
        XCTAssertEqual(wakeRow(noPlan)?.tapTarget, .wakeUp(dayStartID: nil, sleepIDs: ["night"], at: t(7, 5)))
    }

    // MARK: 4. Case c

    func testCaseCIsTappableByDayAndAPlainRowInTheNightTimeDaySection() throws {
        // by day: nothing logged on the phone, only the plan's day start
        let day = TodayTimeline.sections(events: [], plan: plan(wake: t(6, 50)), now: t(14, 10), calendar: cal, baby: baby)
        let byDay = try XCTUnwrap(wakeRow(day, in: .earlier))
        XCTAssertEqual(byDay.tapTarget, .wakeUp(dayStartID: nil, sleepIDs: [], at: t(6, 50)))
        XCTAssertTrue(byDay.isTappable)
        XCTAssertEqual(byDay.accessibilityHint, "Opens the wake-up time to change it")

        // at night, before midnight: "Earlier today" under "Earlier tonight"
        let night = sleep("night", t(19, 15), nil)
        let evening = TodayTimeline.sections(events: [night], plan: plan(wake: t(6, 50)), now: t(21, 0), calendar: cal, baby: baby)
        let beforeMidnight = try XCTUnwrap(evening.first { $0.id == .day })
        XCTAssertEqual(beforeMidnight.title, "Earlier today")
        let plainEvening = try XCTUnwrap(wakeRow(evening, in: .day))
        XCTAssertNil(plainEvening.tapTarget); XCTAssertEqual(plainEvening.eventIDs, [])
        XCTAssertFalse(plainEvening.isTappable); XCTAssertNil(plainEvening.accessibilityHint)
        XCTAssertEqual(plainEvening.detail, "6:50 AM")

        // after midnight: "Yesterday"
        let late = TodayTimeline.sections(events: [night], plan: plan(wake: t(6, 50)), now: t(1, 0, day: 12), calendar: cal, baby: baby)
        XCTAssertEqual(late.first { $0.id == .day }?.title, "Yesterday")
        let plainLate = try XCTUnwrap(wakeRow(late, in: .day))
        XCTAssertNil(plainLate.tapTarget); XCTAssertFalse(plainLate.isTappable); XCTAssertNil(plainLate.accessibilityHint)

        // cases a and b still open the card at night: they edit events that exist
        let caseA = TodayTimeline.sections(events: [night, dayStart("ds", t(6, 50))], plan: plan(wake: t(6, 50)), now: t(1, 0, day: 12),
                                           calendar: cal, baby: baby)
        XCTAssertEqual(wakeRow(caseA, in: .day)?.tapTarget, .wakeUp(dayStartID: "ds", sleepIDs: [], at: t(6, 50)))
        XCTAssertEqual(wakeRow(caseA, in: .day)?.accessibilityHint, "Opens the wake-up time to change it")
        let caseB = TodayTimeline.sections(events: [night, sleep("lastnight", t(19, 30, day: 10), t(6, 50))], plan: plan(wake: t(6, 50)),
                                           now: t(21, 0), calendar: cal, baby: baby)
        XCTAssertEqual(wakeRow(caseB, in: .day)?.tapTarget, .wakeUp(dayStartID: nil, sleepIDs: ["lastnight"], at: t(6, 50)))
    }

    // MARK: 5. Tolerance and deleted events

    func testSixtySecondsLinksSixtyOneDoesNotAndDeletedEventsAreIgnored() throws {
        func target(_ events: [EventDTO]) -> TodayTimeline.Entry.TapTarget? {
            wakeRow(TodayTimeline.sections(events: events, plan: plan(wake: t(7, 5)), now: t(13, 20), calendar: cal, baby: baby))?.tapTarget
        }
        XCTAssertEqual(target([dayStart("ds", t(7, 6, 0))]), .wakeUp(dayStartID: "ds", sleepIDs: [], at: t(7, 5)), "60 s links")
        XCTAssertEqual(target([dayStart("ds", t(7, 4, 0))]), .wakeUp(dayStartID: "ds", sleepIDs: [], at: t(7, 5)), "60 s before links")
        XCTAssertEqual(target([dayStart("ds", t(7, 6, 1))]), .wakeUp(dayStartID: nil, sleepIDs: [], at: t(7, 5)), "61 s does not (plan only)")
        XCTAssertEqual(target([sleep("night", t(19, 30, day: 10), t(7, 6, 0))]),
                       .wakeUp(dayStartID: nil, sleepIDs: ["night"], at: t(7, 5)), "a sleep end 60 s off links")
        XCTAssertEqual(target([sleep("night", t(19, 30, day: 10), t(7, 3, 59))]),
                       .wakeUp(dayStartID: nil, sleepIDs: [], at: t(7, 5)), "a sleep end 61 s off does not")
        XCTAssertEqual(target([dayStart("ds", t(7, 5), deleted: true), sleep("night", t(19, 30, day: 10), t(7, 5), deleted: true)]),
                       .wakeUp(dayStartID: nil, sleepIDs: [], at: t(7, 5)), "deleted events are ignored")
        // an open sleep never backs the wake-up
        XCTAssertEqual(target([sleep("open", t(7, 5), nil)])?.wakeUp?.sleepIDs, [])
    }

    // MARK: 6. Save moves both, and everything shows it at once

    func testAdjustingThePairMovesBothAndEverythingShowsTheNewTimeBeforeAnyServerReply() throws {
        let store = try makeStore()
        clockNow = t(10, 0)
        _ = store.logSleep(start: t(19, 30, day: 10), end: t(6, 50), location: "crib")
        store.log(EventKind.dayStart, start: t(6, 50), end: t(6, 50))
        store.setPlanForTesting(plan(wake: t(6, 50)))
        let target = try wakeTarget(store)
        XCTAssertNotNil(target.dayStartID); XCTAssertEqual(target.sleepIDs.count, 1)

        XCTAssertTrue(store.adjustWakeUp(target, to: t(6, 40)))
        let night = try XCTUnwrap(store.event(id: target.sleepIDs[0]))
        let up = try XCTUnwrap(store.event(id: try XCTUnwrap(target.dayStartID)))
        XCTAssertEqual(night.end, t(6, 40)); XCTAssertEqual(night.start, t(19, 30, day: 10))
        XCTAssertEqual(up.start, t(6, 40)); XCTAssertEqual(up.end, t(6, 40))
        XCTAssertEqual(store.events.filter { $0.type == EventKind.dayStart }.count, 1, "nothing new is logged")
        // the phone moves at once: the plan's day start, the ring's start, the Woke up row and Awake since
        XCTAssertEqual(store.plan?.dayStart, t(6, 40))
        XCTAssertEqual(DayRingGeometry.make(events: store.events, plan: store.plan, now: store.now, calendar: cal).start, t(6, 40))
        XCTAssertEqual(storeWakeRow(store)?.time, t(6, 40)); XCTAssertEqual(storeWakeRow(store)?.detail, "6:40 AM")
        XCTAssertEqual(store.home.since, t(6, 40))
        XCTAssertEqual(store.lastSaved?.text, "Wake-up saved")
    }

    // MARK: 11. Case c with a sleep still open

    func testCaseCEndsASleepStillOpenSinceBeforeTheNewTimeAndUndoReopensIt() throws {
        // by day: a nap open since 10:00, and a wake-up only the plan knows (11:00) after it began
        let store = try makeStore()
        clockNow = t(11, 30)
        _ = store.logSleep(start: t(10, 0), end: nil, location: "crib")
        store.setPlanForTesting(plan(wake: t(11, 0)))
        let open = try XCTUnwrap(store.home.openSleep)
        XCTAssertFalse(DayRingGeometry.make(events: store.events, plan: store.plan, now: store.now, calendar: cal).isNight)
        let target = WakeUpTarget(dayStartID: nil, sleepIDs: [], at: t(11, 0))
        XCTAssertTrue(target.isPlanOnly)
        let limits = WakeUpLimits.make(target, events: store.events, plan: store.plan, now: store.now, calendar: cal)
        XCTAssertEqual(limits.earliest, t(10, 1), "a minute after the open sleep began")
        XCTAssertNil(limits.refusal(t(10, 40), target: target, events: store.events, calendar: cal), "case c may end the open sleep")

        XCTAssertTrue(store.adjustWakeUp(target, to: t(10, 40)))
        XCTAssertEqual(store.event(id: open.id)?.end, t(10, 40), "the open sleep ends at the new time")
        XCTAssertNil(store.home.openSleep)
        let ups = store.events.filter { $0.type == EventKind.dayStart && !$0.deleted }
        XCTAssertEqual(ups.map(\.start), [t(10, 40)], "one day_start")
        XCTAssertEqual(store.plan?.dayStart, t(10, 40))

        store.undoLastSaved()
        XCTAssertNotNil(store.event(id: open.id), "the sleep is still there")
        XCTAssertNil(store.event(id: open.id)?.end, "Undo reopens the sleep")
        XCTAssertEqual(store.event(id: open.id)?.start, t(10, 0))
        XCTAssertEqual(store.home.openSleep?.id, open.id)
        XCTAssertEqual(store.events.filter { $0.type == EventKind.dayStart && !$0.deleted }.count, 0, "the logged day_start is gone")
        XCTAssertEqual(store.plan?.dayStart, t(11, 0), "the plan's day start is back")
    }

    // MARK: 10. No plan (the free tier)

    func testWithNoPlanMovingTheSleepEndMovesTheRowAndTheRingAtOnceAndThePlanStepIsANoOp() throws {
        let free = try makeStore()
        clockNow = t(10, 0)
        _ = free.logSleep(start: t(19, 30, day: 10), end: t(6, 50), location: "crib")
        XCTAssertNil(free.plan, "no plan on the free tier")
        let target = try wakeTarget(free)
        XCTAssertEqual(target.sleepIDs.count, 1); XCTAssertNil(target.dayStartID, "case b: only the sleep end")
        XCTAssertEqual(storeWakeRow(free)?.time, t(6, 50))

        XCTAssertTrue(free.adjustWakeUp(target, to: t(6, 35)))
        XCTAssertNil(free.plan, "the optimistic plan.dayStart step is a no-op without a plan")
        XCTAssertEqual(free.event(id: target.sleepIDs[0])?.end, t(6, 35), "the sleep end moved")
        XCTAssertEqual(free.events.filter { $0.type == EventKind.dayStart }.count, 0, "nothing new is logged")
        XCTAssertEqual(storeWakeRow(free)?.time, t(6, 35), "the Woke up row moves at once")
        XCTAssertEqual(storeWakeRow(free)?.detail, "6:35 AM")
        XCTAssertEqual(DayRingGeometry.make(events: free.events, plan: free.plan, now: free.now, calendar: cal).start, t(6, 35),
                       "the ring's start moves at once")
        XCTAssertEqual(free.home.since, t(6, 35))

        // and Undo puts it back, still with no plan
        free.undoLastSaved()
        XCTAssertNil(free.plan)
        XCTAssertEqual(free.event(id: target.sleepIDs[0])?.end, t(6, 50))
        XCTAssertEqual(storeWakeRow(free)?.time, t(6, 50))
    }

    // MARK: 7. Limits

    func testLimitsRefuseOrClampBeforeTheSleepAfterNowIntoTheNextNapAndAtNightAfterTheNightStart() throws {
        let store = try makeStore()
        clockNow = t(10, 0)
        _ = store.logSleep(start: t(19, 30, day: 10), end: t(6, 50), location: "crib")
        store.log(EventKind.dayStart, start: t(6, 50), end: t(6, 50))
        _ = store.logSleep(start: t(8, 30), end: t(9, 15), location: "crib")
        store.setPlanForTesting(plan(wake: t(6, 50)))
        let target = try wakeTarget(store)
        let limits = WakeUpLimits.make(target, events: store.events, plan: store.plan, now: store.now, calendar: cal)
        XCTAssertEqual(limits.earliest, t(19, 31, day: 10), "the backing sleep's start + 1 min")
        XCTAssertEqual(limits.latest, t(8, 29), "the next nap's start - 1 min")
        XCTAssertNotNil(limits.refusal(t(19, 30, day: 10), target: target, events: store.events, calendar: cal), "before the sleep start + 1 min")
        XCTAssertNil(limits.refusal(t(19, 31, day: 10), target: target, events: store.events, calendar: cal))
        XCTAssertNil(limits.refusal(t(8, 29), target: target, events: store.events, calendar: cal))
        XCTAssertNotNil(limits.refusal(t(8, 45), target: target, events: store.events, calendar: cal), "into the next nap")
        XCTAssertNotNil(limits.refusal(t(10, 5), target: target, events: store.events, calendar: cal), "after now")
        XCTAssertFalse(store.adjustWakeUp(target, to: t(8, 45)), "the store refuses it too")
        XCTAssertFalse(store.adjustWakeUp(target, to: t(19, 0, day: 10)))
        XCTAssertEqual(store.event(id: target.sleepIDs[0])?.end, t(6, 50), "nothing moved")
        XCTAssertEqual(store.plan?.dayStart, t(6, 50))
        // the time control clamps to the same limits (its cap is the latest, its floor the earliest)
        var sel = TimeSelection(value: t(6, 50), now: limits.latest, earliest: limits.earliest, calendar: cal)
        sel.nudge(240); XCTAssertEqual(sel.value, t(8, 29))
        sel.pick(t(19, 0, day: 10)); XCTAssertEqual(sel.value, t(19, 31, day: 10))

        // no next nap: the latest is now
        let byDay = try makeStore()
        _ = byDay.logSleep(start: t(19, 30, day: 10), end: t(6, 50), location: "crib")
        byDay.setPlanForTesting(plan(wake: t(6, 50)))
        let bt = try wakeTarget(byDay)
        let bl = WakeUpLimits.make(bt, events: byDay.events, plan: byDay.plan, now: byDay.now, calendar: cal)
        XCTAssertEqual(bl.latest, t(10, 0))
        XCTAssertNotNil(bl.refusal(t(10, 1), target: bt, events: byDay.events, calendar: cal), "after now")

        // case c by day: the earliest is the end of the last sleep before the wake-up, else the day's midnight
        let planOnly = WakeUpTarget(dayStartID: nil, sleepIDs: [], at: t(6, 50))
        XCTAssertEqual(WakeUpLimits.make(planOnly, events: [], plan: plan(wake: t(6, 50)), now: t(10, 0), calendar: cal).earliest, t(0, 0))
        let early = [sleep("early", t(5, 0), t(5, 40))]
        XCTAssertEqual(WakeUpLimits.make(planOnly, events: early, plan: plan(wake: t(6, 50)), now: t(10, 0), calendar: cal).earliest, t(5, 40))

        // at night: not after the night began (the ring's start, the 7 PM bedtime) - 1 min
        let night = try makeStore()
        clockNow = t(21, 0)
        night.log(EventKind.dayStart, start: t(6, 50), end: t(6, 50))
        _ = night.logSleep(start: t(19, 15), end: nil, location: "crib")
        night.setPlanForTesting(plan(wake: t(6, 50), bedtime: t(19, 0)))
        XCTAssertTrue(DayRingGeometry.make(events: night.events, plan: night.plan, now: night.now, calendar: cal).isNight)
        let nt = try XCTUnwrap(wakeRow(TodayTimeline.sections(events: night.events, plan: night.plan, now: night.now, calendar: cal, baby: baby),
                                       in: .day)?.tapTarget?.wakeUp)
        let nl = WakeUpLimits.make(nt, events: night.events, plan: night.plan, now: night.now, calendar: cal)
        XCTAssertEqual(nl.latest, t(18, 59), "the night's start - 1 min, before the 7:15 PM sleep")
        XCTAssertNotNil(nl.refusal(t(19, 5), target: nt, events: night.events, calendar: cal))
        XCTAssertNil(nl.refusal(t(7, 0), target: nt, events: night.events, calendar: cal))
        XCTAssertFalse(night.adjustWakeUp(nt, to: t(19, 5)))
    }

    // MARK: 8. Case c

    func testCaseCSaveLogsExactlyOneDayStartLeavesEndedSleepsAloneAndNoRatingPrompt() throws {
        let store = try makeStore()
        clockNow = t(14, 10)
        _ = store.logSleep(start: t(9, 10), end: t(10, 20), location: "crib")
        store.setPlanForTesting(plan(wake: t(6, 50)))
        let ratingStore = RatingPromptStore(defaults: UserDefaults(suiteName: "lull.lul186.rating.\(UUID().uuidString)")!)
        let coordinator = RatingPromptCoordinator(store: ratingStore, clock: { self.clockNow }, calendar: cal, appVersion: "1.1",
                                                  sleep: { _ in try await Task.sleep(for: .seconds(3600)) },
                                                  telemetry: Telemetry(defaults: .standard, enabled: false) { _ in })
        var triggers: [RatingTrigger] = []
        coordinator.onTrigger = { triggers.append($0) }
        store.ratingPrompt = coordinator
        let nap = try XCTUnwrap(store.events.first { $0.type == EventKind.sleep })

        let target = try wakeTarget(store)
        XCTAssertEqual(target, WakeUpTarget(dayStartID: nil, sleepIDs: [], at: t(6, 50)))
        XCTAssertTrue(store.adjustWakeUp(target, to: t(6, 40)))
        let ups = store.events.filter { $0.type == EventKind.dayStart && !$0.deleted }
        XCTAssertEqual(ups.map(\.start), [t(6, 40)], "exactly one day_start")
        XCTAssertEqual(ups.first?.end, t(6, 40))
        XCTAssertEqual(store.event(id: nap.id)?.start, t(9, 10)); XCTAssertEqual(store.event(id: nap.id)?.end, t(10, 20), "ended sleeps are left alone")
        XCTAssertEqual(store.plan?.dayStart, t(6, 40))
        XCTAssertEqual(storeWakeRow(store)?.time, t(6, 40))
        XCTAssertEqual(triggers, [], "no rating prompt: it is not a new Up for the day")
        XCTAssertNil(coordinator.pending)
        // the toast: "Wake-up saved" with Undo, for 10 s
        let saved = try XCTUnwrap(store.lastSaved)
        XCTAssertEqual(saved.text, "Wake-up saved"); XCTAssertTrue(saved.canUndo)
        clockNow = t(14, 10, 9)
        XCTAssertNotNil(store.visibleSaved(now: store.now), "still up at 9 s")
        clockNow = t(14, 10, 10)
        XCTAssertNil(store.visibleSaved(now: store.now), "gone at 10 s")
        XCTAssertEqual(AppStore.savedLineSeconds, 8, "the other toasts keep their 8 s")
    }

    // MARK: 9. Undo

    func testUndoRestoresTheEventsAndThePlansDayStartExactly() throws {
        // the pair
        let store = try makeStore()
        clockNow = t(10, 0)
        _ = store.logSleep(start: t(19, 30, day: 10), end: t(6, 50), location: "crib")
        store.log(EventKind.dayStart, start: t(6, 50), end: t(6, 50))
        store.setPlanForTesting(plan(wake: t(6, 50)))
        let target = try wakeTarget(store)
        let before = store.events.filter { !$0.deleted }.sorted { $0.id < $1.id }.map { [$0.id, $0.type, "\($0.start)", "\(String(describing: $0.end))"] }
        XCTAssertTrue(store.adjustWakeUp(target, to: t(6, 40)))
        clockNow = t(10, 0, 5)
        store.undoLastSaved()
        let after = store.events.filter { !$0.deleted }.sorted { $0.id < $1.id }.map { [$0.id, $0.type, "\($0.start)", "\(String(describing: $0.end))"] }
        XCTAssertEqual(after, before, "every touched event is back as it was")
        XCTAssertEqual(store.plan?.dayStart, t(6, 50))
        XCTAssertEqual(storeWakeRow(store)?.time, t(6, 50))
        XCTAssertEqual(DayRingGeometry.make(events: store.events, plan: store.plan, now: store.now, calendar: cal).start, t(6, 50))
        XCTAssertNil(store.lastSaved)

        // case c: the logged day_start goes, and the plan's day start comes back
        let c = try makeStore()
        clockNow = t(14, 10)
        c.setPlanForTesting(plan(wake: t(6, 50)))
        XCTAssertTrue(c.adjustWakeUp(try wakeTarget(c), to: t(6, 30)))
        XCTAssertEqual(c.events.filter { $0.type == EventKind.dayStart && !$0.deleted }.count, 1)
        c.undoLastSaved()
        XCTAssertEqual(c.events.filter { $0.type == EventKind.dayStart && !$0.deleted }.count, 0)
        XCTAssertEqual(c.plan?.dayStart, t(6, 50))
        XCTAssertEqual(storeWakeRow(c)?.time, t(6, 50))
    }
}
