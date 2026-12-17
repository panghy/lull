import XCTest
@testable import LullWatch

final class WatchNowStateTests: XCTestCase {
    let now = Fixture.now

    private func row(_ id: String, likely: TimeInterval, latest: TimeInterval, kind: String = PlanKind.nap) -> PlanRow {
        PlanRow(id: id, kind: kind, earliest: now.addingTimeInterval(likely - 900), likely: now.addingTimeInterval(likely), latest: now.addingTimeInterval(latest),
                hardLimit: nil, why: nil, gradient: nil, sleepEventId: nil, confidence: nil, volumeMl: nil)
    }
    private func plan(_ rows: PlanRow...) -> PlanDTO { PlanDTO(rows: rows) }

    func testAwakeNapSoonCountsDownToTheIdealTime() {
        let s = WatchNowState.compute(events: [], plan: plan(row("n", likely: 12 * 60, latest: 30 * 60)), now: now)
        XCTAssertEqual(s.phaseLabel, "Nap soon"); XCTAssertEqual(s.clock, .countDown(to: now.addingTimeInterval(720))); XCTAssertFalse(s.isOverdue)
        XCTAssertEqual(s.tint, .sun)
    }

    func testOverdueCountsUpFromTheLatestTime() {
        let s = WatchNowState.compute(events: [], plan: plan(row("n", likely: -40 * 60, latest: -8 * 60)), now: now)
        XCTAssertEqual(s.phaseLabel, "Overdue"); XCTAssertTrue(s.isOverdue); XCTAssertEqual(s.tint, .overdue)
        XCTAssertEqual(s.clock, .countUp(from: now.addingTimeInterval(-480)))
    }

    func testAsleepCountsUpAndSaysWhenToWake() {
        var r = row("n", likely: 600, latest: 2400); r.sleepEventId = "0a0a0a0a-0000-4000-8000-0000000000a1"
        let sleep = Fixture.sleep(open: true, start: now.addingTimeInterval(-38 * 60), id: "0a0a0a0a-0000-4000-8000-0000000000a1")
        let s = WatchNowState.compute(events: [sleep], plan: plan(r), now: now)
        XCTAssertEqual(s.phaseLabel, "Asleep"); XCTAssertEqual(s.mode, .asleep); XCTAssertEqual(s.tint, .lavender)
        XCTAssertEqual(s.clock, .countUp(from: sleep.startAt)); XCTAssertTrue(s.subline?.hasPrefix("wake by ") == true)
        XCTAssertEqual(s.openSleepId, "0a0a0a0a-0000-4000-8000-0000000000a1")
    }

    func testDeletedSleepIsNotOpen() {
        var sleep = Fixture.sleep(open: true); sleep.deletedAt = now
        XCTAssertEqual(WatchNowState.compute(events: [sleep], plan: nil, now: now).mode, .awake)
    }

    func testComplicationIsGeneric() {
        let s = WatchNowState.compute(events: [Fixture.sleep(open: true)], plan: nil, now: now)
        let c = s.complication(now: now)
        XCTAssertEqual(c.phaseLabel, "Asleep"); XCTAssertEqual(c.phaseIcon, "moon.zzz.fill")
    }

    func testHistoryTextAndRows() {
        let bottle = EventDTO(type: EventKind.bottle, start: now, end: now, payload: ["takenMl": 120], source: "watch", updatedAt: now)
        XCTAssertEqual(WatchEventText.title(bottle), "Bottle · 120 ml")
        let diaper = EventDTO(type: EventKind.diaper, start: now, payload: ["kind": "wet"], updatedAt: now)
        XCTAssertEqual(WatchEventText.title(diaper), "Diaper · Wet")
        let note = EventDTO(type: EventKind.note, start: now, updatedAt: now)
        XCTAssertFalse(WatchEventText.isShown(note))
    }

    @MainActor func testHistoryShowsAtMostTwelveNewestFirstAndHidesDeleted() {
        var events: [EventDTO] = (0..<20).map { EventDTO(type: EventKind.diaper, start: now.addingTimeInterval(Double(-$0) * 600), payload: ["kind": "wet"], updatedAt: now) }
        events[0].deletedAt = now
        let store = Fixture.store(snapshot: Fixture.snapshot(events: [Fixture.baby1: events]))
        let rows = store.historyEvents()
        XCTAssertEqual(rows.count, 12)
        XCTAssertEqual(rows.first?.startAt, now.addingTimeInterval(-600))
    }

    @MainActor func testDeleteInHistoryCoalescesAnUnsentLogAndOtherwiseQueuesADelete() {
        StubTransport.reset()
        let old = EventDTO(id: "0a0a0a0a-0000-4000-8000-000000000001", type: EventKind.diaper, start: now.addingTimeInterval(-3600), payload: ["kind": "wet"], updatedAt: now)
        let store = Fixture.store(snapshot: Fixture.snapshot(events: [Fixture.baby1: [old]]))
        store.delete(eventId: old.id)
        XCTAssertEqual(store.queue.all.map(\.op), [.delete(eventId: old.id, updatedAt: now)])
        XCTAssertTrue(store.historyEvents().isEmpty)
    }

    func testBabySummaryReadsLikeTheBoard() {
        let sleep = Fixture.sleep(open: true, start: now.addingTimeInterval(-34 * 60))
        XCTAssertEqual(WatchBabySummary.text(WatchNowState.compute(events: [sleep], plan: nil, now: now), now: now), "Asleep 34m")
        XCTAssertEqual(WatchBabySummary.text(WatchNowState.compute(events: [], plan: plan(row("n", likely: 20 * 60, latest: 40 * 60)), now: now), now: now), "Nap in 20m")
    }
}
