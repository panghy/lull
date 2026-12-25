import XCTest
import SwiftUI
@testable import Lull

/// LUL-164: On the under-8-weeks segmented night ring, a logged wake whose circular angular distance to a feed badge
/// (logged single/clustered feed or planned hollow feed) is strictly less than `(badgeRadius + wakeRadius)` measured on
/// the drawn ring merges into that feed badge (thin sand outer ring, no separate wake dot).
/// VoiceOver always retains two separate accessibility elements in chronological order ("Woke 1:55 AM", feed label).
@MainActor final class Lul164NightRingWakeMergeTests: XCTestCase {
    private let cal: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }()
    private var previousUse24hOverride: Bool?

    override func setUp() {
        previousUse24hOverride = Fmt.use24hOverride
        Fmt.use24hOverride = false
    }

    override func tearDown() {
        Fmt.use24hOverride = previousUse24hOverride
        previousUse24hOverride = nil
    }

    private func at(day: Int, hour: Int, minute: Int = 0) -> Date {
        cal.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute))!
    }

    private func newbornBaby(birthDate: String = "2026-11-20") -> BabyDTO {
        BabyDTO(id: "9b1d2c3e-0000-4000-8000-0000000000c1", name: "Milo",
                birthDate: birthDate, dueDate: nil, feedingTypes: ["bottle", "breast"], pronoun: "he")
    }

    private func sleep(_ id: String, _ start: Date, _ end: Date?) -> EventDTO {
        EventDTO(id: id, type: EventKind.sleep, start: start, end: end, updatedAt: end ?? start)
    }

    private func bottle(_ id: String, _ at: Date, ml: Double = 90, milk: String = "formula") -> EventDTO {
        EventDTO(id: id, type: EventKind.bottle, start: at, end: at,
                 payload: ["takenMl": .number(ml), "milk": .string(milk)], updatedAt: at)
    }

    private func nightPlan(bedtime: Date, plannedFeedTimes: [Date] = [], sleepEventId: String = "n-1") -> PlanDTO {
        let bedRow = PlanRow(
            id: "bed-1",
            kind: PlanKind.bedtime,
            earliest: bedtime,
            likely: bedtime,
            latest: bedtime.addingTimeInterval(20 * 60),
            gradient: Lull.Gradient(
                cueFrom: bedtime,
                idealDown: bedtime,
                mustDownBy: bedtime.addingTimeInterval(20 * 60),
                canWakeFrom: at(day: 12, hour: 6, minute: 30),
                shouldWakeBy: at(day: 12, hour: 6, minute: 45),
                mustWakeBy: at(day: 12, hour: 7, minute: 0)
            ),
            sleepEventId: sleepEventId
        )
        let feedRows: [PlanRow] = plannedFeedTimes.enumerated().map { idx, likely in
            var row = PlanRow(
                id: "nf-\(idx + 1)",
                kind: PlanKind.feed,
                earliest: likely.addingTimeInterval(-15 * 60),
                likely: likely,
                latest: likely.addingTimeInterval(15 * 60)
            )
            row.method = "bottle"
            row.volumeMl = VolumeRange(min: 80, max: 100)
            return row
        }
        return PlanDTO(
            rows: [bedRow] + feedRows,
            dayStart: at(day: 11, hour: 7, minute: 0),
            createdAt: bedtime,
            night: NightDTO(sleepEventId: sleepEventId, startedAt: bedtime),
            nightKnown: true
        )
    }

    private func makeRing(events: [EventDTO], plan: PlanDTO, now: Date, baby: BabyDTO? = nil) -> (HomeModel, DayRingModel) {
        let b = baby ?? newbornBaby()
        let h = HomeModel.make(events: events, plan: plan, now: now, calendar: cal, baby: b)
        let r = DayRingModel.make(
            events: events,
            plan: plan,
            now: now,
            calendar: cal,
            home: h,
            feedPaused: false,
            planIsStale: false,
            feedingTypes: b.feedingTypes,
            baby: b
        )
        return (h, r)
    }

    // MARK: Geometry & threshold

    func testWakeFeedMergeThresholdGeometryMatchesBadgePlusWakeRadii() {
        let se = RingMetrics(width: 375).layout      // iPhone SE: side = 335 pt
        let pro = RingMetrics(width: 402).layout     // iPhone 17 Pro: side = 362 pt
        let base = DayRingLayout(boxWidth: 360)      // design width: u = 1

        XCTAssertEqual(base.radius, 146, accuracy: 1e-9)
        XCTAssertEqual(base.badgeRadius, 13, accuracy: 1e-9)
        XCTAssertEqual(base.wakeDotRadius, 5.5, accuracy: 1e-9)

        let expectedDegrees = (18.5 / 146.0) * (180.0 / .pi) // ~7.260082°
        XCTAssertEqual(base.wakeFeedMergeDegrees, expectedDegrees, accuracy: 1e-9)
        XCTAssertEqual(se.wakeFeedMergeDegrees, expectedDegrees, accuracy: 1e-9, "angular threshold is scale-invariant on iPhone SE")
        XCTAssertEqual(pro.wakeFeedMergeDegrees, expectedDegrees, accuracy: 1e-9, "angular threshold is scale-invariant on iPhone 17 Pro")

        // Thin sand outer ring stays clear of both the window line (126 u) and time labels (171 u).
        let outerEdge = base.mergedWakeRingRadius + base.mergedWakeRingLineWidth(increasedContrast: false) / 2
        XCTAssertGreaterThan(base.mergedWakeRingRadius - base.mergedWakeRingLineWidth(increasedContrast: false) / 2, base.badgeRadius, "clean dark gap outside feed badge")
        XCTAssertLessThan(base.radius + outerEdge, base.labelRadius, "outer sand ring clears time labels")
        XCTAssertGreaterThan(base.radius - outerEdge, base.windowRadius, "outer sand ring clears window line")
    }

    func testCircularAngularDistanceWrapsAcrossZeroAnd360() {
        XCTAssertEqual(DayRingLayout.circularAngularDistanceDegrees(359, 1), 2, accuracy: 1e-9)
        XCTAssertEqual(DayRingLayout.circularAngularDistanceDegrees(1, 359), 2, accuracy: 1e-9)
        XCTAssertEqual(DayRingLayout.circularAngularDistanceDegrees(358.5, 1.5), 3, accuracy: 1e-9)
        XCTAssertEqual(DayRingLayout.circularAngularDistanceDegrees(0, 360), 0, accuracy: 1e-9)
        XCTAssertEqual(DayRingLayout.circularAngularDistanceDegrees(200, 207.26), 7.26, accuracy: 1e-9)
        XCTAssertEqual(DayRingLayout.circularAngularDistanceDegrees(10, 190), 180, accuracy: 1e-9)
    }

    func testExactBoundaryDoesNotMerge() {
        let bedtime = at(day: 11, hour: 19, minute: 30)
        let feedAt = at(day: 12, hour: 2, minute: 0)
        let now = at(day: 12, hour: 2, minute: 30)
        let plan = nightPlan(bedtime: bedtime)
        let span = at(day: 12, hour: 7, minute: 0).timeIntervalSince(bedtime)

        for side in [RingMetrics(width: 375).side, RingMetrics(width: 402).side] {
            let layout = DayRingLayout(boxWidth: CGFloat(side))
            let threshold = layout.wakeFeedMergeDegrees

            func merge(deltaDegrees: Double) -> DayRingModel.SegmentedNightWakeMerge {
                let dt = (deltaDegrees / DayRingGeometry.sweep) * span
                let (_, ring) = makeRing(
                    events: [
                        sleep("n-1", bedtime, feedAt.addingTimeInterval(-dt)),
                        bottle("f-1", feedAt, ml: 90),
                        sleep("n-2", at(day: 12, hour: 2, minute: 15), nil),
                    ],
                    plan: plan,
                    now: now
                )
                return ring.segmentedNightWakeMerge(layout: layout)
            }

            let atExact = merge(deltaDegrees: threshold)
            XCTAssertTrue(atExact.mergedMarkerIndices.isEmpty, "exact boundary (distance == threshold) must not merge (side=\(side))")
            XCTAssertEqual(atExact.standaloneWakeDegrees.count, 1)

            let justOutside = merge(deltaDegrees: threshold + 1e-4)
            XCTAssertTrue(justOutside.mergedMarkerIndices.isEmpty, "threshold + 1e-4° must not merge (side=\(side))")
            XCTAssertEqual(justOutside.standaloneWakeDegrees.count, 1)

            let justInside = merge(deltaDegrees: threshold - 1e-4)
            XCTAssertEqual(justInside.mergedMarkerIndices, [0], "threshold - 1e-4° must merge (side=\(side))")
            XCTAssertTrue(justInside.standaloneWakeDegrees.isEmpty)
        }
    }

    // MARK: Fixture 1 — Wake 5 min before logged feed merges

    func testWakeFiveMinutesBeforeLoggedFeedMergesIntoFeedBadge() {
        let bedtime = at(day: 11, hour: 19, minute: 30)
        let now = at(day: 12, hour: 2, minute: 30)
        let events = [
            sleep("n-1", bedtime, at(day: 12, hour: 1, minute: 55)),
            bottle("f-1", at(day: 12, hour: 2, minute: 0), ml: 90),
            sleep("n-2", at(day: 12, hour: 2, minute: 15), nil),
        ]
        let plan = nightPlan(bedtime: bedtime, plannedFeedTimes: [at(day: 12, hour: 4, minute: 30)])
        let (_, ring) = makeRing(events: events, plan: plan, now: now)
        XCTAssertTrue(ring.segmentedNight)

        for side in [RingMetrics(width: 375).side, RingMetrics(width: 402).side] {
            let layout = DayRingLayout(boxWidth: CGFloat(side))
            let merge = ring.segmentedNightWakeMerge(layout: layout)
            XCTAssertEqual(merge.mergedMarkerIndices, [0], "feed badge absorbs wake 5 min before (side=\(side))")
            XCTAssertEqual(merge.absorbedWakeIDs, ["n-1"])
            XCTAssertTrue(merge.standaloneWakeDegrees.isEmpty, "no separate wake dot drawn for absorbed wake")
            XCTAssertTrue(merge.mergedPredictedFeedIDs.isEmpty)
        }
    }

    // MARK: Fixture 2 — Wake outside threshold stays separate (15 min on 6.5h ring; 25 min on 11.5h ring)

    func testWakeOutsideThresholdStaysSeparateOnSixHourAndStandardNightRings() {
        let layout = RingMetrics(width: 402).layout

        // 6.5-hour segmented night (12:30 AM -> 7:00 AM, 390 min over 230° -> 0.5897°/min, threshold 7.26° = 12.31 min):
        // wake 15 min before (8.85° >= 7.26°) stays separate; wake 5 min before (2.95° < 7.26°) merges.
        let lateBed = at(day: 12, hour: 0, minute: 30)
        let sixHalfHourPlan = nightPlan(bedtime: lateBed)
        let (_, separate6h) = makeRing(
            events: [
                sleep("n-1", lateBed, at(day: 12, hour: 2, minute: 45)),
                bottle("f-1", at(day: 12, hour: 3, minute: 0), ml: 90),
                sleep("n-2", at(day: 12, hour: 3, minute: 15), nil),
            ],
            plan: sixHalfHourPlan,
            now: at(day: 12, hour: 3, minute: 30)
        )
        XCTAssertEqual(separate6h.end.timeIntervalSince(separate6h.start), 6.5 * 3600, accuracy: 1)
        let mergeSeparate6h = separate6h.segmentedNightWakeMerge(layout: layout)
        XCTAssertTrue(mergeSeparate6h.mergedMarkerIndices.isEmpty, "15 min gap (8.85° >= 7.26°) stays separate on 6.5h ring")
        XCTAssertTrue(mergeSeparate6h.absorbedWakeIDs.isEmpty)
        XCTAssertEqual(mergeSeparate6h.standaloneWakeDegrees.count, 1)

        let (_, merged6h) = makeRing(
            events: [
                sleep("n-1", lateBed, at(day: 12, hour: 2, minute: 55)),
                bottle("f-1", at(day: 12, hour: 3, minute: 0), ml: 90),
                sleep("n-2", at(day: 12, hour: 3, minute: 15), nil),
            ],
            plan: sixHalfHourPlan,
            now: at(day: 12, hour: 3, minute: 30)
        )
        let merge5m6h = merged6h.segmentedNightWakeMerge(layout: layout)
        XCTAssertEqual(merge5m6h.mergedMarkerIndices, [0], "5 min gap (2.95° < 7.26°) merges on 6.5h ring")
        XCTAssertTrue(merge5m6h.standaloneWakeDegrees.isEmpty)

        // Standard 11.5-hour segmented night (7:30 PM -> 7:00 AM, 690 min over 230° -> 0.3333°/min, threshold 7.26° = 21.78 min):
        // wake 25 min before (8.33° >= 7.26°, arc 21.23 u >= 18.5 u) stays separate;
        // wake 15 min before (5.00° < 7.26°, arc 12.74 u < 18.5 u, center sits inside the 13 u feed badge) merges geometrically.
        let bedtime = at(day: 11, hour: 19, minute: 30)
        let stdPlan = nightPlan(bedtime: bedtime)
        let (_, separate25m) = makeRing(
            events: [
                sleep("n-1", bedtime, at(day: 12, hour: 1, minute: 35)),
                bottle("f-1", at(day: 12, hour: 2, minute: 0), ml: 90),
                sleep("n-2", at(day: 12, hour: 2, minute: 15), nil),
            ],
            plan: stdPlan,
            now: at(day: 12, hour: 2, minute: 30)
        )
        let merge25m = separate25m.segmentedNightWakeMerge(layout: layout)
        XCTAssertTrue(merge25m.mergedMarkerIndices.isEmpty, "25 min gap (8.33° >= 7.26°) stays separate on 11.5h ring")
        XCTAssertEqual(merge25m.standaloneWakeDegrees.count, 1)

        let (_, overlap15m) = makeRing(
            events: [
                sleep("n-1", bedtime, at(day: 12, hour: 1, minute: 45)),
                bottle("f-1", at(day: 12, hour: 2, minute: 0), ml: 90),
                sleep("n-2", at(day: 12, hour: 2, minute: 15), nil),
            ],
            plan: stdPlan,
            now: at(day: 12, hour: 2, minute: 30)
        )
        let merge15m = overlap15m.segmentedNightWakeMerge(layout: layout)
        XCTAssertEqual(merge15m.mergedMarkerIndices, [0], "15 min gap on 11.5h ring is 12.74 u < 18.5 u (overlaps 13 u badge) so merges geometrically")
        XCTAssertTrue(merge15m.standaloneWakeDegrees.isEmpty)
    }

    // MARK: Fixture 3 — Two feeds 10 min apart keep existing feed cluster rule

    func testTwoFeedsTenMinutesApartPreserveExistingClusterRule() {
        let bedtime = at(day: 11, hour: 19, minute: 30)
        let now = at(day: 12, hour: 2, minute: 40)
        let plan = nightPlan(bedtime: bedtime)
        let layout = RingMetrics(width: 402).layout

        // Distant wake (1:00 AM) + two feeds 10 min apart (2:00 AM, 2:10 AM)
        let (_, ringDistantWake) = makeRing(
            events: [
                sleep("n-1", bedtime, at(day: 12, hour: 1, minute: 0)),
                bottle("f-1", at(day: 12, hour: 2, minute: 0), ml: 60),
                bottle("f-2", at(day: 12, hour: 2, minute: 10), ml: 30),
                sleep("n-2", at(day: 12, hour: 2, minute: 25), nil),
            ],
            plan: plan,
            now: now
        )
        let markers = ringDistantWake.markers(layout: layout)
        XCTAssertEqual(markers.count, 1)
        XCTAssertEqual(markers[0].ids, ["f-1", "f-2"], "two feeds 10 min apart still cluster into one group marker")
        XCTAssertTrue(markers[0].isGroup)
        XCTAssertEqual(ringDistantWake.tint(of: markers[0]), .feeds)
        let mergeDistant = ringDistantWake.segmentedNightWakeMerge(layout: layout)
        XCTAssertTrue(mergeDistant.mergedMarkerIndices.isEmpty)
        XCTAssertEqual(mergeDistant.standaloneWakeDegrees.count, 1, "distant wake stays standalone")

        // Wake 5 min before clustered feeds (1:55 AM vs 2:05 AM cluster center): cluster preserved AND absorbs wake
        let (_, ringNearWake) = makeRing(
            events: [
                sleep("n-1", bedtime, at(day: 12, hour: 1, minute: 55)),
                bottle("f-1", at(day: 12, hour: 2, minute: 0), ml: 60),
                bottle("f-2", at(day: 12, hour: 2, minute: 10), ml: 30),
                sleep("n-2", at(day: 12, hour: 2, minute: 25), nil),
            ],
            plan: plan,
            now: now
        )
        let clusterMarkers = ringNearWake.markers(layout: layout)
        XCTAssertEqual(clusterMarkers.map(\.ids), [["f-1", "f-2"]])
        let mergeNear = ringNearWake.segmentedNightWakeMerge(layout: layout)
        XCTAssertEqual(mergeNear.mergedMarkerIndices, [0], "clustered feed badge absorbs wake 5 min before")
        XCTAssertTrue(mergeNear.standaloneWakeDegrees.isEmpty)
    }

    // MARK: Fixture 4 — Planned (hollow) feed with wake 3 min before merges

    func testPlannedHollowFeedWithWakeThreeMinutesBeforeMerges() {
        let bedtime = at(day: 11, hour: 19, minute: 30)
        let plannedAt = at(day: 12, hour: 2, minute: 0)
        let now = at(day: 12, hour: 1, minute: 58)
        let events = [
            sleep("n-1", bedtime, at(day: 12, hour: 1, minute: 57)),
        ]
        let plan = nightPlan(bedtime: bedtime, plannedFeedTimes: [plannedAt, at(day: 12, hour: 5, minute: 0)])
        let (_, ring) = makeRing(events: events, plan: plan, now: now)

        XCTAssertTrue(ring.segmentedNight)
        XCTAssertEqual(ring.predictedFeeds.map(\.id), ["nf-1", "nf-2"])
        XCTAssertFalse(ring.predictedFeeds[0].isDueNow, "planned feed at 2:00 AM is upcoming/hollow at 1:58 AM")

        for side in [RingMetrics(width: 375).side, RingMetrics(width: 402).side] {
            let layout = DayRingLayout(boxWidth: CGFloat(side))
            let merge = ring.segmentedNightWakeMerge(layout: layout)
            XCTAssertEqual(merge.mergedPredictedFeedIDs, ["nf-1"], "planned hollow feed absorbs wake 3 min before (side=\(side))")
            XCTAssertEqual(merge.absorbedWakeIDs, ["n-1"])
            XCTAssertTrue(merge.standaloneWakeDegrees.isEmpty, "no separate wake dot drawn")
            XCTAssertTrue(merge.mergedMarkerIndices.isEmpty)
        }
    }

    func testNonSegmentedNightNeverEmitsWakeMergeOrWakeTargets() {
        let bedtime = at(day: 11, hour: 19, minute: 30)
        let now = at(day: 12, hour: 2, minute: 30)
        let olderBaby = BabyDTO(id: "9b1d2c3e-0000-4000-8000-0000000000c9", name: "Milo",
                                birthDate: "2026-06-01", dueDate: nil, feedingTypes: ["bottle"], pronoun: "he")
        let priorLongSleep = sleep("prior-1", at(day: 10, hour: 20, minute: 0), at(day: 11, hour: 1, minute: 30))
        let events = [
            priorLongSleep,
            sleep("n-1", bedtime, at(day: 12, hour: 1, minute: 55)),
            bottle("f-1", at(day: 12, hour: 2, minute: 0), ml: 90),
            sleep("n-2", at(day: 12, hour: 2, minute: 15), nil),
        ]
        let plan = nightPlan(bedtime: bedtime)
        let (_, ring) = makeRing(events: events, plan: plan, now: now, baby: olderBaby)
        XCTAssertFalse(ring.segmentedNight)
        let layout = RingMetrics(width: 402).layout
        let merge = ring.segmentedNightWakeMerge(layout: layout)
        XCTAssertTrue(merge.mergedMarkerIndices.isEmpty)
        XCTAssertTrue(merge.mergedPredictedFeedIDs.isEmpty)
        XCTAssertTrue(merge.absorbedWakeIDs.isEmpty)
        XCTAssertTrue(merge.standaloneWakeDegrees.isEmpty)
        XCTAssertFalse(ring.targets(layout: layout, calendar: cal).contains { $0.identifier == "ring.wake" })
    }

    // MARK: VoiceOver — Absorbed wake and feed remain TWO separate elements in chronological order

    func testVoiceOverKeepsAbsorbedWakeAndFeedAsTwoSeparateElementsInChronologicalOrder() throws {
        let bedtime = at(day: 11, hour: 19, minute: 30)
        let layout = RingMetrics(width: 402).layout

        // Case 1: Logged wake 1:55 AM + Bottle 2:00 AM (90 ml) — visually merged, VoiceOver keeps BOTH in time order.
        let (_, loggedRing) = makeRing(
            events: [
                sleep("n-1", bedtime, at(day: 12, hour: 1, minute: 55)),
                bottle("f-1", at(day: 12, hour: 2, minute: 0), ml: 90),
                sleep("n-2", at(day: 12, hour: 2, minute: 15), nil),
            ],
            plan: nightPlan(bedtime: bedtime),
            now: at(day: 12, hour: 2, minute: 30)
        )
        XCTAssertTrue(loggedRing.segmentedNightWakeMerge(layout: layout).absorbedWakeIDs.contains("n-1"))
        let loggedTargets = loggedRing.targets(layout: layout, calendar: cal, unit: .ml)
        let wakeIdx = try XCTUnwrap(loggedTargets.firstIndex { $0.identifier == "ring.wake" })
        let feedIdx = try XCTUnwrap(loggedTargets.firstIndex { $0.identifier == "ring.entry" })
        XCTAssertLessThan(wakeIdx, feedIdx, "VoiceOver reads wake before feed in chronological order")
        XCTAssertEqual(loggedTargets[wakeIdx].label, "Woke 1:55 AM")
        XCTAssertEqual(loggedTargets[feedIdx].label, "Bottle, 90 millilitres, 2:00 AM")
        XCTAssertFalse(loggedTargets[wakeIdx].hitTestable, "absorbed wake stays in VoiceOver without stealing finger taps from the feed badge")
        XCTAssertTrue(loggedTargets[feedIdx].hitTestable)
        // Finger tap at the feed badge center hits the feed badge (not the visually absorbed wake).
        let tapped = DayRingModel.target(at: loggedTargets[feedIdx].center, in: loggedTargets, layout: layout)
        XCTAssertEqual(tapped?.id, loggedTargets[feedIdx].id)

        // Case 2: Logged wake 1:57 AM + Planned hollow feed 2:00 AM — visually merged, VoiceOver keeps BOTH in time order.
        let (_, plannedRing) = makeRing(
            events: [sleep("n-1", bedtime, at(day: 12, hour: 1, minute: 57))],
            plan: nightPlan(bedtime: bedtime, plannedFeedTimes: [at(day: 12, hour: 2, minute: 0)]),
            now: at(day: 12, hour: 1, minute: 58)
        )
        XCTAssertTrue(plannedRing.segmentedNightWakeMerge(layout: layout).absorbedWakeIDs.contains("n-1"))
        let plannedTargets = plannedRing.targets(layout: layout, calendar: cal, unit: .ml)
        let plannedWakeIdx = try XCTUnwrap(plannedTargets.firstIndex { $0.identifier == "ring.wake" })
        let predictedIdx = try XCTUnwrap(plannedTargets.firstIndex { $0.identifier == "ring.predicted" })
        XCTAssertLessThan(plannedWakeIdx, predictedIdx, "VoiceOver reads wake before planned feed in chronological order")
        XCTAssertEqual(plannedTargets[plannedWakeIdx].label, "Woke 1:57 AM")

        // Case 3: Standalone wake (15 min before on 6.5h ring) — VoiceOver keeps BOTH and finger tap reaches standalone wake.
        let lateBed = at(day: 12, hour: 0, minute: 30)
        let (_, separateRing) = makeRing(
            events: [
                sleep("n-1", lateBed, at(day: 12, hour: 2, minute: 45)),
                bottle("f-1", at(day: 12, hour: 3, minute: 0), ml: 90),
                sleep("n-2", at(day: 12, hour: 3, minute: 15), nil),
            ],
            plan: nightPlan(bedtime: lateBed),
            now: at(day: 12, hour: 3, minute: 30)
        )
        let sepTargets = separateRing.targets(layout: layout, calendar: cal, unit: .ml)
        let sepWakeIdx = try XCTUnwrap(sepTargets.firstIndex { $0.identifier == "ring.wake" })
        let sepFeedIdx = try XCTUnwrap(sepTargets.firstIndex { $0.identifier == "ring.entry" })
        XCTAssertLessThan(sepWakeIdx, sepFeedIdx)
        XCTAssertEqual(sepTargets[sepWakeIdx].label, "Woke 2:45 AM")
        XCTAssertTrue(sepTargets[sepWakeIdx].hitTestable, "standalone wake dot remains finger-tappable")
    }

    // MARK: Opt-in Snapshot Harness for Mac Studio Verifier (`TEST_RUNNER_LULL_LUL164_SHOT_DIR`)

    /// Renders iPhone 17 Pro (`402 pt`, `@3x`) and iPhone SE (`375 pt`, `@2x`) across all LUL-164 fixtures.
    /// Skipped during normal test runs unless `LULL_LUL164_SHOT_DIR` is set.
    /// Optional `LULL_LUL164_SHOT_TAG` prefixes filenames (e.g. `before-` / `after-`).
    func testRenderLul164Snapshots() throws {
        guard let dirPath = ProcessInfo.processInfo.environment["LULL_LUL164_SHOT_DIR"], !dirPath.isEmpty else {
            throw XCTSkip("LULL_LUL164_SHOT_DIR not set")
        }
        let tag = ProcessInfo.processInfo.environment["LULL_LUL164_SHOT_TAG"].flatMap { $0.isEmpty ? nil : "\($0)-" } ?? ""
        let outDir = URL(fileURLWithPath: dirPath, isDirectory: true)
        try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

        let bedtime = at(day: 11, hour: 19, minute: 30)
        let lateBed = at(day: 12, hour: 0, minute: 30)

        struct FixtureScene {
            var name: String
            var events: [EventDTO]
            var plan: PlanDTO
            var now: Date
        }

        let fixtures: [FixtureScene] = [
            FixtureScene(
                name: "wake-5m-merges",
                events: [
                    sleep("n-1", bedtime, at(day: 12, hour: 1, minute: 55)),
                    bottle("f-1", at(day: 12, hour: 2, minute: 0), ml: 90),
                    sleep("n-2", at(day: 12, hour: 2, minute: 15), nil),
                ],
                plan: nightPlan(bedtime: bedtime, plannedFeedTimes: [at(day: 12, hour: 4, minute: 30)]),
                now: at(day: 12, hour: 2, minute: 30)
            ),
            FixtureScene(
                name: "wake-15m-6h-separate",
                events: [
                    sleep("n-1", lateBed, at(day: 12, hour: 2, minute: 45)),
                    bottle("f-1", at(day: 12, hour: 3, minute: 0), ml: 90),
                    sleep("n-2", at(day: 12, hour: 3, minute: 15), nil),
                ],
                plan: nightPlan(bedtime: lateBed, plannedFeedTimes: [at(day: 12, hour: 5, minute: 30)]),
                now: at(day: 12, hour: 3, minute: 30)
            ),
            FixtureScene(
                name: "wake-25m-separate",
                events: [
                    sleep("n-1", bedtime, at(day: 12, hour: 1, minute: 35)),
                    bottle("f-1", at(day: 12, hour: 2, minute: 0), ml: 90),
                    sleep("n-2", at(day: 12, hour: 2, minute: 15), nil),
                ],
                plan: nightPlan(bedtime: bedtime, plannedFeedTimes: [at(day: 12, hour: 4, minute: 30)]),
                now: at(day: 12, hour: 2, minute: 30)
            ),
            FixtureScene(
                name: "two-feeds-10m-cluster",
                events: [
                    sleep("n-1", bedtime, at(day: 12, hour: 1, minute: 0)),
                    bottle("f-1", at(day: 12, hour: 2, minute: 0), ml: 60),
                    bottle("f-2", at(day: 12, hour: 2, minute: 10), ml: 30),
                    sleep("n-2", at(day: 12, hour: 2, minute: 25), nil),
                ],
                plan: nightPlan(bedtime: bedtime, plannedFeedTimes: [at(day: 12, hour: 4, minute: 30)]),
                now: at(day: 12, hour: 2, minute: 40)
            ),
            FixtureScene(
                name: "planned-feed-wake-3m-merges",
                events: [
                    sleep("n-1", bedtime, at(day: 12, hour: 1, minute: 57)),
                ],
                plan: nightPlan(bedtime: bedtime, plannedFeedTimes: [at(day: 12, hour: 2, minute: 0), at(day: 12, hour: 5, minute: 0)]),
                now: at(day: 12, hour: 1, minute: 58)
            ),
        ]

        let devices: [(slug: String, width: Double, scale: CGFloat)] = [
            ("iphone-17pro", 402, 3),
            ("iphone-se", 375, 2),
        ]

        let backdrop = Color(red: 7 / 255, green: 8 / 255, blue: 18 / 255)
        for dev in devices {
            let metrics = RingMetrics(width: dev.width)
            let boxHeight = metrics.layout.boxSize.height + 40
            for fx in fixtures {
                let (h, ring) = makeRing(events: fx.events, plan: fx.plan, now: fx.now)
                let view = ZStack(alignment: .topLeading) {
                    backdrop
                    ZStack {
                        HorizonWaveView(model: ring, palette: .night, boxWidth: CGFloat(metrics.side), fixedPhase: HorizonWaveMotion.stillPhase, layer: .water)
                        DayRing(model: ring, palette: .night, boxWidth: CGFloat(metrics.side))
                        HorizonWaveView(model: ring, palette: .night, boxWidth: CGFloat(metrics.side), fixedPhase: HorizonWaveMotion.stillPhase, layer: .celestials)
                        HorizonQuoteView(boxWidth: CGFloat(metrics.side), isNight: ring.isNight, now: fx.now, palette: .night, calendar: cal)
                        DayRingCenter(home: h, ring: ring, palette: .night, now: fx.now, stale: false, metrics: metrics, calendar: cal, plan: fx.plan)
                            .position(metrics.layout.centerBlockPosition)
                    }
                    .frame(width: metrics.layout.boxSize.width, height: metrics.layout.boxSize.height)
                    .offset(x: 20, y: 20)
                }
                .frame(width: CGFloat(dev.width), height: boxHeight)

                let renderer = ImageRenderer(content: view)
                renderer.scale = dev.scale
                let image = try XCTUnwrap(renderer.uiImage, "\(dev.slug) \(fx.name)")
                let data = try XCTUnwrap(image.pngData())
                let file = outDir.appendingPathComponent("\(tag)\(dev.slug)-\(fx.name).png")
                try data.write(to: file)
            }
        }
    }
}
