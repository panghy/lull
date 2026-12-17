import XCTest
@testable import LullWatch

final class WatchReviewFixTests: XCTestCase {
    @MainActor private func waitUntil(timeout: TimeInterval = 5, _ cond: @escaping @MainActor () -> Bool) async {
        let end = Date().addingTimeInterval(timeout)
        while !cond(), Date() < end { try? await Task.sleep(for: .milliseconds(20)) }
    }

    @MainActor func testUndoWhileTheUpsertIsInFlightQueuesADelete() {
        StubTransport.reset()   // offline, so nothing finishes
        let store = Fixture.store()
        store.perform(.diaperWet)
        let sent = store.queue.head!
        store.queue.markSent(sent.id)   // on the wire when the parent taps Undo
        store.undo()
        XCTAssertEqual(store.queue.all.count, 2)
        guard case .delete(let id, _) = store.queue.all[1].op else { return XCTFail("a delete is queued behind the upsert") }
        XCTAssertEqual(id, sent.op.eventId)
    }

    @MainActor func testRetriableStatusesStayQueued() async {
        for code in [408, 429, 503] {
            StubTransport.reset()
            var calls = 0
            StubTransport.handler = { _ in calls += 1; return calls < 3 ? (code, Data("{}".utf8)) : (200, Data(#"{"results":[]}"#.utf8)) }
            let store = Fixture.store()
            var waits = 0
            store.sleep = { _ in waits += 1; try? await Task.sleep(for: .milliseconds(5)) }
            store.perform(.bottle)
            await waitUntil { store.queue.count == 0 }
            XCTAssertEqual(calls, 3, "HTTP \(code) is retried, not dropped")
            XCTAssertEqual(waits, 2)
        }
    }

    @MainActor func testAWipeResetsTheFlushSoTheNextTokenDrainsAtOnce() async {
        StubTransport.reset()   // offline: the first flush sits in its retry wait
        let store = Fixture.store()
        store.perform(.bottle)
        await waitUntil { store.queue.head?.sent == true }
        store.wipeEverything()
        XCTAssertFalse(store.isSignedIn)

        StubTransport.handler = { _ in (200, Data(#"{"results":[]}"#.utf8)) }
        store.applyAuth(token: "lull_dt_" + String(repeating: "C", count: 43), hints: WatchHints(activeBabyId: Fixture.baby1))
        store.testSeed(Fixture.snapshot())
        store.perform(.bottle)
        await waitUntil { store.queue.count == 0 && !StubTransport.seen.filter { $0.httpMethod == "POST" }.isEmpty }
        XCTAssertEqual(store.queue.count, 0, "the new write is not stalled behind the cancelled task")
    }

    func testSwitcherSaysBedtimeOrNap() {
        let now = Fixture.now
        func state(_ kind: String) -> WatchNowState {
            let row = PlanRow(id: "r", kind: kind, earliest: now.addingTimeInterval(900), likely: now.addingTimeInterval(1200), latest: now.addingTimeInterval(3600),
                              hardLimit: nil, why: nil, gradient: nil, sleepEventId: nil, confidence: nil, volumeMl: nil)
            return WatchNowState.compute(events: [], plan: PlanDTO(rows: [row]), now: now)
        }
        XCTAssertEqual(WatchBabySummary.text(state(PlanKind.bedtime), now: now), "Bedtime in 20m")
        XCTAssertEqual(WatchBabySummary.text(state(PlanKind.nap), now: now), "Nap in 20m")
    }

    // MARK: Live Activity and complication taps open the Watch app

    func testWatchAppOptsInToLaunchForTheLiveActivity() {
        let types = Bundle.main.infoDictionary?["WKSupportsLiveActivityLaunchAttributeTypes"] as? [String]
        XCTAssertEqual(types, ["LullActivityAttributes"], "without it watchOS shows Open on iPhone")
        let url = Bundle.main.infoDictionary?["CFBundleURLTypes"] as? [[String: Any]]
        XCTAssertTrue((url?.flatMap { $0["CFBundleURLSchemes"] as? [String] ?? [] } ?? []).contains("lull"))
    }

    @MainActor func testLiveActivityLinkSelectsTheBabyAndShowsNow() {
        let store = Fixture.store(snapshot: Fixture.snapshot(babies: [Fixture.baby(Fixture.baby1, "Arden"), Fixture.baby(Fixture.baby2, "Mia", color: 1)]))
        store.page = .history
        store.open(URL(string: "lull://baby/\(Fixture.baby2)")!)
        XCTAssertEqual(store.activeBabyId, Fixture.baby2)
        XCTAssertEqual(store.page, .now)
    }

    @MainActor func testComplicationTapShowsNowAndKeepsTheBaby() {
        let store = Fixture.store(snapshot: Fixture.snapshot(babies: [Fixture.baby(Fixture.baby1, "Arden"), Fixture.baby(Fixture.baby2, "Mia", color: 1)]))
        store.selectBaby(Fixture.baby2)
        store.page = .history
        store.open(URL(string: "lull://watch/now")!)
        XCTAssertEqual(store.page, .now)
        XCTAssertEqual(store.activeBabyId, Fixture.baby2)
    }
}
