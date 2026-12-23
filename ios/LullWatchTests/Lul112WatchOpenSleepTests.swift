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
        XCTAssertEqual(p.notice, "Asleep since \(WatchFmt.short(now.addingTimeInterval(-40 * 60)))")
    }

    func testAsleepWithNothingOpenIsUnchanged() throws {
        let awake = WatchNowState.compute(events: [], plan: nil, now: now)
        let p = try XCTUnwrap(WatchQuickLog.plan(.asleep, now: now, state: awake, snapshot: Fixture.snapshot()))
        XCTAssertEqual(p.ops.count, 1); XCTAssertNil(p.notice)
    }

    func testTheStoreQueuesNothingAndShowsTheNotice() {
        let store = Fixture.store(snapshot: snapshotWithOpenSleep())
        XCTAssertNil(store.perform(.asleep))
        XCTAssertEqual(store.alreadyAsleepNotice, "Asleep since \(WatchFmt.short(now.addingTimeInterval(-40 * 60)))")
        XCTAssertEqual(store.historyEvents().filter { $0.type == EventKind.sleep }.count, 1)
        XCTAssertNil(store.undoPill)
    }

    func testTheWatchSendsTheCapabilityHeader() throws {
        let c = WatchAPIClient(base: URL(string: "https://lull.test/api")!, session: StubTransport.session(), tokenProvider: { "tok" })
        XCTAssertEqual(try c.urlRequest("POST", "events").value(forHTTPHeaderField: "X-Lull-Caps"), "open-sleep-ask")
        XCTAssertEqual(try c.urlRequest("GET", "sync").value(forHTTPHeaderField: "X-Lull-Caps"), "open-sleep-ask")
    }

    // MARK: A 409 open_sleep from the server (two devices racing, or a re-open while another sleep is open)

    private static let conflict = Data(#"{"error":{"code":"open_sleep","message":"A sleep is already open."},"openSleep":{"id":"5e5e5e5e-0000-4000-8000-0000000000c1","start":"2027-01-15T07:30:00Z","isNight":false,"expectedWakeAt":null,"startedBy":null}}"#.utf8)

    @MainActor private func waitUntil(timeout: TimeInterval = 5, _ cond: @escaping @MainActor () -> Bool) async {
        let end = Date().addingTimeInterval(timeout)
        while !cond(), Date() < end { try? await Task.sleep(for: .milliseconds(10)) }
    }

    private func syncBody(_ events: [EventDTO]) throws -> Data {
        struct Page: Encodable { var events: [EventDTO]; var cursor: String; var hasMore: Bool }
        return try LullJSON.encoder.encode(Page(events: events, cursor: "c9", hasMore: false))
    }

    @MainActor func testA409ForANewSleepTakesItOutOfTheSnapshotAndPullsTheServersCopy() async throws {
        StubTransport.reset()
        let server = Fixture.sleep(open: true, start: now.addingTimeInterval(-50 * 60), id: sid)
        let body = try syncBody([server])
        StubTransport.handler = { r in
            if r.httpMethod == "POST" { return (409, Self.conflict) }
            return (200, body)
        }
        let store = Fixture.store()
        store.perform(.asleep)
        let refused = store.historyEvents().first { $0.type == EventKind.sleep }?.id
        XCTAssertNotNil(refused)
        await waitUntil { store.queue.count == 0 && store.snapshot.liveEvents(for: Fixture.baby1).contains { $0.id == self.sid } }
        let sleeps = store.snapshot.liveEvents(for: Fixture.baby1).filter { $0.type == EventKind.sleep }
        XCTAssertEqual(sleeps.map(\.id), [sid], "the refused sleep is gone; the server's open sleep is the only one")
        XCTAssertEqual(store.alreadyAsleepNotice, "Asleep since \(WatchFmt.short(server.startAt))")
    }

    @MainActor func testA409OnReopeningRestoresTheServersCopyEvenWhenTheLocalOneIsNewer() async throws {
        StubTransport.reset()
        let ended = Fixture.sleep(open: false, start: now.addingTimeInterval(-3600), id: "5e5e5e5e-0000-4000-8000-0000000000c2")   // the server's copy
        let body = try syncBody([ended])
        StubTransport.handler = { r in r.httpMethod == "PATCH" ? (409, Self.conflict) : (200, body) }
        var local = ended; local.endAt = nil; local.updatedAt = now          // reopened here, newer than the server's
        let store = Fixture.store(snapshot: Fixture.snapshot(events: [Fixture.baby1: [local]]))
        store.queue.enqueue(.reopenEnd(eventId: ended.id, updatedAt: now), babyId: Fixture.baby1)
        store.flush()
        await waitUntil { store.queue.count == 0 && store.snapshot.liveEvents(for: Fixture.baby1).first?.endAt != nil }
        XCTAssertNotNil(store.snapshot.liveEvents(for: Fixture.baby1).first { $0.id == ended.id }?.endAt, "the server's copy is back")
        XCTAssertNotNil(store.alreadyAsleepNotice)
    }

    // MARK: LUL-127: shared server-parity open-sleep start rule is compiled into Watch too

    func testLul127SharedStartedAsNightMatchesServerRuleOnWatch() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        cal.locale = Locale(identifier: "en_US_POSIX")
        func at(_ day: Int, _ h: Int, _ m: Int) -> Date {
            cal.date(from: DateComponents(year: 2026, month: 12, day: day, hour: h, minute: m))!
        }
        func open(_ start: Date, id: String = "5e5e5e5e-0000-4000-8000-000000000127") -> EventDTO {
            EventDTO(id: id, type: EventKind.sleep, start: start, end: nil, payload: ["location": "crib"], source: "watch", updatedAt: start)
        }
        XCTAssertFalse(EventDTO.startedAsNight(open(at(20, 17, 0)), rows: [], calendar: cal), "5:00 PM -> nap")
        XCTAssertFalse(EventDTO.startedAsNight(open(at(20, 18, 29)), rows: [], calendar: cal), "18:29 -> nap")
        XCTAssertTrue(EventDTO.startedAsNight(open(at(20, 18, 30)), rows: [], calendar: cal), "18:30 -> night sleep")
        XCTAssertTrue(EventDTO.startedAsNight(open(at(20, 19, 30)), rows: [], calendar: cal), "19:30 -> night sleep")
        XCTAssertTrue(EventDTO.startedAsNight(open(at(21, 4, 59)), rows: [], calendar: cal), "04:59 -> night sleep")
        XCTAssertFalse(EventDTO.startedAsNight(open(at(21, 5, 0)), rows: [], calendar: cal), "05:00 -> nap")

        var tiedBed = PlanRow(id: "bed-1", kind: PlanKind.bedtime, earliest: at(20, 18, 45), likely: at(20, 19, 0), latest: at(20, 19, 15))
        tiedBed.sleepEventId = "5e5e5e5e-0000-4000-8000-000000000127"
        XCTAssertTrue(EventDTO.startedAsNight(open(at(20, 17, 30)), rows: [tiedBed], calendar: cal), "plan-tied night -> night sleep")
    }
}
