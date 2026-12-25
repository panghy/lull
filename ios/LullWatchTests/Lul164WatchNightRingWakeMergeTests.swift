import ImageIO
import SwiftUI
import UniformTypeIdentifiers
import XCTest
@testable import LullWatch

/// LUL-164: On the Watch under-8-weeks segmented night AOD ring, a wake whose circular angular distance to a feed badge
/// (logged filled feed or planned hollow feed) is strictly less than `(badgeRadius + wakeRadius)` measured on the drawn
/// ring merges into that feed badge (thin sand outer ring, no separate wake dot).
final class Lul164WatchNightRingWakeMergeTests: XCTestCase {
    /// Real Watch AOD ring slots:
    /// - 41 mm (176 × 215 pt, compact): height = 215 - 44 - 26 = 145 pt, width = 168 pt -> diameter = 145 pt, lineWidth = 7 pt
    /// - 42 mm (187 × 223 pt, compact): height = 223 - 44 - 26 = 153 pt, width = 179 pt -> diameter = 153 pt, lineWidth = 7 pt
    private static let watch41 = (slug: "watch-41mm", screenW: CGFloat(176), screenH: CGFloat(215), diameter: 145.0, lineWidth: 7.0, compact: true)
    private static let watch42 = (slug: "watch-42mm", screenW: CGFloat(187), screenH: CGFloat(223), diameter: 153.0, lineWidth: 7.0, compact: true)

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

    private func sleep(_ id: String, _ start: Date, _ end: Date?) -> EventDTO {
        EventDTO(id: id, type: EventKind.sleep, start: start, end: end, updatedAt: end ?? start)
    }

    private func bottle(_ id: String, _ at: Date, ml: Double = 90) -> EventDTO {
        EventDTO(id: id, type: EventKind.bottle, start: at, end: at,
                 payload: ["takenMl": .number(ml), "milk": "formula"], updatedAt: at)
    }

    private func nightPlan(bedtime: Date, plannedFeedTimes: [Date] = [], sleepEventId: String = "n-1") -> PlanDTO {
        let bedRow = PlanRow(
            id: "bed-1",
            kind: PlanKind.bedtime,
            earliest: bedtime,
            likely: bedtime,
            latest: bedtime.addingTimeInterval(20 * 60),
            gradient: LullWatch.Gradient(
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

    private func computeState(events: [EventDTO], plan: PlanDTO, now: Date) -> WatchNowState {
        WatchNowState.compute(
            events: events,
            plan: plan,
            now: now,
            dreamFeedOn: true,
            unit: .ml,
            feedingTypes: ["bottle", "breast"],
            birthDate: "2026-11-20",
            dueDate: nil,
            calendar: cal
        )
    }

    // MARK: Geometry & threshold

    func testWatchWakeFeedMergeThresholdGeometryFor41mmAnd42mm() {
        XCTAssertEqual(WatchAODRing.feedBadgeScale, 1.15, accuracy: 1e-9)
        XCTAssertEqual(WatchAODRing.wakeDotScale, 0.95, accuracy: 1e-9)

        // 41 mm: d = 145, w = 7 -> r = 69.0 pt, badgeRadius = 4.025 pt, wakeRadius = 3.325 pt, sum = 7.35 pt
        XCTAssertEqual(WatchAODRing.segmentedNightRingRadius(diameter: 145, lineWidth: 7), 69.0, accuracy: 1e-9)
        let expected41 = (7.35 / 69.0) * (180.0 / .pi) // ~6.10325° (~11.70 min on 11.5h night)
        XCTAssertEqual(WatchAODRing.wakeFeedMergeDegrees(diameter: 145, lineWidth: 7), expected41, accuracy: 1e-9)

        // 42 mm: d = 153, w = 7 -> r = 73.0 pt, sum = 7.35 pt
        XCTAssertEqual(WatchAODRing.segmentedNightRingRadius(diameter: 153, lineWidth: 7), 73.0, accuracy: 1e-9)
        let expected42 = (7.35 / 73.0) * (180.0 / .pi) // ~5.76882° (~11.06 min on 11.5h night)
        XCTAssertEqual(WatchAODRing.wakeFeedMergeDegrees(diameter: 153, lineWidth: 7), expected42, accuracy: 1e-9)

        // 49 mm: d = 172.5, w = 8 -> r = 82.25 pt, sum = 8.40 pt
        let expected49 = (8.40 / 82.25) * (180.0 / .pi)
        XCTAssertEqual(WatchAODRing.wakeFeedMergeDegrees(diameter: 172.5, lineWidth: 8), expected49, accuracy: 1e-9)
    }

    func testWatchCircularAngularDistanceWrapsAcrossZeroAnd360() {
        XCTAssertEqual(WatchAODRing.circularAngularDistanceDegrees(359, 1), 2, accuracy: 1e-9)
        XCTAssertEqual(WatchAODRing.circularAngularDistanceDegrees(1, 359), 2, accuracy: 1e-9)
        XCTAssertEqual(WatchAODRing.circularAngularDistanceDegrees(0, 360), 0, accuracy: 1e-9)

        // Full-circle wrap-around across 12 o'clock (0°/360°): wake at 0.995 (358.2°) + feed at 0.005 (1.8°) -> 3.6° < 5.77° -> merges!
        let wrapMergeBand = WatchNowState.SegmentedNightBand(
            start: at(day: 11, hour: 19, minute: 30),
            end: at(day: 12, hour: 7, minute: 0),
            sleepStretches: [],
            plannedFeeds: [],
            loggedFeeds: [0.005],
            loggedWakes: [0.995]
        )
        for cfg in [Self.watch41, Self.watch42] {
            let merge = WatchAODRing.resolveSegmentedNightWakes(band: wrapMergeBand, diameter: cfg.diameter, lineWidth: cfg.lineWidth)
            XCTAssertEqual(merge.mergedLoggedFeedIndices, [0], "\(cfg.slug) wraps across 0°/360° to merge")
            XCTAssertEqual(merge.absorbedWakeIndices, [0])
            XCTAssertTrue(merge.standaloneWakeFractions.isEmpty)
        }

        // Across 0°/360° but outside threshold: 0.98 (352.8°) vs 0.01 (3.6°) -> 10.8° >= 6.10° -> stays separate!
        let wrapSeparateBand = WatchNowState.SegmentedNightBand(
            start: at(day: 11, hour: 19, minute: 30),
            end: at(day: 12, hour: 7, minute: 0),
            sleepStretches: [],
            plannedFeeds: [],
            loggedFeeds: [0.01],
            loggedWakes: [0.98]
        )
        for cfg in [Self.watch41, Self.watch42] {
            let merge = WatchAODRing.resolveSegmentedNightWakes(band: wrapSeparateBand, diameter: cfg.diameter, lineWidth: cfg.lineWidth)
            XCTAssertTrue(merge.mergedLoggedFeedIndices.isEmpty, "\(cfg.slug) keeps distant wrap-around wake separate")
            XCTAssertEqual(merge.standaloneWakeFractions, [0.98])
        }
    }

    func testWatchExactBoundaryDoesNotMerge() {
        let feedFrac = 0.5
        for cfg in [Self.watch41, Self.watch42] {
            let threshold = WatchAODRing.wakeFeedMergeDegrees(diameter: cfg.diameter, lineWidth: cfg.lineWidth)

            func resolve(deltaDegrees: Double) -> WatchAODRing.SegmentedNightWakeMerge {
                let band = WatchNowState.SegmentedNightBand(
                    start: at(day: 11, hour: 19, minute: 30),
                    end: at(day: 12, hour: 7, minute: 0),
                    sleepStretches: [],
                    plannedFeeds: [],
                    loggedFeeds: [feedFrac],
                    loggedWakes: [feedFrac - deltaDegrees / 360.0]
                )
                return WatchAODRing.resolveSegmentedNightWakes(band: band, diameter: cfg.diameter, lineWidth: cfg.lineWidth)
            }

            let boundaryResult = resolve(deltaDegrees: threshold)
            XCTAssertTrue(boundaryResult.mergedLoggedFeedIndices.isEmpty, "\(cfg.slug) exact boundary (distance == threshold) must not merge")
            XCTAssertEqual(boundaryResult.standaloneWakeFractions.count, 1)

            let outsideResult = resolve(deltaDegrees: threshold + 1e-4)
            XCTAssertTrue(outsideResult.mergedLoggedFeedIndices.isEmpty, "\(cfg.slug) threshold + 1e-4° must not merge")
            XCTAssertEqual(outsideResult.standaloneWakeFractions.count, 1)

            let insideResult = resolve(deltaDegrees: threshold - 1e-4)
            XCTAssertEqual(insideResult.mergedLoggedFeedIndices, [0], "\(cfg.slug) threshold - 1e-4° must merge")
            XCTAssertTrue(insideResult.standaloneWakeFractions.isEmpty)
        }
    }

    // MARK: Fixture 1 — Wake 5 min before logged feed merges

    func testWatchWakeFiveMinutesBeforeLoggedFeedMergesOn41mmAnd42mm() throws {
        let bedtime = at(day: 11, hour: 19, minute: 30)
        let now = at(day: 12, hour: 2, minute: 30)
        let state = computeState(
            events: [
                sleep("n-1", bedtime, at(day: 12, hour: 1, minute: 55)),
                bottle("f-1", at(day: 12, hour: 2, minute: 0), ml: 90),
                sleep("n-2", at(day: 12, hour: 2, minute: 15), nil),
            ],
            plan: nightPlan(bedtime: bedtime, plannedFeedTimes: [at(day: 12, hour: 4, minute: 30)]),
            now: now
        )
        let band = try XCTUnwrap(state.segmentedNightBand)
        XCTAssertEqual(band.loggedFeeds.count, 1)
        XCTAssertEqual(band.loggedWakes.count, 1)

        for cfg in [Self.watch41, Self.watch42] {
            let merge = WatchAODRing.resolveSegmentedNightWakes(band: band, diameter: cfg.diameter, lineWidth: cfg.lineWidth)
            XCTAssertEqual(merge.mergedLoggedFeedIndices, [0], "\(cfg.slug) merges 5-min-before wake into logged feed")
            XCTAssertEqual(merge.absorbedWakeIndices, [0])
            XCTAssertTrue(merge.standaloneWakeFractions.isEmpty)
            XCTAssertTrue(merge.mergedPlannedFeedIndices.isEmpty)
        }
    }

    // MARK: Fixture 2 — Wake 15 min before logged feed stays separate

    func testWatchWakeFifteenMinutesBeforeLoggedFeedStaysSeparateOn41mmAnd42mm() throws {
        let bedtime = at(day: 11, hour: 19, minute: 30)
        let now = at(day: 12, hour: 2, minute: 30)
        let state = computeState(
            events: [
                sleep("n-1", bedtime, at(day: 12, hour: 1, minute: 45)),
                bottle("f-1", at(day: 12, hour: 2, minute: 0), ml: 90),
                sleep("n-2", at(day: 12, hour: 2, minute: 15), nil),
            ],
            plan: nightPlan(bedtime: bedtime, plannedFeedTimes: [at(day: 12, hour: 4, minute: 30)]),
            now: now
        )
        let band = try XCTUnwrap(state.segmentedNightBand)
        XCTAssertEqual(band.loggedFeeds.count, 1)
        XCTAssertEqual(band.loggedWakes.count, 1)

        for cfg in [Self.watch41, Self.watch42] {
            let merge = WatchAODRing.resolveSegmentedNightWakes(band: band, diameter: cfg.diameter, lineWidth: cfg.lineWidth)
            XCTAssertTrue(merge.mergedLoggedFeedIndices.isEmpty, "\(cfg.slug) keeps 15-min-before wake (7.83°) separate")
            XCTAssertTrue(merge.absorbedWakeIndices.isEmpty)
            XCTAssertEqual(merge.standaloneWakeFractions, band.loggedWakes)
        }
    }

    // MARK: Fixture 3 — Two feeds 10 min apart preserved alongside distant wake

    func testWatchTwoFeedsTenMinutesApartPreservedAlongsideDistantWake() throws {
        let bedtime = at(day: 11, hour: 19, minute: 30)
        let now = at(day: 12, hour: 2, minute: 40)
        let state = computeState(
            events: [
                sleep("n-1", bedtime, at(day: 12, hour: 1, minute: 0)),
                bottle("f-1", at(day: 12, hour: 2, minute: 0), ml: 60),
                bottle("f-2", at(day: 12, hour: 2, minute: 10), ml: 30),
                sleep("n-2", at(day: 12, hour: 2, minute: 25), nil),
            ],
            plan: nightPlan(bedtime: bedtime, plannedFeedTimes: [at(day: 12, hour: 4, minute: 30)]),
            now: now
        )
        let band = try XCTUnwrap(state.segmentedNightBand)
        XCTAssertEqual(band.loggedFeeds.count, 2)
        for cfg in [Self.watch41, Self.watch42] {
            let merge = WatchAODRing.resolveSegmentedNightWakes(band: band, diameter: cfg.diameter, lineWidth: cfg.lineWidth)
            XCTAssertTrue(merge.mergedLoggedFeedIndices.isEmpty)
            XCTAssertEqual(merge.standaloneWakeFractions, band.loggedWakes)
        }
    }

    // MARK: Fixture 4 — Planned (hollow) feed with wake 3 min before merges

    func testWatchPlannedHollowFeedWithWakeThreeMinutesBeforeMergesOn41mmAnd42mm() throws {
        let bedtime = at(day: 11, hour: 19, minute: 30)
        let plannedAt = at(day: 12, hour: 2, minute: 0)
        let now = at(day: 12, hour: 1, minute: 58)
        let state = computeState(
            events: [
                sleep("n-1", bedtime, at(day: 12, hour: 1, minute: 57)),
            ],
            plan: nightPlan(bedtime: bedtime, plannedFeedTimes: [plannedAt, at(day: 12, hour: 5, minute: 0)]),
            now: now
        )
        let band = try XCTUnwrap(state.segmentedNightBand)
        XCTAssertEqual(band.plannedFeeds.count, 2)
        XCTAssertEqual(band.loggedWakes.count, 1)

        for cfg in [Self.watch41, Self.watch42] {
            let merge = WatchAODRing.resolveSegmentedNightWakes(band: band, diameter: cfg.diameter, lineWidth: cfg.lineWidth)
            XCTAssertEqual(merge.mergedPlannedFeedIndices, [0], "\(cfg.slug) merges 3-min-before wake into planned hollow feed")
            XCTAssertEqual(merge.absorbedWakeIndices, [0])
            XCTAssertTrue(merge.standaloneWakeFractions.isEmpty)
            XCTAssertTrue(merge.mergedLoggedFeedIndices.isEmpty)
        }
    }

    // MARK: Opt-in Snapshot Harness for Mac Studio Verifier (`TEST_RUNNER_LULL_LUL164_SHOT_DIR`)

    /// Renders Watch 41 mm (`176 × 215 pt`, ring `145 pt`, `@2x`) and Watch 42 mm (`187 × 223 pt`, ring `153 pt`, `@2x`)
    /// across all 4 LUL-164 fixtures. Skipped during normal test runs unless `LULL_LUL164_SHOT_DIR` is set.
    /// Optional `LULL_LUL164_SHOT_TAG` prefixes filenames (e.g. `before-` / `after-`).
    @MainActor func testRenderLul164WatchSnapshots() throws {
        guard let dirPath = ProcessInfo.processInfo.environment["LULL_LUL164_SHOT_DIR"], !dirPath.isEmpty else {
            throw XCTSkip("LULL_LUL164_SHOT_DIR not set")
        }
        let tag = ProcessInfo.processInfo.environment["LULL_LUL164_SHOT_TAG"].flatMap { $0.isEmpty ? nil : "\($0)-" } ?? ""
        let outDir = URL(fileURLWithPath: dirPath, isDirectory: true)
        try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

        let bedtime = at(day: 11, hour: 19, minute: 30)

        struct WatchFixture {
            var name: String
            var events: [EventDTO]
            var plan: PlanDTO
            var now: Date
        }

        let fixtures: [WatchFixture] = [
            WatchFixture(
                name: "wake-5m-merges",
                events: [
                    sleep("n-1", bedtime, at(day: 12, hour: 1, minute: 55)),
                    bottle("f-1", at(day: 12, hour: 2, minute: 0), ml: 90),
                    sleep("n-2", at(day: 12, hour: 2, minute: 15), nil),
                ],
                plan: nightPlan(bedtime: bedtime, plannedFeedTimes: [at(day: 12, hour: 4, minute: 30)]),
                now: at(day: 12, hour: 2, minute: 30)
            ),
            WatchFixture(
                name: "wake-15m-separate",
                events: [
                    sleep("n-1", bedtime, at(day: 12, hour: 1, minute: 45)),
                    bottle("f-1", at(day: 12, hour: 2, minute: 0), ml: 90),
                    sleep("n-2", at(day: 12, hour: 2, minute: 15), nil),
                ],
                plan: nightPlan(bedtime: bedtime, plannedFeedTimes: [at(day: 12, hour: 4, minute: 30)]),
                now: at(day: 12, hour: 2, minute: 30)
            ),
            WatchFixture(
                name: "two-feeds-10m",
                events: [
                    sleep("n-1", bedtime, at(day: 12, hour: 1, minute: 0)),
                    bottle("f-1", at(day: 12, hour: 2, minute: 0), ml: 60),
                    bottle("f-2", at(day: 12, hour: 2, minute: 10), ml: 30),
                    sleep("n-2", at(day: 12, hour: 2, minute: 25), nil),
                ],
                plan: nightPlan(bedtime: bedtime, plannedFeedTimes: [at(day: 12, hour: 4, minute: 30)]),
                now: at(day: 12, hour: 2, minute: 40)
            ),
            WatchFixture(
                name: "planned-feed-wake-3m-merges",
                events: [
                    sleep("n-1", bedtime, at(day: 12, hour: 1, minute: 57)),
                ],
                plan: nightPlan(bedtime: bedtime, plannedFeedTimes: [at(day: 12, hour: 2, minute: 0), at(day: 12, hour: 5, minute: 0)]),
                now: at(day: 12, hour: 1, minute: 58)
            ),
        ]

        for cfg in [Self.watch41, Self.watch42] {
            for fx in fixtures {
                let state = computeState(events: fx.events, plan: fx.plan, now: fx.now)
                let model = WatchAODRing.Model.from(state: state, now: fx.now)
                let view = ZStack {
                    Color.black
                    WatchAODRingView(model: model, compact: cfg.compact)
                        .padding(.top, NowLayout.heroTop(compact: cfg.compact))
                        .padding(.horizontal, NowLayout.horizontalPadding)
                        .padding(.bottom, NowLayout.aodRingBottomPadding(compact: cfg.compact))
                }
                .frame(width: cfg.screenW, height: cfg.screenH)

                let renderer = ImageRenderer(content: view)
                renderer.scale = 2
                let cgImage = try XCTUnwrap(renderer.cgImage, "\(cfg.slug) \(fx.name)")
                let url = outDir.appendingPathComponent("\(tag)\(cfg.slug)-\(fx.name).png")
                let dest = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
                CGImageDestinationAddImage(dest, cgImage, nil)
                XCTAssertTrue(CGImageDestinationFinalize(dest), "write \(url.lastPathComponent)")
            }
        }
    }
}
