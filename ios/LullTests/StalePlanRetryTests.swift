import XCTest
import SwiftData
@testable import Lull

/// Home's pull to refresh and the "Plan not refreshed · Try again" line: a fresh plan pulls only; a stale one pulls, then asks the server
/// to plan again (POST /plan, "manual"). One re-plan at a time; a failure keeps the plan stale with a short note; offline, no model call.
@MainActor final class StalePlanRetryTests: XCTestCase {
    static var containers: [ModelContainer] = []
    var cal: Calendar = { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }()
    let now = Date(timeIntervalSince1970: 1_796_000_000)

    func makeStore() async throws -> (AppStore, MockAPIClient) {
        let now = self.now
        let mock = MockAPIClient(clock: { now }, seed: true); mock.calendar = cal
        try await mock.registerDevice(DeviceInfo(appBuild: "1.0 (1)"))
        let c = try LullSchema.container(inMemory: true); Self.containers.append(c)
        let session = SessionStore(useKeychain: false); session.token = "t1"
        let s = AppStore(api: mock, context: c.mainContext, session: session, clock: { now }, calendar: cal)
        return (s, mock)
    }
    /// The last pull failed (the server answered 503): the plan on screen is stale.
    func makeStale() async throws -> (AppStore, MockAPIClient) {
        let (s, mock) = try await makeStore()
        await s.refresh()
        mock.failOnce["snapshot"] = .server(503, "unavailable")
        await s.refresh()
        XCTAssertTrue(s.planStaleShown)
        return (s, mock)
    }

    func testAPullOnAFreshPlanOnlySyncs() async throws {
        let (s, mock) = try await makeStore()
        await s.refresh()
        let pulls = mock.syncRequests.count
        await s.pullToRefresh()
        XCTAssertGreaterThan(mock.syncRequests.count, pulls, "it pulls")
        XCTAssertEqual(mock.planReasons, [], "no model call for a fresh plan")
    }

    func testAPullOnAStalePlanSyncsThenReplans() async throws {
        let (s, mock) = try await makeStale()
        let pulls = mock.syncRequests.count
        await s.pullToRefresh()
        XCTAssertGreaterThan(mock.syncRequests.count, pulls)
        XCTAssertEqual(mock.planReasons, ["manual"])
        XCTAssertFalse(s.planStaleShown, "the new plan is fresh")
        XCTAssertNil(s.replanNote)
    }

    func testTryAgainReplansAndAFailureKeepsItStaleWithANote() async throws {
        let (s, mock) = try await makeStale()
        mock.failOnce["plan"] = .server(504, #"{"error":{"code":"model_timeout"}}"#)
        await s.retryPlan()
        XCTAssertEqual(mock.planReasons, [], "the call failed")
        XCTAssertTrue(s.planStaleShown, "still stale")
        XCTAssertEqual(s.replanNote, AppStore.replanSlowNote)
        XCTAssertFalse(s.replanning)
        s.allowReplanNowForTesting()
        await s.retryPlan()
        XCTAssertEqual(mock.planReasons, ["manual"])
        XCTAssertFalse(s.planStaleShown); XCTAssertNil(s.replanNote, "the note goes on success")
    }

    func testOfflineSaysSoAndMakesNoModelCall() async throws {
        let (s, mock) = try await makeStale()
        mock.offline = true
        await s.retryPlan()
        XCTAssertEqual(mock.planReasons, [])
        XCTAssertEqual(s.staleNote, AppStore.replanOfflineNote)
        XCTAssertTrue(s.planStaleShown)
    }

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
    }

    func testARepeatedTapRightAfterIsDebounced() async throws {
        let (s, mock) = try await makeStale()
        mock.failOnce["plan"] = .server(503, "unavailable")
        await s.retryPlan()
        await s.retryPlan()   // straight after: ignored
        XCTAssertEqual(mock.planReasons, [], "one attempt (it failed), no second call")
        XCTAssertEqual(s.replanAttempts, 1)
    }

    /// At most one quiet line: while the stale line shows, the offline line steps aside; offline, the stale line's note says so.
    func testWhileStaleOnlyTheStaleLineShowsAndOfflineIsItsNote() async throws {
        let (s, mock) = try await makeStore()
        await s.refresh()
        XCTAssertFalse(s.offlineLineShown); XCTAssertNil(s.staleNote)
        mock.offline = true
        await s.refresh(); await s.refresh()   // two failed pulls in a row, offline
        XCTAssertTrue(s.planStaleShown)
        XCTAssertFalse(s.offlineLineShown, "the stale line shows instead")
        XCTAssertEqual(s.staleNote, AppStore.replanOfflineNote, "its note says offline, before any tap")
        await s.retryPlan()
        XCTAssertEqual(mock.planReasons, [], "offline: no model call")
        XCTAssertEqual(s.staleNote, AppStore.replanOfflineNote)
        // a server error (not offline): the plain stale line, no note until a re-plan fails
        mock.offline = false; s.allowReplanNowForTesting()
        mock.failAlways["snapshot"] = .server(503, "unavailable")
        await s.refresh(); await s.refresh()
        XCTAssertFalse(s.offlineLineShown)
        XCTAssertNil(s.staleNote)
        // fresh again: no stale line, no note
        mock.failAlways["snapshot"] = nil
        await s.refresh()
        XCTAssertFalse(s.planStaleShown); XCTAssertNil(s.staleNote)
    }
}
