import XCTest
@testable import LullWatch

final class WatchPendingOpQueueTests: XCTestCase {
    let baby = Fixture.baby1
    var now: Date { Fixture.now }

    private func event(_ id: String = UUID().uuidString.lowercased()) -> EventDTO {
        EventDTO(id: id, type: EventKind.bottle, start: now, end: now, payload: ["takenMl": 120], source: "watch", updatedAt: now)
    }

    func testFIFOSurvivesAReinstantiation() {
        let dir = Fixture.tempDir()
        let q = WatchPendingOpQueue(directory: dir)
        let a = event(), b = event()
        q.enqueue(.upsert(a), babyId: baby)
        q.enqueue(.upsert(b), babyId: baby)
        q.enqueue(.delete(eventId: a.id, updatedAt: now), babyId: baby)

        let again = WatchPendingOpQueue(directory: dir)
        XCTAssertEqual(again.all.map(\.op.eventId), [a.id, b.id, a.id])
        XCTAssertEqual(again.head?.op, .upsert(a))
        again.complete(again.head!.id)
        XCTAssertEqual(WatchPendingOpQueue(directory: dir).all.map(\.op.eventId), [b.id, a.id])
        // ids keep rising after a relaunch
        let next = again.enqueue(.upsert(event()), babyId: baby)
        XCTAssertGreaterThan(next.id, again.all.first!.id)
    }

    func testFileIsProtectedAndOutOfBackups() throws {
        let q = WatchPendingOpQueue(directory: Fixture.tempDir())
        q.enqueue(.upsert(event()), babyId: baby)
        XCTAssertTrue(FileManager.default.fileExists(atPath: q.fileURL.path))
        XCTAssertTrue(ProtectedFile.isExcludedFromBackup(q.fileURL))
        let protection = (try? FileManager.default.attributesOfItem(atPath: q.fileURL.path))?[.protectionKey] as? FileProtectionType
        if let protection { XCTAssertEqual(protection, .completeUntilFirstUserAuthentication) }   // the simulator may not report one
    }

    func testSnapshotFileIsProtectedAndOutOfBackups() {
        let store = WatchSnapshotStore(directory: Fixture.tempDir())
        XCTAssertTrue(store.save(Fixture.snapshot()))
        XCTAssertTrue(ProtectedFile.isExcludedFromBackup(store.fileURL))
    }

    func testARetryReusesTheSameClientUUID() {
        let dir = Fixture.tempDir()
        let q = WatchPendingOpQueue(directory: dir)
        let e = event()
        let p = q.enqueue(.upsert(e), babyId: baby)
        q.markSent(p.id)   // the app dies in flight
        let again = WatchPendingOpQueue(directory: dir)
        guard case .upsert(let retried)? = again.head?.op else { return XCTFail("upsert expected") }
        XCTAssertEqual(retried.id, e.id)
        XCTAssertTrue(again.head!.sent)
        XCTAssertEqual(retried.id, retried.id.lowercased())
    }

    func testUndoOfAnUnsentLogIsLocalOnly() {
        let q = WatchPendingOpQueue(directory: Fixture.tempDir())
        let e = event()
        q.enqueue(.upsert(e), babyId: baby)
        XCTAssertEqual(q.undoCreated(eventId: e.id, babyId: baby, now: now), .removedLocally)
        XCTAssertEqual(q.count, 0)
    }

    func testUndoOfASentLogQueuesADelete() {
        let q = WatchPendingOpQueue(directory: Fixture.tempDir())
        let e = event()
        let p = q.enqueue(.upsert(e), babyId: baby)
        q.markSent(p.id)
        XCTAssertEqual(q.undoCreated(eventId: e.id, babyId: baby, now: now), .enqueued(.delete(eventId: e.id, updatedAt: now)))
        XCTAssertEqual(q.all.count, 2)
    }

    func testUndoOfAnAlreadyAcknowledgedLogQueuesADelete() {
        let q = WatchPendingOpQueue(directory: Fixture.tempDir())
        XCTAssertEqual(q.undoCreated(eventId: "a1", babyId: baby, now: now), .enqueued(.delete(eventId: "a1", updatedAt: now)))
    }

    func testUndoOfWokeUpDropsAnUnsentPatchOrQueuesReopen() {
        let q = WatchPendingOpQueue(directory: Fixture.tempDir())
        let p = q.enqueue(.patchEnd(eventId: "s1", endAt: now, updatedAt: now), babyId: baby)
        XCTAssertEqual(q.undoEnded(eventId: "s1", babyId: baby, now: now), .removedLocally)
        XCTAssertEqual(q.count, 0)

        let p2 = q.enqueue(.patchEnd(eventId: "s1", endAt: now, updatedAt: now), babyId: baby)
        q.markSent(p2.id)
        XCTAssertEqual(q.undoEnded(eventId: "s1", babyId: baby, now: now), .enqueued(.reopenEnd(eventId: "s1", updatedAt: now)))
        _ = p
    }

    func testWipeRemovesTheFile() {
        let q = WatchPendingOpQueue(directory: Fixture.tempDir())
        q.enqueue(.upsert(event()), babyId: baby)
        q.wipe()
        XCTAssertEqual(q.count, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: q.fileURL.path))
    }

    // MARK: Flushing through the store

    @MainActor func testFlushSendsStrictlyInOrderWithBabyHeaderAndWatchSource() async throws {
        StubTransport.reset()
        StubTransport.handler = { _ in (200, Data(#"{"results":[{"id":"x","status":"created"}]}"#.utf8)) }
        let store = Fixture.store(snapshot: Fixture.snapshot(events: [Fixture.baby1: [Fixture.sleep(open: true, id: "5e5e5e5e-0000-4000-8000-000000000001")]]))
        let pill = store.perform(.bottle)
        XCTAssertNotNil(pill, "signed=\(store.isSignedIn) baby=\(String(describing: store.activeBabyId)) q=\(store.queue.count) babies=\(store.snapshot.babies.count)")
        store.perform(.diaperWet)
        await waitUntil { store.queue.count == 0 }

        let seen = StubTransport.seen.filter { $0.httpMethod == "POST" }
        XCTAssertEqual(seen.count, 2)
        XCTAssertEqual(seen[0].value(forHTTPHeaderField: "X-Lull-Baby"), Fixture.baby1)
        XCTAssertTrue(seen[0].value(forHTTPHeaderField: "Authorization")?.hasPrefix("Bearer lull_dt_") == true)
        let first = String(data: seen[0].httpBody ?? Data(), encoding: .utf8) ?? ""
        let second = String(data: seen[1].httpBody ?? Data(), encoding: .utf8) ?? ""
        XCTAssertTrue(first.contains("feed_bottle")); XCTAssertTrue(first.contains(#""source":"watch""#))
        XCTAssertTrue(second.contains("diaper"))
    }

    @MainActor func testOfflineKeepsTheQueueAndRetriesWithBackoff() async {
        StubTransport.reset()   // no handler: the network is unreachable
        let store = Fixture.store()
        var waits: [TimeInterval] = []
        var attempts = 0
        store.sleep = { w in waits.append(w); attempts += 1; try? await Task.sleep(for: .milliseconds(5)); if attempts == 5 { StubTransport.handler = { _ in (200, Data(#"{"results":[]}"#.utf8)) } } }
        store.perform(.bottle)
        await waitUntil { store.queue.count == 0 }
        XCTAssertEqual(Array(waits.prefix(4)), [2, 5, 15, 60])
        XCTAssertEqual(store.queue.count, 0)
    }

    @MainActor func test401DuringFlushHaltsAndWipes() async {
        StubTransport.reset()
        StubTransport.handler = { _ in (401, Data()) }
        let store = Fixture.store()
        store.perform(.bottle)
        await waitUntil { !store.isSignedIn }
        XCTAssertEqual(store.queue.count, 0)
        XCTAssertNil(store.auth.token)
    }

    @MainActor func testARefusedWriteDoesNotBlockTheQueueBehindIt() async {
        StubTransport.reset()
        var n = 0
        StubTransport.handler = { _ in n += 1; return n == 1 ? (409, Data("{}".utf8)) : (200, Data(#"{"results":[]}"#.utf8)) }
        let store = Fixture.store()
        store.perform(.bottle); store.perform(.diaperWet)
        await waitUntil { store.queue.count == 0 }
        XCTAssertEqual(n, 2)
    }

    @MainActor func waitUntil(timeout: TimeInterval = 5, _ cond: @escaping @MainActor () -> Bool) async {
        let end = Date().addingTimeInterval(timeout)
        while !cond(), Date() < end { try? await Task.sleep(for: .milliseconds(20)) }
    }
}
