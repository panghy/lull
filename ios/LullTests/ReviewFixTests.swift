import XCTest
import SwiftData
import UserNotifications
@testable import Lull

/// Regression tests for the review of the app core (panghy/lull#2). Each test names the finding it covers.
final class ReviewFixTests: XCTestCase {
    var cal = Calendar.current
    var now: Date!
    var clockNow: Date!
    var containers: [ModelContainer] = []

    override func setUp() async throws {
        now = date(2026, 12, 8, 14, 10)
        clockNow = now
    }

    func date(_ y: Int, _ mo: Int, _ d: Int, _ h: Int, _ m: Int) -> Date {
        cal.date(from: DateComponents(year: y, month: mo, day: d, hour: h, minute: m))!
    }

    @MainActor func makeStore(api: MockAPIClient? = nil, offline: Bool = false, decision: Bool = false, question: Bool = false,
                              container: ModelContainer? = nil) throws -> (AppStore, MockAPIClient, SessionStore) {
        let mock = api ?? MockAPIClient(clock: { self.clockNow }, decision: decision, question: question, offline: offline)
        mock.calendar = cal
        let c = try container ?? LullSchema.container(inMemory: true)
        containers.append(c)
        let session = SessionStore(useKeychain: false)
        session.token = "t1"
        let store = AppStore(api: mock, context: c.mainContext, session: session, clock: { self.clockNow }, calendar: cal)
        return (store, mock, session)
    }

    // MARK: 1. One rejected write blocks all sync

    @MainActor func testRejectedWriteDoesNotBlockLaterWrites() async throws {
        let (store, mock, _) = try makeStore()
        mock.rejectPut = { $0.type == EventKind.note ? .server(422, "bad") : nil }
        store.log(EventKind.note, payload: ["text": "x"])
        store.log(EventKind.diaper, payload: ["kind": "wet"])
        await store.flush()
        XCTAssertEqual(store.pendingCount, 0)
        XCTAssertTrue(mock.liveEvents.contains { $0.type == EventKind.diaper })
        XCTAssertNotNil(store.lastError, "a dropped write must be visible")
    }

    @MainActor func testOfflineLogThenDeleteSendsNothing() async throws {
        let (store, mock, _) = try makeStore(offline: true)
        let e = store.log(EventKind.note, payload: ["text": "oops"])
        store.delete(id: e.id)
        mock.offline = false
        mock.strictDelete = true
        await store.flush()
        XCTAssertEqual(store.pendingCount, 0)
        XCTAssertEqual(mock.deleteCalls, [])
        XCTAssertEqual(mock.putCount, 0)
    }

    @MainActor func testDeleteOfIdServerLostCountsAsDone() async throws {
        let (store, mock, _) = try makeStore()
        let e = store.log(EventKind.note, payload: ["text": "x"])
        await store.flush()
        mock.forget(e.id)
        mock.strictDelete = true
        store.delete(id: e.id)
        await store.flush()
        XCTAssertEqual(store.pendingCount, 0)
        XCTAssertNil(store.lastError)
    }

    @MainActor func testUndecodable2xxRemovesOp() async throws {
        let (store, mock, _) = try makeStore()
        mock.undecodablePut = true
        store.log(EventKind.diaper, payload: ["kind": "wet"])
        await store.flush()
        await store.flush()
        XCTAssertEqual(store.pendingCount, 0)
        XCTAssertEqual(mock.putCount, 1)
    }

    @MainActor func testServerErrorKeepsOpForRetry() async throws {
        let (store, mock, _) = try makeStore()
        mock.failOnce["put"] = .server(503, "busy")
        store.log(EventKind.diaper, payload: ["kind": "wet"])
        await store.flush()
        XCTAssertEqual(store.pendingCount, 1)
        await store.flush()
        XCTAssertEqual(store.pendingCount, 0)
    }

    @MainActor func testRepeatedEditsQueueOnePut() async throws {
        let (store, mock, _) = try makeStore(offline: true)
        let e = store.log(EventKind.diaper, payload: ["kind": "wet"])
        for k in ["dirty", "both", "wet"] { var x = store.event(id: e.id)!; x.payload["kind"] = .string(k); store.update(x) }
        XCTAssertEqual(store.pendingCount, 1)
        mock.offline = false
        await store.flush()
        XCTAssertEqual(mock.putCount, 1)
    }

    // MARK: 2. Bottle from the Log sheet

    @MainActor func testBottleFromLogSheetIsNotAnOpenFeed() {
        var d = EventDraft(now: now)
        d.type = EventKind.bottle
        d.start = now.addingTimeInterval(-90 * 60)
        let e = d.event()
        XCTAssertEqual(e.end, e.start)
        XCTAssertNil(e.payload["instant"], "the server has no `instant` field: a bottle is finished because it has an end")
        XCTAssertEqual(HomeModel.make(events: [e], plan: nil, now: now, calendar: cal).phase, .awake)
    }

    @MainActor func testEndSetUnderSleepIsDroppedWhenTypeChanges() {
        var d = EventDraft(now: now)
        d.type = EventKind.sleep
        d.end = now
        d.start = now.addingTimeInterval(-3600)
        d.type = EventKind.diaper
        let e = d.event()
        XCTAssertEqual(e.end, e.start)
    }

    // MARK: 3. Sign out and delete account

    @MainActor func testFailedAccountDeletionKeepsSession() async throws {
        let (store, mock, session) = try makeStore()
        store.log(EventKind.diaper, payload: ["kind": "wet"])
        await store.flush()
        mock.failAlways["deleteAccount"] = .offline
        let r = await store.endSession(deleteAccount: true)
        guard case .failed = r else { return XCTFail("expected failure, got \(r)") }
        XCTAssertEqual(session.token, "t1")
        XCTAssertFalse(store.events.isEmpty)
    }

    @MainActor func testAccountDeletionSignsOutOnSuccess() async throws {
        let (store, mock, session) = try makeStore()
        store.log(EventKind.diaper, payload: ["kind": "wet"])
        await store.flush()
        let r = await store.endSession(deleteAccount: true)
        guard case .done = r else { return XCTFail("expected done, got \(r)") }
        XCTAssertTrue(mock.deleted)
        XCTAssertNil(session.token)
        XCTAssertTrue(store.events.isEmpty)
    }

    @MainActor func testSignOutWithUnsyncedWritesAsksFirst() async throws {
        let (store, _, session) = try makeStore(offline: true)
        store.log(EventKind.diaper, payload: ["kind": "wet"])
        let r = await store.endSession(deleteAccount: false)
        guard case .unsyncedWrites(1) = r else { return XCTFail("expected unsyncedWrites(1), got \(r)") }
        XCTAssertEqual(session.token, "t1")
        let forced = await store.endSession(deleteAccount: false, force: true)
        guard case .done = forced else { return XCTFail("expected done, got \(forced)") }
        XCTAssertNil(session.token)
    }

    @MainActor func testNotificationActionIgnoredWhenSignedOut() async throws {
        let (store, _, session) = try makeStore(offline: true)
        session.token = nil
        await store.handleNotificationAction("PUTTING_DOWN", category: NudgeCategory.putDown)
        XCTAssertTrue(store.events.isEmpty)
        XCTAssertEqual(store.pendingCount, 0)
    }

    @MainActor func testResponseAfterWipeIsDropped() async throws {
        let (store, mock, _) = try makeStore()
        await store.refresh()
        store.log(EventKind.diaper, payload: ["kind": "wet"])
        mock.onPut = { store.wipeLocal() }
        await store.flush()
        XCTAssertNil(store.plan)
        XCTAssertTrue(store.events.isEmpty)
        XCTAssertEqual(store.pendingCount, 0)
    }

    // MARK: 4. Notification actions

    @MainActor func testWakingNowRefreshesBeforeApplying() async throws {
        let (store, mock, _) = try makeStore()
        let sleep = EventDTO(id: "11111111-aaaa-4aaa-8aaa-000000000001", type: EventKind.sleep, start: now.addingTimeInterval(-50 * 60), updatedAt: now.addingTimeInterval(-50 * 60))
        mock.serverUpsert(sleep)
        await store.handleNotificationAction("WAKING_NOW", category: NudgeCategory.wake, userInfo: ["sleepId": "11111111-aaaa-4aaa-8aaa-000000000001"])
        await store.flush()
        XCTAssertNotNil(mock.events["11111111-aaaa-4aaa-8aaa-000000000001"]?.end)
    }

    @MainActor func testPuttingDownOnStaleCacheDoesNotCreateSecondSleep() async throws {
        let (store, mock, _) = try makeStore()
        mock.serverUpsert(EventDTO(id: "11111111-aaaa-4aaa-8aaa-000000000001", type: EventKind.sleep, start: now.addingTimeInterval(-5 * 60), updatedAt: now))
        await store.handleNotificationAction("PUTTING_DOWN", category: NudgeCategory.putDown)
        await store.flush()
        XCTAssertEqual(mock.liveEvents.filter { $0.type == EventKind.sleep && $0.end == nil }.count, 1)
    }

    @MainActor func testStaleWakeActionDoesNotEndADifferentSleep() async throws {
        let (store, _, _) = try makeStore(offline: true)
        let current = store.log(EventKind.sleep, start: now.addingTimeInterval(-30 * 60))
        await store.handleNotificationAction("WAKING_NOW", category: NudgeCategory.wake,
                                             userInfo: ["sleepId": "old-nap", "decisionId": "d9"])
        XCTAssertNil(store.event(id: current.id)?.end)
        let d = store.events.first { $0.type == EventKind.decision }
        XCTAssertEqual(d?.payload["sleepId"], "old-nap")
        XCTAssertEqual(d?.payload["promptId"], "d9")
        XCTAssertEqual(d?.payload["category"], .string(NudgeCategory.wake))
    }

    // MARK: 5 and 6. Offline backup nudges

    @MainActor final class FakeCenter: NudgeCenter {
        var pending: [String: UNNotificationRequest] = [:]
        func pendingIDs(_ completion: @escaping @MainActor ([String]) -> Void) {
            Task { @MainActor in completion(Array(self.pending.keys)) }
        }
        func remove(_ ids: [String]) { for i in ids { pending.removeValue(forKey: i) } }
        func add(_ r: UNNotificationRequest) { pending[r.identifier] = r }
    }

    @MainActor func testTwoFailedSyncsStillLeaveBackupNudges() async throws {
        let (_, mock, _) = try makeStore()
        let center = FakeCenter()
        let n = LocalNudges(center: center)
        n.schedule(plan: mock.plan, events: [], now: now)
        try await Task.sleep(for: .milliseconds(50))
        n.schedule(plan: mock.plan, events: [], now: now)
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertFalse(center.pending.isEmpty)
        n.clear()
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertTrue(center.pending.isEmpty)
    }

    @MainActor func testBackupNudgesSkipRowsAlreadySlept() throws {
        let (_, mock, _) = try makeStore()
        let row = mock.napRow(id: "n", likely: date(2026, 12, 8, 15, 45))
        let plan = PlanDTO(rows: [row])
        let asleep = EventDTO(type: EventKind.sleep, start: row.gradient!.idealDown!)
        let during = LocalNudges(center: FakeCenter()).points(plan: plan, events: [asleep], now: now)
        XCTAssertFalse(during.contains { $0.id == "n.down" })
        XCTAssertTrue(during.contains { $0.id == "n.must" })
        var done = asleep; done.end = row.gradient!.idealDown!.addingTimeInterval(3600)
        let after = LocalNudges(center: FakeCenter()).points(plan: plan, events: [done], now: now)
        XCTAssertTrue(after.isEmpty, "\(after.map(\.id))")
    }

    // MARK: 7. Push registration retry

    @MainActor func testFailedPushRegistrationIsRetried() async throws {
        let (_, mock, _) = try makeStore()
        mock.failOnce["registerDevice"] = .offline
        let r = DeviceRegistrar(api: mock)
        await r.register(token: "abc", build: "7")
        XCTAssertNil(mock.apnsToken)
        await r.retryIfNeeded()
        XCTAssertEqual(mock.apnsToken, "abc")
        await r.retryIfNeeded()
        XCTAssertEqual(mock.registerCount, 2)
    }

    // MARK: 9. Expired session

    @MainActor func testEvery401SignsOutAndWipes() async throws {
        let (store, mock, session) = try makeStore()
        var expiredCalls = 0
        store.onSessionExpired = { expiredCalls += 1 }
        await store.refresh()
        mock.failAlways["snapshot"] = .unauthorized
        await store.refresh()
        XCTAssertNil(session.token)
        XCTAssertTrue(store.events.isEmpty)
        XCTAssertEqual(expiredCalls, 1)
        session.token = "t2"
        await store.refresh()
        XCTAssertNil(session.token)
        XCTAssertEqual(expiredCalls, 2)
    }

    // MARK: 10. Decisions and questions

    @MainActor func testAnsweredDecisionDoesNotComeBack() async throws {
        let (store, mock, _) = try makeStore(decision: true)
        await store.refresh()
        store.log(EventKind.sleep, start: now.addingTimeInterval(-50 * 60))
        await store.flush()
        let d = try XCTUnwrap(store.decision)
        mock.onPut = { XCTAssertNil(store.decision, "banner came back while the ops were in flight") }
        // Waking now opens the wake sheet; the decision is answered when the parent confirms it
        guard case .awake(let sheet)? = store.choose(d.actions.first { $0.choice == "waking_now" }!) else { return XCTFail("expected the wake sheet") }
        store.confirm(sheet)
        await store.flush()
        XCTAssertNil(store.decision)
    }

    @MainActor func testAnsweredDecisionStaysHiddenAfterRelaunch() async throws {
        let (store, mock, _) = try makeStore(decision: true)
        await store.refresh()
        XCTAssertNotNil(store.decision)
        mock.offline = true
        await store.handleNotificationAction("LET_SLEEP", category: NudgeCategory.wake)
        let (again, _, _) = try makeStore(api: mock, container: containers.last!)
        XCTAssertNil(again.decision)
    }

    @MainActor func testAnswerOfflineKeepsQuestion() async throws {
        let (store, mock, _) = try makeStore(question: true)
        await store.refresh()
        let q = try XCTUnwrap(store.question)
        mock.offline = true
        await store.answer(q, answers: [QuestionAnswer(itemId: "i1", option: "Yes", text: nil, skipped: false)], on: .home)
        XCTAssertEqual(store.question?.id, q.id)
        XCTAssertFalse(store.chat.contains { $0.kind == "parent" && $0.text == "Yes" })
    }

    @MainActor func testExpiredDecisionIsHidden() throws {
        let (store, _, _) = try makeStore()
        let d = DecisionDTO(id: "d", text: "x", actions: [], deadline: now.addingTimeInterval(-60))
        XCTAssertNil(store.visibleDecision(d, now: now))
        let live = DecisionDTO(id: "d", text: "x", actions: [], deadline: now.addingTimeInterval(60))
        XCTAssertNotNil(store.visibleDecision(live, now: now))
    }

    // MARK: 11. Undo

    @MainActor func testUndoOfEventMissingFromCacheStillDeletesOnServer() async throws {
        let (store, mock, _) = try makeStore()
        let e = EventDTO(id: "22222222-bbbb-4bbb-8bbb-000000000002", type: EventKind.sleep, start: now.addingTimeInterval(-600), source: "chat", updatedAt: now)
        mock.serverUpsert(e)
        mock.seedChat([ChatMessageDTO(id: "r1", kind: "receipt", text: "Logged sleep", createdAt: now, undo: UndoOp(op: "delete", eventId: e.id, event: nil))])
        await store.refreshChat()
        store.undo(store.chat.first { $0.id == "r1" }!)
        await store.flush()
        XCTAssertEqual(mock.events[e.id]?.deleted, true)
        XCTAssertTrue(store.chat.first { $0.id == "r1" }!.undone)
    }

    // MARK: 12. refresh()

    @MainActor func testServerEditWinsWhenNoLocalChangePending() async throws {
        let (store, mock, _) = try makeStore()
        let e = store.log(EventKind.diaper, payload: ["kind": "wet"])
        await store.flush()
        var other = e; other.payload["kind"] = "dirty"; other.updatedAt = now.addingTimeInterval(-3600)
        mock.serverUpsert(other)
        await store.refresh()
        XCTAssertEqual(store.event(id: e.id)?.payload["kind"], "dirty")
    }

    @MainActor func testDeleteDuringSnapshotIsNotUndone() async throws {
        let (store, mock, _) = try makeStore()
        let e = store.log(EventKind.note, payload: ["text": "x"])
        await store.flush()
        mock.offline = false
        mock.onSnapshot = { mock.offline = true; store.delete(id: e.id) }
        await store.refresh()
        XCTAssertNil(store.event(id: e.id))
    }

    @MainActor func testRefreshWaitsForRunningFlush() async throws {
        let (store, mock, _) = try makeStore()
        mock.onPut = { try? await Task.sleep(for: .milliseconds(50)) }
        store.log(EventKind.diaper, payload: ["kind": "wet"])
        async let a: Void = store.flush()
        async let b: Void = store.refresh()
        _ = await (a, b)
        XCTAssertEqual(mock.snapshotCount, 1)
    }

    @MainActor func testConcurrentRefreshesShareOnePull() async throws {
        let (store, mock, _) = try makeStore()
        mock.onSnapshot = { try? await Task.sleep(for: .milliseconds(50)) }
        async let a: Void = store.refresh()
        async let b: Void = store.refresh()
        _ = await (a, b)
        XCTAssertEqual(mock.snapshotCount, 1)
    }

    // MARK: 13. Event form

    @MainActor func testDraftRejectsEndBeforeStartAndFutureStart() {
        var d = EventDraft(now: now)
        d.type = EventKind.sleep
        d.start = now.addingTimeInterval(-600)
        d.end = now.addingTimeInterval(-1200)
        XCTAssertNotNil(d.validationError(now: now, events: []))
        d.end = nil
        d.start = now.addingTimeInterval(3600)
        XCTAssertNotNil(d.validationError(now: now, events: []))
        d.start = now.addingTimeInterval(-600)
        XCTAssertNil(d.validationError(now: now, events: []))
    }

    @MainActor func testDraftRejectsOpenSleepBeforeCompletedSleep() {
        let done = EventDTO(type: EventKind.sleep, start: now.addingTimeInterval(-3 * 3600), end: now.addingTimeInterval(-2 * 3600))
        var d = EventDraft(now: now)
        d.type = EventKind.sleep
        d.start = now.addingTimeInterval(-4 * 3600)
        XCTAssertNotNil(d.validationError(now: now, events: [done]))
    }

    @MainActor func testMinusOneDayKeepsClockTimeAcrossDST() {
        var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        let t = c.date(from: DateComponents(year: 2026, month: 11, day: 2, hour: 10))!
        let back = EventDraft.shifted(t, days: -1, calendar: c)
        XCTAssertEqual(c.component(.hour, from: back), 10)
        XCTAssertEqual(c.component(.day, from: back), 1)
    }

    @MainActor func testEditingKeepsSource() {
        let e = EventDTO(type: EventKind.sleep, start: now, source: "chat")
        XCTAssertEqual(EventDraft(event: e).event(id: e.id).source, "chat")
    }

    // MARK: 15. Local time-shift

    @MainActor func testOnPlanNapDoesNotPullBedtimeEarlier() async throws {
        let (store, _, _) = try makeStore()
        await store.refresh()
        let bed = store.plan!.rows.first { $0.kind == PlanKind.bedtime }!.likely
        let s = store.log(EventKind.sleep, start: date(2026, 12, 8, 15, 35))
        clockNow = date(2026, 12, 8, 16, 35)
        store.endOpen(store.event(id: s.id)!)
        XCTAssertEqual(store.plan!.rows.first { $0.kind == PlanKind.bedtime }!.likely, bed)
    }

    @MainActor func testResettleShiftsDoNotAddUp() async throws {
        let (store, mock, _) = try makeStore(offline: false)
        await store.refresh()
        mock.offline = true
        let bed = store.plan!.rows.first { $0.kind == PlanKind.bedtime }!.likely
        var s = store.log(EventKind.sleep, start: date(2026, 12, 8, 14, 10))
        clockNow = date(2026, 12, 8, 14, 20); store.endOpen(store.event(id: s.id)!)
        clockNow = date(2026, 12, 8, 14, 30); s = store.log(EventKind.sleep, start: clockNow)
        clockNow = date(2026, 12, 8, 15, 30); store.endOpen(store.event(id: s.id)!)
        let moved = store.plan!.rows.first { $0.kind == PlanKind.bedtime }!.likely
        XCTAssertLessThanOrEqual(bed.timeIntervalSince(moved), 60 * 60, "bedtime moved \(bed.timeIntervalSince(moved) / 60) min")
    }

    @MainActor func testBackdatedNapIsNotMatchedToUpcomingRow() throws {
        let (_, mock, _) = try makeStore()
        let rows = [mock.napRow(id: "n", likely: date(2026, 12, 8, 15, 45))]
        XCTAssertNil(HomeModel.nearestSleepRow(to: date(2026, 12, 8, 13, 0), rows: rows))
        XCTAssertNotNil(HomeModel.nearestSleepRow(to: date(2026, 12, 8, 14, 10), rows: rows))
    }
}
