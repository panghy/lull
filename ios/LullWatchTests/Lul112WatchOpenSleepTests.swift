import XCTest
@testable import LullWatch

/// LUL-112 (Watch half): Asleep while a sleep is open writes nothing and says "Already asleep since 2:10 PM"; the Watch sends `X-Lull-Caps`.
@MainActor final class Lul112WatchOpenSleepTests: XCTestCase {
    let now = Fixture.now
    let sid = "5e5e5e5e-0000-4000-8000-0000000000c1"

    private func snapshotWithOpenSleep() -> WatchSnapshot {
        let sleep = Fixture.sleep(open: true, start: now.addingTimeInterval(-40 * 60), id: sid)
        return Fixture.snapshot(events: [Fixture.baby1: [sleep]])
    }
    private func openState() -> WatchNowState { WatchNowState.compute(events: [Fixture.sleep(open: true, start: now.addingTimeInterval(-40 * 60), id: sid)], plan: nil, now: now) }

    func testAsleepWithASleepOpenWritesNothingAndSaysSo() throws {
        let p = try XCTUnwrap(WatchQuickLog.plan(.asleep, now: now, state: openState(), snapshot: snapshotWithOpenSleep()))
        XCTAssertTrue(p.ops.isEmpty, "no second sleep")
        XCTAssertNil(p.undo)
        let since = Fmt.time(now.addingTimeInterval(-40 * 60))
        XCTAssertEqual(p.notice, "Already asleep since \(since)")
    }

    func testAsleepWithNothingOpenIsUnchanged() throws {
        let awake = WatchNowState.compute(events: [], plan: nil, now: now)
        let p = try XCTUnwrap(WatchQuickLog.plan(.asleep, now: now, state: awake, snapshot: Fixture.snapshot()))
        XCTAssertEqual(p.ops.count, 1); XCTAssertNil(p.notice)
    }

    func testTheStoreQueuesNothingAndShowsTheNotice() {
        let store = Fixture.store(snapshot: snapshotWithOpenSleep())
        XCTAssertNil(store.perform(.asleep))
        XCTAssertEqual(store.alreadyAsleepNotice, "Already asleep since \(Fmt.time(now.addingTimeInterval(-40 * 60)))")
        XCTAssertEqual(store.historyEvents().filter { $0.type == EventKind.sleep }.count, 1)
        XCTAssertNil(store.undoPill)
    }

    func testTheWatchSendsTheCapabilityHeader() throws {
        let c = WatchAPIClient(base: URL(string: "https://lull.test/api")!, session: StubTransport.session(), tokenProvider: { "tok" })
        XCTAssertEqual(try c.urlRequest("POST", "events").value(forHTTPHeaderField: "X-Lull-Caps"), "open-sleep-ask")
        XCTAssertEqual(try c.urlRequest("GET", "sync").value(forHTTPHeaderField: "X-Lull-Caps"), "open-sleep-ask")
    }
}
