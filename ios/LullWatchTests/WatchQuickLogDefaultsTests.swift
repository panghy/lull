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

    // MARK: LUL-20 quick-pick cards

    func testBottleStepIsFiveMlClampedFiveToFiveHundredLikeTheIPhone() {
        XCTAssertEqual(WatchQuickLog.bottleStepMl, 5)
        XCTAssertEqual(WatchQuickLog.bottleRange, 5...500)
        XCTAssertEqual(WatchQuickLog.steppedBottle(120, by: 1), 125)
        XCTAssertEqual(WatchQuickLog.steppedBottle(120, by: -1), 115)
        XCTAssertEqual(WatchQuickLog.steppedBottle(5, by: -1), 5)
        XCTAssertEqual(WatchQuickLog.steppedBottle(500, by: 1), 500)
        XCTAssertEqual(WatchQuickLog.steppedBottle(498, by: 1), 500)
        XCTAssertEqual(WatchQuickLog.initialBottleMl(snap(ml: 122)), 120, "snaps to the 5 ml grid")
        XCTAssertEqual(WatchQuickLog.initialBottleMl(snap(ml: 900)), 500)
        XCTAssertEqual(WatchQuickLog.initialBottleMl(snap(ml: 0)), 5)
    }

    func testBottleSheetLogsCustomMlAndMilkAndRemembersThem() throws {
        let p = try XCTUnwrap(WatchQuickLog.plan(.bottleCustom(ml: 135, milk: "breast_milk"), now: now, state: awake(), snapshot: snap(ml: 120, milk: "formula"), newId: ids()))
        guard case .upsert(let e) = p.ops[0] else { return XCTFail() }
        XCTAssertEqual(e.type, EventKind.bottle); XCTAssertEqual(e.payload["takenMl"], 135); XCTAssertEqual(e.payload["offeredMl"], 135)
        XCTAssertEqual(e.payload["milk"], "breast_milk"); XCTAssertEqual(e.source, "watch")
        XCTAssertEqual(p.title, "Bottle saved"); XCTAssertEqual(p.detail, "135 ml")
    }

    @MainActor func testBottleSheetUpdatesLastMlAndLastMilkAndOffersUndo() {
        StubTransport.reset()
        let store = Fixture.store()
        let pill = store.perform(.bottleCustom(ml: 135, milk: "breast_milk"))
        XCTAssertEqual(store.snapshot.lastMl, 135); XCTAssertEqual(store.snapshot.lastMilk, "breast_milk")
        XCTAssertEqual(pill?.expiresAt, Fixture.now.addingTimeInterval(10)); XCTAssertEqual(pill?.detail, "135 ml")
    }

    func testMilkToggleReadsEitherSpellingOfTheIPhoneValue() {
        XCTAssertEqual(WatchMilk(stored: "breast milk"), .breastMilk)
        XCTAssertEqual(WatchMilk(stored: "breast_milk"), .breastMilk)
        XCTAssertEqual(WatchMilk(stored: "formula"), .formula)
        XCTAssertEqual(WatchMilk(stored: "nonsense"), .formula)
        XCTAssertEqual(WatchMilk.breastMilk.wire, "breast_milk"); XCTAssertEqual(WatchMilk.formula.title, "Formula")
    }

    func testDiaperSheetLogsWetDirtyAndBoth() throws {
        for (action, kind) in [(WatchQuickAction.diaperWet, "wet"), (.diaperDirty, "dirty"), (.diaperBoth, "both")] {
            let p = try XCTUnwrap(WatchQuickLog.plan(action, now: now, state: awake(), snapshot: snap(), newId: ids()))
            guard case .upsert(let e) = p.ops[0] else { return XCTFail() }
            XCTAssertEqual(e.type, EventKind.diaper); XCTAssertEqual(e.payload["kind"], .string(kind)); XCTAssertEqual(e.source, "watch")
            XCTAssertEqual(p.title, "Diaper saved"); XCTAssertEqual(p.detail, kind.capitalized)
            XCTAssertEqual(p.undo, .created(eventId: e.id))
        }
        XCTAssertEqual(WatchDiaperKind.allCases.map(\.title), ["Wet", "Dirty", "Both"])
    }

    func testBreastSheetStartsLeftOrRightWithSidesAndSuggestsTheOtherSide() throws {
        let start = try XCTUnwrap(WatchQuickLog.plan(.breastStart(side: "right"), now: now, state: awake(), snapshot: snap(), newId: ids()))
        guard case .upsert(let feed) = start.ops[0] else { return XCTFail() }
        XCTAssertEqual(feed.type, EventKind.breast); XCTAssertNil(feed.endAt); XCTAssertEqual(feed.payload["sides"], ["right"]); XCTAssertEqual(feed.source, "watch")
        XCTAssertEqual(start.title, "Feeding"); XCTAssertEqual(start.detail, "Right")
        XCTAssertEqual(start.undo, .created(eventId: feed.id))

        let last = EventDTO(type: EventKind.breast, start: now.addingTimeInterval(-3 * 3600), end: now.addingTimeInterval(-3 * 3600 + 600), payload: ["sides": ["left"]], updatedAt: now)
        XCTAssertEqual(WatchQuickLog.suggestedSide(events: [last], now: now), "right")
        let lastRight = EventDTO(type: EventKind.breast, start: now.addingTimeInterval(-3600), end: now.addingTimeInterval(-3000), payload: ["sides": ["left", "right"]], updatedAt: now)
        XCTAssertEqual(WatchQuickLog.suggestedSide(events: [last, lastRight], now: now), "right", "LUL-136: flips the newest finished feed's starting side (left -> right)")
        XCTAssertNil(WatchQuickLog.suggestedSide(events: [], now: now))
    }

    func testBreastSheetSwitchesSideAndDoneEndsTheFeedWithUndoThatReopens() throws {
        let start = try XCTUnwrap(WatchQuickLog.plan(.breastStart(side: "left"), now: now, state: awake(), snapshot: snap(), newId: ids()))
        guard case .upsert(let feed) = start.ops[0] else { return XCTFail() }
        var s = snap(); s.events[Fixture.baby1] = [feed]
        let later = now.addingTimeInterval(480)
        let running = WatchNowState.compute(events: [feed], plan: nil, now: later)
        XCTAssertEqual(running.mode, .nursing)
        XCTAssertEqual(WatchQuickLog.currentSide(of: feed), "left")
        XCTAssertEqual(WatchQuickLog.otherSide("left"), "right")

        let sw = try XCTUnwrap(WatchQuickLog.plan(.breastSwitch(to: "right"), now: later, state: running, snapshot: s))
        guard case .upsert(let switched) = sw.ops[0] else { return XCTFail() }
        XCTAssertEqual(switched.id, feed.id); XCTAssertEqual(switched.payload["sides"], ["left", "right"]); XCTAssertNil(switched.endAt)
        XCTAssertNil(sw.undo, "switching sides stays on the sheet: no Undo pill")

        let done = try XCTUnwrap(WatchQuickLog.plan(.breastStop, now: later, state: running, snapshot: s))
        XCTAssertEqual(done.ops, [.patchEnd(eventId: feed.id, endAt: later, updatedAt: later)])
        XCTAssertEqual(done.undo, .ended(eventId: feed.id)); XCTAssertEqual(done.title, "Breast"); XCTAssertEqual(done.detail, "8m")
    }

    @MainActor func testBreastDoneUndoReopensTheFeed() {
        StubTransport.reset()
        let feed = EventDTO(id: "0b0b0b0b-0000-4000-8000-000000000001", type: EventKind.breast, start: Fixture.now.addingTimeInterval(-600), payload: ["sides": ["left"]], source: "watch", updatedAt: Fixture.now)
        let store = Fixture.store(snapshot: Fixture.snapshot(events: [Fixture.baby1: [feed]]))
        XCTAssertEqual(store.nowState(at: Fixture.now).mode, .nursing)
        store.perform(.breastStop)
        XCTAssertEqual(store.nowState(at: Fixture.now).mode, .awake)
        store.undo()
        XCTAssertEqual(store.nowState(at: Fixture.now).mode, .nursing)
    }

    @MainActor func testBreastSwitchKeepsTheFeedOpenAndShowsNoPill() {
        StubTransport.reset()
        let feed = EventDTO(id: "0b0b0b0b-0000-4000-8000-000000000002", type: EventKind.breast, start: Fixture.now.addingTimeInterval(-600), payload: ["sides": ["left"]], source: "watch", updatedAt: Fixture.now.addingTimeInterval(-600))
        let store = Fixture.store(snapshot: Fixture.snapshot(events: [Fixture.baby1: [feed]]))
        XCTAssertNil(store.perform(.breastSwitch(to: "right")))
        XCTAssertNil(store.undoPill)
        XCTAssertEqual(store.nowState(at: Fixture.now).mode, .nursing)
        XCTAssertEqual(WatchQuickLog.currentSide(of: store.snapshot.liveEvents(for: Fixture.baby1)[0]), "right")
        XCTAssertEqual(store.queue.count, 1)
    }

    // MARK: The bottom of Now: no More, no Cue

    func testAwakeHasBottleBreastAndDiaperAsleepAddsStir() {
        let awakeSlots = WatchQuickLog.slots(for: awake(), snapshot: snap(), now: now)
        XCTAssertEqual(awakeSlots.map(\.title), ["Bottle", "Breast", "Diaper"])
        XCTAssertEqual(awakeSlots.map(\.kind), [.sheet(.bottle), .sheet(.breast), .sheet(.diaper)])
        XCTAssertEqual(awakeSlots[0].subtitle, "150 ml"); XCTAssertEqual(awakeSlots[2].subtitle, "Wet · Dirty · Both ›")
        let asleepSlots = WatchQuickLog.slots(for: asleep(), snapshot: snap(), now: now)
        XCTAssertEqual(asleepSlots.map(\.title), ["Bottle", "Breast", "Stir", "Diaper"])
        XCTAssertEqual(asleepSlots[2].kind, .action(.stir)); XCTAssertEqual(asleepSlots[3].kind, .sheet(.diaper))
        XCTAssertEqual(Array(asleepSlots.map(\.title).prefix(2)), Array(awakeSlots.map(\.title).prefix(2)), "Bottle and Breast never move")
    }

    func testBreastTileSaysNursingWhileAFeedRuns() {
        let feed = EventDTO(type: EventKind.breast, start: now.addingTimeInterval(-480), payload: ["sides": ["left"]], updatedAt: now)
        let running = WatchNowState.compute(events: [feed], plan: nil, now: now)
        let slot = WatchQuickLog.slots(for: running, snapshot: snap(), now: now)[1]
        XCTAssertEqual(slot.kind, .sheet(.breast)); XCTAssertEqual(slot.subtitle, "Feeding · 8m")
    }

    func testNoCueNoMoreAndNoBottlePlusMinusRemain() {
        XCTAssertFalse(WatchEventText.shownTypes.contains(EventKind.cue))
        let cue = EventDTO(type: EventKind.cue, start: now, payload: ["kind": "yawning"], updatedAt: now)
        XCTAssertFalse(WatchEventText.isShown(cue))
        XCTAssertEqual(WatchEventText.shownTypes, [EventKind.sleep, EventKind.bottle, EventKind.breast, EventKind.diaper, EventKind.stir])
        for state in [awake(), asleep()] {
            let titles = WatchQuickLog.slots(for: state, snapshot: snap(), now: now).map(\.title)
            XCTAssertFalse(titles.contains("More")); XCTAssertFalse(titles.contains("Cue"))
        }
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
