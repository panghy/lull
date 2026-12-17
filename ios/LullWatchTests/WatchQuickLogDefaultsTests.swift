import XCTest
@testable import LullWatch

final class WatchQuickLogDefaultsTests: XCTestCase {
    let now = Fixture.now
    private func awake() -> WatchNowState { WatchNowState.compute(events: [], plan: nil, now: now) }
    private func asleep(id: String = "5e5e5e5e-0000-4000-8000-000000000001") -> WatchNowState {
        WatchNowState.compute(events: [Fixture.sleep(open: true, id: id)], plan: nil, now: now)
    }
    private func snap(ml: Int = 150, milk: String = "breast milk", place: String = "contact") -> WatchSnapshot {
        var s = Fixture.snapshot(); s.lastMl = ml; s.lastMilk = milk; s.lastLocation = place; return s
    }
    private func ids() -> () -> String { var n = 0; return { n += 1; return "id-\(n)" } }

    func testBottleUsesLastMlAndLastMilk() throws {
        let p = try XCTUnwrap(WatchQuickLog.plan(.bottle, now: now, state: awake(), snapshot: snap(), newId: ids()))
        guard case .upsert(let e) = p.ops[0] else { return XCTFail() }
        XCTAssertEqual(e.type, EventKind.bottle)
        XCTAssertEqual(e.payload["takenMl"], 150); XCTAssertEqual(e.payload["offeredMl"], 150)
        XCTAssertEqual(e.payload["milk"], "breast_milk")
        XCTAssertEqual(e.source, "watch")
        XCTAssertEqual(p.title, "Bottle saved"); XCTAssertEqual(p.detail, "150 ml")
    }

    func testBottleStepsChangeByThirty() throws {
        let plus = try XCTUnwrap(WatchQuickLog.plan(.bottlePlus, now: now, state: awake(), snapshot: snap(ml: 120)))
        let minus = try XCTUnwrap(WatchQuickLog.plan(.bottleMinus, now: now, state: awake(), snapshot: snap(ml: 120)))
        XCTAssertEqual(plus.detail, "150 ml"); XCTAssertEqual(minus.detail, "90 ml")
    }

    func testAsleepAndWokeUpToggle() throws {
        let sleep = try XCTUnwrap(WatchQuickLog.plan(.asleep, now: now, state: awake(), snapshot: snap(), newId: ids()))
        guard case .upsert(let e) = sleep.ops[0] else { return XCTFail() }
        XCTAssertEqual(e.type, EventKind.sleep); XCTAssertNil(e.endAt); XCTAssertEqual(e.payload["location"], "contact"); XCTAssertEqual(e.source, "watch")
        XCTAssertEqual(WatchQuickLog.primary(for: awake()), .asleep)

        let state = asleep()
        XCTAssertEqual(WatchQuickLog.primary(for: state), .wokeUp)
        let woke = try XCTUnwrap(WatchQuickLog.plan(.wokeUp, now: now, state: state, snapshot: snap()))
        XCTAssertEqual(woke.ops, [.patchEnd(eventId: "5e5e5e5e-0000-4000-8000-000000000001", endAt: now, updatedAt: now)])
        XCTAssertEqual(woke.undo, .ended(eventId: "5e5e5e5e-0000-4000-8000-000000000001"))
        XCTAssertNil(WatchQuickLog.plan(.wokeUp, now: now, state: awake(), snapshot: snap()), "nothing to wake")
    }

    func testBreastStartsAndStopsTheTimer() throws {
        let start = try XCTUnwrap(WatchQuickLog.plan(.breastStart, now: now, state: awake(), snapshot: snap(), newId: ids()))
        guard case .upsert(let feed) = start.ops[0] else { return XCTFail() }
        XCTAssertEqual(feed.type, EventKind.breast); XCTAssertNil(feed.endAt)

        let running = WatchNowState.compute(events: [feed], plan: nil, now: now.addingTimeInterval(480))
        XCTAssertEqual(running.mode, .nursing)
        let slots = WatchQuickLog.slots(for: running, snapshot: snap(), now: now.addingTimeInterval(480))
        XCTAssertEqual(slots[1].kind, .action(.breastStop)); XCTAssertEqual(slots[1].subtitle, "Stop · 8m")
        let stop = try XCTUnwrap(WatchQuickLog.plan(.breastStop, now: now.addingTimeInterval(480), state: running, snapshot: snap()))
        XCTAssertEqual(stop.ops, [.patchEnd(eventId: feed.id, endAt: now.addingTimeInterval(480), updatedAt: now.addingTimeInterval(480))])
    }

    func testSlotThreeSwapsDiaperAndStirAndMoreSurfacesTheOther() {
        let awakeSlots = WatchQuickLog.slots(for: awake(), snapshot: snap(), now: now)
        XCTAssertEqual(awakeSlots.map(\.title), ["Bottle", "Breast", "Diaper", "More"])
        XCTAssertEqual(awakeSlots[2].kind, .action(.diaperWet))
        XCTAssertEqual(WatchQuickLog.moreActions(for: awake()), [.stir, .cue, .diaperDirty, .bottlePlus, .bottleMinus])

        let state = asleep()
        let asleepSlots = WatchQuickLog.slots(for: state, snapshot: snap(), now: now)
        XCTAssertEqual(asleepSlots.map(\.title), ["Bottle", "Breast", "Stir", "More"])
        XCTAssertEqual(asleepSlots[2].kind, .action(.stir))
        XCTAssertEqual(WatchQuickLog.moreActions(for: state), [.diaperWet, .diaperDirty, .cue, .bottlePlus, .bottleMinus])
        XCTAssertEqual(asleepSlots[0].subtitle, "150 ml")
    }

    func testStirWhileAsleepPointsAtTheOpenSleepAndDiaperIsWet() throws {
        let state = asleep()
        let stir = try XCTUnwrap(WatchQuickLog.plan(.stir, now: now, state: state, snapshot: snap(), newId: ids()))
        guard case .upsert(let e) = stir.ops[0] else { return XCTFail() }
        XCTAssertEqual(e.type, EventKind.stir); XCTAssertEqual(e.payload["sleepId"], "5e5e5e5e-0000-4000-8000-000000000001"); XCTAssertEqual(e.payload["level"], "stirring")
        let diaper = try XCTUnwrap(WatchQuickLog.plan(.diaperWet, now: now, state: awake(), snapshot: snap(), newId: ids()))
        guard case .upsert(let d) = diaper.ops[0] else { return XCTFail() }
        XCTAssertEqual(d.payload["kind"], "wet"); XCTAssertEqual(d.source, "watch")
    }

    // MARK: The 10-second pure Undo

    @MainActor func testUndoPillLastsTenSecondsAndExpires() {
        let clock = Clock(Fixture.now)
        let store = Fixture.store(clock: { clock.now })
        let pill = store.perform(.bottle)
        XCTAssertEqual(pill?.title, "Bottle saved")
        XCTAssertEqual(pill?.expiresAt, Fixture.now.addingTimeInterval(10))
        XCTAssertTrue(pill!.isActive(at: Fixture.now.addingTimeInterval(9.9)))
        XCTAssertEqual(pill?.secondsLeft(at: Fixture.now.addingTimeInterval(3)), 7)
        store.expireUndo(at: Fixture.now.addingTimeInterval(9))
        XCTAssertNotNil(store.undoPill)
        store.expireUndo(at: Fixture.now.addingTimeInterval(10))
        XCTAssertNil(store.undoPill)
    }

    @MainActor func testUndoAfterExpiryDoesNothing() {
        let clock = Clock(Fixture.now)
        let store = Fixture.store(clock: { clock.now })
        store.perform(.bottle)
        let queued = store.queue.count
        clock.now = Fixture.now.addingTimeInterval(11)
        store.undo()
        XCTAssertNil(store.undoPill)
        XCTAssertEqual(store.queue.count, queued, "an expired Undo changes nothing")
    }

    @MainActor func testUndoCancelsTheLocalLogWithoutANetworkCall() {
        StubTransport.reset()
        let store = Fixture.store()
        store.perform(.diaperWet)
        XCTAssertEqual(store.historyEvents().count, 1)
        store.undo()
        XCTAssertNil(store.undoPill)
        XCTAssertEqual(store.historyEvents().count, 0)
    }

    func testThePillOffersUndoAndNothingElse() {
        let pill = WatchUndoPill(title: "Bottle saved", detail: "120 ml", undo: .created(eventId: "x"), babyId: "b", expiresAt: Fixture.now)
        XCTAssertEqual(pill.accessibilityLabel, "Bottle saved. Undo")
        XCTAssertEqual(Mirror(reflecting: pill).children.compactMap(\.label).sorted(), ["babyId", "detail", "expiresAt", "title", "undo"])
    }

    @MainActor func testWokeUpUndoReopensTheSleep() {
        StubTransport.reset()   // offline: the patch stays queued and unsent... then Undo drops it
        let sleep = Fixture.sleep(open: true, id: "5e5e5e5e-0000-4000-8000-000000000001")
        let store = Fixture.store(snapshot: Fixture.snapshot(events: [Fixture.baby1: [sleep]]))
        store.perform(.wokeUp)
        XCTAssertNotNil(store.nowState(at: Fixture.now).openSleepId == nil ? 1 : nil)
        store.undo()
        XCTAssertEqual(store.nowState(at: Fixture.now).openSleepId, sleep.id)
    }
}

final class Clock: @unchecked Sendable { var now: Date; init(_ d: Date) { now = d } }
