import XCTest
import SwiftUI
@testable import Lull

/// Option B: the 210° sky-dome arc over a calm horizon wave, its dawn and moon endpoints, the Day ↔ Night transition and the horizon quotes.
@MainActor final class HorizonArcTests: XCTestCase {
    var cal: Calendar = { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }()
    func t(_ h: Int, _ m: Int = 0, day: Int = 11) -> Date { cal.date(from: DateComponents(year: 2026, month: 12, day: day, hour: h, minute: m))! }
    override func setUp() { Fmt.use24hOverride = false }
    override func tearDown() { Fmt.use24hOverride = nil }

    // MARK: Sky-dome geometry

    func testTheSkyDomeBoxIs360By246AndTheHorizonPassesThroughBothEnds() {
        let l = DayRingLayout(boxWidth: 360)
        XCTAssertEqual(DayRingLayout.designWidth, 360); XCTAssertEqual(DayRingLayout.designHeight, 246)
        XCTAssertEqual(DayRingLayout.aspectRatio, 360.0 / 246.0, accuracy: 1e-9)
        XCTAssertEqual(l.boxSize.width, 360, accuracy: 1e-9); XCTAssertEqual(l.boxSize.height, 246, accuracy: 1e-9)
        let start = l.point(.degrees(DayRingGeometry.startDegrees), radius: l.radius)
        let end = l.point(.degrees(DayRingGeometry.startDegrees + DayRingGeometry.sweep), radius: l.radius)
        XCTAssertEqual(l.horizonY, start.y, accuracy: 1e-9); XCTAssertEqual(l.horizonY, end.y, accuracy: 1e-9)
        XCTAssertEqual(l.horizonY, 180 + 146 * sin(15 * .pi / 180), accuracy: 1e-6)
        XCTAssertEqual(start.x, 38.97, accuracy: 0.01); XCTAssertEqual(end.x, 321.03, accuracy: 0.01)
        XCTAssertEqual(l.horizonLeftX, 10); XCTAssertEqual(l.horizonRightX, 350)
        XCTAssertEqual(l.quoteMaxWidth, 196)
        XCTAssertEqual(l.timestampY, l.horizonY + 8, accuracy: 1e-9); XCTAssertEqual(l.quoteY, l.horizonY + 8.5, accuracy: 1e-9)
    }

    func testTheCentreBlockSitsMidwayBetweenTheTopWindowArcAndTheHorizon() {
        for w in [243.0, 300, 362, 380, 620] {
            let l = DayRingLayout(boxWidth: w)
            let top = l.center.y - l.windowRadius
            XCTAssertEqual(l.centerBlockPosition.x, l.center.x, accuracy: 1e-9)
            XCTAssertEqual(l.centerBlockPosition.y - top, l.horizonY - l.centerBlockPosition.y, accuracy: 1e-9, "\(w)")
            XCTAssertGreaterThan(l.centerBlockPosition.y, top); XCTAssertLessThan(l.centerBlockPosition.y, l.horizonY)
        }
        XCTAssertEqual(DayRingLayout(boxWidth: 360).centerBlockPosition.y, 135.9, accuracy: 0.05)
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
        XCTAssertEqual(RingMetrics(side: 362).boxHeight, 362 * 246 / 360, accuracy: 1e-9)
        XCTAssertEqual(RingMetrics(side: 300).boxHeight, 205, accuracy: 0.5, "the Chat glance")
        XCTAssertEqual(RingMetrics(side: 620).boxHeight, 424, accuracy: 0.5, "the 13 inch iPad")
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

    func testTheWaveRunsAt15FpsOr5InLowPowerOnA12SecondLoop() {
        XCTAssertEqual(HorizonWaveMotion.period, 12); XCTAssertEqual(HorizonWaveMotion.liveFps, 15); XCTAssertEqual(HorizonWaveMotion.lowPowerFps, 5)
        XCTAssertEqual(HorizonWaveMotion.minimumInterval(lowPower: false), 1.0 / 15, accuracy: 1e-12)
        XCTAssertEqual(HorizonWaveMotion.minimumInterval(lowPower: true), 1.0 / 5, accuracy: 1e-12)
        XCTAssertEqual(AmbientTiming.loop.truncatingRemainder(dividingBy: HorizonWaveMotion.period), 0, "the wave loop divides the sky's")
        let s = Date(timeIntervalSince1970: 1_000_000)
        XCTAssertEqual(HorizonWaveMotion.phase(at: s, since: s, still: false), 0, accuracy: 1e-9)
        XCTAssertEqual(HorizonWaveMotion.phase(at: s.addingTimeInterval(3), since: s, still: false), .pi / 2, accuracy: 1e-9)
        XCTAssertEqual(HorizonWaveMotion.phase(at: s.addingTimeInterval(12), since: s, still: false), 0, accuracy: 1e-9, "seamless wrap")
        XCTAssertEqual(HorizonWaveMotion.phase(at: s.addingTimeInterval(-3), since: s, still: false), 3 * .pi / 2, accuracy: 1e-9)
        XCTAssertEqual(HorizonWaveMotion.phase(at: s.addingTimeInterval(7), since: s, still: true), 0, "still: frame zero")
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
                    HorizonWaveView.draw(&ctx, layout: l, palette: palette, isNight: ring.isNight, phase: 0, transition: nil, increasedContrast: ic, reduceTransparency: rt)
                }
                .frame(width: l.boxSize.width, height: l.boxSize.height)
                let r = ImageRenderer(content: view); r.scale = 1
                let image = try XCTUnwrap(r.cgImage, name)
                XCTAssertEqual(image.height, 246, name)
                let label = "\(name) ic:\(ic) rt:\(rt)"
                XCTAssertGreaterThan(maxAlpha(image, in: CGRect(x: 120, y: l.horizonY - 3, width: 120, height: 6), scale: 1), 0, "\(label): the wave")
                for x in [38.97, 321.03] {
                    XCTAssertGreaterThan(maxAlpha(image, in: CGRect(x: x - 6, y: l.horizonY - 12, width: 12, height: 10), scale: 1), 20, "\(label): the crest at \(x)")
                    XCTAssertGreaterThan(maxAlpha(image, in: CGRect(x: x - 16, y: l.horizonY + 1.5, width: 32, height: 4), scale: 1), 0, "\(label): its reflection at \(x)")
                }
            }
            // the full static ring renders too, at the new box
            let full = DayRing(model: ring, palette: palette, boxWidth: 360)
            let fr = ImageRenderer(content: full); fr.scale = 1
            XCTAssertEqual(try XCTUnwrap(fr.cgImage, name).height, 246)
        }
    }

    func testMidTransitionBothSetsOfBodiesAreDrawnAndTheSunkOneIsGone() throws {
        let l = DayRingLayout(boxWidth: 360)
        let s = Date(timeIntervalSinceReferenceDate: 0)
        let tr = HorizonTransition(fromNight: false, toNight: true, since: s)
        let sunk = tr.phase(at: s.addingTimeInterval(0.52 * 1.2), reduceMotion: false)   // outgoing gone, incoming still low
        let view = Canvas { ctx, _ in
            HorizonWaveView.draw(&ctx, layout: l, palette: .night, isNight: true, phase: 0, transition: (tr, sunk), increasedContrast: false, reduceTransparency: false)
        }.frame(width: l.boxSize.width, height: l.boxSize.height)
        let r = ImageRenderer(content: view); r.scale = 1
        let image = try XCTUnwrap(r.cgImage)
        XCTAssertLessThan(maxAlpha(image, in: CGRect(x: 33, y: l.horizonY - 16, width: 12, height: 10), scale: 1), 30, "nothing above the water")
    }
}
