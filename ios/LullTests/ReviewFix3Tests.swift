import XCTest
import SwiftData
@testable import Lull

/// Regression tests for the review of the server-contract commits (panghy/lull#2). Each test names its item.
@MainActor final class ReviewFix3Tests: XCTestCase {
    var cal = Calendar.current
    var now: Date!
    var clockNow: Date!
    var containers: [ModelContainer] = []

    override func setUp() async throws {
        now = cal.date(from: DateComponents(year: 2026, month: 12, day: 8, hour: 14, minute: 10))!
        clockNow = now
        HTTPStub.requests = []
        HTTPStub.respond = { _, _ in (200, "{}") }
    }

    func makeStore(api: MockAPIClient? = nil, container: ModelContainer? = nil) throws -> (AppStore, MockAPIClient, SessionStore) {
        let mock = api ?? MockAPIClient(clock: { self.clockNow }, seed: false)
        mock.calendar = cal
        mock.servesPlan = false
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

    // MARK: 1. Only a 400 or 413 means "this push is refused"

    func testOtherClientErrorsKeepTheQueueAndShowTheError() async throws {
        for code in [403, 404, 405] {
            let (store, mock, _) = try makeStore()
            mock.offline = true
            for i in 0..<3 { store.log(EventKind.note, payload: ["text": .string("n\(i)")]) }
            mock.offline = false
            mock.failAlways["push"] = .server(code, "<html>Not found</html>")
            await store.flush()
            XCTAssertEqual(store.pendingCount, 3, "\(code): unsent events stay queued")
            XCTAssertEqual(store.events.count, 3, "\(code): and stay on the phone")
            XCTAssertNotNil(store.lastError, "\(code): the parent sees the error")
            XCTAssertLessThanOrEqual(mock.pushBatches.count, 3, "\(code): no request storm")
            mock.failAlways["push"] = nil
            await store.flush()
            XCTAssertEqual(store.pendingCount, 0, "\(code): they go out once the route works")
            XCTAssertEqual(mock.liveEvents.count, 3)
        }
    }

    func test413SendsOneByOne() async throws {
        let (store, mock, _) = try makeStore()
        mock.offline = true
        for i in 0..<3 { store.log(EventKind.note, payload: ["text": .string("n\(i)")]) }
        mock.offline = false
        mock.failBatchOnce = .server(413, "{}")
        await store.flush()
        XCTAssertEqual(mock.pushBatches.map(\.count), [3, 1, 1, 1])
    }

    func testDelete404IsDoneOnlyForTheServersNotFoundBody() async throws {
        let (store, mock, _) = try makeStore()
        let e = store.log(EventKind.note, payload: ["text": "x"])
        await store.flush()
        mock.failOnce["delete"] = .server(404, "<html>nope</html>")
        store.delete(id: e.id)
        await store.flush()
        XCTAssertEqual(store.pendingCount, 1, "a 404 page that is not the server's error is not a delete")
        XCTAssertNotNil(store.lastError)
        await store.flush()
        XCTAssertEqual(store.pendingCount, 0)
        XCTAssertEqual(mock.events[e.id]?.deleted, true)
        // the server's own error counts as done
        let f = store.log(EventKind.note, payload: ["text": "y"])
        await store.flush()
        mock.forget(f.id)
        store.delete(id: f.id)
        await store.flush()
        XCTAssertEqual(store.pendingCount, 0)
    }

    // MARK: 2. Edits of events the server has go through PATCH

    func testEditOfAnEventTheServerHasUsesPatch() async throws {
        let (store, mock, _) = try makeStore()
        let e = store.log(EventKind.note, payload: ["text": "one"])
        await store.flush()
        var x = store.event(id: e.id)!; x.payload["text"] = "two"
        store.update(x)
        await store.flush()
        XCTAssertEqual(mock.patchRequests.map(\.id), [e.id])
        XCTAssertEqual(mock.pushBatches.count, 1, "no second POST")
        XCTAssertEqual(mock.events[e.id]?.payload["text"], "two")
        XCTAssertEqual(store.pendingCount, 0)
    }

    func testEditOfAnEventTheServerMayNotHaveStillUsesPost() async throws {
        let (store, mock, _) = try makeStore()
        mock.offline = true
        let e = store.log(EventKind.note, payload: ["text": "one"])
        var x = store.event(id: e.id)!; x.payload["text"] = "two"
        store.update(x)
        mock.offline = false
        await store.flush()
        XCTAssertEqual(mock.pushBatches.map(\.count), [1])
        XCTAssertEqual(mock.patchRequests.count, 0)
        XCTAssertEqual(mock.events[e.id]?.payload["text"], "two")
    }

    func testEditAfterAnotherPhoneDeletedDoesNotBringTheEventBack() async throws {
        let (store, mock, _) = try makeStore()
        let s = store.log(EventKind.sleep, payload: ["location": "crib"])
        await store.flush()
        mock.serverDelete(s.id)
        store.endOpen(store.event(id: s.id)!) // "Awake" on a sleep the other phone deleted
        await store.flush()
        XCTAssertEqual(mock.events[s.id]?.deleted, true, "still deleted on the server")
        XCTAssertNil(store.event(id: s.id), "gone from this phone too")
        XCTAssertEqual(store.pendingCount, 0)
        XCTAssertNil(store.lastError)
    }

    func testRestoringADeletedEventStillUsesPost() async throws {
        let (store, mock, _) = try makeStore()
        let e = store.log(EventKind.note, payload: ["text": "x"])
        await store.flush()
        store.delete(id: e.id)
        await store.flush()
        var back = e; back.deleted = false
        store.update(back)
        await store.flush()
        XCTAssertEqual(mock.patchRequests.count, 0)
        XCTAssertEqual(mock.events[e.id]?.deleted, false)
        XCTAssertNotNil(store.event(id: e.id))
    }

    func testPatchStaleMeansTheServerCopyWins() async throws {
        let (store, mock, _) = try makeStore()
        let e = store.log(EventKind.note, payload: ["text": "mine"])
        await store.flush()
        var theirs = e; theirs.payload["text"] = "theirs"; theirs.updatedAt = now.addingTimeInterval(3600)
        mock.serverUpsert(theirs)
        var x = store.event(id: e.id)!; x.payload["text"] = "mine again"
        store.update(x)
        await store.flush()
        XCTAssertEqual(store.event(id: e.id)?.payload["text"], "theirs")
        XCTAssertEqual(store.pendingCount, 0)
    }

    func testPatchOnTheWire() async throws {
        HTTPStub.respond = { _, _ in (200, #"{"event":\#(Fixtures.eventSleep)}"#) }
        var e = try LullJSON.decoder.decode(EventDTO.self, from: Data(Fixtures.eventSleep.utf8))
        e.endAt = nil
        let r = try await http().patchEvent(e)
        XCTAssertEqual(r.event.id, "7b0c4a52-3f0e-4c1b-9a51-0d6f2a1b9c11")
        let req = HTTPStub.requests[0]
        XCTAssertEqual(req.request.httpMethod, "PATCH")
        XCTAssertEqual(req.request.url?.path, "/api/events/7b0c4a52-3f0e-4c1b-9a51-0d6f2a1b9c11")
        let body = try XCTUnwrap(try JSONSerialization.jsonObject(with: req.body) as? [String: Any])
        XCTAssertEqual(Set(body.keys), ["type", "startAt", "endAt", "payload", "updatedAt"], "the server's PATCH takes only these")
        XCTAssertTrue(body["endAt"] is NSNull, "an event without an end clears the end")
    }

    // MARK: 3. A dropped write brings the server copy back

    func testDroppedEditClearsTheCursorSoTheServerCopyComesBack() async throws {
        let (store, mock, _) = try makeStore()
        let e = store.log(EventKind.note, payload: ["text": "keep me"])
        await store.flush()
        await store.refresh()
        var x = store.event(id: e.id)!; x.payload["text"] = " "
        store.update(x)
        await store.flush()
        XCTAssertNotNil(store.lastError)
        await store.refresh()
        XCTAssertEqual(mock.syncRequests.count, 2)
        XCTAssertNil(mock.syncRequests[1], "the next pull starts from the beginning")
        XCTAssertEqual(store.event(id: e.id)?.payload["text"], "keep me", "the server's copy is back")
    }

    func testFormBlocksAnEmptyNoteAndTooBigAnAmount() {
        var d = EventDraft(now: now)
        d.type = EventKind.note; d.text = "  "
        XCTAssertNotNil(d.validationError(now: now, events: []))
        d.text = "hello"; XCTAssertNil(d.validationError(now: now, events: []))
        d.type = EventKind.bottle; d.ml = "1500"
        XCTAssertNotNil(d.validationError(now: now, events: []))
        d.ml = "abc"; XCTAssertNotNil(d.validationError(now: now, events: []))
        d.ml = "-5"; XCTAssertNotNil(d.validationError(now: now, events: []))
        d.ml = "1000"; XCTAssertNil(d.validationError(now: now, events: []))
        d.ml = ""; XCTAssertNil(d.validationError(now: now, events: []), "no amount is fine")
    }

    func testEditingABottleWithoutAnAmountDoesNotInventOne() {
        let e = EventDTO(type: EventKind.bottle, start: now, end: now, payload: ["milk": "formula"])
        let d = EventDraft(event: e)
        XCTAssertEqual(d.ml, "")
        XCTAssertNil(d.event(id: e.id).payload["offeredMl"])
        XCTAssertNil(d.event(id: e.id).payload["takenMl"])
    }

    // MARK: 4. A queued delete keeps the clock of the delete

    func testQueuedDeleteSendsItsOwnClockSoARestoreDoesNotTie() async throws {
        let (store, mock, _) = try makeStore()
        let e = store.log(EventKind.note, payload: ["text": "x"])
        await store.flush()
        mock.offline = true
        store.delete(id: e.id)
        var back = e; back.deleted = false
        store.update(back)
        mock.offline = false
        await store.flush()
        let sent = try XCTUnwrap(mock.deleteRequests.first?.updatedAt)
        XCTAssertGreaterThan(sent, e.updatedAt)
        XCTAssertLessThan(sent, try XCTUnwrap(store.event(id: e.id)).updatedAt, "the restore is newer than the delete")
        XCTAssertEqual(mock.events[e.id]?.deleted, false, "the restore won")
        XCTAssertEqual(store.pendingCount, 0)
    }

    // MARK: 5. Smaller items

    func testTwoChangesLessThanAMillisecondApartDoNotTie() async throws {
        let (store, _, _) = try makeStore()
        let e = store.log(EventKind.note, payload: ["text": "a"])
        var seen = [LullJSON.string(e.updatedAt)]
        for i in 0..<3 {
            clockNow = clockNow.addingTimeInterval(0.0004)
            var x = store.event(id: e.id)!; x.payload["text"] = .string("b\(i)")
            store.update(x)
            seen.append(LullJSON.string(try XCTUnwrap(store.event(id: e.id)).updatedAt))
        }
        XCTAssertEqual(Set(seen).count, seen.count, "\(seen)")
    }

    func testTimeZoneAtSignInIsAlwaysAnIANAName() {
        XCTAssertEqual(AppleSignIn.timeZoneName(for: TimeZone(identifier: "Europe/Amsterdam")!), "Europe/Amsterdam")
        XCTAssertEqual(AppleSignIn.timeZoneName(for: TimeZone(secondsFromGMT: 3600)!), "Etc/GMT-1")
        XCTAssertEqual(AppleSignIn.timeZoneName(for: TimeZone(secondsFromGMT: -5 * 3600)!), "Etc/GMT+5")
        XCTAssertEqual(AppleSignIn.timeZoneName(for: TimeZone(secondsFromGMT: 19_800)!), "UTC", "no IANA name for +05:30 without a place")
        for tz in [TimeZone(identifier: "GMT+0100")!, TimeZone(identifier: "GMT")!, TimeZone(identifier: "UTC")!, TimeZone(secondsFromGMT: 3600)!] {
            let name = AppleSignIn.timeZoneName(for: tz)
            XCTAssertTrue(TimeZone.knownTimeZoneIdentifiers.contains(name) || name.hasPrefix("Etc/GMT"), tz.identifier)
            XCTAssertNotNil(TimeZone(identifier: name), name)
        }
    }

    func testUnknownPushStatusKeepsTheWrite() async throws {
        let r = try LullJSON.decoder.decode(PushResponse.self, from: Data(#"{"results":[{"id":"a","status":"snoozed"}]}"#.utf8))
        XCTAssertEqual(r.results[0].status, .unknown)
        let (store, mock, _) = try makeStore()
        mock.pushStatusOverride = .unknown
        store.log(EventKind.note, payload: ["text": "x"])
        await store.flush()
        XCTAssertEqual(store.pendingCount, 1, "a result the app does not understand is not 'stored'")
    }

    func testLegacyMigrationRunsOnce() throws {
        let c = try LullSchema.container(inMemory: true)
        containers.append(c)
        _ = try makeStore(container: c) // first start: migrates (nothing) and remembers
        let legacy = EventDTO(id: "ABCDEF00-0000-4000-8000-0000000000AA", type: "breast", start: now, payload: ["side": "left"], updatedAt: now)
        c.mainContext.insert(CachedEvent(legacy))
        try c.mainContext.save()
        let (second, _, _) = try makeStore(container: c)
        XCTAssertEqual(second.events.first?.payload["side"], "left", "not touched again on the next start")
    }

    func testPushedSleepIDIsComparedLowerCase() async throws {
        let (store, mock, _) = try makeStore()
        mock.offline = true
        let s = store.log(EventKind.sleep, start: now.addingTimeInterval(-1800))
        await store.handleNotificationAction("WAKING_NOW", category: NudgeCategory.wake, userInfo: ["sleepId": s.id.uppercased()])
        XCTAssertNotNil(store.event(id: s.id)?.end)
    }

    func testRootREADMENamesTheRealDomain() throws {
        let path = #filePath.replacingOccurrences(of: "ios/LullTests/ReviewFix3Tests.swift", with: "README.md")
        let readme = try String(contentsOfFile: path, encoding: .utf8)
        XCTAssertFalse(readme.contains("lull.baby"))
    }
}
