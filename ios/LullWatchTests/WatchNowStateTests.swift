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
        XCTAssertEqual(NowLayout.totalHeight(screenHeight: 215, compact: true), 207, accuracy: 0.01)
        XCTAssertEqual(NowLayout.totalHeight(screenHeight: 223, compact: true), 207, accuracy: 0.01)
        XCTAssertEqual(NowLayout.totalHeight(screenHeight: 248, compact: false), 233, accuracy: 0.01)
        XCTAssertEqual(NowLayout.totalHeight(screenHeight: 251, compact: false), 233, accuracy: 0.01)
        XCTAssertLessThanOrEqual(NowLayout.totalHeight(screenHeight: 215, compact: true), 215)
        XCTAssertLessThanOrEqual(NowLayout.totalHeight(screenHeight: 223, compact: true), 223)
        XCTAssertLessThanOrEqual(NowLayout.totalHeight(screenHeight: 248, compact: false), 248)
        XCTAssertLessThanOrEqual(NowLayout.totalHeight(screenHeight: 251, compact: false), 251)
    }

    func testNowLayoutSharesItsConstantsWithTheViews() {
        XCTAssertEqual(NowLayout.sectionSpacing(compact: true), 4)
        XCTAssertEqual(NowLayout.sectionSpacing(compact: false), 5)
        XCTAssertEqual(NowLayout.primaryHeight(compact: true), 38)
        XCTAssertEqual(NowLayout.primaryHeight(compact: false), 42)
        XCTAssertEqual(NowLayout.tileHeight(compact: true), 36)
        XCTAssertEqual(NowLayout.tileHeight(compact: false), 42)
        XCTAssertEqual(WatchHero.barSpacing, 4)
        XCTAssertEqual(NowLayout.heroLeading, 8)
        XCTAssertEqual(NowLayout.babyRowHeight, 16)
        XCTAssertEqual(NowLayout.babyToHeroSpacing, 3)
        XCTAssertEqual(NowLayout.babyRowTop(compact: true), 25)
        XCTAssertEqual(NowLayout.babyRowTop(compact: false), 28)
        XCTAssertEqual(NowLayout.heroTop(compact: true), 44)
        XCTAssertEqual(NowLayout.heroTop(compact: false), 47)
        let hero = WatchHero.headerRowHeight(compact: false) + WatchHero.barSpacing + WatchHero.barHeight
        let expected = NowLayout.heroTop(compact: false) + hero + 42 + 84 + 15
        XCTAssertEqual(NowLayout.totalHeight(screenHeight: 248, compact: false), expected, accuracy: 0.001)
    }

    /// LUL-70: the Now screen's elapsed line: awake since the last wake (within 18 hours, as the server's `awakeSinceAt`), asleep since the
    /// sleep began; none while nursing (LUL-53's) or with no wake logged, and (P&D option A) none where the timer already counts up from
    /// the same start. The Watch face carries the same, with no name.
    func testElapsedSincePerState() {
        let woke = Fixture.sleep(open: false, start: now.addingTimeInterval(-7200))   // ended 100 minutes ago
        let wake = now.addingTimeInterval(-6000)
        let napSoon = plan(row("n", likely: 12 * 60, latest: 30 * 60))
        let soon = WatchNowState.compute(events: [woke], plan: napSoon, now: now)
        XCTAssertEqual(soon.phaseLabel, "Nap in", "LUL-79: a label beside a number says \"… in\"")
        XCTAssertEqual(soon.elapsedSince, wake); XCTAssertEqual(soon.elapsedWord, "Awake")
        XCTAssertEqual(soon.subline, "ideal " + WatchFmt.short(now.addingTimeInterval(720)), "the subline stays, for VoiceOver")

        let plainAwake = WatchNowState.compute(events: [woke], plan: nil, now: now)
        XCTAssertEqual(plainAwake.clock, .countUp(from: wake))
        XCTAssertNil(plainAwake.elapsedSince, "the timer already says how long the baby has been up")

        let open = Fixture.sleep(open: true, start: now.addingTimeInterval(-2520))
        let plainNap = WatchNowState.compute(events: [woke, open], plan: nil, now: now)
        XCTAssertEqual(plainNap.clock, .countUp(from: open.startAt))
        XCTAssertNil(plainNap.elapsedSince, "a plain nap: hidden")
        var wakeRow = row("n", likely: -2520, latest: 3600)
        wakeRow.sleepEventId = open.id
        wakeRow.gradient = Gradient(shouldWakeBy: now.addingTimeInterval(1500))
        let wakeIn = WatchNowState.compute(events: [woke, open], plan: plan(wakeRow), now: now)
        XCTAssertEqual(wakeIn.phaseLabel, "Wake in")
        XCTAssertEqual(wakeIn.elapsedSince, open.startAt); XCTAssertEqual(wakeIn.elapsedWord, "Asleep", "a countdown: shown")

        let feed = EventDTO(id: UUID().uuidString, type: EventKind.breast, start: now.addingTimeInterval(-600), end: nil, payload: [:], source: "tap", updatedAt: now)
        let nursing = WatchNowState.compute(events: [woke, feed], plan: nil, now: now)
        XCTAssertEqual(nursing.mode, .nursing)
        XCTAssertNil(nursing.elapsedSince); XCTAssertNil(nursing.elapsedWord)

        XCTAssertNil(WatchNowState.compute(events: [], plan: napSoon, now: now).elapsedSince, "no wake logged")
        let exactly = Fixture.sleep(open: false, start: now.addingTimeInterval(-(18 * 3600 + 1200)))
        XCTAssertEqual(WatchNowState.compute(events: [exactly], plan: napSoon, now: now).elapsedSince, now.addingTimeInterval(-18 * 3600), "18 hours is kept")
        let older = Fixture.sleep(open: false, start: now.addingTimeInterval(-(18 * 3600 + 1260)))
        XCTAssertNil(WatchNowState.compute(events: [older], plan: napSoon, now: now).elapsedSince, "over 18 hours: none")

        let face = soon.complication(now: now)
        XCTAssertEqual(face.elapsedSince, wake); XCTAssertEqual(face.elapsedWord, "Awake")
        XCTAssertEqual(wakeIn.complication(now: now).elapsedWord, "Asleep")
        XCTAssertNil(plainNap.complication(now: now).elapsedSince)
        XCTAssertNil(nursing.complication(now: now).elapsedSince)
    }

    func testAwakeInTheCueZoneSaysNapInAndCountsDownToTheIdealTime() {
        let s = WatchNowState.compute(events: [], plan: plan(row("n", likely: 12 * 60, latest: 30 * 60)), now: now)   // earliest (cueFrom) = 3 min ago
        XCTAssertEqual(s.phaseLabel, "Nap in"); XCTAssertTrue(s.inCueZone); XCTAssertEqual(s.clock, .countDown(to: now.addingTimeInterval(720))); XCTAssertFalse(s.isOverdue)
        XCTAssertEqual(s.tint, .sun)
    }

    func testBeforeCueFromTheWatchSaysNapInOrBedtimeIn() {
        let pre = WatchNowState.compute(events: [], plan: plan(row("n", likely: 50 * 60, latest: 70 * 60)), now: now)   // cueFrom 35 min ahead
        XCTAssertEqual(pre.phaseLabel, "Nap in"); XCTAssertFalse(pre.inCueZone); XCTAssertEqual(pre.clock, .countDown(to: now.addingTimeInterval(3000)))
        let bed = WatchNowState.compute(events: [], plan: plan(row("b", likely: 50 * 60, latest: 70 * 60, kind: PlanKind.bedtime)), now: now)
        XCTAssertEqual(bed.phaseLabel, "Bedtime in"); XCTAssertTrue(bed.isBedtime)
        XCTAssertEqual(WatchNowState.compute(events: [], plan: plan(row("n", likely: 3 * 3600, latest: 4 * 3600)), now: now).phaseLabel, "Awake", "beyond the 60 minute lead")
        XCTAssertEqual(pre.complication(now: now).phaseLabel, "Awake", "before cueFrom the Watch face is still the awake look")
        XCTAssertEqual(pre.complication(now: now).tint, .awake)
    }

    func testTheCueZoneStartsExactlyAtCueFromAndUsesTheGradientWhenThereIsOne() {
        var r = row("n", likely: 30 * 60, latest: 50 * 60)
        r.gradient = Gradient(cueFrom: now.addingTimeInterval(60), idealDown: now.addingTimeInterval(30 * 60))
        XCTAssertFalse(WatchNowState.compute(events: [], plan: plan(r), now: now).inCueZone)
        XCTAssertTrue(WatchNowState.compute(events: [], plan: plan(r), now: now.addingTimeInterval(60)).inCueZone)
        XCTAssertEqual(WatchNowState.compute(events: [], plan: plan(r), now: now.addingTimeInterval(60)).phaseLabel, "Nap in", "LUL-79: the number keeps \"in\"")
        XCTAssertEqual(WatchNowState.compute(events: [], plan: plan(r), now: now.addingTimeInterval(60)).complication(now: now).phaseLabel, "Nap soon",
                       "the Watch face has no number: \"soon\"")
        var bed = row("b", likely: 30 * 60, latest: 50 * 60, kind: PlanKind.bedtime)
        bed.gradient = Gradient(cueFrom: now.addingTimeInterval(60), idealDown: now.addingTimeInterval(30 * 60))
        XCTAssertEqual(WatchNowState.compute(events: [], plan: plan(bed), now: now.addingTimeInterval(61)).phaseLabel, "Bedtime in")
        XCTAssertEqual(WatchNowState.compute(events: [], plan: plan(bed), now: now.addingTimeInterval(61)).complication(now: now).phaseLabel, "Bedtime soon")
    }

    func testTheHeroHasOneConstantHeaderRowAndAThreePointBar() {
        XCTAssertEqual(WatchHero.headerRowHeight(compact: true), 34); XCTAssertEqual(WatchHero.headerRowHeight(compact: false), 38)
        XCTAssertEqual(WatchHero.clockHeight(compact: true), 30); XCTAssertEqual(WatchHero.clockHeight(compact: false), 34)
        XCTAssertEqual(WatchHero.clockSize(compact: true), 22); XCTAssertEqual(WatchHero.clockSize(compact: false), 26)
        XCTAssertEqual(WatchHero.barHeight, 3)
    }

    @MainActor func testTheZoneBarRendersAtThreePointsForProgressAndNothingForSolid() {
        let progress = ImageRenderer(content: LullZoneBar(track: .progress(now.addingTimeInterval(-600)...now.addingTimeInterval(600)), tint: .orange, height: 3).frame(width: 120))
        progress.scale = 1
        XCTAssertEqual(progress.cgImage?.height, 3)
        // LUL-79: a Track.solid has no bounded end, so no bar is drawn
        let solid = ImageRenderer(content: LullZoneBar(track: .solid, tint: .orange, height: 3))
        solid.scale = 1
        XCTAssertTrue(solid.cgImage == nil || solid.cgImage?.height == 0, "solid renders no bar, got \(String(describing: solid.cgImage?.height))")
    }

    func testOverdueCountsUpFromTheLatestTime() {
        let s = WatchNowState.compute(events: [], plan: plan(row("n", likely: -40 * 60, latest: -8 * 60)), now: now)
        XCTAssertEqual(s.phaseLabel, "Nap overdue"); XCTAssertTrue(s.isOverdue); XCTAssertFalse(s.isBedtime); XCTAssertEqual(s.tint, .overdue)
        XCTAssertEqual(s.clock, .countUp(from: now.addingTimeInterval(-480)))
        XCTAssertEqual(s.complication(now: now).phaseLabel, "Overdue", "short watch-face complication stays \"Overdue\"")
    }

    func testBedtimeOverdueSaysBedtimeOverdueAndSetsIsBedtime() {
        let s = WatchNowState.compute(events: [], plan: plan(row("b", likely: -40 * 60, latest: -8 * 60, kind: PlanKind.bedtime)), now: now)
        XCTAssertEqual(s.phaseLabel, "Bedtime overdue"); XCTAssertTrue(s.isOverdue); XCTAssertTrue(s.isBedtime); XCTAssertEqual(s.tint, .overdue)
        XCTAssertEqual(s.clock, .countUp(from: now.addingTimeInterval(-480)))
        XCTAssertEqual(s.complication(now: now).phaseLabel, "Overdue", "short watch-face complication stays \"Overdue\"")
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

    // MARK: LUL-126: Watch ring and complication count from a later `day_start`

    func testLul126WatchCountsAwakeFromLaterDayStart() {
        let sleepEnd = now.addingTimeInterval(-200 * 60)      // e.g. 5:10 AM (200 min ago)
        let dayStartAt = now.addingTimeInterval(-120 * 60)    // e.g. 6:30 AM (80 min after sleep end)
        let sleep = EventDTO(id: "s1", type: EventKind.sleep, start: sleepEnd.addingTimeInterval(-8 * 3600), end: sleepEnd, payload: ["location": "crib"], source: "tap", updatedAt: sleepEnd)
        let dayStart = EventDTO(id: "d1", type: EventKind.dayStart, start: dayStartAt, end: dayStartAt, payload: [:], source: "tap", updatedAt: dayStartAt)
        let napSoon = plan(row("n", likely: 20 * 60, latest: 40 * 60))

        // 1. Sleep end + later day_start -> Watch ring, AOD ring, and complication all count from day_start
        let plainLater = WatchNowState.compute(events: [sleep, dayStart], plan: nil, now: now)
        XCTAssertEqual(plainLater.clock, .countUp(from: dayStartAt))
        XCTAssertEqual(WatchAODRing.Model.from(state: plainLater, now: now).timer, "2h00m")
        let soonLater = WatchNowState.compute(events: [sleep, dayStart], plan: napSoon, now: now)
        XCTAssertEqual(soonLater.elapsedSince, dayStartAt)
        XCTAssertEqual(soonLater.complication(now: now).elapsedSince, dayStartAt)

        // 2. No day_start -> counts from sleep end
        XCTAssertEqual(WatchNowState.compute(events: [sleep], plan: nil, now: now).clock, .countUp(from: sleepEnd))
        XCTAssertEqual(WatchNowState.compute(events: [sleep], plan: napSoon, now: now).elapsedSince, sleepEnd)

        // 3. day_start BEFORE sleep end -> counts from sleep end
        let earlier = EventDTO(id: "d-early", type: EventKind.dayStart, start: sleepEnd.addingTimeInterval(-30 * 60), end: sleepEnd.addingTimeInterval(-30 * 60), payload: [:], source: "tap", updatedAt: sleepEnd)
        XCTAssertEqual(WatchNowState.compute(events: [earlier, sleep], plan: nil, now: now).clock, .countUp(from: sleepEnd))
        XCTAssertEqual(WatchNowState.compute(events: [earlier, sleep], plan: napSoon, now: now).elapsedSince, sleepEnd)

        // 4. Deleted day_start after sleep end -> ignored, counts from sleep end
        var deletedDayStart = dayStart
        deletedDayStart.deletedAt = dayStartAt.addingTimeInterval(60)
        XCTAssertEqual(WatchNowState.compute(events: [sleep, deletedDayStart], plan: nil, now: now).clock, .countUp(from: sleepEnd))
        XCTAssertEqual(WatchNowState.compute(events: [sleep, deletedDayStart], plan: napSoon, now: now).elapsedSince, sleepEnd)
    }
}
