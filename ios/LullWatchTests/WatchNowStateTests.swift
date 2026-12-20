import XCTest
import SwiftUI
@testable import LullWatch

final class WatchNowStateTests: XCTestCase {
    let now = Fixture.now

    private func row(_ id: String, likely: TimeInterval, latest: TimeInterval, kind: String = PlanKind.nap) -> PlanRow {
        PlanRow(id: id, kind: kind, earliest: now.addingTimeInterval(likely - 900), likely: now.addingTimeInterval(likely), latest: now.addingTimeInterval(latest),
                hardLimit: nil, why: nil, gradient: nil, sleepEventId: nil, confidence: nil, volumeMl: nil)
    }
    private func plan(_ rows: PlanRow...) -> PlanDTO { PlanDTO(rows: rows) }

    func testNowPaneFitsEveryWatchSizeWithoutScrolling() {
        XCTAssertFalse(NowLayout.usesScrollView)
        XCTAssertEqual(NowLayout.totalHeight(screenHeight: 215, compact: true), 204.475, accuracy: 0.01)
        XCTAssertEqual(NowLayout.totalHeight(screenHeight: 248, compact: false), 229.92, accuracy: 0.01)
        XCTAssertEqual(NowLayout.totalHeight(screenHeight: 251, compact: false), 230.415, accuracy: 0.01)
        XCTAssertLessThanOrEqual(NowLayout.totalHeight(screenHeight: 215, compact: true), 215)
        XCTAssertLessThanOrEqual(NowLayout.totalHeight(screenHeight: 248, compact: false), 248)
        XCTAssertLessThanOrEqual(NowLayout.totalHeight(screenHeight: 251, compact: false), 251)
    }

    func testNowLayoutSharesItsConstantsWithTheViews() {
        XCTAssertEqual(NowLayout.spacing, 5)
        XCTAssertEqual(NowLayout.primaryHeight(compact: true), 38)
        XCTAssertEqual(NowLayout.primaryHeight(compact: false), 42)
        XCTAssertEqual(NowLayout.tileHeight(compact: true), 36)
        XCTAssertEqual(NowLayout.tileHeight(compact: false), 42)
        XCTAssertEqual(WatchHero.barSpacing, 4)
        XCTAssertEqual(NowLayout.clockClearance(compact: true), 56)
        XCTAssertEqual(NowLayout.clockClearance(compact: false), 64)
        let hero = WatchHero.headerRowHeight(compact: false) + WatchHero.barSpacing + WatchHero.barHeight
        let expected = NowLayout.topSpacer(screenHeight: 248) + hero + 42 + 84 + 5 + 15
        XCTAssertEqual(NowLayout.totalHeight(screenHeight: 248, compact: false), expected, accuracy: 0.001)
    }

    /// LUL-70: the Now screen's elapsed line: awake since the last wake (within 18 hours, as the server's `awakeSinceAt`), asleep since the
    /// sleep began; none while nursing (LUL-53's) or with no wake logged. The Watch face carries the same, with no name.
    func testElapsedSincePerState() {
        let woke = Fixture.sleep(open: false, start: now.addingTimeInterval(-7200))   // ended 100 minutes ago
        let wake = now.addingTimeInterval(-6000)
        let awake = WatchNowState.compute(events: [woke], plan: nil, now: now)
        XCTAssertEqual(awake.mode, .awake)
        XCTAssertEqual(awake.elapsedSince, wake); XCTAssertEqual(awake.elapsedWord, "Awake")
        let soon = WatchNowState.compute(events: [woke], plan: plan(row("n", likely: 12 * 60, latest: 30 * 60)), now: now)
        XCTAssertEqual(soon.phaseLabel, "Nap soon")
        XCTAssertEqual(soon.elapsedSince, wake, "a nap soon still says how long the baby has been up")
        XCTAssertEqual(soon.subline, "ideal " + WatchFmt.short(now.addingTimeInterval(720)), "the subline stays, for VoiceOver")

        let open = Fixture.sleep(open: true, start: now.addingTimeInterval(-2520))
        let asleep = WatchNowState.compute(events: [woke, open], plan: nil, now: now)
        XCTAssertEqual(asleep.mode, .asleep)
        XCTAssertEqual(asleep.elapsedSince, open.startAt); XCTAssertEqual(asleep.elapsedWord, "Asleep")

        let feed = EventDTO(id: UUID().uuidString, type: EventKind.breast, start: now.addingTimeInterval(-600), end: nil, payload: [:], source: "tap", updatedAt: now)
        let nursing = WatchNowState.compute(events: [woke, feed], plan: nil, now: now)
        XCTAssertEqual(nursing.mode, .nursing)
        XCTAssertNil(nursing.elapsedSince); XCTAssertNil(nursing.elapsedWord)

        XCTAssertNil(WatchNowState.compute(events: [], plan: nil, now: now).elapsedSince, "no wake logged")
        let exactly = Fixture.sleep(open: false, start: now.addingTimeInterval(-(18 * 3600 + 1200)))
        XCTAssertEqual(WatchNowState.compute(events: [exactly], plan: nil, now: now).elapsedSince, now.addingTimeInterval(-18 * 3600), "18 hours is kept")
        let older = Fixture.sleep(open: false, start: now.addingTimeInterval(-(18 * 3600 + 1260)))
        XCTAssertNil(WatchNowState.compute(events: [older], plan: nil, now: now).elapsedSince, "over 18 hours: none")

        let face = soon.complication(now: now)
        XCTAssertEqual(face.elapsedSince, wake); XCTAssertEqual(face.elapsedWord, "Awake")
        XCTAssertEqual(asleep.complication(now: now).elapsedWord, "Asleep")
        XCTAssertNil(nursing.complication(now: now).elapsedSince)
    }

    func testAwakeInTheCueZoneSaysNapSoonAndCountsDownToTheIdealTime() {
        let s = WatchNowState.compute(events: [], plan: plan(row("n", likely: 12 * 60, latest: 30 * 60)), now: now)   // earliest (cueFrom) = 3 min ago
        XCTAssertEqual(s.phaseLabel, "Nap soon"); XCTAssertEqual(s.clock, .countDown(to: now.addingTimeInterval(720))); XCTAssertFalse(s.isOverdue)
        XCTAssertEqual(s.tint, .sun)
    }

    func testBeforeCueFromTheWatchSaysNextNapInOrBedtimeIn() {
        let pre = WatchNowState.compute(events: [], plan: plan(row("n", likely: 50 * 60, latest: 70 * 60)), now: now)   // cueFrom 35 min ahead
        XCTAssertEqual(pre.phaseLabel, "Next nap in"); XCTAssertEqual(pre.clock, .countDown(to: now.addingTimeInterval(3000)))
        let bed = WatchNowState.compute(events: [], plan: plan(row("b", likely: 50 * 60, latest: 70 * 60, kind: PlanKind.bedtime)), now: now)
        XCTAssertEqual(bed.phaseLabel, "Bedtime in"); XCTAssertTrue(bed.isBedtime)
        XCTAssertEqual(WatchNowState.compute(events: [], plan: plan(row("n", likely: 3 * 3600, latest: 4 * 3600)), now: now).phaseLabel, "Awake", "beyond the 60 minute lead")
        XCTAssertEqual(pre.complication(now: now).phaseLabel, "Awake", "before cueFrom the Watch face is still the awake look")
        XCTAssertEqual(pre.complication(now: now).tint, .awake)
    }

    func testTheCueZoneStartsExactlyAtCueFromAndUsesTheGradientWhenThereIsOne() {
        var r = row("n", likely: 30 * 60, latest: 50 * 60)
        r.gradient = Gradient(cueFrom: now.addingTimeInterval(60), idealDown: now.addingTimeInterval(30 * 60))
        XCTAssertEqual(WatchNowState.compute(events: [], plan: plan(r), now: now).phaseLabel, "Next nap in")
        XCTAssertEqual(WatchNowState.compute(events: [], plan: plan(r), now: now.addingTimeInterval(60)).phaseLabel, "Nap soon")
        var bed = row("b", likely: 30 * 60, latest: 50 * 60, kind: PlanKind.bedtime)
        bed.gradient = Gradient(cueFrom: now.addingTimeInterval(60), idealDown: now.addingTimeInterval(30 * 60))
        XCTAssertEqual(WatchNowState.compute(events: [], plan: plan(bed), now: now.addingTimeInterval(61)).phaseLabel, "Bedtime soon")
    }

    func testTheHeroHasOneConstantHeaderRowAndAThreePointBar() {
        XCTAssertEqual(WatchHero.headerRowHeight(compact: true), 34); XCTAssertEqual(WatchHero.headerRowHeight(compact: false), 38)
        XCTAssertEqual(WatchHero.clockHeight(compact: true), 30); XCTAssertEqual(WatchHero.clockHeight(compact: false), 34)
        XCTAssertEqual(WatchHero.clockSize(compact: true), 22); XCTAssertEqual(WatchHero.clockSize(compact: false), 26)
        XCTAssertEqual(WatchHero.barHeight, 3)
    }

    @MainActor func testTheZoneBarRendersAtThreePointsForBothTracks() {
        for track in [LullActivityPresentation.Track.solid, .progress(now.addingTimeInterval(-600)...now.addingTimeInterval(600))] {
            let r = ImageRenderer(content: LullZoneBar(track: track, tint: .orange, height: 3).frame(width: 120))
            r.scale = 1
            XCTAssertEqual(r.cgImage?.height, 3, "\(track)")
        }
    }

    func testOverdueCountsUpFromTheLatestTime() {
        let s = WatchNowState.compute(events: [], plan: plan(row("n", likely: -40 * 60, latest: -8 * 60)), now: now)
        XCTAssertEqual(s.phaseLabel, "Overdue"); XCTAssertTrue(s.isOverdue); XCTAssertEqual(s.tint, .overdue)
        XCTAssertEqual(s.clock, .countUp(from: now.addingTimeInterval(-480)))
    }

    func testAsleepCountsUpAndSaysWhenToWake() {
        var r = row("n", likely: 600, latest: 2400); r.sleepEventId = "0a0a0a0a-0000-4000-8000-0000000000a1"
        r.gradient = Gradient(shouldWakeBy: now.addingTimeInterval(3 * 3600))
        let sleep = Fixture.sleep(open: true, start: now.addingTimeInterval(-38 * 60), id: "0a0a0a0a-0000-4000-8000-0000000000a1")
        let s = WatchNowState.compute(events: [sleep], plan: plan(r), now: now)
        XCTAssertEqual(s.phaseLabel, "Asleep for"); XCTAssertEqual(s.mode, .asleep); XCTAssertEqual(s.tint, .lavender)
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
