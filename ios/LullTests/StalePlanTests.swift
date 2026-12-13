import XCTest
import SwiftData
@testable import Lull

/// A plan is shown only if the planner has seen every write of this phone: plans carry `logRev`, writes answer with their `rev`.
@MainActor final class StalePlanTests: XCTestCase {
    var cal = Calendar.current
    var clockNow: Date!
    var containers: [ModelContainer] = []
    override func setUp() async throws { clockNow = cal.date(from: DateComponents(year: 2026, month: 12, day: 8, hour: 14, minute: 10))! }

    func makeStore() throws -> (AppStore, MockAPIClient) {
        let mock = MockAPIClient(clock: { self.clockNow }, seed: false); mock.calendar = cal
        let c = try LullSchema.container(inMemory: true); containers.append(c)
        let session = SessionStore(useKeychain: false); session.token = "t1"
        let s = AppStore(api: mock, context: c.mainContext, session: session, clock: { self.clockNow }, calendar: cal)
        return (s, mock)
    }
    func plan(_ rev: Int?, _ line: String) -> PlanUpdate {
        var p = PlanDTO(rows: [], createdAt: clockNow.addingTimeInterval(Double(rev ?? 0))); p.logRev = rev
        return PlanUpdate(plan: p, statusLine: line)
    }
    /// The plan already on screen, from before any write of ours.
    func start(_ s: AppStore) { s.applyPlanUpdate(plan(9, "before")) }

    func testPlanAfterTheWriteIsShownThenUndoDropsItAndWaitsForThePostUndoPlan() async throws {
        let (s, _) = try makeStore(); start(s)
        let e = s.log(EventKind.diaper, payload: ["kind": "wet"])
        XCTAssertTrue(s.planAwaited); XCTAssertTrue(s.isPlanning, "a plan is on its way")
        await s.flush()   // the write goes out; its answer carries the rev
        s.noteWrite(rev: 10, eventID: e.id)
        s.applyPlanUpdate(plan(10, "diaper line"))
        XCTAssertEqual(s.statusLine, "diaper line"); XCTAssertFalse(s.planAwaited)
        // Undo
        s.delete(id: e.id)
        XCTAssertTrue(s.planAwaited, "the plan that saw the diaper is stale now")
        XCTAssertTrue(s.isPlanning); XCTAssertNil(s.visibleStatusLine, "its status is not shown")
        await s.flush()
        s.noteDelete(eventID: e.id, rev: 11, replanPending: true)
        s.applyPlanUpdate(plan(10, "late diaper plan"))
        XCTAssertNotEqual(s.statusLine, "late diaper plan", "a plan below the undo's rev is dropped")
        XCTAssertTrue(s.isPlanning)
        s.applyPlanUpdate(plan(11, "after undo"))
        XCTAssertEqual(s.statusLine, "after undo"); XCTAssertFalse(s.isPlanning)
    }

    func testIfTheServerCancelledTheReplanThePlanFromBeforeStands() async throws {
        let (s, _) = try makeStore(); start(s)
        let e = s.log(EventKind.diaper, payload: ["kind": "wet"])
        await s.flush()
        s.noteWrite(rev: 10, eventID: e.id)
        s.applyPlanUpdate(plan(10, "diaper line"))
        s.delete(id: e.id)
        await s.flush()
        // the server's answer to the Undo carries the plan from before (logRev 9 < the delete's rev 11) and says nothing more is coming
        s.noteDelete(eventID: e.id, rev: 11, replanPending: false, planLogRev: 9)
        s.applyPlanUpdate(plan(9, "before"))
        XCTAssertFalse(s.isPlanning, "nothing more is coming")
        XCTAssertEqual(s.statusLine, "before", "the plan from before the undone entry stands")
    }

    func testAnEditIgnoresPlansBelowItsRevUntilThePostEditPlanArrives() async throws {
        let (s, _) = try makeStore(); start(s)
        let e = s.log(EventKind.sleep, payload: [:])
        await s.flush()
        s.noteWrite(rev: 10, eventID: e.id); s.applyPlanUpdate(plan(10, "p10"))
        var edited = e; edited.start = e.start.addingTimeInterval(-600)
        s.update(edited)
        XCTAssertTrue(s.planAwaited); XCTAssertTrue(s.isPlanning)
        await s.flush()
        s.noteWrite(rev: 12, eventID: e.id)
        s.applyPlanUpdate(plan(11, "old"))
        XCTAssertEqual(s.statusLine, "p10", "below the edit's rev: ignored"); XCTAssertTrue(s.isPlanning)
        s.applyPlanUpdate(plan(12, "post-edit"))
        XCTAssertEqual(s.statusLine, "post-edit"); XCTAssertFalse(s.isPlanning)
    }

    func testTheSamePlanWithAHigherLogRevIsAccepted() async throws {
        let (s, _) = try makeStore(); start(s)
        let e = s.log(EventKind.diaper, payload: ["kind": "wet"])
        await s.flush()
        s.noteWrite(rev: 10, eventID: e.id)
        s.applyPlanUpdate(plan(10, "before"))   // the server advanced the current plan's logRev: same plan, higher logRev
        XCTAssertFalse(s.isPlanning); XCTAssertFalse(s.planAwaited)
    }

    func testTheRevsAreReadFromTheEventInTheResponses() throws {
        let json = #"{"results":[{"id":"a","status":"created","event":{"id":"a","type":"note","startAt":"2026-12-08T14:10:00Z","endAt":"2026-12-08T14:10:00Z","payload":{},"source":"tap","updatedAt":"2026-12-08T14:10:00Z","rev":7}}]}"#
        let r = try LullJSON.decoder.decode(PushResponse.self, from: Data(json.utf8))
        XCTAssertEqual(r.results.first?.rev, 7)
        let d = #"{"event":{"id":"a","type":"note","startAt":"2026-12-08T14:10:00Z","endAt":"2026-12-08T14:10:00Z","payload":{},"source":"tap","updatedAt":"2026-12-08T14:10:00Z","deletedAt":"2026-12-08T14:11:00Z","rev":9},"replanPending":false,"update":{"plan":{"rows":[],"createdAt":"2026-12-08T14:00:00Z","logRev":8}}}"#
        let e = try LullJSON.decoder.decode(EventResponse.self, from: Data(d.utf8))
        XCTAssertEqual(e.rev, 9); XCTAssertEqual(e.replanPending, false); XCTAssertEqual(e.update?.plan?.logRev, 8)
    }

    func testAServerWithoutLogRevBehavesAsBefore() async throws {
        let (s, _) = try makeStore()
        s.applyPlanUpdate(plan(nil, "a"))
        let e = s.log(EventKind.diaper, payload: ["kind": "wet"])
        XCTAssertFalse(s.planAwaited)
        s.delete(id: e.id)
        s.applyPlanUpdate(plan(nil, "b"))
        XCTAssertEqual(s.statusLine, "b")
    }

    func testTheDecisionIsHiddenWhileAPlanIsAwaited() async throws {
        let (s, _) = try makeStore(); start(s)
        s.setDecisionForTesting(DecisionDTO(id: "d", text: "Wake him", actions: [], deadline: nil))
        _ = s.log(EventKind.diaper, payload: ["kind": "wet"])
        XCTAssertNil(s.visibleDecision(s.decision, now: clockNow))
    }

    // MARK: per baby, and always a way out

    func testTheBarrierBelongsToTheBabyThatWasWrittenFor() async throws {
        let (s, _) = try makeStore(); start(s)
        _ = s.log(EventKind.diaper, payload: ["kind": "wet"])
        await s.flush()
        s.noteWrite(rev: 50, eventID: "x", baby: s.currentBabyKeyForTesting)
        XCTAssertEqual(s.minLogRev, 50)
        // a write for another baby (the add flow, a notification action) only moves that baby's barrier
        s.noteWrite(rev: 900, eventID: "y", baby: "other-baby")
        XCTAssertEqual(s.minLogRev, 50, "this baby's barrier did not move")
        XCTAssertEqual(s.barrier(forBaby: "other-baby").minRev, 900)
        s.forgetBarrier(forBaby: "other-baby")
        XCTAssertEqual(s.barrier(forBaby: "other-baby").minRev, 0, "dropped with the baby")
    }

    func testAWriteForAnotherBabyNeverSticksThisBabysLight() async throws {
        let (s, _) = try makeStore(); start(s)
        s.markAwaitedForTesting(baby: "other-baby")
        XCTAssertFalse(s.planAwaited)
        XCTAssertFalse(s.isPlanning)
        XCTAssertNotNil(s.visibleDecision(DecisionDTO(id: "d", text: "t", actions: [], deadline: nil), now: clockNow))
    }

    func testAnAnswerWithNoNewPlanClearsTheLightForEveryKindOfWrite() async throws {
        let (s, _) = try makeStore(); start(s)
        let e = s.log(EventKind.diaper, payload: ["kind": "wet"])
        await s.flush()
        XCTAssertTrue(s.planAwaited)
        // POST answered with replanPending false and the plan from before (logRev 9 < the write's rev 10): the turn failed or did nothing
        s.noteAnswer(eventID: e.id, rev: 10, replanPending: false, planLogRev: 9)
        XCTAssertFalse(s.planAwaited, "a way out")
        XCTAssertEqual(s.minLogRev, 9)
        XCTAssertFalse(s.isPlanning)
    }

    func testWhenThePullsGiveUpTheLastPlanShowsAgain() async throws {
        let (s, _) = try makeStore(); start(s)
        s.maxReplanSpan = 0   // the chain gives up at once
        let e = s.log(EventKind.diaper, payload: ["kind": "wet"])
        await s.flush()
        s.noteWrite(rev: 20, eventID: e.id, baby: s.currentBabyKeyForTesting)
        s.applyPlanUpdate(plan(15, "too old"))   // below the barrier: dropped, and no pull can be scheduled
        XCTAssertFalse(s.planAwaited, "giving up clears the light")
        XCTAssertFalse(s.isPlanning)
    }

    func testABarrierKeptBeforeTheBabyWasKnownMovesToTheBabyOnAdoption() async throws {
        let (s, _) = try makeStore()
        s.noteWrite(rev: 30, eventID: "e", baby: "")
        XCTAssertEqual(s.barrier(forBaby: "").minRev, 30)
        s.adoptForTesting("baby-1")
        XCTAssertEqual(s.barrier(forBaby: "").minRev, 0)
        XCTAssertEqual(s.barrier(forBaby: "baby-1").minRev, 30)
    }

    func testTheWayOutKeepsTheLightWhileAnotherWriteIsQueued() async throws {
        let (s, _) = try makeStore(); start(s)
        let e = s.log(EventKind.diaper, payload: ["kind": "wet"])
        await s.flush()
        _ = s.log(EventKind.diaper, payload: ["kind": "dirty"])   // a second write, still queued
        s.noteAnswer(eventID: e.id, rev: 10, replanPending: false, planLogRev: 9)
        XCTAssertTrue(s.planAwaited, "the queued write has its own plan coming")
    }

    // MARK: the re-plan pull that does not apply

    func testASkippedPullWhileAWriteIsQueuedKeepsTheLightEvenWhenTheChainGivesUp() async throws {
        let (s, m) = try makeStore(); start(s)
        s.replanPullDelay = 0.01; s.maxReplanSpan = 0   // the chain gives up at the first reschedule
        m.offline = true                                  // the write stays queued
        let e = s.log(EventKind.diaper, payload: ["kind": "wet"])
        s.noteWrite(rev: 20, eventID: e.id, baby: s.currentBabyKeyForTesting)
        s.applyPlanUpdate(plan(15, "too old"))            // dropped: a pull is scheduled
        try await Task.sleep(for: .milliseconds(300))     // the pull finds a queued write and gives up
        XCTAssertTrue(s.planAwaited, "the queued write has its own plan coming: the light stays")
    }

    func testASkippedPullWithNothingQueuedLetsTheLastPlanShowWhenTheChainGivesUp() async throws {
        let (s, m) = try makeStore(); start(s)
        s.replanPullDelay = 0.01; s.maxReplanSpan = 0
        let e = s.log(EventKind.diaper, payload: ["kind": "wet"])
        await s.flush()
        s.noteWrite(rev: 20, eventID: e.id, baby: s.currentBabyKeyForTesting)
        m.offline = true   // the pull fails: nothing applies, and nothing is queued
        s.applyPlanUpdate(plan(15, "too old"))
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertFalse(s.planAwaited, "giving up with no queued write shows the last plan")
    }
}
