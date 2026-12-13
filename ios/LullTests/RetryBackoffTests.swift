import XCTest
import SwiftData
@testable import Lull

/// No "plan not refreshed" message: while the plan is old and the backend fails, the planning light stays and pulls are retried with a
/// growing delay (2, 4, 8 ... 60 s, with jitter), paused in the background, at once on the foreground, reset on success.
@MainActor final class RetryBackoffTests: XCTestCase {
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

    func testTheDelaysGrowFrom2SecondsTo60WithJitter() {
        XCTAssertEqual((0..<8).map { Backoff.delay(attempt: $0, jitter: 1) }, [2, 4, 8, 16, 32, 60, 60, 60])
        XCTAssertEqual(Backoff.delay(attempt: 3, jitter: 0.8), 12.8, accuracy: 0.001)
        XCTAssertEqual(Backoff.delay(attempt: 3, jitter: 1.2), 19.2, accuracy: 0.001)
        for a in 0..<10 { let d = Backoff.delay(attempt: a); XCTAssertLessThanOrEqual(d, 72); XCTAssertGreaterThanOrEqual(d, 1.6) }
    }

    func testAFailureKeepsTheLightOnAndSchedulesRetriesWithGrowingDelays() async throws {
        let (s, m) = try makeStore()
        var delays: [TimeInterval] = []
        s.retryWait = { d in delays.append(d); if delays.count >= 4 { try await Task.sleep(for: .seconds(3600)) } }
        s.retryJitter = { 1 }
        m.offline = true
        await s.refresh()
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertTrue(s.isPlanning, "the planning light stays while the backend fails")
        XCTAssertEqual(delays, [2, 4, 8, 16], "retries with growing delays")
    }

    func testSuccessClearsTheLightAndResetsTheBackoff() async throws {
        let (s, m) = try makeStore()
        var delays: [TimeInterval] = []
        s.retryWait = { d in delays.append(d); try await Task.sleep(for: .milliseconds(20)) }
        s.retryJitter = { 1 }
        m.offline = true
        await s.refresh()
        try await Task.sleep(for: .milliseconds(150))
        m.offline = false
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertFalse(s.isPlanning, "a good pull ends it")
        let count = delays.count
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(delays.count, count, "and no more retries are scheduled")
        m.offline = true
        await s.refresh()
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(delays[count], 2, "the next failure starts again at 2 s")
    }

    func testRetriesPauseInTheBackgroundAndRunAtOnceOnTheForeground() async throws {
        let (s, m) = try makeStore()
        var delays: [TimeInterval] = []
        s.retryWait = { d in delays.append(d); try await Task.sleep(for: .seconds(3600)) }
        m.offline = true
        await s.refresh()
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(delays.count, 1)
        s.pauseRetries()
        XCTAssertFalse(s.retryScheduled, "nothing waits in the background")
        m.offline = false
        await s.resumeRetries()
        XCTAssertFalse(s.isPlanning, "the foreground pull ran at once and worked")
    }

    func testSigningOutStopsTheRetriesAndResetsTheBackoff() async throws {
        let (s, m) = try makeStore()
        var delays: [TimeInterval] = []
        s.retryWait = { d in delays.append(d); try await Task.sleep(for: .seconds(3600)) }
        s.retryJitter = { 1 }
        m.offline = true
        await s.refresh()
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertTrue(s.retryScheduled)
        s.expireSession()
        XCTAssertFalse(s.retryScheduled, "wipeLocal stops them")
    }
}
