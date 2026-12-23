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
        XCTAssertEqual(soon.subline, "\(WatchFmt.short(target)) · start R")
        XCTAssertEqual(soon.sublineFallback, WatchFmt.short(target))
        XCTAssertTrue(WatchHero.usesFullWidthSubline(soon))
        XCTAssertFalse(soon.subline?.contains("ml") == true)
        XCTAssertFalse(soon.subline?.contains("oz") == true)
        XCTAssertTrue(WatchAODRing.isAllowedSubline(WatchAODRing.sentenceCase(soon.subline ?? "")), soon.subline ?? "nil")

        // Feed now
        let dueRow = feedRow("f-due", offset: -5 * 60, method: "breast")
        let duePlan = PlanDTO(rows: [dueRow], createdAt: now.addingTimeInterval(-3 * 3600))
        let due = WatchNowState.compute(events: [recent], plan: duePlan, now: now)
        XCTAssertEqual(due.phaseLabel, "Feed now")
        XCTAssertEqual(due.subline, "due \(WatchFmt.short(now.addingTimeInterval(-5 * 60))) · start R")
        XCTAssertEqual(due.sublineFallback, "due \(WatchFmt.short(now.addingTimeInterval(-5 * 60)))")
        XCTAssertTrue(WatchHero.usesFullWidthSubline(due))
        XCTAssertTrue(WatchAODRing.isAllowedSubline(WatchAODRing.sentenceCase(due.subline ?? "")), due.subline ?? "nil")

        // Older than 24 h -> omit "· start R" (time-only uses standard inline layout)
        let stale = breastFeed(start: now.addingTimeInterval(-26 * 3600), end: now.addingTimeInterval(-(24 * 3600 + 1)), sides: ["left", "right"])
        let noSide = WatchNowState.compute(events: [stale], plan: plan, now: now)
        XCTAssertEqual(noSide.subline, WatchFmt.short(target))
        XCTAssertNil(noSide.sublineFallback)
        XCTAssertFalse(WatchHero.usesFullWidthSubline(noSide))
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
        XCTAssertEqual(noVol.subline, WatchFmt.short(target))
        XCTAssertFalse(WatchHero.usesFullWidthSubline(noVol))

        // >= 3 live bottles in last 7 days -> rounded volume, NEVER start side, NEVER milk type
        let fullEvents = fewEvents + [bottle(at: now.addingTimeInterval(-3 * 86_400))]
        let withVol = WatchNowState.compute(events: fullEvents, plan: plan, now: now)
        XCTAssertEqual(withVol.phaseLabel, "Feed in")
        XCTAssertEqual(withVol.subline, "\(WatchFmt.short(target)) · ~115 ml")
        XCTAssertEqual(withVol.sublineFallback, WatchFmt.short(target))
        XCTAssertTrue(WatchHero.usesFullWidthSubline(withVol))
        XCTAssertFalse(withVol.subline?.contains("start") == true)
        XCTAssertFalse(withVol.subline?.contains("Formula") == true)
        XCTAssertFalse(withVol.subline?.contains("Breast milk") == true)
        XCTAssertTrue(WatchAODRing.isAllowedSubline(WatchAODRing.sentenceCase(withVol.subline ?? "")), withVol.subline ?? "nil")
    }

    // MARK: 4. Exact 24 h boundary, oz rounding, compact fallbacks & feedingTypes guards

    func testWatchExact24HourBoundaryOzSublinesFallbacksAndFeedingTypes() {
        // Exact 24 h boundary via explicit now:
        let exact24h = breastFeed(start: now.addingTimeInterval(-(24 * 3600 + 600)), end: now.addingTimeInterval(-24 * 3600), sides: ["left", "right"])
        XCTAssertEqual(WatchQuickLog.suggestedSide(events: [exact24h], now: now), "right", "exactly 24 h ago is kept")
        let over24h = breastFeed(start: now.addingTimeInterval(-(24 * 3600 + 601)), end: now.addingTimeInterval(-(24 * 3600 + 1)), sides: ["left", "right"])
        XCTAssertNil(WatchQuickLog.suggestedSide(events: [over24h], now: now), "24 h + 1 s is dropped")

        // Future clock-skew tolerance (<= 120 s accepted; > 120 s ignored)
        let skewOk = breastFeed(start: now.addingTimeInterval(-600), end: now.addingTimeInterval(120), sides: ["left"])
        XCTAssertEqual(WatchQuickLog.suggestedSide(events: [skewOk], now: now), "right", "within 120 s future skew is accepted")
        let tooFuture = breastFeed(start: now.addingTimeInterval(-600), end: now.addingTimeInterval(121), sides: ["right"])
        XCTAssertEqual(WatchQuickLog.suggestedSide(events: [skewOk, tooFuture], now: now), "right", "> 120 s in the future is ignored")
        XCTAssertNil(WatchQuickLog.suggestedSide(events: [tooFuture], now: now))

        // Nursing fallback & VoiceOver
        let target = now.addingTimeInterval(25 * 60)
        let nursePlan = PlanDTO(rows: [feedRow("f-n", offset: 25 * 60, method: "breast")], createdAt: now.addingTimeInterval(-3 * 3600))
        let recent = breastFeed(start: now.addingTimeInterval(-2 * 3600), end: now.addingTimeInterval(-2 * 3600 + 900), sides: ["right", "left"])
        let nurseState = WatchNowState.compute(events: [recent], plan: nursePlan, now: now)
        XCTAssertEqual(nurseState.subline, "\(WatchFmt.short(target)) · start L")
        XCTAssertEqual(nurseState.sublineFallback, WatchFmt.short(target), "compact fallback drops side, never truncates time")
        XCTAssertTrue(nurseState.spokenSubline?.contains("Start on the left side.") == true, nurseState.spokenSubline ?? "nil")

        // Bottle oz rounding & fallback
        let botPlan = PlanDTO(rows: [feedRow("f-b", offset: 25 * 60, method: "bottle", ml: VolumeRange(min: 112, max: 117))], createdAt: now.addingTimeInterval(-3 * 3600))
        let threeBottles = [bottle(at: now.addingTimeInterval(-86_400)), bottle(at: now.addingTimeInterval(-2 * 86_400)), bottle(at: now.addingTimeInterval(-3 * 86_400))]
        let ozState = WatchNowState.compute(events: [recent] + threeBottles, plan: botPlan, now: now, unit: .oz)
        XCTAssertEqual(ozState.subline, "\(WatchFmt.short(target)) · ~4 oz")
        XCTAssertEqual(ozState.sublineFallback, WatchFmt.short(target), "compact fallback drops volume, never truncates time")
        XCTAssertTrue(WatchAODRing.isAllowedSubline(WatchAODRing.sentenceCase(ozState.subline ?? "")), ozState.subline ?? "nil")

        // Pre-LUL-137 method == nil + feedingTypes guard
        let unkPlan = PlanDTO(rows: [feedRow("f-u", offset: 25 * 60, method: nil, ml: nil)], createdAt: now.addingTimeInterval(-3 * 3600))
        let formulaOnly = WatchNowState.compute(events: [recent], plan: unkPlan, now: now, feedingTypes: ["formula"])
        XCTAssertEqual(formulaOnly.subline, WatchFmt.short(target), "formula-only baby never shows start side")
        let pumpedOnly = WatchNowState.compute(events: [recent], plan: unkPlan, now: now, feedingTypes: ["pumped"])
        XCTAssertEqual(pumpedOnly.subline, WatchFmt.short(target), "pumped-only baby never shows start side")
        let breastBaby = WatchNowState.compute(events: [recent], plan: unkPlan, now: now, feedingTypes: ["breast"])
        XCTAssertEqual(breastBaby.subline, "\(WatchFmt.short(target)) · start L", "breast baby with volumeless unknown row shows start side")
    }

    // MARK: 5. Full-width feed subline vertical budget across all Watch sizes (LUL-136 / LUL-137 r4)

    func testFullWidthFeedSublineFits42mmAndAllWatchSizesWithoutShrinkingControlsOrAODRing() {
        // Non-feed sleep/awake states keep exact standard layout (usesFullWidthSubline == false)
        let awake = WatchNowState.compute(events: [], plan: nil, now: now)
        XCTAssertFalse(WatchHero.usesFullWidthSubline(awake))
        XCTAssertEqual(NowLayout.totalHeight(screenHeight: 223, compact: true), 207, accuracy: 0.001)

        // Full-width feed subline on compact 41 mm (215 pt) & 42 mm (223 pt): fits without shrinking primary pill or tiles
        XCTAssertEqual(NowLayout.primaryHeight(compact: true), 38)
        XCTAssertEqual(NowLayout.tileHeight(compact: true), 36)
        XCTAssertEqual(NowLayout.aodRingBottomPadding(compact: true), 26, "AOD 153 pt ring untouched")
        XCTAssertEqual(223 - NowLayout.heroTop(compact: true) - NowLayout.aodRingBottomPadding(compact: true), 153)

        let compactFull = NowLayout.totalHeight(screenHeight: 223, compact: true, fullWidthSubline: true)
        XCTAssertEqual(compactFull, 214, accuracy: 0.001)
        XCTAssertLessThanOrEqual(compactFull, 223, "fits comfortably on 42 mm (223 pt)")
        XCTAssertLessThanOrEqual(NowLayout.totalHeight(screenHeight: 215, compact: true, fullWidthSubline: true), 215, "fits on 41 mm (215 pt)")

        let standardFull = NowLayout.totalHeight(screenHeight: 248, compact: false, fullWidthSubline: true)
        XCTAssertEqual(standardFull, 240, accuracy: 0.001)
        XCTAssertLessThanOrEqual(standardFull, 248, "fits on 46 mm (248 pt)")
        XCTAssertLessThanOrEqual(NowLayout.totalHeight(screenHeight: 251, compact: false, fullWidthSubline: true), 251, "fits on 49 mm (251 pt)")
        XCTAssertLessThanOrEqual(NowLayout.totalHeight(screenHeight: 257, compact: false, fullWidthSubline: true), 257, "fits on Ultra 3 (257 pt)")
    }
}
