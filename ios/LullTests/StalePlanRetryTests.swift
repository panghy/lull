import XCTest
import SwiftData
@testable import Lull

/// Home's pull to refresh and the "Plan not refreshed · Try again" line. A fresh plan pulls only. A stale one pulls, then asks the server for
/// a new plan (POST /plan, "manual") only when the pull worked, nothing is on its way (no `replanAt`) and the plan is shifted or flagged.
/// One re-plan at a time. The line shows after two failures in a row (#105's rule), and VoiceOver hears how it ended.
@MainActor final class StalePlanRetryTests: XCTestCase {
    static var containers: [ModelContainer] = []
    var cal: Calendar = { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }()
    let now = Date(timeIntervalSince1970: 1_796_000_000)
    var spoken: [String] = []

    func makeStore(seed: Bool = true) async throws -> (AppStore, MockAPIClient) {
        let now = self.now
        let mock = MockAPIClient(clock: { now }, seed: seed); mock.calendar = cal
        try await mock.registerDevice(DeviceInfo(appBuild: "1.0 (1)"))
        let c = try LullSchema.container(inMemory: true); Self.containers.append(c)
        let session = SessionStore(useKeychain: false); session.token = "t1"
        let s = AppStore(api: mock, context: c.mainContext, session: session, clock: { now }, calendar: cal)
        s.announce = { [weak self] in self?.spoken.append($0) }
        return (s, mock)
    }
    /// The server's plan was shifted (the model did not answer): a new plan is worth asking for.
    func shift(_ mock: MockAPIClient, _ status: String = "shifted") { var p = mock.plan; p.status = status; mock.usePlan(p) }
    /// Two pulls failed in a row (503): the plan is stale and the line shows.
    func makeStale(shifted: Bool = true, seed: Bool = true) async throws -> (AppStore, MockAPIClient) {
        let (s, mock) = try await makeStore(seed: seed)
        if shifted && seed { shift(mock) }
        await s.refresh()
        mock.failAlways["snapshot"] = .server(503, "unavailable")
        await s.refresh(); await s.refresh()
        mock.failAlways["snapshot"] = nil
        XCTAssertTrue(s.planStaleShown); XCTAssertTrue(s.staleLineShown)
        return (s, mock)
    }

    // MARK: When to ask for a new plan

    func testAPullOnAFreshPlanOnlySyncs() async throws {
        let (s, mock) = try await makeStore()
        await s.refresh()
        let pulls = mock.syncRequests.count
        await s.pullToRefresh()
        XCTAssertGreaterThan(mock.syncRequests.count, pulls, "it pulls")
        XCTAssertEqual(mock.planReasons, [], "no model call for a fresh plan")
    }

    func testAStaleShiftedPlanIsReplannedAfterThePullWorks() async throws {
        let (s, mock) = try await makeStale()
        let pulls = mock.syncRequests.count
        await s.pullToRefresh()
        XCTAssertGreaterThan(mock.syncRequests.count, pulls)
        XCTAssertEqual(mock.planReasons, ["manual"])
        XCTAssertFalse(s.planStaleShown); XCTAssertFalse(s.staleLineShown)
        XCTAssertEqual(spoken, ["Plan refreshed."])
    }

    func testAFlaggedPlanIsReplannedToo() async throws {
        let (s, mock) = try await makeStale()
        shift(mock, "flagged")
        await s.retryPlan()
        XCTAssertEqual(mock.planReasons, ["manual"])
    }

    func testWhenThePullBringsAFreshPlanThereIsNoModelCall() async throws {
        let (s, mock) = try await makeStale(shifted: false)
        await s.retryPlan()
        XCTAssertEqual(mock.planReasons, [], "the pull brought a fresh plan: nothing to ask for")
        XCTAssertFalse(s.staleLineShown)
        XCTAssertEqual(spoken, ["Plan refreshed."])
    }

    func testWhenTheServerIsAlreadyPlanningTheReplanAtPullBringsIt() async throws {
        let (s, mock) = try await makeStale()
        mock.replanAt = now.addingTimeInterval(30)   // the pull's answer: one more model call is on its way
        await s.retryPlan()
        XCTAssertEqual(mock.planReasons, [], "no second turn alongside the server's")
        XCTAssertTrue(s.isPlanning, "the planning light stays on for the plan on its way")
        XCTAssertEqual(spoken, ["The new plan is on its way."])
    }

    func testWhenThePullFailsThereIsNoModelCall() async throws {
        let (s, mock) = try await makeStale()
        mock.failAlways["snapshot"] = .server(503, "unavailable")
        await s.retryPlan()
        XCTAssertEqual(mock.planReasons, [])
        XCTAssertTrue(s.staleLineShown)
        XCTAssertEqual(s.staleNote, AppStore.replanUnreachableNote)
        XCTAssertEqual(spoken, [AppStore.replanUnreachableNote])
    }

    func testAFailedReplanKeepsItStaleWithANoteThenTryAgainWorks() async throws {
        let (s, mock) = try await makeStale()
        mock.failOnce["plan"] = .server(504, #"{"error":{"code":"model_timeout"}}"#)
        await s.retryPlan()
        XCTAssertEqual(mock.planReasons, [], "the call failed")
        XCTAssertTrue(s.planStaleShown); XCTAssertTrue(s.staleLineShown, "still stale: the line stays")
        XCTAssertEqual(s.staleNote, AppStore.replanSlowNote)
        XCTAssertFalse(s.replanning)
        s.allowReplanNowForTesting()
        await s.retryPlan()
        XCTAssertEqual(mock.planReasons, ["manual"])
        XCTAssertFalse(s.staleLineShown); XCTAssertNil(s.staleNote, "the note goes on success")
        XCTAssertEqual(spoken, [AppStore.replanSlowNote, "Plan refreshed."])
    }

    func testOfflineSaysSoAndMakesNoModelCall() async throws {
        let (s, mock) = try await makeStale()
        mock.offline = true
        await s.retryPlan()
        XCTAssertEqual(mock.planReasons, [])
        XCTAssertEqual(s.staleNote, AppStore.replanOfflineNote)
        XCTAssertTrue(s.planStaleShown)
        XCTAssertEqual(spoken, [AppStore.replanOfflineNote])
    }

    // MARK: One at a time

    func testAPullWhileTryAgainRunsJoinsIt() async throws {
        let (s, mock) = try await makeStale()
        var release: CheckedContinuation<Void, Never>?
        let entered = expectation(description: "the re-plan is running")
        mock.onPlan = { entered.fulfill(); await withCheckedContinuation { release = $0 } }
        let first = Task { await s.retryPlan() }
        await fulfillment(of: [entered], timeout: 5)
        XCTAssertTrue(s.replanning); XCTAssertTrue(s.isPlanning, "the planning light is on")
        let pull = Task { await s.pullToRefresh() }
        let again = Task { await s.retryPlan() }
        try await Task.sleep(for: .milliseconds(100))
        release?.resume()
        await first.value; await pull.value; await again.value
        XCTAssertEqual(mock.planReasons, ["manual"], "one model call")
        XCTAssertFalse(s.replanning)
        XCTAssertEqual(spoken, ["Plan refreshed."], "announced once")
    }

    func testARepeatedTapRightAfterIsDebounced() async throws {
        let (s, mock) = try await makeStale()
        mock.failOnce["plan"] = .server(503, "unavailable")
        await s.retryPlan()
        await s.retryPlan()   // straight after: ignored
        XCTAssertEqual(mock.planReasons, [], "one attempt (it failed), no second call")
        XCTAssertEqual(s.replanAttempts, 1)
    }

    // MARK: Two failures in a row (#105)

    func testOneFailureThenASuccessNeverShowsTheLine() async throws {
        let (s, mock) = try await makeStore()
        await s.refresh()
        mock.failOnce["snapshot"] = .server(503, "unavailable")
        await s.refresh()
        XCTAssertTrue(s.planStaleShown, "the plan may be old")
        XCTAssertFalse(s.staleLineShown, "but one blip shows no line")
        XCTAssertNil(s.staleNote)
        await s.refresh()
        XCTAssertFalse(s.staleLineShown)
        mock.failOnce["snapshot"] = .server(503, "unavailable")
        await s.refresh()
        XCTAssertFalse(s.staleLineShown, "a failure after a success counts from one again")
        mock.failOnce["snapshot"] = .server(503, "unavailable")
        await s.refresh()
        XCTAssertTrue(s.staleLineShown, "two in a row: the line")
    }

    /// At most one quiet line: while the stale line shows, the offline line steps aside; offline, the stale line's note says so.
    func testWhileStaleOnlyTheStaleLineShowsAndOfflineIsItsNote() async throws {
        let (s, mock) = try await makeStore()
        await s.refresh()
        XCTAssertFalse(s.offlineLineShown); XCTAssertNil(s.staleNote)
        mock.offline = true
        await s.refresh(); await s.refresh()   // two failed pulls in a row, offline
        XCTAssertTrue(s.staleLineShown)
        XCTAssertFalse(s.offlineLineShown, "the stale line shows instead")
        XCTAssertEqual(s.staleNote, AppStore.replanOfflineNote, "its note says offline, before any tap")
        // a server error (not offline): the plain stale line, no note until a Try again fails
        mock.offline = false
        mock.failAlways["snapshot"] = .server(503, "unavailable")
        await s.refresh(); await s.refresh()
        XCTAssertTrue(s.staleLineShown); XCTAssertFalse(s.offlineLineShown)
        XCTAssertNil(s.staleNote)
        mock.failAlways["snapshot"] = nil
        await s.refresh()
        XCTAssertFalse(s.planStaleShown); XCTAssertFalse(s.staleLineShown); XCTAssertNil(s.staleNote)
    }

    // MARK: Minors

    /// On its way: the planning light (`updating`) stays on until the replanAt pull brings the plan, then goes off.
    func testOnItsWayTheLightGoesOffWhenTheReplanAtPullBringsThePlan() async throws {
        let (s, mock) = try await makeStale()
        s.replanPullDelay = 0
        mock.replanAt = now   // the pull's answer: the server is planning
        await s.retryPlan()
        XCTAssertEqual(mock.planReasons, [], "no forced turn")
        XCTAssertTrue(s.updating, "the light is on for the plan on its way")
        mock.replanAt = nil   // the GET /plan answer has the plan, nothing more on its way
        let deadline = Date().addingTimeInterval(5)
        while s.updating && Date() < deadline { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertGreaterThanOrEqual(mock.planPulls, 1, "the replanAt pull ran")
        XCTAssertFalse(s.updating, "and the light went off")
        XCTAssertFalse(s.isPlanning)
    }

    /// No plan at all after a pull that worked: ask for one (not "Plan refreshed.").
    func testWithNoPlanAtAllAPullThatWorksAsksForOne() async throws {
        let (s, mock) = try await makeStale(seed: false)
        XCTAssertNil(s.plan)
        await s.retryPlan()
        XCTAssertEqual(mock.planReasons, ["manual"])
        XCTAssertNotNil(s.plan)
        XCTAssertEqual(spoken, ["Plan refreshed."], "said once the plan came")
    }
}
