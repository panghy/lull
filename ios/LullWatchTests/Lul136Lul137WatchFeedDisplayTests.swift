import XCTest
@testable import LullWatch

/// LUL-136 + LUL-137 (Watch): breast start-side alternation with 24 h cutoff,
/// Watch Now nursing & bottle subline formats, rounding (nearest 5 ml / 0.5 oz),
/// 3-bottles-in-7-days rule, and CISO AOD subline allowlist compliance.
final class Lul136Lul137WatchFeedDisplayTests: XCTestCase {
    let now = Fixture.now

    private func breastFeed(start: Date, end: Date?, sides: [String], deleted: Date? = nil) -> EventDTO {
        var e = EventDTO(id: UUID().uuidString, type: EventKind.breast, start: start, end: end,
                         payload: ["sides": .array(sides.map { .string($0) })], source: "watch", updatedAt: end ?? start)
        e.deletedAt = deleted
        return e
    }

    private func bottle(at start: Date, ml: Double = 115, deleted: Date? = nil) -> EventDTO {
        var e = EventDTO(id: UUID().uuidString, type: EventKind.bottle, start: start, end: start,
                         payload: ["takenMl": .number(ml), "offeredMl": .number(ml), "milk": "formula"], source: "watch", updatedAt: start)
        e.deletedAt = deleted
        return e
    }

    private func feedRow(_ id: String, offset: TimeInterval, method: String?, ml: VolumeRange? = nil) -> PlanRow {
        let likely = now.addingTimeInterval(offset)
        var r = PlanRow(id: id, kind: PlanKind.feed, earliest: likely.addingTimeInterval(-900), likely: likely,
                        latest: likely.addingTimeInterval(900), hardLimit: nil, why: nil, gradient: nil,
                        sleepEventId: nil, confidence: nil, volumeMl: ml)
        r.method = method
        return r
    }

    // MARK: 1. Start-side alternation + 24 h cutoff (LUL-136)

    func testWatchStartSideAlternatesByStartingSideAndRespects24HourCutoff() {
        let ref = Date()
        let lr = breastFeed(start: ref.addingTimeInterval(-3600), end: ref.addingTimeInterval(-3000), sides: ["left", "right"])
        XCTAssertEqual(WatchQuickLog.suggestedSide(events: [lr]), "right", "Left->Right started on left -> suggest right")

        let lOnly = breastFeed(start: ref.addingTimeInterval(-3600), end: ref.addingTimeInterval(-3000), sides: ["left"])
        XCTAssertEqual(WatchQuickLog.suggestedSide(events: [lOnly]), "right", "Left only -> suggest right")

        let rl = breastFeed(start: ref.addingTimeInterval(-3600), end: ref.addingTimeInterval(-3000), sides: ["right", "left"])
        XCTAssertEqual(WatchQuickLog.suggestedSide(events: [rl]), "left", "Right->Left started on right -> suggest left")

        XCTAssertNil(WatchQuickLog.suggestedSide(events: []), "no finished breast feed -> nil")

        // Open breast feed must be ignored
        let open = breastFeed(start: ref.addingTimeInterval(-600), end: nil, sides: ["right"])
        XCTAssertEqual(WatchQuickLog.suggestedSide(events: [lr, open]), "right", "open breast feed ignored")

        // Deleted breast feed must be ignored
        let del = breastFeed(start: ref.addingTimeInterval(-1200), end: ref.addingTimeInterval(-900), sides: ["right"], deleted: ref)
        XCTAssertEqual(WatchQuickLog.suggestedSide(events: [lr, del]), "right", "deleted breast feed ignored")

        // Older than 24 h -> nil
        let stale = breastFeed(start: ref.addingTimeInterval(-25 * 3600), end: ref.addingTimeInterval(-(24 * 3600 + 60)), sides: ["left", "right"])
        XCTAssertNil(WatchQuickLog.suggestedSide(events: [stale]), "older than 24 h -> nil")
    }

    // MARK: 2. Watch Now nursing subline (LUL-136 + LUL-137)

    func testWatchFeedInAndFeedNowNursingSublineShowsStartSideAndNeverVolume() {
        let target = now.addingTimeInterval(25 * 60)
        // Even with volumeMl set on a breast row, nursing must NEVER display ml/oz
        let row = feedRow("f-nurse", offset: 25 * 60, method: "breast", ml: VolumeRange(min: 110, max: 130))
        let plan = PlanDTO(rows: [row], createdAt: now.addingTimeInterval(-3 * 3600))
        let recent = breastFeed(start: now.addingTimeInterval(-2 * 3600), end: now.addingTimeInterval(-2 * 3600 + 900), sides: ["left", "right"])

        let soon = WatchNowState.compute(events: [recent], plan: plan, now: now)
        XCTAssertEqual(soon.phaseLabel, "Feed in")
        XCTAssertEqual(soon.subline, "feed \(WatchFmt.short(target)) · start R")
        XCTAssertFalse(soon.subline?.contains("ml") == true)
        XCTAssertFalse(soon.subline?.contains("oz") == true)
        XCTAssertTrue(WatchAODRing.isAllowedSubline(WatchAODRing.sentenceCase(soon.subline ?? "")), soon.subline ?? "nil")

        // Feed now
        let dueRow = feedRow("f-due", offset: -5 * 60, method: "breast")
        let duePlan = PlanDTO(rows: [dueRow], createdAt: now.addingTimeInterval(-3 * 3600))
        let due = WatchNowState.compute(events: [recent], plan: duePlan, now: now)
        XCTAssertEqual(due.phaseLabel, "Feed now")
        XCTAssertEqual(due.subline, "due \(WatchFmt.short(now.addingTimeInterval(-5 * 60))) · start R")
        XCTAssertTrue(WatchAODRing.isAllowedSubline(WatchAODRing.sentenceCase(due.subline ?? "")), due.subline ?? "nil")

        // Older than 24 h -> omit "· start R"
        let stale = breastFeed(start: now.addingTimeInterval(-26 * 3600), end: now.addingTimeInterval(-(24 * 3600 + 1)), sides: ["left", "right"])
        let noSide = WatchNowState.compute(events: [stale], plan: plan, now: now)
        XCTAssertEqual(noSide.subline, "feed \(WatchFmt.short(target))")
    }

    // MARK: 3. Watch Now bottle subline & 3-bottles-in-7d rule (LUL-137)

    func testWatchBottleSublineRoundingAndThreeBottlesInSevenDaysRule() {
        let target = now.addingTimeInterval(25 * 60)
        // Midpoint 114.5 -> nearest 5 ml = 115 ml
        let row = feedRow("f-bot", offset: 25 * 60, method: "bottle", ml: VolumeRange(min: 112, max: 117))
        let plan = PlanDTO(rows: [row], createdAt: now.addingTimeInterval(-3 * 3600))
        let recentBreast = breastFeed(start: now.addingTimeInterval(-2 * 3600), end: now.addingTimeInterval(-2 * 3600 + 900), sides: ["left"])

        // < 3 bottles in last 7 days -> no volume, no start side
        let fewEvents = [recentBreast, bottle(at: now.addingTimeInterval(-86_400)), bottle(at: now.addingTimeInterval(-2 * 86_400))]
        let noVol = WatchNowState.compute(events: fewEvents, plan: plan, now: now)
        XCTAssertEqual(noVol.phaseLabel, "Feed in")
        XCTAssertEqual(noVol.subline, "feed \(WatchFmt.short(target))")

        // >= 3 live bottles in last 7 days -> rounded volume, NEVER start side, NEVER milk type
        let fullEvents = fewEvents + [bottle(at: now.addingTimeInterval(-3 * 86_400))]
        let withVol = WatchNowState.compute(events: fullEvents, plan: plan, now: now)
        XCTAssertEqual(withVol.phaseLabel, "Feed in")
        XCTAssertEqual(withVol.subline, "feed \(WatchFmt.short(target)) · ~115 ml")
        XCTAssertFalse(withVol.subline?.contains("start") == true)
        XCTAssertFalse(withVol.subline?.contains("Formula") == true)
        XCTAssertFalse(withVol.subline?.contains("Breast milk") == true)
        XCTAssertTrue(WatchAODRing.isAllowedSubline(WatchAODRing.sentenceCase(withVol.subline ?? "")), withVol.subline ?? "nil")
    }
}
