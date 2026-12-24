import XCTest
import SwiftData
@testable import Lull

/// The quiet offline line on Home ("Offline — your changes are saved on this phone"): shown while the phone is offline, or once the
/// plan pulls have failed at least twice in a row; gone as soon as a pull or a write succeeds. The planning light is unchanged.
@MainActor final class OfflineLineTests: XCTestCase {
    var cal = Calendar.current
    var clockNow: Date!
    var containers: [ModelContainer] = []
    override func setUp() async throws { clockNow = cal.date(from: DateComponents(year: 2026, month: 12, day: 8, hour: 14, minute: 10))! }

    func makeStore() throws -> (AppStore, MockAPIClient) {
        let mock = MockAPIClient(clock: { self.clockNow }, seed: false); mock.calendar = cal
        let c = try LullSchema.container(inMemory: true); containers.append(c)
        let session = SessionStore(useKeychain: false); session.token = "t1"
        let s = AppStore(api: mock, context: c.mainContext, session: session, clock: { self.clockNow }, calendar: cal)
        // no retry runs by itself in these tests: each pull is the test's own
        s.retryWait = { _ in try await Task.sleep(for: .seconds(3600)) }
        return (s, mock)
    }

    // MARK: The rule

    func testTheLineShowsWhenOfflineOrAfterTwoFailuresAndGoesOnSuccess() {
        var l = OfflineLine()
        XCTAssertFalse(l.isShown, "nothing has failed")
        l.failed(APIError.offline)
        XCTAssertFalse(l.isShown, "one offline blip: not yet, the retry may well work")
        l.failed(APIError.offline)
        XCTAssertTrue(l.isShown, "offline twice in a row")
        l.succeeded()
        XCTAssertFalse(l.isShown, "a pull or a write got through")
        l.failed(APIError.server(500, ""))
        XCTAssertFalse(l.isShown, "one server failure: the retry may well work")
        l.failed(APIError.server(503, ""))
        XCTAssertTrue(l.isShown, "failed twice: the back-off is retrying")
        l.succeeded()
        XCTAssertFalse(l.isShown)
        XCTAssertEqual(OfflineLine.text, "Offline — your changes are saved on this phone")
    }

    func testASingleOfflineBlipThenASuccessNeverShowsTheLine() {
        var l = OfflineLine()
        l.failed(APIError.offline)
        XCTAssertFalse(l.isShown)
        l.succeeded()
        l.failed(APIError.offline)
        XCTAssertFalse(l.isShown, "a success in between starts the count again")
    }

    // MARK: In the store

    func testOfflinePullsShowTheLineAndAPullThatWorksHidesIt() async throws {
        let (s, m) = try makeStore()
        XCTAssertFalse(s.offlineLine.isShown)
        m.offline = true
        await s.refresh()
        XCTAssertFalse(s.offlineLine.isShown, "one failed pull")
        await s.refresh()
        XCTAssertTrue(s.offlineLine.isShown, "two in a row")
        XCTAssertTrue(s.isPlanning, "the planning light is unchanged")
        m.offline = false
        await s.refresh()
        XCTAssertFalse(s.offlineLine.isShown)
    }

    func testServerFailuresShowTheLineFromTheSecond() async throws {
        let (s, m) = try makeStore()
        m.failAlways["snapshot"] = .server(500, "")
        await s.refresh()
        XCTAssertFalse(s.offlineLine.isShown, "one failure")
        await s.refresh()
        XCTAssertTrue(s.offlineLine.isShown, "two in a row")
        m.failAlways["snapshot"] = nil
        await s.refresh()
        XCTAssertFalse(s.offlineLine.isShown)
    }

    func testAWriteThatGetsThroughHidesTheLine() async throws {
        let (s, m) = try makeStore()
        m.offline = true
        s.log(EventKind.diaper, payload: ["kind": "wet"])
        await s.flush()
        await s.flush()
        XCTAssertTrue(s.offlineLine.isShown)
        XCTAssertEqual(s.pendingCount, 1, "the change is kept on the phone")
        m.offline = false
        // only the write: the pull may still fail, the line goes because something got through
        m.failAlways["snapshot"] = .server(500, "")
        await s.flush()
        XCTAssertEqual(s.pendingCount, 0)
        XCTAssertFalse(s.offlineLine.isShown)
    }

    func testSigningOutForgetsTheLine() async throws {
        let (s, m) = try makeStore()
        m.offline = true
        await s.refresh(); await s.refresh()
        XCTAssertTrue(s.offlineLine.isShown)
        s.wipeLocal()
        XCTAssertFalse(s.offlineLine.isShown, "a new account does not start offline")
    }

    /// One quiet line at most: a failure (a write or a pull) leaves the plan stale, and the stale line ("Plan not refreshed · Try again",
    /// its note saying offline) takes the offline line's place; the network-blocked message never brings the offline line back.
    func testTheStaleLineTakesTheOfflineLinesPlace() async throws {
        let (s, m) = try makeStore()
        m.offline = true
        s.log(EventKind.diaper, payload: ["kind": "wet"])
        await s.flush(); await s.flush()
        XCTAssertTrue(s.offlineLine.isShown, "two failures in a row")
        XCTAssertTrue(s.planStaleShown)
        XCTAssertFalse(s.offlineLineShown, "the stale line shows instead")
        XCTAssertEqual(s.staleNote, AppStore.replanOfflineNote, "and says offline")
        XCTAssertEqual(s.staleNote, "You're offline. The plan refreshes once you're back.", "exact rendered replanNote copy")
        // a change made offline is kept and the quiet stale line stays (never replaced by offlineLine)
        s.startFeed(side: "left", at: clockNow)
        XCTAssertNotNil(s.feed)
        XCTAssertTrue(s.staleLineShown)
        XCTAssertFalse(s.offlineLineShown)
        XCTAssertEqual(s.staleNote, "You're offline. The plan refreshes once you're back.")
        s.lastError = AppStore.blockedMessage(.server(403, "<html>"))
        XCTAssertFalse(s.offlineLineShown)
        s.lastError = nil
        XCTAssertFalse(s.offlineLineShown)
        m.offline = false
        await s.refresh()
        XCTAssertFalse(s.planStaleShown); XCTAssertFalse(s.offlineLineShown); XCTAssertNil(s.staleNote)
    }
}
