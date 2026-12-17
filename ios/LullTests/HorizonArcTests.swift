import XCTest
import SwiftUI
@testable import Lull

/// Option B: the 210° sky-dome arc over a calm horizon wave, its dawn and moon endpoints, the Day ↔ Night transition and the horizon quotes.
@MainActor final class HorizonArcTests: XCTestCase {
    var cal: Calendar = { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }()
    func t(_ h: Int, _ m: Int = 0, day: Int = 11) -> Date { cal.date(from: DateComponents(year: 2026, month: 12, day: day, hour: h, minute: m))! }
    override func setUp() { Fmt.use24hOverride = false }
    override func tearDown() { Fmt.use24hOverride = nil }

    // MARK: Sky-dome geometry (230°)

    func testTheSkyDomeIs230DegreesIn360By274AndTheHorizonPassesThroughBothEnds() {
        let l = DayRingLayout(boxWidth: 360)
        XCTAssertEqual(DayRingGeometry.sweep, 230); XCTAssertEqual(DayRingGeometry.startDegrees, 155)
        XCTAssertEqual(DayRingGeometry.startDegrees + DayRingGeometry.sweep, 385)
        XCTAssertEqual(DayRingGeometry.startDegrees, 270 - DayRingGeometry.sweep / 2, "symmetric about the zenith")
        XCTAssertEqual(DayRingLayout.halfGap, 65)
        XCTAssertEqual(DayRingLayout.designWidth, 360); XCTAssertEqual(DayRingLayout.designHeight, 274)
        XCTAssertEqual(DayRingLayout.aspectRatio, 360.0 / 274.0, accuracy: 1e-9)
        XCTAssertEqual(l.boxSize.width, 360, accuracy: 1e-9); XCTAssertEqual(l.boxSize.height, 274, accuracy: 1e-9)
        let start = l.point(.degrees(DayRingGeometry.startDegrees), radius: l.radius)
        let end = l.point(.degrees(DayRingGeometry.startDegrees + DayRingGeometry.sweep), radius: l.radius)
        XCTAssertEqual(l.horizonY, start.y, accuracy: 1e-9); XCTAssertEqual(l.horizonY, end.y, accuracy: 1e-9)
        XCTAssertEqual(l.horizonY, 241.70, accuracy: 0.01)
        XCTAssertEqual(start.x, 47.68, accuracy: 0.01); XCTAssertEqual(end.x, 312.32, accuracy: 0.01)
        XCTAssertEqual(l.horizonLeftX, 10); XCTAssertEqual(l.horizonRightX, 350)
        XCTAssertEqual(l.quoteMaxWidth, 178.6, accuracy: 0.05)
        XCTAssertEqual(l.timestampY, l.horizonY + 10, accuracy: 1e-9); XCTAssertEqual(l.quoteY, l.horizonY + 10.5, accuracy: 1e-9)
    }

    func testTheReadoutAndItsPillSitInTheDomeCentreClearOfTheZenithAndTheWater() {
        for w in [230.0, 243, 300, 362, 380, 760] {
            let l = DayRingLayout(boxWidth: w)
            let winTop = l.center.y - l.windowRadius
            XCTAssertEqual(l.centerBlockPosition.x, l.center.x, accuracy: 1e-9)
            XCTAssertEqual(l.centerBlockPosition.y, winTop + 0.52 * (l.horizonY - winTop), accuracy: 1e-9, "\(w)")
            // the readout with its pill (136.9 u), and the tallest state ("Nap now" with its elapsed line at xxxLarge, about 166 u)
            for (h, name) in [(136.9, "normal"), (166.0, "tallest")] {
                XCTAssertGreaterThanOrEqual(l.centerBlockPosition.y - h / 2 * l.u, winTop, "\(w) \(name): under the window line's top")
                XCTAssertLessThan(l.centerBlockPosition.y + h / 2 * l.u, l.horizonY, "\(w) \(name): clear of the water")
            }
        }
        XCTAssertEqual(DayRingLayout(boxWidth: 360).centerBlockPosition.y, 151.6, accuracy: 0.05)
    }

    /// The centre with its pill, rendered at the largest ring text size, fits in the dome on the SE, the 17 Pro and the 13 inch iPad.
    func testTheRenderedCentreWithItsPillFitsInTheDomeAtXXXLarge() throws {
        let s1 = sleep("s1", t(8, 56), t(9, 50)), s2 = sleep("s2", t(11, 4), t(12, 38))
        let cases: [(String, Date)] = [("nap-in", t(14, 37)), ("awake", t(13, 20)), ("overdue", t(15, 32))]
        for side in [230.0, 362, 760] {
            let metrics = RingMetrics(side: side), l = metrics.layout
            let winTop = l.center.y - l.windowRadius
            for (name, now) in cases {
                let h = HomeModel.make(events: [s1, s2], plan: dayPlan(), now: now, calendar: cal)
                let ring = DayRingModel.make(events: [s1, s2], plan: dayPlan(), now: now, calendar: cal, home: h, feedPaused: false, planIsStale: false)
                let centre = RingCentre(home: h, plan: dayPlan(), now: now, calendar: cal, feeds: ring.predictedFeeds)
                if name != "awake" { XCTAssertNotNil(centre.chip ?? h.chip(now: now, calendar: cal, approximate: false, feeds: ring.predictedFeeds), "\(name): a pill") }
                let view = DayRingCenter(home: h, ring: ring, palette: .day, now: now, stale: false, metrics: metrics, calendar: cal, plan: dayPlan())
                    .dynamicTypeSize(.xxxLarge)
                let size = UIHostingController(rootView: view).sizeThatFits(in: CGSize(width: l.boxSize.width, height: 2000))
                let top = l.centerBlockPosition.y - size.height / 2, bottom = l.centerBlockPosition.y + size.height / 2
                XCTAssertGreaterThanOrEqual(top, winTop, "\(side) \(name): \(size.height) tall")
                XCTAssertLessThan(bottom, l.horizonY, "\(side) \(name): \(size.height) tall")
            }
        }
    }

    func testTheCentresSpacingAndPillPaddingScaleWithTheRing() {
        XCTAssertEqual(DayRingCenter.spacing(showsElapsedWord: false, layout: DayRingLayout(boxWidth: 360)), 5, accuracy: 1e-9)
        XCTAssertEqual(DayRingCenter.spacing(showsElapsedWord: true, layout: DayRingLayout(boxWidth: 360)), 4, accuracy: 1e-9)
        XCTAssertEqual(DayRingCenter.spacing(showsElapsedWord: false, layout: DayRingLayout(boxWidth: 230)), 5 * 230 / 360, accuracy: 1e-9)
        let pad = DayRingChip.padding(layout: DayRingLayout(boxWidth: 720))
        XCTAssertEqual(pad.horizontal, 18, accuracy: 1e-9, "9 u: chord-safe"); XCTAssertEqual(pad.vertical, 9, accuracy: 1e-9)
    }

    func testTheZenithLabelAndTheTimestampsStayInsideTheBox() {
        let l = DayRingLayout(boxWidth: 360)
        XCTAssertGreaterThanOrEqual(l.center.y - l.labelRadius - 6.2 * l.u, 0, "the zenith label's top")
        XCTAssertLessThan(l.timestampY + 15 * l.u, l.boxSize.height, "a 12.5 u timestamp hangs from timestampY")
        XCTAssertGreaterThan(l.quoteY, 0); XCTAssertLessThan(l.quoteY, l.boxSize.height)
        XCTAssertLessThan(PlanningLightView.labelPosition(layout: l).y, l.boxSize.height, "\"Updating plan…\" is on screen")
        XCTAssertEqual(PlanningLightView.labelPosition(layout: l).x, l.center.x, accuracy: 1e-9)
    }

    func testTheRingBoxComesFromOneAspectRatio() {
        XCTAssertEqual(RingMetrics.side(mode: .wide, columnWidth: 900, availableHeight: 300), 300 * DayRingLayout.aspectRatio, accuracy: 1e-9)
        XCTAssertEqual(RingMetrics(side: 362).boxHeight, 362 * 274 / 360, accuracy: 1e-9)
        XCTAssertEqual(RingMetrics(side: 300).boxHeight, 228.3, accuracy: 0.5, "the Chat glance")
        XCTAssertEqual(RingMetrics(side: 760).boxHeight, 578.4, accuracy: 0.5, "the 13 inch iPad in landscape")
        XCTAssertEqual(HomeFit.externalChipHeight, 0, "the pill is inside the dome: no row under it")
    }

    // MARK: Hit testing on the 210° arc

    func testTapsPastEitherHorizonEndResolveWithoutAWrapAndTheOpenBottomIsEmpty() {
        let l = DayRingLayout(boxWidth: 360)
        let s = DayRingGeometry.startDegrees, e = s + DayRingGeometry.sweep
        let startArc = RingTarget(id: "a", action: .sleep(id: "a", isOpen: false), center: l.point(.degrees(s + 15), radius: l.radius), arc: s...(s + 30), label: "a", hint: "", identifier: "ring.sleep")
        let endArc = RingTarget(id: "b", action: .planned(rowID: "b"), center: l.point(.degrees(e - 15), radius: l.radius), arc: (e - 30)...e, label: "b", hint: "", identifier: "ring.planned")
        let ts = [startArc, endArc]
        XCTAssertEqual(DayRingModel.target(at: l.point(.degrees(s - 7), radius: l.radius), in: ts, layout: l)?.id, "a", "just past the left end")
        XCTAssertEqual(DayRingModel.target(at: l.point(.degrees(e + 7), radius: l.radius), in: ts, layout: l)?.id, "b", "just past the right end")
        XCTAssertNil(DayRingModel.target(at: l.point(.degrees(90), radius: l.radius), in: ts, layout: l), "the open horizon")
        XCTAssertNil(DayRingModel.target(at: l.point(.degrees(80), radius: l.radius), in: ts, layout: l))
        XCTAssertNil(DayRingModel.target(at: l.point(.degrees(100), radius: l.radius), in: ts, layout: l))
    }

    // MARK: Wave motion

    func testTheWaterFlowsAt24FpsOr5InLowPowerOnA6point5SecondLoop() {
        XCTAssertEqual(HorizonWaveMotion.period, 6.5); XCTAssertEqual(HorizonPerspectiveWater.period, 6.5)
        XCTAssertEqual(HorizonWaveMotion.liveFps, 24); XCTAssertEqual(HorizonWaveMotion.lowPowerFps, 5)
        XCTAssertEqual(HorizonWaveMotion.minimumInterval(lowPower: false), 1.0 / 24, accuracy: 1e-12)
        XCTAssertEqual(HorizonWaveMotion.minimumInterval(lowPower: true), 1.0 / 5, accuracy: 1e-12)
        let s = Date(timeIntervalSinceReferenceDate: 1_000_000)
        XCTAssertEqual(HorizonWaveMotion.phase(at: s, since: s, still: false), 0, accuracy: 1e-9)
        XCTAssertEqual(HorizonWaveMotion.phase(at: s.addingTimeInterval(6.5 / 4), since: s, still: false), .pi / 2, accuracy: 1e-9)
        XCTAssertEqual(HorizonWaveMotion.phase(at: s.addingTimeInterval(6.5), since: s, still: false), 0, accuracy: 1e-9, "seamless wrap")
        XCTAssertEqual(HorizonWaveMotion.phase(at: s.addingTimeInterval(-6.5 / 4), since: s, still: false), 3 * .pi / 2, accuracy: 1e-9)
        XCTAssertEqual(HorizonPerspectiveWater.stillProgress, 0.35)
        XCTAssertEqual(HorizonWaveMotion.phase(at: s.addingTimeInterval(7), since: s, still: true), 2 * .pi * 0.35, accuracy: 1e-9,
                       "still: five staggered crests, the same frame every time")
    }

    func testTheWaveIsStillForReduceMotionScreenshotsAndTests() {
        XCTAssertTrue(HorizonWaveMotion.isStill(reduceMotion: true, environment: [:]))
        XCTAssertTrue(HorizonWaveMotion.isStill(reduceMotion: false, environment: ["LULL_SCREENSHOT": "1"]))
        XCTAssertTrue(HorizonWaveMotion.isStill(reduceMotion: false, environment: ["LULL_STILL_WAVE": "1"]))
        XCTAssertTrue(HorizonWaveMotion.isStill(reduceMotion: false, environment: ["XCTestConfigurationFilePath": "/x"]))
        XCTAssertFalse(HorizonWaveMotion.isStill(reduceMotion: false, environment: [:]))
        XCTAssertFalse(HorizonWaveMotion.isStill(reduceMotion: false, environment: ["LULL_SCREENSHOT": "0"]))
    }

    // MARK: Day ↔ Night transition

    func testTheLiveTransitionSinksTheOutgoingBodyThenRaisesTheIncomingOne() {
        let s = Date(timeIntervalSinceReferenceDate: 0)
        let tr = HorizonTransition(fromNight: false, toNight: true, since: s)
        XCTAssertEqual(HorizonTransition.duration(reduceMotion: false), 1.2); XCTAssertEqual(HorizonTransition.duration(reduceMotion: true), 0.4)
        let p0 = tr.phase(at: s, reduceMotion: false)
        XCTAssertEqual(p0.outgoingOffsetY, 0); XCTAssertEqual(p0.outgoingOpacity, 1)
        XCTAssertEqual(p0.incomingOffsetY, 20); XCTAssertEqual(p0.incomingOpacity, 0); XCTAssertFalse(p0.isComplete)
        let mid = tr.phase(at: s.addingTimeInterval(0.52 * 1.2), reduceMotion: false)
        XCTAssertEqual(mid.outgoingOffsetY, 20, accuracy: 1e-9, "fully sunk"); XCTAssertEqual(mid.outgoingOpacity, 0, accuracy: 1e-9)
        XCTAssertLessThan(mid.incomingOffsetY, 20, "already rising"); XCTAssertGreaterThan(mid.incomingOpacity, 0)
        let end = tr.phase(at: s.addingTimeInterval(1.2), reduceMotion: false)
        XCTAssertEqual(end.incomingOffsetY, 0, accuracy: 1e-9); XCTAssertEqual(end.incomingOpacity, 1, accuracy: 1e-9); XCTAssertTrue(end.isComplete)
        XCTAssertTrue(tr.phase(at: s.addingTimeInterval(5), reduceMotion: false).isComplete)
        // the bodies never share the sky: the incoming one starts rising only once the outgoing one is nearly under
        let early = tr.phase(at: s.addingTimeInterval(0.4 * 1.2), reduceMotion: false)
        XCTAssertEqual(early.incomingOffsetY, 20, accuracy: 1e-9); XCTAssertEqual(early.incomingOpacity, 0, accuracy: 1e-9)
    }

    func testUnderReduceMotionTheTransitionIsAPureCrossFade() {
        let s = Date(timeIntervalSinceReferenceDate: 0)
        let tr = HorizonTransition(fromNight: true, toNight: false, since: s)
        for f in [0, 0.25, 0.5, 0.75, 1.0] {
            let p = tr.phase(at: s.addingTimeInterval(f * 0.4), reduceMotion: true)
            XCTAssertEqual(p.outgoingOffsetY, 0); XCTAssertEqual(p.incomingOffsetY, 0)
            XCTAssertEqual(p.outgoingOpacity, 1 - f, accuracy: 1e-9); XCTAssertEqual(p.incomingOpacity, f, accuracy: 1e-9)
            XCTAssertEqual(p.isComplete, f >= 1)
        }
    }

    func testBothDirectionsSwapTheEndpointKindsSymmetrically() {
        XCTAssertTrue(HorizonTransition.kinds(night: false) == (left: .sun, right: .sunset), "by day dawn on the left, dusk on the right")
        XCTAssertTrue(HorizonTransition.kinds(night: true) == (left: .sunset, right: .sun), "by night bedtime's moon left, dawn right")
        let s = Date(timeIntervalSinceReferenceDate: 0)
        let toNight = HorizonTransition(fromNight: false, toNight: true, since: s), toDay = HorizonTransition(fromNight: true, toNight: false, since: s)
        XCTAssertTrue(toNight.outgoing == toDay.incoming); XCTAssertTrue(toNight.incoming == toDay.outgoing)
        XCTAssertTrue(toNight.outgoing.left != toNight.incoming.left); XCTAssertTrue(toNight.outgoing.right != toNight.incoming.right)
    }

    // MARK: Horizon quotes

    func testTheQuotesAreShortCalmAndUnique() {
        XCTAssertEqual(HorizonQuote.dayLines.count, 10); XCTAssertEqual(HorizonQuote.nightLines.count, 10)
        XCTAssertEqual(HorizonQuote.dayLines.first, "Small rhythms add up."); XCTAssertEqual(HorizonQuote.nightLines.first, "Every night passes.")
        XCTAssertEqual(HorizonQuote.dayLines.last, "Meet the day as it unfolds."); XCTAssertEqual(HorizonQuote.nightLines.last, "Steady through the quiet.")
        let banned = ["sids", "cry it out", "sleep training", "should", "must", "afternoon", "3 a.m.", "doctor", "medical"]
        for (pool, name) in [(HorizonQuote.dayLines, "day"), (HorizonQuote.nightLines, "night")] {
            XCTAssertEqual(Set(pool).count, pool.count, "\(name): unique")
            for line in pool {
                XCTAssertFalse(line.isEmpty); XCTAssertLessThanOrEqual(line.count, 28, line)
                for b in banned { XCTAssertFalse(line.lowercased().contains(b), "\(line): \(b)") }
            }
        }
    }

    func testAQuoteHoldsForAThreeHourBlock() {
        XCTAssertEqual(HorizonQuote.line(isNight: true, now: t(2, 5), calendar: cal), HorizonQuote.line(isNight: true, now: t(2, 55), calendar: cal))
        XCTAssertNotEqual(HorizonQuote.line(isNight: true, now: t(2, 55), calendar: cal), HorizonQuote.line(isNight: true, now: t(3, 0), calendar: cal))
        XCTAssertTrue(HorizonQuote.dayLines.contains(HorizonQuote.line(isNight: false, now: t(13), calendar: cal)))
        XCTAssertTrue(HorizonQuote.nightLines.contains(HorizonQuote.line(isNight: true, now: t(13), calendar: cal)))
    }

    func testTenNightsAt3AMShowTenDifferentLines() {
        let lines = (1...10).map { HorizonQuote.line(isNight: true, now: t(3, 0, day: $0), calendar: cal) }
        XCTAssertEqual(Set(lines).count, 10)
    }

    func testTheQuoteHidesForTheUpdatingLabelAccessibilitySizesAndSmallRings() {
        XCTAssertFalse(HorizonQuote.isShown(boxWidth: 362, dynamicTypeSize: .large, planningMode: .label))
        XCTAssertFalse(HorizonQuote.isShown(boxWidth: 362, dynamicTypeSize: .accessibility2, planningMode: .none))
        XCTAssertFalse(HorizonQuote.isShown(boxWidth: 279, dynamicTypeSize: .large, planningMode: .none))
        for w in [300.0, 362, 620] {
            XCTAssertTrue(HorizonQuote.isShown(boxWidth: CGFloat(w), dynamicTypeSize: .large, planningMode: .none), "\(w)")
            XCTAssertTrue(HorizonQuote.isShown(boxWidth: CGFloat(w), dynamicTypeSize: .xxxLarge, planningMode: .shimmer), "\(w)")
        }
    }

    // MARK: Smoke renders

    func sleep(_ id: String, _ s: Date, _ e: Date?) -> EventDTO { EventDTO(id: id, type: EventKind.sleep, start: s, end: e, updatedAt: s) }
    func dayPlan() -> PlanDTO {
        let nap = PlanRow(id: "n2", kind: PlanKind.nap, earliest: t(14, 55), likely: t(14, 55), latest: t(15, 10),
                          gradient: Lull.Gradient(cueFrom: t(14, 35), idealDown: t(14, 55), mustDownBy: t(15, 10), canWakeFrom: t(15, 40), shouldWakeBy: t(15, 45)))
        return PlanDTO(rows: [nap, PlanRow(id: "bed", kind: PlanKind.bedtime, earliest: t(19), likely: t(19), latest: t(19, 20))], dayStart: t(7, 5), createdAt: t(7))
    }
    func nightPlan() -> PlanDTO {
        let nb = PlanRow(id: "nb", kind: PlanKind.bedtime, earliest: t(19, 10), likely: t(19, 10), latest: t(19, 30),
                         gradient: Lull.Gradient(canWakeFrom: t(30, 30), shouldWakeBy: t(30, 50), mustWakeBy: t(31)), sleepEventId: "ns1")
        return PlanDTO(rows: [nb], dayStart: t(7, 5), createdAt: t(19))
    }

    /// The largest alpha in a rect of a rendered image (in points).
    func maxAlpha(_ image: CGImage, in r: CGRect, scale: CGFloat) -> UInt8 {
        let w = image.width, h = image.height
        var data = [UInt8](repeating: 0, count: w * h * 4)
        let ctx = CGContext(data: &data, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        var best: UInt8 = 0
        for y in max(0, Int(r.minY * scale))..<min(h, Int(r.maxY * scale)) {
            for x in max(0, Int(r.minX * scale))..<min(w, Int(r.maxX * scale)) { best = max(best, data[(y * w + x) * 4 + 3]) }
        }
        return best
    }

    func testTheHorizonRendersInEveryStateAndAccessibilityMode() throws {
        let s1 = sleep("s1", t(8, 56), t(9, 50)), s2 = sleep("s2", t(11, 4), t(12, 38))
        let cases: [(String, [EventDTO], PlanDTO, Date)] = [
            ("day-awake", [s1, s2], dayPlan(), t(13, 20)),
            ("day-asleep", [s1, sleep("s3", t(14, 56), nil)], dayPlan(), t(15, 20)),
            ("day-overdue", [s1, s2], dayPlan(), t(15, 32)),
            ("night-asleep", [sleep("ns1", t(19, 10), nil)], nightPlan(), t(26, 14)),
            ("night-awake", [sleep("ns1", t(19, 10), t(26, 0))], nightPlan(), t(27)),
        ]
        let l = DayRingLayout(boxWidth: 360)
        for (name, events, plan, now) in cases {
            let h = HomeModel.make(events: events, plan: plan, now: now, calendar: cal)
            let ring = DayRingModel.make(events: events, plan: plan, now: now, calendar: cal, home: h, feedPaused: false, planIsStale: false)
            if name == "day-overdue" { XCTAssertNotNil(ring.overrun, "coral overrun on the dome") }
            XCTAssertEqual(ring.isNight, name.hasPrefix("night"), name)
            let palette: RingPalette = ring.isNight ? .night : .day
            for (ic, rt) in [(false, false), (true, false), (false, true)] {
                let view = Canvas { ctx, _ in
                    HorizonWaveView.draw(&ctx, layout: l, palette: palette, isNight: ring.isNight, phase: HorizonWaveMotion.stillPhase, transition: nil, increasedContrast: ic, reduceTransparency: rt)
                }
                .frame(width: l.boxSize.width, height: l.boxSize.height)
                let r = ImageRenderer(content: view); r.scale = 1
                let image = try XCTUnwrap(r.cgImage, name)
                XCTAssertEqual(image.height, 274, name)
                let label = "\(name) ic:\(ic) rt:\(rt)"
                XCTAssertGreaterThan(maxAlpha(image, in: CGRect(x: 120, y: l.horizonY - 3, width: 120, height: 6), scale: 1), 0, "\(label): the wave")
                let ends = [l.point(.degrees(DayRingGeometry.startDegrees), radius: l.radius).x, l.point(.degrees(DayRingGeometry.startDegrees + DayRingGeometry.sweep), radius: l.radius).x]
                for x in ends {
                    XCTAssertGreaterThan(maxAlpha(image, in: CGRect(x: x - 6, y: l.horizonY - 12, width: 12, height: 10), scale: 1), 20, "\(label): the crest at \(x)")
                    XCTAssertGreaterThan(maxAlpha(image, in: CGRect(x: x - 16, y: l.horizonY + 1.5, width: 32, height: 4), scale: 1), 0, "\(label): its reflection at \(x)")
                }
            }
            // the full static ring renders too, at the new box
            let full = DayRing(model: ring, palette: palette, boxWidth: 360)
            let fr = ImageRenderer(content: full); fr.scale = 1
            XCTAssertEqual(try XCTUnwrap(fr.cgImage, name).height, 274)
        }
    }

    func testMidTransitionBothSetsOfBodiesAreDrawnAndTheSunkOneIsGone() throws {
        let l = DayRingLayout(boxWidth: 360)
        let s = Date(timeIntervalSinceReferenceDate: 0)
        let tr = HorizonTransition(fromNight: false, toNight: true, since: s)
        let sunk = tr.phase(at: s.addingTimeInterval(0.52 * 1.2), reduceMotion: false)   // outgoing gone, incoming still low
        let view = Canvas { ctx, _ in
            // the bodies only: the water's far crests are drawn above the horizon too now (behind the ring)
            HorizonWaveView.draw(&ctx, layout: l, palette: .night, isNight: true, phase: HorizonWaveMotion.stillPhase, transition: (tr, sunk), increasedContrast: false,
                                 reduceTransparency: false, layer: .celestials)
        }.frame(width: l.boxSize.width, height: l.boxSize.height)
        let r = ImageRenderer(content: view); r.scale = 1
        let image = try XCTUnwrap(r.cgImage)
        XCTAssertLessThan(maxAlpha(image, in: CGRect(x: l.point(.degrees(DayRingGeometry.startDegrees), radius: l.radius).x - 6, y: l.horizonY - 16, width: 12, height: 10), scale: 1), 30, "nothing above the water")
    }

    // MARK: Sun rays and the brighter glow

    func testSevenSunRaysFanAcrossTheUpperHemisphereClearOfTheWater() {
        let R = HorizonSunRays.self
        XCTAssertEqual(R.anglesDegrees, [195, 220, 245, 270, 295, 320, 345])
        XCTAssertEqual(R.anglesDegrees.count, 7)
        for a in R.anglesDegrees {
            XCTAssertGreaterThanOrEqual(a, 180 + 15, "15° above the waterline on the left"); XCTAssertLessThanOrEqual(a, 360 - 15, "and on the right")
        }
        for (a, b) in zip(R.anglesDegrees, R.anglesDegrees.reversed()) { XCTAssertEqual(a - 270, 270 - b, accuracy: 1e-9, "symmetric about straight up") }
        XCTAssertEqual(R.anglesDegrees.indices.filter { R.isPrimary(index: $0) }.map { R.anglesDegrees[$0] }, [220, 270, 320])
        let u: CGFloat = 1.5
        XCTAssertEqual(R.innerRadius(u: u), 11.5 * u, accuracy: 1e-9)
        XCTAssertGreaterThan(R.innerRadius(u: u), 9.5 * u, "clears the half sun")
        for i in R.anglesDegrees.indices {
            let day = R.outerRadius(index: i, night: false, reduceTransparency: false, u: u)
            let night = R.outerRadius(index: i, night: true, reduceTransparency: false, u: u)
            let rt = R.outerRadius(index: i, night: false, reduceTransparency: true, u: u)
            XCTAssertEqual(day, (R.isPrimary(index: i) ? 21.5 : 17.5) * u, accuracy: 1e-9)
            XCTAssertEqual(night, (R.isPrimary(index: i) ? 18.0 : 15.0) * u, accuracy: 1e-9)
            XCTAssertLessThan(night, day, "calmer by night"); XCTAssertEqual(rt, day - 2 * u, accuracy: 1e-9, "trimmed for Reduce Transparency")
            XCTAssertGreaterThan(rt, R.innerRadius(u: u))
        }
        XCTAssertGreaterThan(R.outerRadius(index: 3, night: false, reduceTransparency: false, u: u), R.outerRadius(index: 2, night: false, reduceTransparency: false, u: u),
                             "primaries are longer")
        XCTAssertEqual(R.baseHalfWidth(u: u, increasedContrast: false), 0.95 * u, accuracy: 1e-9)
        XCTAssertEqual(R.baseHalfWidth(u: u, increasedContrast: true), 1.15 * u, accuracy: 1e-9)
        XCTAssertEqual(R.tipHalfWidth(u: u), 0.22 * u, accuracy: 1e-9)
        XCTAssertEqual(R.peakAlpha(.day, increasedContrast: false), 0.42, accuracy: 1e-9)
        XCTAssertEqual(R.peakAlpha(.night, increasedContrast: false), 0.22, accuracy: 1e-9)
        XCTAssertEqual(R.peakAlpha(.light, increasedContrast: false), 0.36, accuracy: 1e-9)
        XCTAssertLessThan(R.peakAlpha(.night, increasedContrast: false), R.peakAlpha(.day, increasedContrast: false), "dimmer by night")
        XCTAssertEqual(R.peakAlpha(.day, increasedContrast: true), 0.56, accuracy: 1e-9)
        XCTAssertLessThanOrEqual(R.peakAlpha(.day, increasedContrast: true), 0.68)
        // a tapered wedge from the inner to the outer radius
        let c = CGPoint(x: 50, y: 100)
        let up = R.ray(index: 3, center: c, night: false, reduceTransparency: false, increasedContrast: false, u: u)
        XCTAssertEqual(up.inner.y, c.y - 11.5 * u, accuracy: 1e-6); XCTAssertEqual(up.outer.y, c.y - 21.5 * u, accuracy: 1e-6)
        XCTAssertEqual(up.inner.x, c.x, accuracy: 1e-6)
        let b = up.path.boundingRect
        XCTAssertEqual(b.width, 2 * 0.95 * u, accuracy: 0.05); XCTAssertLessThanOrEqual(b.maxY, c.y - 11.5 * u + 0.01)
        XCTAssertGreaterThanOrEqual(b.minY, c.y - 21.5 * u - 0.01)
    }

    func render(palette: RingPalette, night: Bool, ic: Bool = false, rt: Bool = false, transition: (HorizonTransition, HorizonTransition.Phase)? = nil,
                layer: HorizonWaveView.Layer = .all) throws -> CGImage {
        let l = DayRingLayout(boxWidth: 360)
        let view = Canvas { ctx, _ in
            HorizonWaveView.draw(&ctx, layout: l, palette: palette, isNight: night, phase: HorizonWaveMotion.stillPhase, transition: transition, increasedContrast: ic,
                                 reduceTransparency: rt, layer: layer)
        }.frame(width: l.boxSize.width, height: l.boxSize.height)
        let r = ImageRenderer(content: view); r.scale = 1
        return try XCTUnwrap(r.cgImage)
    }

    func testTheDawnShowsRaysAndBothBodiesHaveABrighterHalo() throws {
        let l = DayRingLayout(boxWidth: 360), u = l.u
        let ends = (l.point(.degrees(DayRingGeometry.startDegrees), radius: l.radius).x, l.point(.degrees(DayRingGeometry.startDegrees + DayRingGeometry.sweep), radius: l.radius).x)
        let day = try render(palette: .day, night: false)
        let ccY = l.horizonY + 1 * u
        // the straight-up ray, between the crest and its tip
        XCTAssertGreaterThan(maxAlpha(day, in: CGRect(x: ends.0 - 1, y: ccY - 19 * u, width: 2, height: 6 * u), scale: 1), 40, "a ray above the dawn")
        // the sun's halo reaches past the rays (26 u up), the moon's past 22 u above its glow centre
        XCTAssertGreaterThan(maxAlpha(day, in: CGRect(x: ends.0 - 2, y: l.horizonY - 27 * u, width: 4, height: 2 * u), scale: 1), 20, "the sun's wider halo")
        XCTAssertGreaterThan(maxAlpha(day, in: CGRect(x: ends.1 - 2, y: l.horizonY - 6 * u - 23 * u, width: 4, height: 2 * u), scale: 1), 20, "the moon's wider halo")
        // by night the dawn is on the right, its rays calmer but still there
        let night = try render(palette: .night, night: true)
        let dayRay = maxAlpha(day, in: CGRect(x: ends.0 - 1, y: ccY - 17 * u, width: 2, height: 4 * u), scale: 1)
        let nightRay = maxAlpha(night, in: CGRect(x: ends.1 - 1, y: ccY - 17 * u, width: 2, height: 4 * u), scale: 1)
        XCTAssertGreaterThan(nightRay, 0, "night rays"); XCTAssertLessThan(nightRay, dayRay, "dimmer by night")
        // and nothing is drawn below the water's edge from the rays (the sky clip): the ray band never reaches the timestamps
        for (ic, rt) in [(false, false), (true, false), (false, true), (true, true)] {
            let img = try render(palette: .day, night: false, ic: ic, rt: rt)
            XCTAssertEqual(img.height, 274)
            XCTAssertGreaterThan(maxAlpha(img, in: CGRect(x: ends.0 - 1, y: ccY - 17 * u, width: 2, height: 4 * u), scale: 1), 0, "ic:\(ic) rt:\(rt): a ray")
        }
    }

    // MARK: Perspective water

    func testFiveCrestsRecedeBehindTheRingAndReachDeeperTowardTheViewer() {
        let l = DayRingLayout(boxWidth: 360)
        let W = HorizonPerspectiveWater.self
        XCTAssertEqual(W.bandCount, 5)
        XCTAssertEqual(W.topOffset(l), -10, accuracy: 1e-9); XCTAssertEqual(W.waterDepth(l), 50, accuracy: 1e-9)
        XCTAssertEqual(W.topOffset(DayRingLayout(boxWidth: 720)), -20, accuracy: 1e-9, "in ring units")
        let s = W.depths(progress: 0.35)
        XCTAssertEqual(s.count, 5)
        for (i, v) in s.enumerated() { XCTAssertEqual(v, (Double(i) + 0.35) / 5, accuracy: 1e-12) }
        let dy = s.map { Double(W.y(s: $0, layout: l) - l.horizonY) }
        for (got, want) in zip(dy, [-9.074, -2.985, 6.111, 17.421, 30.574]) { XCTAssertEqual(got, want, accuracy: 0.01) }
        for i in 1..<(dy.count - 1) { XCTAssertGreaterThan(dy[i + 1] - dy[i], dy[i] - dy[i - 1], "wider toward the viewer") }
        // less dense: every gap is more than twice the old water's (six crests in 26 u at pow 1.65: 2.0, 3.3, 4.4, 5.4, 6.2 u)
        let old = (0..<6).map { 26 * pow((Double($0) + 0.35) / 6, 1.65) }
        for i in 1..<dy.count { XCTAssertGreaterThan(dy[i] - dy[i - 1], 2 * (old[i] - old[i - 1]), "gap \(i)") }
        XCTAssertGreaterThan(dy[1] - dy[0], 6, "the tightest gap is now over 6 u")
        XCTAssertLessThan(W.y(s: 0, layout: l), l.horizonY, "the far ripples recede behind the ring's lower edge")
        XCTAssertGreaterThan(W.y(s: 1, layout: l), l.horizonY + 35 * l.u, "and the near swell reaches toward the viewer")
        XCTAssertEqual(W.y(s: 1, layout: l), l.horizonY + 40, accuracy: 1e-9)
        // calmer ink, still born and dissolving at zero
        XCTAssertEqual(W.baseOpacity(s: 0.5, night: false, increasedContrast: false), 0.25 * W.envelope(0.5), accuracy: 1e-12)
        XCTAssertEqual(W.baseOpacity(s: 0.5, night: true, increasedContrast: false), 0.18 * W.envelope(0.5), accuracy: 1e-12)
        XCTAssertEqual(W.baseOpacity(s: 0.5, night: false, increasedContrast: true), (0.25 + 0.14) * W.envelope(0.5), accuracy: 1e-12)
        XCTAssertEqual(W.baseOpacity(s: 0, night: false, increasedContrast: true), 0, accuracy: 1e-12)
        XCTAssertEqual(W.envelope(0), 0, accuracy: 1e-12)
        XCTAssertEqual(W.envelope(1), 0, accuracy: 1e-9)
        XCTAssertGreaterThan(W.envelope(0.5), 0.9)
        XCTAssertEqual(W.lineWidth(s: 0, layout: l, increasedContrast: false), 0.65, accuracy: 1e-9)
        XCTAssertEqual(W.lineWidth(s: 1, layout: l, increasedContrast: true), 0.65 + 0.85 + 0.3, accuracy: 1e-9)
        // the crests flow: a moment later each band is a little nearer
        let later = W.depths(progress: 0.40)
        XCTAssertGreaterThan(later[2], s[2])
        // and wrap: progress 1 is progress 0
        XCTAssertEqual(W.depths(progress: 1).map { $0 }, W.depths(progress: 0))
        // breadth: narrower near the horizon, wider in front
        let near = W.span(s: 0, layout: l), far = W.span(s: 1, layout: l)
        XCTAssertEqual(near.lowerBound, 20, accuracy: 1e-9); XCTAssertEqual(near.upperBound, 340, accuracy: 1e-9)
        XCTAssertEqual(far.lowerBound, 6, accuracy: 1e-9); XCTAssertEqual(far.upperBound, 354, accuracy: 1e-9)
    }

    /// The ring box stays 274 u; the water's own canvas runs past it so the fading front swell (to 40 u under the horizon) is never cut.
    func testTheWaterCanvasRunsPastTheRingBoxSoTheFrontSwellIsNeverCut() {
        XCTAssertEqual(DayRingLayout.designHeight, 274)
        for w in [230.0, 360, 760] {
            let l = DayRingLayout(boxWidth: w)
            let W = HorizonPerspectiveWater.self
            let deepest = W.y(s: 1, layout: l) + W.waveOffsetAmplitude(s: 1, layout: l) + W.lineWidth(s: 1, layout: l, increasedContrast: true)
            XCTAssertGreaterThan(deepest, l.boxSize.height, "\(w): the swell's crest is below the ring box")
            XCTAssertGreaterThanOrEqual(W.canvasHeight(l), deepest, "\(w): and inside the water's canvas")
            XCTAssertLessThanOrEqual(W.canvasHeight(l), l.boxSize.height + 20 * l.u, "\(w): only a little past it")
        }
    }

    /// The water goes behind the ring and the sun, moon and rim above it: each layer draws only its own part.
    func testTheWaterAndTheCelestialsDrawAsTwoLayers() throws {
        let l = DayRingLayout(boxWidth: 360), u = l.u
        let sunX = l.point(.degrees(DayRingGeometry.startDegrees), radius: l.radius).x
        let water = try render(palette: .day, night: false, layer: .water)
        let sky = try render(palette: .day, night: false, layer: .celestials)
        let both = try render(palette: .day, night: false)
        let ray = CGRect(x: sunX - 1, y: l.horizonY + 1 * u - 19 * u, width: 2, height: 6 * u)
        XCTAssertEqual(maxAlpha(water, in: ray, scale: 1), 0, "no rays in the water layer")
        XCTAssertGreaterThan(maxAlpha(sky, in: ray, scale: 1), 40, "the rays are celestial")
        XCTAssertGreaterThan(maxAlpha(both, in: ray, scale: 1), 40)
        // the shimmer and the near crests are water; nothing celestial below the rim
        let under = CGRect(x: sunX - 16, y: l.horizonY + 1.5, width: 32, height: 4)
        XCTAssertGreaterThan(maxAlpha(water, in: under, scale: 1), 0, "the reflection is on the water")
        XCTAssertEqual(maxAlpha(sky, in: CGRect(x: 0, y: l.horizonY + 2, width: 360, height: 274 - l.horizonY - 2), scale: 1), 0,
                       "the bodies are cut at the horizon")
        // the far crests recede behind the ring: drawn above the horizon line, mid-span
        XCTAssertGreaterThan(maxAlpha(water, in: CGRect(x: 170, y: l.horizonY - 11, width: 20, height: 10), scale: 1), 0, "a far crest above the horizon")
    }

    /// Regression: when the 6.5 s loop wraps, band i (at the front of its slot) hands over to band i + 1 at the same depth; the crest's shape
    /// and its light must be the same on both sides of the wrap, or every crest snaps once a loop.
    func testTheWaterLoopsWithoutASnap() {
        let l = DayRingLayout(boxWidth: 760)
        let W = HorizonPerspectiveWater.self
        for i in 0..<(W.bandCount - 1) {
            XCTAssertEqual(W.depth(band: i, progress: 1), W.depth(band: i + 1, progress: 0), accuracy: 1e-12)
            for f in stride(from: 0.0, through: 1.0, by: 0.125) {
                XCTAssertEqual(W.crestOffset(f: f, band: i, progress: 1, layout: l), W.crestOffset(f: f, band: i + 1, progress: 0, layout: l),
                               accuracy: 1e-6, "band \(i) at f \(f)")
            }
            XCTAssertEqual(W.shimmerSway(band: i, progress: 1, layout: l), W.shimmerSway(band: i + 1, progress: 0, layout: l), accuracy: 1e-6, "sway \(i)")
        }
    }

    // MARK: Endpoint dissolve

    func testTheNightSleepDissolvesBeforeTheMoonAndShowsMidArc() throws {
        let l = DayRingLayout(boxWidth: 360)
        let events = [sleep("ns1", t(19, 10), nil)]
        let h = HomeModel.make(events: events, plan: nightPlan(), now: t(26, 14), calendar: cal)
        let ring = DayRingModel.make(events: events, plan: nightPlan(), now: t(26, 14), calendar: cal, home: h, feedPaused: false, planIsStale: false)
        XCTAssertTrue(ring.isNight)
        XCTAssertEqual(ring.start, t(19, 10), "the sleep starts at the ring's start")
        let r = ImageRenderer(content: DayRing(model: ring, palette: .night, boxWidth: 360)); r.scale = 1
        let image = try XCTUnwrap(r.cgImage)
        let s = DayRingGeometry.startDegrees
        let atStart = l.point(.degrees(s + 2), radius: l.radius)
        XCTAssertEqual(maxAlpha(image, in: CGRect(x: atStart.x - 1, y: atStart.y - 1, width: 2, height: 2), scale: 1), 0, "clear of the moon")
        let mid = l.point(.degrees(ring.degrees(at: t(22))), radius: l.radius)
        XCTAssertGreaterThan(maxAlpha(image, in: CGRect(x: mid.x - 1, y: mid.y - 1, width: 2, height: 2), scale: 1), 0, "the sleep shows mid-arc")
        let fading = l.point(.degrees(s + 9), radius: l.radius)
        let a = maxAlpha(image, in: CGRect(x: fading.x - 1, y: fading.y - 1, width: 2, height: 2), scale: 1)
        let full = maxAlpha(image, in: CGRect(x: mid.x - 1, y: mid.y - 1, width: 2, height: 2), scale: 1)
        XCTAssertLessThan(a, full, "fading in toward the horizon")
    }

    func ghost(_ id: String, at: Date, due: Bool = false) -> FeedPrediction {
        FeedPrediction(id: id, method: .bottle, earliest: at.addingTimeInterval(-900), likely: at, latest: at.addingTimeInterval(900), isDueNow: due, at: at)
    }

    /// Regression (TF30): a predicted bottle at sunrise was drawn over the rising sun and under the water, into "~7:45 AM". Now every ghost and
    /// badge is clipped at the horizon and dissolves into the endpoint glow like the arc.
    func testGhostsAndBadgesNearAnEndStayAboveTheWaterAndDissolveIntoTheGlow() throws {
        let l = DayRingLayout(boxWidth: 360)
        let events = [sleep("ns1", t(19, 10), t(26, 0))]
        let h = HomeModel.make(events: events, plan: nightPlan(), now: t(27), calendar: cal)
        var ring = DayRingModel.make(events: events, plan: nightPlan(), now: t(27), calendar: cal, home: h, feedPaused: false, planIsStale: false)
        XCTAssertTrue(ring.isNight)
        func image(_ feeds: [FeedPrediction]) throws -> CGImage {
            ring.predictedFeeds = feeds
            let r = ImageRenderer(content: DayRing(model: ring, palette: .night, boxWidth: 360)); r.scale = 1
            return try XCTUnwrap(r.cgImage)
        }
        let endX = l.point(.degrees(DayRingGeometry.startDegrees + DayRingGeometry.sweep), radius: l.radius).x
        let nearSunrise = try image([ghost("sunrise", at: ring.end)])
        // under the waterline, above the endpoint time: nothing of the ghost
        let underWater = CGRect(x: endX - 20, y: l.horizonY + 0.5, width: 40, height: l.timestampY - l.horizonY - 1)
        XCTAssertEqual(maxAlpha(nearSunrise, in: underWater, scale: 1), 0, "no ghost under the water at the rising sun")
        // a due ghost there too
        ring.now = ring.end.addingTimeInterval(-300)
        let due = try image([ghost("due", at: ring.now, due: true)])
        XCTAssertEqual(maxAlpha(due, in: underWater, scale: 1), 0, "nor a due one")
        ring.now = t(27)
        // the ghost's horizon-facing edge feathers into the glow: much fainter than the same edge of a ghost mid-arc
        let hi = DayRingGeometry.startDegrees + DayRingGeometry.sweep - l.badgeEndClearance
        let midD = DayRingGeometry.startDegrees + DayRingGeometry.sweep / 2
        func edge(_ d: Double) -> CGRect {
            // the ghost's rim toward the ring's end, along the track
            let c = l.point(.degrees(d + Double((l.badgeRadius - 1.5) / l.radius) * 180 / .pi), radius: l.radius)
            return CGRect(x: c.x - 1, y: c.y - 1, width: 2, height: 2)
        }
        let midTime = ring.start.addingTimeInterval(ring.end.timeIntervalSince(ring.start) / 2)
        let mid = try image([ghost("mid", at: midTime)])
        let midAlpha = maxAlpha(mid, in: edge(midD), scale: 1), endAlpha = maxAlpha(nearSunrise, in: edge(hi), scale: 1)
        XCTAssertGreaterThan(midAlpha, 60, "a ghost mid-arc is solid")
        XCTAssertLessThan(Double(endAlpha), 0.5 * Double(midAlpha), "the one at the end dissolves into the glow")
    }
}
