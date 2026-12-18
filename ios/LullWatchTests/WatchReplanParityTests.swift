import XCTest
@testable import LullWatch

/// LUL-27: the Watch's writes carry the server's re-plan back (and pull for it when it is still running), and Now says what the iPhone says.
final class WatchReplanParityTests: XCTestCase {
    let now = Fixture.now

    // MARK: Plan helpers

    private func row(_ id: String, kind: String = PlanKind.nap, likely: TimeInterval, spread: TimeInterval = 900) -> PlanRow {
        PlanRow(id: id, kind: kind, earliest: now.addingTimeInterval(likely - spread), likely: now.addingTimeInterval(likely), latest: now.addingTimeInterval(likely + spread),
                hardLimit: nil, why: nil, gradient: nil, sleepEventId: nil, confidence: nil, volumeMl: nil)
    }
    private func plan(_ rows: PlanRow..., createdAt: Date? = nil) -> PlanDTO { PlanDTO(rows: rows, createdAt: createdAt ?? now.addingTimeInterval(-3600)) }
    private func woke(at ago: TimeInterval = 0) -> EventDTO { Fixture.sleep(open: false, start: now.addingTimeInterval(-ago - 1200)) }   // ended `ago` seconds ago
    private func state(_ p: PlanDTO, events: [EventDTO]? = nil, at offset: TimeInterval = 0, dreamFeedOn: Bool = true) -> WatchNowState {
        WatchNowState.compute(events: events ?? [woke()], plan: p, now: now.addingTimeInterval(offset), dreamFeedOn: dreamFeedOn)
    }
    private var lastWake: Date { now }

    // MARK: Now parity with HomeV2.RingCentre

    func testNothingWithinTheHourIsAwakeElapsedNeverACountdownAndNamesTheNextFeed() {
        let s = state(plan(row("n", likely: 90 * 60), row("f", kind: PlanKind.feed, likely: 75 * 60)))
        XCTAssertEqual(s.phaseLabel, "Awake")
        XCTAssertEqual(s.clock, .countUp(from: lastWake), "0:00 right after Woke up, not 1:30 to go")
        XCTAssertEqual(s.subline, "feed " + WatchFmt.short(now.addingTimeInterval(75 * 60)))
        XCTAssertEqual(s.symbol, "sun.max.fill")
        guard case .progress(let range) = s.track else { return XCTFail("the arc keeps its bounds") }
        XCTAssertEqual(range, lastWake...now.addingTimeInterval(90 * 60))
        let c = s.complication(now: now)
        XCTAssertEqual(c.tint, .awake); XCTAssertEqual(c.phaseIcon, "sun.max.fill"); XCTAssertEqual(c.mouthLabel, "AWAKE"); XCTAssertEqual(c.targetDate, lastWake)
        XCTAssertEqual(c.trackStart, lastWake); XCTAssertEqual(c.trackEnd, now.addingTimeInterval(90 * 60))
    }

    func testNothingWithinTheHourNamesTheNapWhenItComesBeforeTheFeed() {
        XCTAssertEqual(state(plan(row("n", likely: 80 * 60), row("f", kind: PlanKind.feed, likely: 100 * 60))).subline, "nap " + WatchFmt.short(now.addingTimeInterval(80 * 60)))
        XCTAssertEqual(state(plan(row("b", kind: PlanKind.bedtime, likely: 80 * 60))).subline, "bed " + WatchFmt.short(now.addingTimeInterval(80 * 60)))
        let none = WatchNowState.compute(events: [woke()], plan: nil, now: now)
        XCTAssertEqual(none.phaseLabel, "Awake"); XCTAssertNil(none.subline); XCTAssertEqual(none.clock, .countUp(from: lastWake))
    }

    func testAFeedSoonerWithinTheHourCountsDownAndTheComplicationIsFeeding() {
        let s = state(plan(row("n", likely: 55 * 60), row("f", kind: PlanKind.feed, likely: 35 * 60)))
        XCTAssertEqual(s.phaseLabel, "Feed in"); XCTAssertEqual(s.clock, .countDown(to: now.addingTimeInterval(35 * 60)))
        XCTAssertEqual(s.symbol, "drop.fill")
        let c = s.complication(now: now)
        XCTAssertEqual(c.tint, .feeding); XCTAssertEqual(c.phaseIcon, "drop.fill"); XCTAssertEqual(c.mouthLabel, "FEED"); XCTAssertEqual(c.targetDate, now.addingTimeInterval(35 * 60))
        let dream = state(plan(row("d", kind: PlanKind.dreamFeed, likely: 20 * 60)))
        XCTAssertEqual(dream.phaseLabel, "Dream feed in")
        XCTAssertEqual(state(plan(row("d", kind: PlanKind.dreamFeed, likely: 20 * 60)), dreamFeedOn: false).phaseLabel, "Awake", "the baby's Dream feed switch is off")
    }

    func testATieGoesToTheSleepAndASleepSoonerKeepsItsCountdown() {
        let tie = state(plan(row("n", likely: 40 * 60), row("f", kind: PlanKind.feed, likely: 40 * 60)))
        XCTAssertEqual(tie.phaseLabel, "Next nap in")
        XCTAssertEqual(state(plan(row("n", likely: 30 * 60), row("f", kind: PlanKind.feed, likely: 45 * 60))).phaseLabel, "Next nap in")
    }

    func testSleepWithinTheHourIsAwakeMintBeforeCueFromAndTheCueAfterIt() {
        var r = row("n", likely: 30 * 60); r.gradient = Gradient(cueFrom: now.addingTimeInterval(10 * 60), idealDown: now.addingTimeInterval(30 * 60))
        let pre = state(plan(r))
        XCTAssertEqual(pre.phaseLabel, "Next nap in")
        XCTAssertEqual(pre.complication(now: now).tint, .awake); XCTAssertEqual(pre.complication(now: now).phaseIcon, "sun.max.fill")
        XCTAssertEqual(pre.complication(now: now).targetDate, now.addingTimeInterval(30 * 60))
        let cue = state(plan(r), at: 10 * 60)
        XCTAssertEqual(cue.phaseLabel, "Nap soon")
        XCTAssertEqual(cue.complication(now: now).tint, .cue); XCTAssertEqual(cue.complication(now: now).phaseIcon, "moon.stars.fill")
    }

    func testAFeedDueNowComesBeforeCountdownsAndFifteenMinutesLateIsOverdue() {
        let p = plan(row("n", likely: 50 * 60), row("f", kind: PlanKind.feed, likely: -5 * 60))
        let due = state(p)
        XCTAssertEqual(due.phaseLabel, "Feed now"); XCTAssertEqual(due.clock, .countUp(from: lastWake)); XCTAssertFalse(due.isOverdue)
        XCTAssertEqual(due.complication(now: now).tint, .feeding)
        let late = state(plan(row("n", likely: 50 * 60), row("f", kind: PlanKind.feed, likely: -20 * 60)))
        XCTAssertEqual(late.phaseLabel, "Feed overdue"); XCTAssertEqual(late.clock, .countUp(from: now.addingTimeInterval(-20 * 60))); XCTAssertTrue(late.isOverdue)
        XCTAssertEqual(late.complication(now: now).tint, .overdue); XCTAssertEqual(late.complication(now: now).phaseIcon, "drop.fill")
        XCTAssertEqual(state(plan(row("d", kind: PlanKind.dreamFeed, likely: -1 * 60))).phaseLabel, "Dream feed now")
    }

    func testADueOrOverdueNapBeatsADueFeed() {
        let feed = row("f", kind: PlanKind.feed, likely: -5 * 60)
        let longAgo = [Fixture.sleep(open: false, start: now.addingTimeInterval(-3 * 3600))]   // woke well before these rows' windows
        XCTAssertEqual(state(plan(row("n", likely: -2 * 60), feed), events: longAgo).phaseLabel, "Nap now")
        XCTAssertEqual(state(plan(row("b", kind: PlanKind.bedtime, likely: -2 * 60), feed), events: longAgo).phaseLabel, "Bedtime now")
        XCTAssertEqual(state(plan(row("n", likely: -20 * 60, spread: 600), feed), events: longAgo).phaseLabel, "Overdue")
    }

    func testAFeedTheLogHasAlreadyAnsweredIsNotPredictedAgain() {
        let fed = EventDTO(id: UUID().uuidString, type: EventKind.bottle, start: now.addingTimeInterval(-60), end: nil, payload: [:], source: "tap", updatedAt: now.addingTimeInterval(-60))
        let p = plan(row("f", kind: PlanKind.feed, likely: -5 * 60, spread: 600), createdAt: now.addingTimeInterval(-3600))
        XCTAssertEqual(state(p, events: [woke(), fed]).phaseLabel, "Awake", "a bottle the plan did not see covers its row")
        let seen = plan(row("f", kind: PlanKind.feed, likely: -5 * 60, spread: 600), createdAt: now)
        XCTAssertEqual(state(seen, events: [woke(), fed]).phaseLabel, "Feed now", "a plan that saw the bottle still lists the row")
        XCTAssertEqual(state(plan(row("f", kind: PlanKind.feed, likely: -3 * 3600)), events: [woke()]).phaseLabel, "Awake", "two hours past its window it is gone")
    }

    // MARK: Writes carry the re-plan

    private func planUpdate(_ createdAt: Date, line: String) -> PlanUpdate {
        PlanUpdate(plan: PlanDTO(rows: [row("n", likely: 5400)], createdAt: createdAt), statusLine: line)
    }
    private func json<T: Encodable>(_ v: T) -> Data { try! LullJSON.encoder.encode(v) }
    private func syncBody(_ u: PlanUpdate?) -> Data {
        struct B: Encodable { var events: [EventDTO] = []; var cursor = "c1"; var hasMore = false; var update: PlanUpdate? }
        return json(B(update: u))
    }
    private func mutationBody(update: PlanUpdate?, pending: Bool?) -> Data {
        struct B: Encodable { var update: PlanUpdate?; var replanPending: Bool? }
        return json(B(update: update, replanPending: pending))
    }
    @MainActor private func wait(_ cond: @escaping @MainActor () -> Bool) async {
        let end = Date().addingTimeInterval(5)
        while !cond(), Date() < end { try? await Task.sleep(for: .milliseconds(20)) }
    }
    private func syncCalls() -> Int { StubTransport.seen.filter { $0.url?.path.hasSuffix("/sync") == true }.count }

    func testTheWriteRoutesWaitForTheReplanButReadsStaySnappy() {
        let c = WatchAPIClient(base: WatchAPIClient.productionBase, session: StubTransport.session(), tokenProvider: { "t" })
        XCTAssertEqual(try c.urlRequest("GET", "sync").timeoutInterval, 30)
        XCTAssertEqual(try c.urlRequest("GET", "babies").timeoutInterval, 30)
        for m in ["POST", "PATCH", "DELETE"] { XCTAssertEqual(try c.urlRequest(m, "events/x").timeoutInterval, 95) }
    }

    @MainActor func testWokeUpAppliesThePlanTheServerAnswersWithAndRefreshesTheComplication() async {
        StubTransport.reset()
        let fresh = planUpdate(now, line: "Next nap around 2")
        StubTransport.handler = { _ in (200, self.mutationBody(update: fresh, pending: false)) }
        let open = Fixture.sleep(open: true)
        let store = Fixture.store(snapshot: Fixture.snapshot(events: [Fixture.baby1: [open]]))
        var reloads = 0
        store.reloadComplications = { reloads += 1 }
        store.perform(.wokeUp)
        await wait { store.pendingCount == 0 && store.snapshot.plans[Fixture.baby1] != nil }
        XCTAssertEqual(store.snapshot.plans[Fixture.baby1]?.statusLine, "Next nap around 2")
        XCTAssertEqual(store.complication.load()?.phaseLabel, "Awake")
        XCTAssertGreaterThan(reloads, 0)
        XCTAssertEqual(syncCalls(), 0, "nothing pending: no follow-up pull")
    }

    @MainActor func testUndoOfWokeUpAndADeleteApplyTheirPlansToo() async {
        for op in [WatchOp.reopenEnd(eventId: "e1", updatedAt: now), .delete(eventId: "e1", updatedAt: now)] {
            StubTransport.reset()
            let fresh = planUpdate(now, line: "after \(op)")
            StubTransport.handler = { _ in (200, self.mutationBody(update: fresh, pending: nil)) }
            let store = Fixture.store()
            store.queue.enqueue(op, babyId: Fixture.baby1)
            store.flush()
            await wait { store.queue.count == 0 && store.snapshot.plans[Fixture.baby1] != nil }
            XCTAssertEqual(store.snapshot.plans[Fixture.baby1]?.statusLine, "after \(op)")
        }
    }

    @MainActor func testReplanPendingPullsAgainAndStopsOncePlanIsNew() async {
        StubTransport.reset()
        let old = planUpdate(now.addingTimeInterval(-60), line: "old")
        let new = planUpdate(now.addingTimeInterval(30), line: "new")
        var syncs = 0
        StubTransport.handler = { req in
            if req.url?.path.hasSuffix("/sync") == true { syncs += 1; return (200, self.syncBody(syncs == 1 ? old : new)) }
            return (200, self.mutationBody(update: old, pending: true))
        }
        var snap = Fixture.snapshot(events: [Fixture.baby1: [Fixture.sleep(open: true)]]); snap.plans[Fixture.baby1] = old
        let store = Fixture.store(snapshot: snap)
        var waits: [TimeInterval] = []
        store.sleep = { waits.append($0) }
        store.perform(.wokeUp)
        await wait { store.snapshot.plans[Fixture.baby1]?.statusLine == "new" }
        XCTAssertEqual(store.snapshot.plans[Fixture.baby1]?.statusLine, "new")
        try? await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(syncCalls(), 2, "one pull while the plan was still old, one that got the new plan, then it stops")
        XCTAssertEqual(waits, [4, 10])
    }

    @MainActor func testFollowUpIsBoundedAndCoalescedAndStopsInTheBackground() async {
        StubTransport.reset()
        let old = planUpdate(now.addingTimeInterval(-60), line: "old")
        StubTransport.handler = { req in
            if req.url?.path.hasSuffix("/sync") == true { return (200, self.syncBody(old)) }
            return (200, self.mutationBody(update: nil, pending: true))
        }
        var snap = Fixture.snapshot(); snap.plans[Fixture.baby1] = old
        let store = Fixture.store(snapshot: snap)
        store.sleep = { _ in }
        store.scheduleFollowUpPull(Fixture.baby1)
        store.scheduleFollowUpPull(Fixture.baby1)   // coalesced
        await wait { self.syncCalls() >= 2 }
        try? await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(syncCalls(), 2, "two attempts at most, however many writes asked")

        StubTransport.reset(); StubTransport.handler = { _ in (200, self.syncBody(old)) }
        let gate = Fixture.store(snapshot: snap)
        gate.sleep = { _ in try? await Task.sleep(for: .seconds(3600)) }
        gate.scheduleFollowUpPull(Fixture.baby1)
        gate.cancelFollowUp()
        try? await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(syncCalls(), 0)
    }
}
