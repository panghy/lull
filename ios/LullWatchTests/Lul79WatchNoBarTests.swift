import XCTest
@testable import LullWatch

/// LUL-79 on the Watch: no bounded end means no bar on Watch Now (nursing, overdue, a due feed, awake with no plan); "Nap in" / "Bedtime in"
/// beside the countdown either side of the cue zone; the Watch face, which shows no number, keeps "Nap soon" / "Bedtime soon".
final class Lul79WatchNoBarTests: XCTestCase {
    let now = Fixture.now
    private static let root = #filePath.replacingOccurrences(of: "LullWatchTests/Lul79WatchNoBarTests.swift", with: "")

    private func row(_ id: String, likely: TimeInterval, latest: TimeInterval, kind: String = PlanKind.nap) -> PlanRow {
        PlanRow(id: id, kind: kind, earliest: now.addingTimeInterval(likely - 900), likely: now.addingTimeInterval(likely), latest: now.addingTimeInterval(latest),
                hardLimit: nil, why: nil, gradient: nil, sleepEventId: nil, confidence: nil, volumeMl: nil)
    }

    func testNursingHasNoBar() {
        let feed = EventDTO(id: UUID().uuidString, type: EventKind.breast, start: now.addingTimeInterval(-37), end: nil, payload: ["side": "left"],
                            source: "tap", updatedAt: now)
        let s = WatchNowState.compute(events: [feed], plan: nil, now: now)
        XCTAssertEqual(s.mode, .nursing)
        XCTAssertFalse(s.track.showsBar, "37 seconds into a feed a full bar read as done")
    }

    func testAwakeWithNoPlanAndOverdueHaveNoBar() {
        let woke = Fixture.sleep(open: false, start: now.addingTimeInterval(-7200))
        XCTAssertFalse(WatchNowState.compute(events: [woke], plan: nil, now: now).track.showsBar)
        let overdue = WatchNowState.compute(events: [woke], plan: PlanDTO(rows: [row("n", likely: -40 * 60, latest: -10 * 60)]), now: now)
        XCTAssertTrue(overdue.isOverdue)
        XCTAssertFalse(overdue.track.showsBar)
    }

    func testACountdownKeepsItsBar() {
        let woke = Fixture.sleep(open: false, start: now.addingTimeInterval(-7200))
        let s = WatchNowState.compute(events: [woke], plan: PlanDTO(rows: [row("n", likely: 30 * 60, latest: 50 * 60)]), now: now)
        XCTAssertEqual(s.phaseLabel, "Nap in")
        XCTAssertTrue(s.track.showsBar)
    }

    func testTheCueZoneChangesTheFaceNotTheWords() {
        let pre = WatchNowState.compute(events: [], plan: PlanDTO(rows: [row("n", likely: 50 * 60, latest: 70 * 60)]), now: now)
        let cue = WatchNowState.compute(events: [], plan: PlanDTO(rows: [row("n", likely: 12 * 60, latest: 30 * 60)]), now: now)
        XCTAssertEqual(pre.phaseLabel, "Nap in"); XCTAssertEqual(cue.phaseLabel, "Nap in")
        XCTAssertFalse(pre.inCueZone); XCTAssertTrue(cue.inCueZone)
        XCTAssertEqual(pre.complication(now: now).phaseLabel, "Awake")
        XCTAssertEqual(cue.complication(now: now).phaseLabel, "Nap soon", "no number on the face: \"soon\"")
        XCTAssertEqual(cue.complication(now: now).tint, .cue)
        let bed = WatchNowState.compute(events: [], plan: PlanDTO(rows: [row("b", likely: 12 * 60, latest: 30 * 60, kind: PlanKind.bedtime)]), now: now)
        XCTAssertEqual(bed.phaseLabel, "Bedtime in")
        XCTAssertEqual(bed.complication(now: now).phaseLabel, "Bedtime soon")
    }

    /// No bar on Watch Now when there is no end or outside bounded sleep/wake countdowns (LUL-134); the pane never scrolls, so its slot stays (clear) and the pill and tiles never jump.
    func testWatchNowDrawsTheBarOnlyWhenItHasAnEnd() throws {
        let src = try String(contentsOfFile: Self.root + "LullWatch/Views/NowView.swift", encoding: .utf8)
        XCTAssertTrue(src.contains("if calm.showsBar {\n                LullZoneBar(track: state.track, tint: state.tint.color, height: Self.barHeight)"), "the bar only on bounded sleep/wake countdowns")
        XCTAssertTrue(src.contains("Color.clear.frame(height: Self.barHeight)"), "its slot stays, so nothing below moves")
        XCTAssertEqual(WatchNowCalmStack.barPhases, ["Time to wake", "Wake in", "Nap in", "Bedtime in"])
    }
}
