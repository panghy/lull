import XCTest
import SwiftData
import UserNotifications
@testable import Lull

/// Regression tests for the second review of the app core (panghy/lull#2). Each test names its finding (A to H).
final class ReviewFix2Tests: XCTestCase {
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

    @MainActor func makeStore(api: MockAPIClient? = nil, offline: Bool = false, decision: Bool = false,
                              container: ModelContainer? = nil) throws -> (AppStore, MockAPIClient, SessionStore) {
        let mock = api ?? MockAPIClient(clock: { self.clockNow }, decision: decision, offline: offline)
        mock.calendar = cal
        let c = try container ?? LullSchema.container(inMemory: true)
        containers.append(c)
        let session = SessionStore(useKeychain: false)
        session.token = "t1"
        let store = AppStore(api: mock, context: c.mainContext, session: session, clock: { self.clockNow }, calendar: cal)
        return (store, mock, session)
    }

    @MainActor final class FakeCenter: NudgeCenter {
        var pending: [String: UNNotificationRequest] = [:]
        func pendingIDs(_ completion: @escaping @MainActor ([String]) -> Void) {
            Task { @MainActor in completion(Array(self.pending.keys)) }
        }
        func remove(_ ids: [String]) { for i in ids { pending.removeValue(forKey: i) } }
        func add(_ r: UNNotificationRequest) { pending[r.identifier] = r }
    }

    // MARK: A. A PUT that failed without a clear answer may be on the server

    @MainActor func testDeleteAfterLostPutResponseSendsDelete() async throws {
        let (store, mock, _) = try makeStore()
        mock.putStoredThenFail = .offline
        let e = store.log(EventKind.sleep)
        await store.flush()
        XCTAssertNotNil(mock.events[e.id], "the server stored it")
        XCTAssertEqual(store.pendingCount, 1)
        store.delete(id: e.id)
        await store.flush()
        XCTAssertEqual(mock.deleteCalls, [e.id])
        XCTAssertEqual(mock.events[e.id]?.deleted, true)
        XCTAssertEqual(store.pendingCount, 0)
    }

    @MainActor func testDeleteAfterServerErrorPutSendsDelete() async throws {
        let (store, mock, _) = try makeStore()
        mock.putStoredThenFail = .server(504, "gateway timeout")
        let e = store.log(EventKind.note, payload: ["text": "x"])
        await store.flush()
        store.delete(id: e.id)
        await store.flush()
        XCTAssertEqual(mock.deleteCalls, [e.id])
    }

    // MARK: B. A short or early sleep does not move bedtime by hours

    @MainActor func napPlan() throws -> (PlanDTO, MockAPIClient) {
        let (_, mock, _) = try makeStore()
        let plan = PlanDTO(rows: [mock.napRow(id: "n", likely: date(2026, 12, 8, 15, 45)),
                                  mock.napRow(id: "bed", likely: date(2026, 12, 8, 19, 10), kind: PlanKind.bedtime)])
        return (plan, mock)
    }

    @MainActor func testFailedAttemptDoesNotMoveBedtime() throws {
        let (plan, _) = try napPlan()
        let out = PlanShift.sleepEnded(plan: plan, sleepStart: date(2026, 12, 8, 14, 10), at: date(2026, 12, 8, 14, 20))
        XCTAssertEqual(out.rows.last!.likely, plan.rows.last!.likely)
    }

    @MainActor func testOnPlanTenMinuteSleepDoesNotMoveBedtime() throws {
        let (plan, _) = try napPlan()
        let out = PlanShift.sleepEnded(plan: plan, sleepStart: date(2026, 12, 8, 15, 35), at: date(2026, 12, 8, 15, 45))
        XCTAssertEqual(out.rows.last!.likely, plan.rows.last!.likely)
    }

    @MainActor func testMorningResettleDoesNotMoveBedtime() throws {
        let (_, mock, _) = try makeStore()
        let plan = PlanDTO(rows: [mock.napRow(id: "n1", likely: date(2026, 12, 8, 9, 20)),
                                  mock.napRow(id: "bed", likely: date(2026, 12, 8, 19, 10), kind: PlanKind.bedtime)])
        let out = PlanShift.sleepEnded(plan: plan, sleepStart: date(2026, 12, 8, 7, 10), at: date(2026, 12, 8, 7, 40))
        XCTAssertEqual(out.rows.last!.likely, plan.rows.last!.likely)
    }

    @MainActor func testLongNapShiftIsCapped() throws {
        let (plan, _) = try napPlan()
        let out = PlanShift.sleepEnded(plan: plan, sleepStart: date(2026, 12, 8, 15, 35), at: date(2026, 12, 8, 19, 0))
        let moved = out.rows.last!.likely.timeIntervalSince(plan.rows.last!.likely)
        XCTAssertGreaterThan(moved, 0)
        XCTAssertLessThanOrEqual(moved, 3600)
    }

    @MainActor func testOfflineAfterFailedAttemptKeepsNapBackupNudges() throws {
        let (plan, _) = try napPlan()
        let attempt = EventDTO(type: EventKind.sleep, start: date(2026, 12, 8, 14, 10), end: date(2026, 12, 8, 14, 20))
        let ids = LocalNudges(center: FakeCenter()).points(plan: plan, events: [attempt], now: now).map(\.id)
        XCTAssertTrue(ids.contains("n.down"), "\(ids)")
        XCTAssertTrue(ids.contains("n.should"), "\(ids)")
        XCTAssertTrue(ids.contains("n.must"), "\(ids)")
    }

    @MainActor func testStoreKeepsBasePlanAfterFailedAttempt() async throws {
        let (store, mock, _) = try makeStore()
        await store.refresh()
        mock.offline = true
        let bed = store.plan!.rows.first { $0.kind == PlanKind.bedtime }!.likely
        let s = store.log(EventKind.sleep, start: date(2026, 12, 8, 14, 10))
        clockNow = date(2026, 12, 8, 14, 20)
        store.endOpen(store.event(id: s.id)!)
        XCTAssertEqual(store.plan!.rows.first { $0.kind == PlanKind.bedtime }!.likely, bed)
    }

    // MARK: C. A write accepted during a pull is not overwritten by the older snapshot

    @MainActor func testAwakeDuringPullIsNotReopened() async throws {
        let (store, mock, _) = try makeStore()
        let s = store.log(EventKind.sleep, start: now.addingTimeInterval(-30 * 60))
        await store.flush()
        mock.onSnapshot = {
            mock.onSnapshot = nil
            store.endOpen(store.event(id: s.id)!)
            await store.flush()
        }
        await store.refresh()
        XCTAssertNotNil(store.event(id: s.id)?.end, "Home would say Asleep again")
        XCTAssertNotNil(mock.events[s.id]?.end)
    }

    @MainActor func testDeleteAcceptedDuringPullStaysDeleted() async throws {
        let (store, mock, _) = try makeStore()
        let e = store.log(EventKind.note, payload: ["text": "x"])
        await store.flush()
        mock.onSnapshot = {
            mock.onSnapshot = nil
            store.delete(id: e.id)
            await store.flush()
        }
        await store.refresh()
        XCTAssertNil(store.event(id: e.id))
    }

    // MARK: D. Leftovers in the queue

    @MainActor func testOpThatKeepsFailingDoesNotBlockLaterWrites() async throws {
        let (store, mock, _) = try makeStore()
        mock.rejectPut = { $0.type == EventKind.note ? .server(503, "busy") : nil }
        store.log(EventKind.note, payload: ["text": "stuck"])
        store.log(EventKind.diaper, payload: ["kind": "wet"])
        await store.flush()
        XCTAssertTrue(mock.liveEvents.contains { $0.type == EventKind.diaper }, "the later write went through")
        XCTAssertEqual(store.pendingCount, 1)
    }

    @MainActor func testPullGoesThroughWhileAWriteKeepsFailing() async throws {
        let (store, mock, _) = try makeStore()
        mock.rejectPut = { $0.type == EventKind.note ? .server(503, "busy") : nil }
        store.log(EventKind.note, payload: ["text": "stuck"])
        await store.flush()
        mock.serverUpsert(EventDTO(id: "from-mom", type: EventKind.diaper, start: now, payload: ["kind": "wet"], updatedAt: now))
        await store.refresh()
        XCTAssertNotNil(store.event(id: "from-mom"))
        XCTAssertEqual(store.pendingCount, 1)
    }

    @MainActor func testUpdatingClearsAfterDroppedWrite() async throws {
        let (store, mock, _) = try makeStore()
        mock.rejectPut = { _ in .server(422, "bad") }
        store.log(EventKind.note, payload: ["text": "x"])
        XCTAssertTrue(store.updating)
        await store.flush()
        XCTAssertFalse(store.updating)
    }

    @MainActor func testUpdatingClearsAfterDelete404() async throws {
        let (store, mock, _) = try makeStore()
        let e = store.log(EventKind.note, payload: ["text": "x"])
        await store.flush()
        mock.forget(e.id); mock.strictDelete = true
        store.delete(id: e.id)
        XCTAssertTrue(store.updating)
        await store.flush()
        XCTAssertFalse(store.updating)
    }

    @MainActor func testUpdatingClearsAndPullStartsAfterUndecodable2xx() async throws {
        let (store, mock, _) = try makeStore()
        mock.undecodablePut = true
        store.log(EventKind.diaper, payload: ["kind": "wet"])
        await store.flush()
        XCTAssertFalse(store.updating)
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(mock.snapshotCount, 1, "a pull fetches the plan the body should have carried")
    }

    // MARK: E. Session edges

    @MainActor func testChatReplyAfterSignOutIsDropped() async throws {
        let (store, mock, _) = try makeStore()
        mock.onSend = { store.wipeLocal() }
        await store.send("he fell asleep at 2")
        XCTAssertTrue(store.events.isEmpty)
        XCTAssertTrue(store.chat.isEmpty)
        XCTAssertNil(store.plan)
    }

    @MainActor func testLate401FromOldRequestDoesNotSignOutNewSession() async throws {
        let (store, mock, session) = try makeStore()
        mock.failAlways["chat"] = .unauthorized
        mock.onSend = { store.wipeLocal(); session.token = "t2" }
        await store.send("hello")
        XCTAssertEqual(session.token, "t2")
    }

    // MARK: G. An action without decisionId

    @MainActor func testActionWithoutIdKeepsUnrelatedDecision() async throws {
        let (store, mock, _) = try makeStore(decision: true)
        await store.refresh()
        XCTAssertNotNil(store.decision)
        mock.offline = true
        await store.handleNotificationAction("FEEDING", category: NudgeCategory.dreamFeed)
        XCTAssertNotNil(store.decision, "FEEDING is not one of the choices of the wake decision")
        let (again, _, _) = try makeStore(api: mock, container: containers.last!)
        XCTAssertNotNil(again.decision)
    }

    @MainActor func testActionWithoutIdAnswersDecisionItMatches() async throws {
        let (store, mock, _) = try makeStore(decision: true)
        await store.refresh()
        mock.offline = true
        await store.handleNotificationAction("LET_SLEEP", category: NudgeCategory.wake)
        XCTAssertNil(store.decision)
    }
}

// MARK: E and F. Later tests (they need the session and vault APIs)

final class FakeVault: TokenVault {
    var stored: String?
    var failing = false
    func set(_ value: String?, for account: String) -> Bool {
        if failing { return false }
        stored = value; return true
    }
    func read(_ account: String) -> Keychain.Read { stored.map { .value($0) } ?? .missing }
}

extension ReviewFix2Tests {
    @MainActor func testExpiryTellsHowManyWritesWereLost() async throws {
        let (store, mock, session) = try makeStore()
        mock.failAlways["put"] = .unauthorized
        store.log(EventKind.diaper, payload: ["kind": "wet"])
        await store.flush()
        XCTAssertNil(session.token)
        XCTAssertTrue(try XCTUnwrap(store.expiryNotice).contains("1 change"), store.expiryNotice ?? "")
    }

    @MainActor func testSettings401SignsOut() async throws {
        let (store, mock, session) = try makeStore()
        mock.failAlways["settings"] = .unauthorized
        let model = SettingsModel(api: mock, store: store)
        await model.setModel("x/y")
        XCTAssertNil(session.token)
    }

    @MainActor func testLateSettings401DoesNotSignOutNewSession() async throws {
        let (store, mock, session) = try makeStore()
        mock.failAlways["settings"] = .unauthorized
        let model = SettingsModel(api: mock, store: store)
        mock.onSettings = { store.wipeLocal(); session.token = "t2" }
        await model.setReasoning("high")
        XCTAssertEqual(session.token, "t2")
    }

    @MainActor func testRegistration401SignsOut() async throws {
        let (_, mock, _) = try makeStore()
        mock.failOnce["registerDevice"] = .unauthorized
        let r = DeviceRegistrar(api: mock)
        var calls = 0
        r.onUnauthorized = { calls += 1 }
        await r.register(token: "abc", build: "1")
        XCTAssertEqual(calls, 1)
    }

    @MainActor func testFailedKeychainDeleteIsRetried() {
        let vault = FakeVault()
        let s = SessionStore(useKeychain: true, vault: vault)
        s.token = "t"
        XCTAssertEqual(vault.stored, "t")
        vault.failing = true
        s.token = nil
        XCTAssertTrue(s.keychainOutOfSync)
        XCTAssertEqual(vault.stored, "t", "the old token is still there")
        vault.failing = false
        s.reloadIfNeeded()
        XCTAssertNil(vault.stored)
        XCTAssertFalse(s.keychainOutOfSync)
    }

    @MainActor func testFailedKeychainSaveIsRetried() {
        let vault = FakeVault()
        vault.failing = true
        let s = SessionStore(useKeychain: true, vault: vault)
        s.token = "t"
        XCTAssertTrue(s.keychainOutOfSync)
        vault.failing = false
        s.reloadIfNeeded()
        XCTAssertEqual(vault.stored, "t")
    }
}
