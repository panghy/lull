import XCTest
import SwiftData
@testable import Lull

/// The app against the real server contract (panghy/lull feat/server-foundation, server/README.md).
/// The JSON in `Fixtures` is copied from that README; the wire tests go through `HTTPAPIClient` and a stubbed URLSession.
enum Fixtures {
    static let eventSleep = """
    {"id":"7b0c4a52-3f0e-4c1b-9a51-0d6f2a1b9c11","babyId":"b1","memberId":"m1","type":"sleep",
     "startAt":"2026-12-07T22:10:00.000Z","endAt":"2026-12-08T05:40:00.000Z",
     "payload":{"location":"crib","settled":"pacifier"},"source":"tap","createdAt":"2026-12-08T05:41:00.000Z",
     "updatedAt":"2026-12-08T05:41:00.000Z","deletedAt":null}
    """
    static let eventBottle = """
    {"id":"11111111-2222-4333-8444-555555555555","type":"feed_bottle","startAt":"2026-12-08T06:00:00Z","endAt":null,
     "payload":{"milk":"formula","offeredMl":120,"takenMl":90.5,"extra":{"nested":[1,true,null]}},
     "source":"model","updatedAt":"2026-12-08T06:01:00Z","deletedAt":"2026-12-08T07:00:00Z"}
    """
    static let signInResponse = """
    {"token":"lull_dt_abc","created":true,
     "family":{"id":"f1","timeZone":"Europe/Amsterdam","model":null,"reasoningLevel":"medium","hasOpenRouterKey":false},
     "member":{"id":"2f1c0a9e-0000-4000-8000-000000000001","displayName":"Sam","role":"caregiver"},
     "device":{"id":"d1","platform":"iphone","appBuild":"1.0 (42)","toolManifest":["update_plan@1"],"apnsToken":null,"apnsEnvironment":"production"},
     "baby":{"id":"b1","name":null,"birthDate":null,"dueDate":null,"feedingTypes":[]}}
    """
    static func syncPage(events: [String], cursor: String, hasMore: Bool) -> String {
        #"{"family":{"id":"f1","timeZone":"UTC","model":null,"reasoningLevel":"medium","hasOpenRouterKey":false},"baby":{"id":"b1","name":null,"birthDate":null,"dueDate":null,"feedingTypes":[]},"events":[\#(events.joined(separator: ","))],"cursor":"\#(cursor)","hasMore":\#(hasMore)}"#
    }
    static let pushResults = """
    {"results":[
      {"id":"a","status":"created","event":\(eventSleep)},
      {"id":"b","status":"unchanged","event":\(eventSleep)},
      {"id":"c","status":"updated","event":\(eventSleep)},
      {"id":"d","status":"stale","event":\(eventSleep)},
      {"id":"e","status":"rejected","error":{"code":"invalid_event","message":"payload.kind: Invalid option"}}]}
    """
    static let staleBody = """
    {"error":{"code":"stale","message":"The stored event is newer."},"event":\(eventSleep)}
    """
}

final class HTTPStub: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var requests: [(request: URLRequest, body: Data)] = []
    nonisolated(unsafe) static var headers: [String: String] = [:]
    nonisolated(unsafe) static var respond: (URLRequest, Data) -> (Int, String) = { _, _ in (200, "{}") }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        var data = request.httpBody ?? Data()
        if data.isEmpty, let s = request.httpBodyStream {
            s.open(); defer { s.close() }
            var buf = [UInt8](repeating: 0, count: 4096)
            while s.hasBytesAvailable { let n = s.read(&buf, maxLength: buf.count); if n <= 0 { break }; data.append(buf, count: n) }
        }
        HTTPStub.requests.append((request, data))
        let (code, body) = HTTPStub.respond(request, data)
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: code, httpVersion: nil, headerFields: HTTPStub.headers)!,
                            cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

@MainActor final class ServerContractTests: XCTestCase {
    var cal = Calendar.current
    var now: Date!
    var clockNow: Date!
    var containers: [ModelContainer] = []

    override func setUp() async throws {
        now = date(2026, 12, 8, 14, 10)
        clockNow = now
        HTTPStub.requests = []
        HTTPStub.respond = { _, _ in (200, "{}") }
    }

    func date(_ y: Int, _ mo: Int, _ d: Int, _ h: Int, _ m: Int) -> Date {
        cal.date(from: DateComponents(year: y, month: mo, day: d, hour: h, minute: m))!
    }

    func makeStore(api: MockAPIClient? = nil, container: ModelContainer? = nil) throws -> (AppStore, MockAPIClient, SessionStore) {
        let mock = api ?? MockAPIClient(clock: { self.clockNow }, seed: false)
        mock.calendar = cal
        let c = try container ?? LullSchema.container(inMemory: true)
        containers.append(c)
        let session = SessionStore(useKeychain: false)
        session.token = "t1"
        let store = AppStore(api: mock, context: c.mainContext, session: session, clock: { self.clockNow }, calendar: cal)
        return (store, mock, session)
    }

    func http() -> HTTPAPIClient {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [HTTPStub.self]
        return HTTPAPIClient(session: URLSession(configuration: cfg), tokenProvider: { "tok" })
    }

    func json(_ d: Data) throws -> [String: Any] { try XCTUnwrap(try JSONSerialization.jsonObject(with: d) as? [String: Any]) }

    // MARK: 2. Event shape

    func testTypeNamesMatchTheServer() {
        XCTAssertEqual(EventKind.breast, "feed_breast")
        XCTAssertEqual(EventKind.bottle, "feed_bottle")
        XCTAssertEqual([EventKind.sleep, EventKind.diaper, EventKind.cue, EventKind.stir, EventKind.decision, EventKind.note, EventKind.status],
                       ["sleep", "diaper", "cue", "stir", "decision", "note", "status"])
    }

    func testEventEncodesWithServerFieldNames() throws {
        let e = EventDTO(id: "7B0C4A52-3F0E-4C1B-9A51-0D6F2A1B9C11", type: EventKind.sleep, start: now, end: now.addingTimeInterval(600),
                         payload: ["location": "crib"], source: "tap", updatedAt: now)
        let o = try json(LullJSON.encoder.encode(e))
        XCTAssertEqual(o["id"] as? String, "7b0c4a52-3f0e-4c1b-9a51-0d6f2a1b9c11", "ids are lower case")
        XCTAssertNotNil(o["startAt"]); XCTAssertNotNil(o["endAt"])
        for old in ["start", "end", "deleted"] { XCTAssertNil(o[old], old) }
        XCTAssertTrue((o["startAt"] as? String ?? "").contains("."), "milliseconds, so a tie on updatedAt is rare")
        XCTAssertTrue((o["updatedAt"] as? String ?? "").contains("."))
        XCTAssertNil(o["deletedAt"] as? String)
    }

    func testDeletedEventEncodesDeletedAt() throws {
        var e = EventDTO(type: EventKind.note, start: now, payload: ["text": "x"], updatedAt: now)
        e.deleted = true
        XCTAssertNotNil(try json(LullJSON.encoder.encode(e))["deletedAt"] as? String)
    }

    func testServerEventDecodes() throws {
        let e = try LullJSON.decoder.decode(EventDTO.self, from: Data(Fixtures.eventSleep.utf8))
        XCTAssertEqual(e.id, "7b0c4a52-3f0e-4c1b-9a51-0d6f2a1b9c11")
        XCTAssertEqual(e.type, "sleep")
        XCTAssertNotNil(e.end)
        XCTAssertEqual(e.payload["location"], "crib")
        XCTAssertFalse(e.deleted)
    }

    func testTypedPayloadsDecodeAndRoundTrip() throws {
        let e = try LullJSON.decoder.decode(EventDTO.self, from: Data(Fixtures.eventBottle.utf8))
        XCTAssertEqual(e.type, EventKind.bottle)
        XCTAssertEqual(e.payload["offeredMl"], .number(120))
        XCTAssertEqual(e.payload["takenMl"], .number(90.5))
        XCTAssertEqual(e.payload["milk"], "formula")
        XCTAssertEqual(e.payload["extra"], .object(["nested": .array([.number(1), .bool(true), .null])]))
        XCTAssertTrue(e.deleted)
        let again = try LullJSON.decoder.decode(EventDTO.self, from: LullJSON.encoder.encode(e))
        XCTAssertEqual(again.payload, e.payload)
        let wire = try json(LullJSON.encoder.encode(e))
        XCTAssertEqual((wire["payload"] as? [String: Any])?["offeredMl"] as? Int, 120, "a whole number goes out as 120, not a string")
    }

    func testIdsAreLowerCaseEverywhere() throws {
        let fresh = EventDTO(type: "note", start: now)
        XCTAssertEqual(fresh.id, fresh.id.lowercased())
        XCTAssertEqual(EventDTO(id: "ABC-DEF", type: "note", start: now).id, "abc-def")
        let (store, _, _) = try makeStore()
        let e = store.log(EventKind.note, payload: ["text": "x"])
        XCTAssertEqual(e.id, e.id.lowercased())
        XCTAssertNotNil(store.event(id: e.id.uppercased()))
    }

    func testDraftsWriteServerPayloads() {
        var d = EventDraft(now: now)
        d.type = EventKind.bottle; d.ml = "120"; d.milk = "breast milk"
        var p = d.event().payload
        XCTAssertEqual(p["offeredMl"], .number(120)); XCTAssertEqual(p["takenMl"], .number(120)); XCTAssertEqual(p["milk"], "breast_milk")
        XCTAssertNil(p["ml"]); XCTAssertNil(p["instant"])
        d.milk = "formula"; XCTAssertEqual(d.event().payload["milk"], "formula")
        d.type = EventKind.breast; d.side = "left"
        XCTAssertEqual(d.event().payload["sides"], .array(["left"]))
        d.side = "both"; XCTAssertEqual(d.event().payload["sides"], .array(["left", "right"]))
        d.type = EventKind.sleep; d.location = "crib"; p = d.event().payload
        XCTAssertEqual(p["location"], "crib")
        d.type = EventKind.diaper; d.diaper = "dirty"; XCTAssertEqual(d.event().payload["kind"], "dirty")
        d.type = EventKind.bottle; d.ml = "abc"
        XCTAssertNil(d.event().payload["offeredMl"], "an amount that is not a number is left out, not sent as text")
    }

    func testEditingATypedEventKeepsItsFields() throws {
        let e = try LullJSON.decoder.decode(EventDTO.self, from: Data(Fixtures.eventBottle.utf8))
        let d = EventDraft(event: e)
        XCTAssertEqual(d.ml, "90.5")
        XCTAssertEqual(d.milk, "formula")
        XCTAssertEqual(d.event(id: e.id).payload["extra"], e.payload["extra"], "unknown fields survive an edit")
    }

    func testEverythingTheAppWritesPassesTheServerRules() async throws {
        let (store, mock, _) = try makeStore()
        mock.servesPlan = false
        store.log(EventKind.sleep, payload: ["location": "crib"])
        store.log(EventKind.diaper, payload: ["kind": "wet"])
        store.log(EventKind.cue, payload: ["kind": "rubbing_eyes"])
        store.log(EventKind.stir, payload: ["level": "stirring"])
        store.log(EventKind.note, payload: ["text": "hi"])
        store.log(EventKind.breast)
        var d = EventDraft(now: now); d.type = EventKind.bottle
        store.log(d.type, start: d.start, end: d.start, payload: d.event().payload)
        d.type = EventKind.breast; d.side = "both"
        store.log(d.type, start: d.start, end: d.start, payload: d.event().payload)
        store.applyDecision(choice: "waking_now", context: ["decisionId": "p1", "category": "WAKE"])
        store.log(EventKind.status, payload: ["kind": "teething"])
        await store.flush()
        XCTAssertEqual(mock.rejectedByValidation, [], "the mock port of the server's rules rejected: \(mock.rejectedByValidation)")
        XCTAssertEqual(store.pendingCount, 0)
        XCTAssertNil(store.lastError)
        let decision = mock.liveEvents.first { $0.type == EventKind.decision }
        XCTAssertEqual(decision?.payload["promptId"], "p1")
        XCTAssertEqual(decision?.payload["choice"], "waking_now")
    }

    func testMockRejectsWhatTheServerRejects() async throws {
        let mock = MockAPIClient(clock: { self.now })
        let bad = [EventDTO(type: "breast", start: now), EventDTO(type: EventKind.diaper, start: now, payload: ["kind": "green"]),
                   EventDTO(type: EventKind.status, start: now, payload: ["status": "teething"]),
                   EventDTO(type: EventKind.bottle, start: now, payload: ["offeredMl": "120"]),
                   EventDTO(type: EventKind.note, start: now, end: now.addingTimeInterval(-60), payload: ["text": "x"])]
        let r = try await mock.pushEvents(bad)
        XCTAssertEqual(r.results.map(\.status), Array(repeating: .rejected, count: 5))
    }

    // MARK: 2. Legacy cache

    func testOldCacheIsMigrated() throws {
        let c = try LullSchema.container(inMemory: true)
        containers.append(c)
        let legacy = EventDTO(id: "ABCDEF00-0000-4000-8000-000000000001", type: "bottle", start: now, end: nil,
                              payload: ["ml": "120", "milk": "formula", "instant": "1"], updatedAt: now)
        c.mainContext.insert(CachedEvent(legacy, localOnly: true))
        let breast = EventDTO(id: "ABCDEF00-0000-4000-8000-000000000002", type: "breast", start: now, payload: ["side": "right"], updatedAt: now)
        c.mainContext.insert(CachedEvent(breast))
        let status = EventDTO(id: "ABCDEF00-0000-4000-8000-000000000003", type: "status", start: now, payload: ["status": "teething"], updatedAt: now)
        c.mainContext.insert(CachedEvent(status))
        c.mainContext.insert(PendingOp(kind: "put", eventID: "ABCDEF00-0000-4000-8000-000000000001", createdAt: now))
        try c.mainContext.save()
        let (store, _, _) = try makeStore(container: c)
        let byID = Dictionary(uniqueKeysWithValues: store.events.map { ($0.id, $0) })
        let b = try XCTUnwrap(byID["abcdef00-0000-4000-8000-000000000001"])
        XCTAssertEqual(b.type, EventKind.bottle)
        XCTAssertEqual(b.payload["offeredMl"], .number(120)); XCTAssertEqual(b.payload["takenMl"], .number(120))
        XCTAssertNil(b.payload["ml"]); XCTAssertNil(b.payload["instant"])
        XCTAssertEqual(b.end, b.start, "an instant bottle becomes a finished feed")
        let br = try XCTUnwrap(byID["abcdef00-0000-4000-8000-000000000002"])
        XCTAssertEqual(br.type, EventKind.breast); XCTAssertEqual(br.payload["sides"], .array(["right"]))
        let st = try XCTUnwrap(byID["abcdef00-0000-4000-8000-000000000003"])
        XCTAssertEqual(st.payload["kind"], "teething"); XCTAssertNil(st.payload["status"])
        XCTAssertEqual(try c.mainContext.fetch(FetchDescriptor<PendingOp>()).map(\.eventID), ["abcdef00-0000-4000-8000-000000000001"])
    }

    // MARK: 1. Sync

    func testSyncPagesUntilHasMoreIsFalse() async throws {
        let (store, mock, _) = try makeStore()
        mock.servesPlan = false
        mock.pageLimit = 500
        mock.seedServerEvents(1200)
        await store.refresh()
        XCTAssertEqual(mock.syncRequests.map { $0 ?? "nil" }, ["nil", "500", "1000"])
        XCTAssertEqual(store.events.count, 1200)
        await store.refresh()
        XCTAssertEqual(mock.syncRequests.last, "1200", "the next pull starts at the saved cursor")
        XCTAssertEqual(mock.syncRequests.count, 4)
    }

    func testCursorSurvivesARelaunch() async throws {
        let (store, mock, _) = try makeStore()
        mock.servesPlan = false
        mock.seedServerEvents(3)
        await store.refresh()
        let (again, _, _) = try makeStore(api: mock, container: containers.last!)
        await again.refresh()
        XCTAssertEqual(mock.syncRequests.last, "3")
    }

    func testDeletedEventsFromAPullDisappear() async throws {
        let (store, mock, _) = try makeStore()
        mock.servesPlan = false
        let e = store.log(EventKind.note, payload: ["text": "x"])
        await store.flush()
        mock.serverDelete(e.id)
        await store.refresh()
        XCTAssertNil(store.event(id: e.id))
    }

    func testPullKeepsLocalWriteOfEventWithQueuedOp() async throws {
        let (store, mock, _) = try makeStore()
        mock.servesPlan = false
        let e = store.log(EventKind.note, payload: ["text": "mine"])
        mock.offline = true
        await store.flush()
        mock.offline = false
        var theirs = e; theirs.payload["text"] = "theirs"; theirs.updatedAt = now.addingTimeInterval(-3600)
        mock.serverUpsert(theirs)
        mock.failOnce["put"] = .server(503, "busy")
        await store.refresh()
        XCTAssertEqual(store.event(id: e.id)?.payload["text"], "mine")
    }

    func testPullAppliesNoPlanWhenServerHasNone() async throws {
        let (store, mock, session) = try makeStore()
        mock.servesPlan = false
        mock.seedServerEvents(2)
        await store.refresh()
        XCTAssertNil(store.plan)
        XCTAssertEqual(store.events.count, 2)
        XCTAssertEqual(store.home.phase, .awake)
        XCTAssertNotNil(session.token)
        XCTAssertFalse(store.planNotRefreshed)
    }

    // MARK: 1. Push

    func testQueuedWritesGoOutInOneBatch() async throws {
        let (store, mock, _) = try makeStore()
        mock.servesPlan = false
        mock.offline = true
        for i in 0..<3 { store.log(EventKind.note, payload: ["text": .string("n\(i)")]) }
        mock.offline = false
        await store.flush()
        XCTAssertEqual(mock.pushBatches.map(\.count), [3])
        XCTAssertEqual(store.pendingCount, 0)
        XCTAssertEqual(mock.liveEvents.count, 3)
    }

    func testBatchesAreAtMost500() async throws {
        let (store, mock, _) = try makeStore()
        mock.servesPlan = false
        mock.offline = true
        for i in 0..<501 { store.log(EventKind.note, payload: ["text": .string("n\(i)")]) }
        mock.offline = false
        await store.flush()
        XCTAssertEqual(mock.pushBatches.map(\.count), [500, 1])
    }

    func testRepeatedPushIsUnchangedAndRemovesTheOp() async throws {
        let (store, mock, _) = try makeStore()
        mock.servesPlan = false
        let e = store.log(EventKind.note, payload: ["text": "x"])
        await store.flush()
        _ = try await mock.pushEvents([try XCTUnwrap(store.events.first { $0.id == e.id })])
        XCTAssertEqual(mock.lastPushStatuses, [.unchanged])
    }

    func testStaleResultMeansTheServerCopyWins() async throws {
        let (store, mock, _) = try makeStore()
        mock.servesPlan = false
        let e = store.log(EventKind.note, payload: ["text": "mine"])
        var newer = e; newer.payload["text"] = "from the other phone"; newer.updatedAt = now.addingTimeInterval(3600)
        mock.serverUpsert(newer)
        await store.flush()
        XCTAssertEqual(store.pendingCount, 0)
        XCTAssertEqual(store.event(id: e.id)?.payload["text"], "from the other phone")
        XCTAssertNil(store.lastError, "a stale write is not an error the parent can fix")
    }

    func testRejectedResultDropsOnlyThatEvent() async throws {
        let (store, mock, _) = try makeStore()
        mock.servesPlan = false
        mock.offline = true
        let bad = store.log(EventKind.note, payload: ["text": "bad"])
        let good = store.log(EventKind.diaper, payload: ["kind": "wet"])
        mock.offline = false
        mock.rejectPut = { $0.id == bad.id ? .server(422, "invalid_event") : nil }
        await store.flush()
        XCTAssertEqual(store.pendingCount, 0)
        XCTAssertNotNil(mock.events[good.id])
        XCTAssertNil(store.event(id: bad.id))
        XCTAssertNotNil(store.lastError)
    }

    func testWholePushRefusedWith400FallsBackToOneByOne() async throws {
        let (store, mock, _) = try makeStore()
        mock.servesPlan = false
        mock.offline = true
        for i in 0..<3 { store.log(EventKind.note, payload: ["text": .string("n\(i)")]) }
        mock.offline = false
        mock.failBatchOnce = .server(400, "events.1.id: must be a UUID")
        await store.flush()
        XCTAssertEqual(mock.pushBatches.map(\.count), [3, 1, 1, 1])
        XCTAssertEqual(store.pendingCount, 0)
    }

    func test503KeepsTheWriteQueued() async throws {
        let (store, mock, _) = try makeStore()
        mock.servesPlan = false
        mock.failOnce["push"] = .server(503, "db_unavailable")
        store.log(EventKind.note, payload: ["text": "x"])
        await store.flush()
        XCTAssertEqual(store.pendingCount, 1)
        XCTAssertNil(store.lastError)
        await store.flush()
        XCTAssertEqual(store.pendingCount, 0)
    }

    func testEditsOfOneEventNeverTieOnTheClock() async throws {
        let (store, mock, _) = try makeStore()
        mock.servesPlan = false
        let s = store.log(EventKind.sleep, payload: ["location": "crib"])
        await store.flush()
        store.endOpen(store.event(id: s.id)!)
        await store.flush()
        XCTAssertNotNil(mock.events[s.id]?.end, "the second write has a newer updatedAt even with a frozen clock")
        XCTAssertEqual(mock.patchRequests.map(\.id), [s.id], "an edit of an event the server has is a PATCH")
    }

    // MARK: 1. Delete

    func testDeleteSendsTheEventClock() async throws {
        let (store, mock, _) = try makeStore()
        mock.servesPlan = false
        let e = store.log(EventKind.note, payload: ["text": "x"])
        await store.flush()
        clockNow = now.addingTimeInterval(60)
        store.delete(id: e.id)
        await store.flush()
        let sent = try XCTUnwrap(mock.deleteRequests.first)
        XCTAssertEqual(sent.id, e.id)
        XCTAssertGreaterThan(try XCTUnwrap(sent.updatedAt), e.updatedAt)
        XCTAssertEqual(mock.events[e.id]?.deleted, true)
        XCTAssertEqual(store.pendingCount, 0)
    }

    func testDelete409StaleRestoresTheServerCopy() async throws {
        let (store, mock, _) = try makeStore()
        mock.servesPlan = false
        let e = store.log(EventKind.note, payload: ["text": "x"])
        await store.flush()
        var newer = e; newer.payload["text"] = "edited elsewhere"; newer.updatedAt = now.addingTimeInterval(7200)
        mock.serverUpsert(newer)
        store.delete(id: e.id)
        await store.flush()
        XCTAssertEqual(store.pendingCount, 0)
        XCTAssertEqual(store.event(id: e.id)?.payload["text"], "edited elsewhere")
    }

    // MARK: Wire

    func testSyncRequestPathAndQuery() async throws {
        HTTPStub.respond = { _, _ in (200, Fixtures.syncPage(events: [Fixtures.eventSleep, Fixtures.eventBottle], cursor: "42", hasMore: true)) }
        let page = try await http().sync(since: nil, limit: 500)
        XCTAssertEqual(page.events.count, 2); XCTAssertEqual(page.cursor, "42"); XCTAssertTrue(page.hasMore)
        XCTAssertNil(page.update)
        _ = try await http().sync(since: "42", limit: 1000)
        let urls = HTTPStub.requests.map { $0.request.url!.absoluteString }
        XCTAssertEqual(urls, ["https://lull.family/api/sync?limit=500", "https://lull.family/api/sync?since=42&limit=1000"])
        XCTAssertEqual(HTTPStub.requests[0].request.httpMethod, "GET")
        XCTAssertEqual(HTTPStub.requests[0].request.value(forHTTPHeaderField: "Authorization"), "Bearer tok")
    }

    func testPushBodyAndResultsOnTheWire() async throws {
        HTTPStub.respond = { _, _ in (200, Fixtures.pushResults) }
        let e = EventDTO(type: EventKind.note, start: now, payload: ["text": "x"], updatedAt: now)
        let r = try await http().pushEvents([e, e, e, e, e])
        XCTAssertEqual(r.results.map(\.status), [.created, .unchanged, .updated, .stale, .rejected])
        XCTAssertNotNil(r.results[3].event); XCTAssertNil(r.results[4].event)
        XCTAssertEqual(r.results[4].error?.code, "invalid_event")
        let req = HTTPStub.requests[0]
        XCTAssertEqual(req.request.httpMethod, "POST"); XCTAssertEqual(req.request.url?.path, "/api/events")
        let events = try XCTUnwrap(try json(req.body)["events"] as? [[String: Any]])
        XCTAssertEqual(events.count, 5)
        XCTAssertEqual(Set(events[0].keys), ["id", "type", "startAt", "payload", "source", "updatedAt"])
    }

    func testDeleteRequestOnTheWire() async throws {
        HTTPStub.respond = { _, _ in (200, #"{"event":\#(Fixtures.eventSleep)}"#) }
        let at = Date(timeIntervalSince1970: 1_796_000_000.125)
        let r = try await http().deleteEvent(id: "7b0c4a52-3f0e-4c1b-9a51-0d6f2a1b9c11", updatedAt: at)
        XCTAssertEqual(r.event.id, "7b0c4a52-3f0e-4c1b-9a51-0d6f2a1b9c11")
        let req = HTTPStub.requests[0].request
        XCTAssertEqual(req.httpMethod, "DELETE")
        XCTAssertEqual(req.url?.path, "/api/events/7b0c4a52-3f0e-4c1b-9a51-0d6f2a1b9c11")
        let q = URLComponents(url: req.url!, resolvingAgainstBaseURL: false)?.queryItems
        XCTAssertEqual(q?.first?.name, "updatedAt")
        XCTAssertTrue(q?.first?.value?.hasSuffix(".125Z") ?? false, q?.first?.value ?? "")
    }

    func testStale409OnTheWireCarriesTheStoredEvent() async throws {
        HTTPStub.respond = { _, _ in (409, Fixtures.staleBody) }
        do { _ = try await http().deleteEvent(id: "x", updatedAt: now); XCTFail("expected stale") }
        catch let APIError.stale(e) { XCTAssertEqual(e.id, "7b0c4a52-3f0e-4c1b-9a51-0d6f2a1b9c11") }
    }

    func testSignInBodyAndResponse() async throws {
        HTTPStub.respond = { _, _ in (200, Fixtures.signInResponse) }
        let s = try await http().signIn(identityToken: "idt", nonce: "raw", authorizationCode: "code", timeZone: "Europe/Amsterdam")
        XCTAssertEqual(s.token, "lull_dt_abc")
        XCTAssertEqual(s.memberId, "2f1c0a9e-0000-4000-8000-000000000001", "member.id")
        let body = try json(HTTPStub.requests[0].body)
        XCTAssertEqual(body["timeZone"] as? String, "Europe/Amsterdam")
        XCTAssertEqual(body["nonce"] as? String, "raw"); XCTAssertEqual(body["authorizationCode"] as? String, "code")
        XCTAssertEqual(HTTPStub.requests[0].request.url?.path, "/api/auth/apple")
    }

    func testDeviceRequestOnTheWire() async throws {
        HTTPStub.respond = { _, _ in (200, #"{"device":{"id":"d1"}}"#) }
        try await http().registerDevice(DeviceInfo(apnsToken: String(repeating: "ab", count: 32), apnsEnvironment: "sandbox", appBuild: "1.0 (7)"))
        let req = HTTPStub.requests[0]
        XCTAssertEqual(req.request.httpMethod, "PATCH"); XCTAssertEqual(req.request.url?.path, "/api/device")
        let b = try json(req.body)
        XCTAssertEqual(Set(b.keys), ["apnsToken", "apnsEnvironment", "platform", "appBuild", "toolManifest"])
        XCTAssertEqual(b["apnsEnvironment"] as? String, "sandbox")
        XCTAssertEqual(b["platform"] as? String, "iphone")
        XCTAssertEqual(b["appBuild"] as? String, "1.0 (7)")
        XCTAssertEqual(b["toolManifest"] as? [String], DeviceInfo.supportedTools)
    }

    func testDebugBuildsUseTheSandboxPushServer() {
        #if DEBUG
        XCTAssertEqual(DeviceInfo.currentEnvironment, "sandbox")
        #else
        XCTAssertEqual(DeviceInfo.currentEnvironment, "production")
        #endif
    }

    func testRegistrarSendsDeviceInfo() async throws {
        let mock = MockAPIClient(clock: { self.now })
        let r = DeviceRegistrar(api: mock)
        await r.register(token: String(repeating: "cd", count: 32), build: "1.0 (9)")
        XCTAssertEqual(mock.lastDevice?.appBuild, "1.0 (9)")
        XCTAssertEqual(mock.lastDevice?.apnsEnvironment, DeviceInfo.currentEnvironment)
        XCTAssertEqual(mock.lastDevice?.toolManifest, DeviceInfo.supportedTools)
    }

    // MARK: 5. Routes the server does not have yet

    func testMissingRoutesAreCalm() async throws {
        let (store, mock, session) = try makeStore()
        mock.servesPlan = false
        mock.missingRoutes = ["chat", "questions", "settings", "debug"]
        await store.refresh()
        await store.send("hello")
        XCTAssertNotNil(session.token, "a 404 never signs the app out")
        XCTAssertFalse(store.chatBusy)
        XCTAssertTrue(store.chat.contains { $0.kind == "model" && $0.text.contains("not available") })
        XCTAssertFalse(store.planNotRefreshed)
        XCTAssertEqual(mock.chatHistoryCalls, 1, "one pull asks for the chat once, and nothing loops")
        let m = SettingsModel(api: mock, store: store)
        await m.load(); await m.loadCalls()
        XCTAssertEqual(m.error, "Settings are not available yet.")
        XCTAssertNotNil(session.token)
    }

    func testMissingQuestionRouteKeepsTheQuestion() async throws {
        let (store, mock, session) = try makeStore()
        mock.missingRoutes = ["questions"]
        let q = QuestionDTO(id: "q", items: [QuestionItem(id: "i", text: "?", options: ["a"])], askedAt: now, expiresAt: now.addingTimeInterval(60))
        await store.answer(q, answers: [QuestionAnswer(itemId: "i", option: "a", text: nil, skipped: false)], on: .home)
        XCTAssertNotNil(session.token)
        XCTAssertNotNil(store.lastError)
    }

    func testEventsWorkWithNoPlanAtAll() async throws {
        let (store, mock, _) = try makeStore()
        mock.servesPlan = false
        let s = store.log(EventKind.sleep, payload: ["location": "crib"])
        XCTAssertEqual(store.home.phase, .asleep)
        await store.flush()
        XCTAssertFalse(store.updating)
        store.endOpen(store.event(id: s.id)!)
        await store.flush()
        XCTAssertEqual(store.home.phase, .awake)
        XCTAssertNil(store.plan)
        XCTAssertEqual(store.pendingCount, 0)
        XCTAssertEqual(mock.snapshotLikeCalls, 0, "no pull after an ordinary write")
    }

    // MARK: Fixtures decode

    func testSignInFixtureReadsMemberID() throws {
        let s = try LullJSON.decoder.decode(SessionDTO.self, from: Data(Fixtures.signInResponse.utf8))
        XCTAssertEqual(s.memberId, "2f1c0a9e-0000-4000-8000-000000000001")
    }

    func testDecisionChoiceNamesAreTheDocumentedList() {
        XCTAssertEqual(Set(AppStore.actionChoices.values),
                       ["waking_now", "ten_more", "let_sleep", "putting_down", "not_tired", "feeding", "skip"])
        let api = (try? String(contentsOfFile: #filePath.replacingOccurrences(of: "LullTests/ServerContractTests.swift", with: "API.md"), encoding: .utf8)) ?? ""
        for c in AppStore.actionChoices.values { XCTAssertTrue(api.contains("`\(c)`"), "API.md lists \(c)") }
    }

    // MARK: Cross-check with the server's own code

    /// Writes what the app really sends (every kind of event, the device body, the sign-in body) to the file in
    /// `LULL_WIRE_OUT`, for `ios/contract/wire.test.ts`, which runs it through the server's zod schemas.
    /// Without the variable it only checks that the output is well formed.
    func testWireFixturesForTheServerCheck() async throws {
        let (store, mock, _) = try makeStore()
        mock.servesPlan = false
        store.log(EventKind.sleep, start: now.addingTimeInterval(-3600), end: now.addingTimeInterval(-600), payload: ["location": "crib"])
        store.log(EventKind.diaper, payload: ["kind": "both"])
        store.cue("rubbing_eyes")
        store.log(EventKind.stir, payload: ["level": "crying"])
        store.log(EventKind.note, payload: ["text": "Slept well"])
        store.log(EventKind.breast)
        store.log(EventKind.status, payload: ["kind": "teething"])
        var d = EventDraft(now: now)
        d.type = EventKind.bottle; d.ml = "120"; d.milk = "breast milk"
        store.log(d.type, start: d.start, end: d.start, payload: d.event().payload)
        d.type = EventKind.breast; d.side = "both"
        store.log(d.type, start: d.start.addingTimeInterval(-1800), end: d.start.addingTimeInterval(-1200), payload: d.event().payload)
        let open = store.log(EventKind.sleep, payload: ["location": "stroller"])
        store.applyDecision(choice: "waking_now", context: ["decisionId": "p1", "category": "WAKE", "sleepId": open.id])
        await store.flush()
        store.endOpen(store.event(id: open.id)!)
        let gone = store.log(EventKind.note, payload: ["text": "oops"])
        await store.flush()
        store.delete(id: gone.id)
        await store.flush()
        var restored = try XCTUnwrap(store.events.first { $0.id == open.id }); restored.deleted = false
        store.update(restored)
        await store.flush()
        XCTAssertEqual(mock.rejectedByValidation, [])
        XCTAssertGreaterThanOrEqual(Set(mock.pushedEvents.map(\.type)).count, 9, "every event type the app writes")

        let events = try mock.pushedEvents.map { try JSONSerialization.jsonObject(with: LullJSON.encoder.encode($0)) }
        let sign = try JSONSerialization.jsonObject(with: LullJSON.encoder.encode(
            SignInBody(identityToken: "x.y.z", nonce: AppleSignIn.makeNonce(), authorizationCode: "c1.0.abc", timeZone: TimeZone.current.identifier,
                       device: SignInDevice(appBuild: "1.0 (42)"))))
        let device = try JSONSerialization.jsonObject(with: LullJSON.encoder.encode(
            DeviceInfo(apnsToken: String(repeating: "0a", count: 32), appBuild: "1.0 (42)")))
        let patches = try mock.patchRequests.map { try JSONSerialization.jsonObject(with: LullJSON.encoder.encode(PatchBody($0))) }
        var draft = BabyDraft(now: now, calendar: cal)
        draft.name = "Mika"; draft.feeding = ["breast", "formula"]; draft.hasDueDate = true
        let babies = try [draft.fields(calendar: cal)].map { try JSONSerialization.jsonObject(with: LullJSON.encoder.encode($0)) }
        let doc: [String: Any] = ["events": events, "patches": patches, "babies": babies, "deviceNoToken": try JSONSerialization.jsonObject(with: LullJSON.encoder.encode(DeviceInfo(appBuild: "1.0 (42)"))), "signIn": sign, "device": device, "deleteQuery": LullJSON.string(now)]
        let data = try JSONSerialization.data(withJSONObject: doc, options: [.prettyPrinted, .sortedKeys])
        XCTAssertGreaterThan(data.count, 1000)
        if let out = ProcessInfo.processInfo.environment["LULL_WIRE_OUT"] { try data.write(to: URL(fileURLWithPath: out)) }
    }

    // MARK: Real answers of the server's routes (LullTests/Fixtures/server-responses.json)

    /// Written by `contract/dump-responses.test.ts`, which runs the server's own route handlers.
    func realAnswer(_ key: String) throws -> Data {
        let path = #filePath.replacingOccurrences(of: "ServerContractTests.swift", with: "Fixtures/server-responses.json")
        let doc = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: path))) as? [String: Any])
        let part = try XCTUnwrap(doc[key], key)
        return try JSONSerialization.data(withJSONObject: part)
    }

    func testRealSignInAnswerDecodes() throws {
        let doc = try json(realAnswer("signIn"))
        let body = try JSONSerialization.data(withJSONObject: try XCTUnwrap(doc["body"]))
        let s = try LullJSON.decoder.decode(SessionDTO.self, from: body)
        XCTAssertTrue(s.token.hasPrefix("lull_dt_"))
        XCTAssertEqual(s.memberId, ((doc["body"] as? [String: Any])?["member"] as? [String: Any])?["id"] as? String)
    }

    func testRealPushAnswerDecodes() throws {
        let r = try LullJSON.decoder.decode(PushResponse.self, from: realAnswer("push"))
        XCTAssertEqual(r.results.map(\.status), [.created, .created, .created, .created, .created, .stale, .rejected])
        XCTAssertEqual(r.results[1].event?.payload["takenMl"], .number(130.5))
        XCTAssertEqual(r.results[1].event?.type, EventKind.bottle)
        XCTAssertEqual(r.results[6].error?.code, "invalid_event")
        XCTAssertNil(r.results[6].event)
        let again = try LullJSON.decoder.decode(PushResponse.self, from: realAnswer("repeat"))
        XCTAssertEqual(again.results.map(\.status), [.unchanged])
    }

    func testRealSyncPagesDecodeAndMockPagesTheSame() async throws {
        let p1 = try LullJSON.decoder.decode(SyncPage.self, from: realAnswer("page1"))
        let p2 = try LullJSON.decoder.decode(SyncPage.self, from: realAnswer("page2"))
        let p3 = try LullJSON.decoder.decode(SyncPage.self, from: realAnswer("page3"))
        XCTAssertEqual([p1.events.count, p2.events.count, p3.events.count], [3, 2, 0])
        XCTAssertEqual([p1.hasMore, p2.hasMore, p3.hasMore], [true, false, false])
        XCTAssertEqual([p1.cursor, p2.cursor, p3.cursor], ["3", "5", "5"])
        XCTAssertNil(p1.update, "the server sends no plan yet")
        // The mock follows the same rules: revision cursors, a short last page, an empty page keeps the cursor.
        let mock = MockAPIClient(clock: { self.now }, seed: false)
        mock.seedServerEvents(5)
        let m1 = try await mock.sync(since: nil, limit: 3), m2 = try await mock.sync(since: m1.cursor, limit: 3), m3 = try await mock.sync(since: m2.cursor, limit: 3)
        XCTAssertEqual([m1.cursor, m2.cursor, m3.cursor], [p1.cursor, p2.cursor, p3.cursor])
        XCTAssertEqual([m1.hasMore, m2.hasMore, m3.hasMore], [p1.hasMore, p2.hasMore, p3.hasMore])
    }

    func testRealDeleteAnswersDecode() async throws {
        let d = try LullJSON.decoder.decode(DeleteResponse.self, from: realAnswer("delete"))
        XCTAssertTrue(d.event.deleted)
        XCTAssertEqual(d.event.updatedAt.timeIntervalSince1970.rounded(.down), d.event.deletedAt!.timeIntervalSince1970.rounded(.down))
        let stale = try json(realAnswer("deleteStale"))
        HTTPStub.respond = { _, _ in (409, String(data: try! JSONSerialization.data(withJSONObject: stale["body"]!), encoding: .utf8)!) }
        do { _ = try await http().deleteEvent(id: "x", updatedAt: now); XCTFail("expected stale") }
        catch let APIError.stale(e) { XCTAssertEqual(e.type, "note"); XCTAssertFalse(e.deleted) }
        let unknown = try json(realAnswer("deleteUnknown"))
        HTTPStub.respond = { _, _ in (404, String(data: try! JSONSerialization.data(withJSONObject: unknown["body"]!), encoding: .utf8)!) }
        do { _ = try await http().deleteEvent(id: "x", updatedAt: nil); XCTFail("expected 404") }
        catch let e as APIError { XCTAssertTrue(AppStore.isNotFound(e)) }
    }

    func testRealRefusedPushIsAPermanentError() async throws {
        let refused = try json(realAnswer("refused"))
        HTTPStub.respond = { _, _ in (400, String(data: try! JSONSerialization.data(withJSONObject: refused["body"]!), encoding: .utf8)!) }
        do { _ = try await http().pushEvents([EventDTO(type: "note", start: now)]); XCTFail("expected 400") }
        catch let e as APIError { XCTAssertTrue(AppStore.isRefusal(e)) }
    }

    func testRealDeviceAnswerIsAccepted() async throws {
        HTTPStub.respond = { _, _ in (200, String(data: try! self.realAnswer("device"), encoding: .utf8)!) }
        try await http().registerDevice(DeviceInfo(apnsToken: String(repeating: "ab", count: 32), appBuild: "1.0 (42)"))
    }

    func testRealPatchAnswersDecode() async throws {
        let ok = try LullJSON.decoder.decode(EventResponse.self, from: realAnswer("patch"))
        XCTAssertEqual(ok.event.payload["takenMl"], .number(140))
        let gone = try json(realAnswer("patchDeleted"))
        XCTAssertEqual(gone["status"] as? Int, 404)
        let body = String(data: try JSONSerialization.data(withJSONObject: gone["body"]!), encoding: .utf8)!
        XCTAssertTrue(AppStore.isEventNotFound(.server(404, body)), "an edit of a deleted event is the server's not_found")
        XCTAssertFalse(AppStore.isEventNotFound(.server(404, "<html>Not found</html>")))
        let stale = try json(realAnswer("patchStale"))
        HTTPStub.respond = { _, _ in (409, String(data: try! JSONSerialization.data(withJSONObject: stale["body"]!), encoding: .utf8)!) }
        do { _ = try await http().patchEvent(EventDTO(type: "note", start: now)); XCTFail("expected stale") }
        catch let APIError.stale(e) { XCTAssertEqual(e.type, EventKind.bottle) }
        let empty = try json(realAnswer("patchEmpty"))
        XCTAssertEqual(empty["status"] as? Int, 400)
    }
}
