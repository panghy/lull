import XCTest
import SwiftUI
@testable import Lull

/// LUL-103: a logged late-afternoon nap (5:09 to 5:33 PM, 23 minutes) had its "5:09" label on the Home ring but no arc. The day ring runs
/// 6:57 AM to 7:00 PM (723 minutes over 230 degrees), so 23 minutes is 7.3 degrees; a sleep pill's two round caps (10 u each at radius
/// 146 u) take 7.85 degrees. `cappedAngles` turns a span shorter than its caps into a zero-length "dot" (start == end), and a zero-length
/// arc strokes to an empty path: nothing is drawn. Any sleep under about 24.7 minutes on a 12-hour ring vanished the same way.
/// Replays the reported day: now 6:54 PM, the centre says "Bedtime in 6 min", a bottle at 3:08 and 6:27 PM.
@MainActor final class Lul103ShortNapArcTests: XCTestCase {
    var cal: Calendar = { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }()
    func t(_ h: Int, _ m: Int = 0) -> Date { cal.date(from: DateComponents(year: 2026, month: 12, day: 20, hour: h, minute: m))! }
    override func setUp() { Fmt.use24hOverride = false }
    override func tearDown() { Fmt.use24hOverride = nil }

    func sleep(_ id: String, _ s: Date, _ e: Date?) -> EventDTO { EventDTO(id: id, type: EventKind.sleep, start: s, end: e, updatedAt: e ?? s) }
    func bottle(_ id: String, _ at: Date) -> EventDTO { EventDTO(id: id, type: EventKind.bottle, start: at, end: at, payload: ["takenMl": 120], updatedAt: at) }

    var plan: PlanDTO {
        let bed = PlanRow(id: "bed", kind: PlanKind.bedtime, earliest: t(18, 45), likely: t(19), latest: t(19, 20),
                          gradient: Lull.Gradient(cueFrom: t(18, 40), idealDown: t(19), mustDownBy: t(19, 20), canWakeFrom: t(30, 30), shouldWakeBy: t(30, 50), mustWakeBy: t(31)))
        return PlanDTO(rows: [bed], dayStart: t(6, 57), createdAt: t(17, 34))
    }
    /// The reported day, with `lateNap` minutes of sleep from 5:09 PM (23 in the report).
    func events(lateNap: Int = 23) -> [EventDTO] {
        [sleep("s0855", t(8, 55), t(9, 40)), sleep("s1050", t(10, 30), t(11, 2)), sleep("s1110", t(11, 10), t(11, 48)),
         sleep("s1316", t(13, 16), t(15, 23)), sleep("s1709", t(17, 9), t(17, 9).addingTimeInterval(Double(lateNap) * 60)),
         bottle("b0700", t(7, 5)), bottle("b1035", t(12, 5)), bottle("b1508", t(15, 8)), bottle("b1827", t(18, 27))]
    }
    var now: Date { t(18, 54) }
    func ring(_ ev: [EventDTO]) -> DayRingModel {
        let h = HomeModel.make(events: ev, plan: plan, now: now, calendar: cal)
        return DayRingModel.make(events: ev, plan: plan, now: now, calendar: cal, home: h, feedPaused: false, planIsStale: false)
    }

    // MARK: The model: the sleep is on the ring, with a real span

    func testTheReportedDayIsADayRingFrom657To700WithEveryLoggedSleep() throws {
        let m = ring(events())
        XCTAssertFalse(m.isNight, "still the day at 6:54 PM: the centre says Bedtime in 6 min")
        XCTAssertEqual(m.start, t(6, 57)); XCTAssertEqual(m.end, t(19))
        XCTAssertGreaterThanOrEqual(m.end, now, "the ring has not ended before now")
        XCTAssertGreaterThanOrEqual(m.end, t(18, 27), "nor before the last logged event")
        XCTAssertEqual(m.sleeps.map(\.id), ["s0855", "s1050", "s1110", "s1316", "s1709"], "every logged sleep, the most recent too")
        for s in m.sleeps {
            let end = try XCTUnwrap(s.end)
            XCTAssertGreaterThan(m.degrees(at: end) - m.degrees(at: s.start), 0, "\(s.id) has a span on the ring")
        }
        let late = try XCTUnwrap(m.sleeps.first { $0.id == "s1709" })
        XCTAssertEqual(m.degrees(at: try XCTUnwrap(late.end)) - m.degrees(at: late.start), 230.0 * 23 / 723, accuracy: 0.01,
                       "23 min of a 723 min ring: 7.3 degrees, under the 7.85 of a pill's two caps")
    }

    // MARK: The drawing: every sleep's tube is a non-empty shape

    /// The exact call the Canvas makes for a finished sleep: a capped arc, stroked at the pill's width. A zero-length arc strokes to nothing.
    func testEveryLoggedSleepsTubeHasAnOutline() throws {
        for minutes in [23, 10, 5, 1] {
            let m = ring(events(lateNap: minutes))
            for w in [335.0, 362.0, 760.0] {
                let l = DayRingLayout(boxWidth: CGFloat(w))
                for tube in DayRing.sleepTubes(model: m, layout: l) {
                    let b = tube.path.boundingRect
                    XCTAssertFalse(b.isEmpty || b.isNull, "\(tube.id) (late nap \(minutes) min) draws on a \(w) pt ring: \(b)")
                    XCTAssertGreaterThanOrEqual(min(b.width, b.height), l.pillWidth * 0.95, "\(tube.id): at least a dot as wide as the pill")
                }
            }
        }
    }

    // MARK: Rendered: pixels on the nap

    /// The ring's pixel at `p`, rendered at 1x (FeedBandTests' reader).
    func pixel(_ image: CGImage, _ p: CGPoint) -> [UInt8] {
        var px = [UInt8](repeating: 0, count: 4)
        let ctx = CGContext(data: &px, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.draw(image, in: CGRect(x: -p.x, y: p.y - CGFloat(image.height) + 1, width: CGFloat(image.width), height: CGFloat(image.height)))
        return px
    }

    /// The late nap's middle is drawn in the nap's colour, not left as the elapsed track (sampled at 4:20 PM, clear of every badge), on the
    /// SE's ring (335 pt), the 17 Pro's (362), the smallest shrunk ring (230) and the iPad's largest (760), for a 23, 10 and 5 minute nap.
    func testTheLateNapDrawsPixelsOnEveryRingSize() throws {
        for minutes in [23, 10, 5] {
            let m = ring(events(lateNap: minutes))
            let mid = t(17, 9).addingTimeInterval(Double(minutes) * 30)
            for w in [230.0, 335.0, 362.0, 760.0] {
                let l = DayRingLayout(boxWidth: CGFloat(w))
                let r = ImageRenderer(content: DayRing(model: m, palette: .day, boxWidth: CGFloat(w))); r.scale = 1
                let image = try XCTUnwrap(r.cgImage)
                let onNap = pixel(image, l.point(.degrees(m.degrees(at: mid)), radius: l.radius))
                let track = pixel(image, l.point(.degrees(m.degrees(at: t(16, 20))), radius: l.radius))
                let onLongNap = pixel(image, l.point(.degrees(m.degrees(at: t(14, 20))), radius: l.radius))
                XCTAssertGreaterThan(track[3], 0, "the track is drawn (\(w) pt)")
                XCTAssertNotEqual(onLongNap, track, "the 1:16 nap draws (\(w) pt): the check works")
                XCTAssertNotEqual(onNap, track, "the \(minutes) min nap at 5:09 draws on the \(w) pt ring, not bare track: \(onNap) vs \(track)")
            }
        }
    }

    // MARK: P&D's rule: a minimum visible pill, centred; close short naps touch

    func span(_ m: DayRingModel, _ l: DayRingLayout, _ id: String) throws -> DayRingLayout.TubeSpan {
        try XCTUnwrap(DayRing.sleepTubes(model: m, layout: l).first { $0.id == id }).span
    }

    func testAShortNapIsDrawnAtTheMinimumLengthCentredOnItsMiddle() throws {
        let l = DayRingLayout(boxWidth: 362)
        XCTAssertEqual(l.minSleepTubeLength, 1.5 * l.pillWidth)
        for minutes in [23, 10, 5] {
            let m = ring(events(lateNap: minutes))
            let s = try span(m, l, "s1709")
            let mid = m.degrees(at: t(17, 9).addingTimeInterval(Double(minutes) * 30))
            XCTAssertEqual(s.to - s.from, l.minSleepTubeDegrees, accuracy: 1e-9, "\(minutes) min: the minimum length")
            XCTAssertEqual((s.from + s.to) / 2, mid, accuracy: 1e-9, "\(minutes) min: centred on the nap")
            XCTAssertEqual(s.width, l.pillWidth, "the normal pill")
            XCTAssertLessThanOrEqual(s.from, m.degrees(at: t(17, 9))); XCTAssertGreaterThanOrEqual(s.to, m.degrees(at: t(17, 9).addingTimeInterval(Double(minutes) * 60)))
        }
        // a nap longer than the minimum keeps its own ends
        let m = ring(events())
        let long = try span(m, l, "s1316")
        XCTAssertEqual(long.from, m.degrees(at: t(13, 16)), accuracy: 1e-9); XCTAssertEqual(long.to, m.degrees(at: t(15, 23)), accuracy: 1e-9)
    }

    /// Two 5 minute naps 5 minutes apart (4:00 to 4:05, 4:10 to 4:15) would overlap at the minimum: they touch at 4:07:30 instead, each
    /// still covering its own times, and each is drawn.
    func testTwoCloseShortNapsTouchRatherThanMerge() throws {
        let ev = events() + [sleep("a", t(16), t(16, 5)), sleep("b", t(16, 10), t(16, 15))]
        let m = ring(ev)
        for w in [230.0, 335.0, 362.0, 760.0] {
            let l = DayRingLayout(boxWidth: CGFloat(w))
            let a = try span(m, l, "a"), b = try span(m, l, "b")
            let cut = m.degrees(at: t(16, 7).addingTimeInterval(30))
            XCTAssertEqual(a.to, cut, accuracy: 1e-9, "they meet in the middle of the gap"); XCTAssertEqual(b.from, cut, accuracy: 1e-9)
            XCTAssertLessThanOrEqual(a.from, m.degrees(at: t(16))); XCTAssertGreaterThanOrEqual(b.to, m.degrees(at: t(16, 15)))
            XCTAssertEqual(a.to - a.from, b.to - b.from, accuracy: 1e-9, "symmetrical")
            for s in [a, b] { XCTAssertLessThanOrEqual(s.width, CGFloat((s.to - s.from) * .pi / 180) * l.radius + 1e-6, "no cap pokes past the cut") }
            let tubes = DayRing.sleepTubes(model: m, layout: l).filter { ["a", "b"].contains($0.id) }
            let pa = tubes[0].path, pb = tubes[1].path
            XCTAssertFalse(pa.boundingRect.isEmpty); XCTAssertFalse(pb.boundingRect.isEmpty)
            let probeA = l.point(.degrees(cut - 0.3), radius: l.radius), probeB = l.point(.degrees(cut + 0.3), radius: l.radius)
            XCTAssertTrue(pa.contains(probeA) && !pa.contains(probeB), "a stops at the cut (\(w) pt)")
            XCTAssertTrue(pb.contains(probeB) && !pb.contains(probeA), "b starts at the cut (\(w) pt)")
            // rendered: both naps draw
            let r = ImageRenderer(content: DayRing(model: m, palette: .day, boxWidth: CGFloat(w))); r.scale = 1
            let image = try XCTUnwrap(r.cgImage)
            let track = pixel(image, l.point(.degrees(m.degrees(at: t(16, 50))), radius: l.radius))
            for at in [t(16, 2).addingTimeInterval(30), t(16, 12).addingTimeInterval(30)] {
                XCTAssertNotEqual(pixel(image, l.point(.degrees(m.degrees(at: at)), radius: l.radius)), track, "\(at) draws on the \(w) pt ring")
            }
        }
    }

    /// A short nap next to a long one grows only into the gap's half on that side.
    func testAShortNapNextToALongOneStopsAtTheGapsMiddle() throws {
        let l = DayRingLayout(boxWidth: 362)
        let m = ring(events() + [sleep("c", t(15, 27), t(15, 33))])   // 4 minutes after the 1:16 to 3:23 nap
        let long = try span(m, l, "s1316"), c = try span(m, l, "c")
        let cut = m.degrees(at: t(15, 25))
        XCTAssertEqual(long.to, m.degrees(at: t(15, 23)), accuracy: 1e-9, "the long nap keeps its end")
        XCTAssertEqual(c.from, cut, accuracy: 1e-9, "the short one stops at the gap's middle"); XCTAssertGreaterThan(c.from, long.to)
    }

    /// An open sleep that has just begun is a pill-wide dot whose tip is now (the shading's edge), never nothing.
    func testAJustStartedSleepIsADotEndingAtNow() throws {
        let l = DayRingLayout(boxWidth: 362)
        let m = ring(events() + [sleep("open", t(18, 53), nil)])
        let tube = try XCTUnwrap(DayRing.sleepTubes(model: m, layout: l).first { $0.id == "open" })
        XCTAssertTrue(tube.isOpen)
        XCTAssertEqual(tube.span.to, m.degrees(at: now), accuracy: 1e-9, "its tip is now")
        XCTAssertEqual(tube.span.to - tube.span.from, 2 * l.capDegrees(l.pillWidth), accuracy: 1e-9, "a dot as wide as the pill")
        XCTAssertFalse(tube.path.boundingRect.isEmpty)
    }

    // MARK: Review round 1

    /// The running feed never draws into the future: a feed younger than its two round caps (about 12 minutes on a 12 hour ring) is a
    /// feed-wide dot whose tip is now, not a dot centred between its start and now (whose tip went about 2 degrees past now).
    func testAJustStartedFeedEndsAtNow() throws {
        for w in [230.0, 335.0, 362.0, 760.0] {
            let l = DayRingLayout(boxWidth: CGFloat(w))
            for minutes in [1, 5, 30] {
                var m = ring(events())
                m.runningFeed = DayRingModel.RunningFeed(start: now.addingTimeInterval(-Double(minutes) * 60), isPaused: false)
                let path = try XCTUnwrap(DayRing.runningFeedPath(model: m, layout: l))
                let nowD = m.degrees(at: now)
                XCTAssertFalse(path.boundingRect.isEmpty, "\(minutes) min feed is drawn (\(w) pt)")
                XCTAssertTrue(path.contains(l.point(.degrees(nowD - 0.3), radius: l.radius)), "\(minutes) min feed reaches now (\(w) pt)")
                XCTAssertFalse(path.contains(l.point(.degrees(nowD + 0.3), radius: l.radius)), "\(minutes) min feed stops at now (\(w) pt)")
            }
        }
    }

    /// Three short naps in a row (4:00 to 4:03, 4:06 to 4:09, 4:12 to 4:15; the middle one is cut on both sides): every tube covers its
    /// real span, none enters a neighbour's, and none is wider than it is long.
    func testThreeShortNapsInARowEachCoverOnlyTheirOwnTimes() throws {
        let naps = [("a", t(16), t(16, 3)), ("b", t(16, 6), t(16, 9)), ("c", t(16, 12), t(16, 15))]
        let m = ring(events() + naps.map { sleep($0.0, $0.1, $0.2) })
        for w in [230.0, 335.0, 362.0, 760.0] {
            let l = DayRingLayout(boxWidth: CGFloat(w))
            let spans = try naps.map { try span(m, l, $0.0) }
            for (i, (id, s, e)) in naps.enumerated() {
                let tube = spans[i]
                XCTAssertLessThanOrEqual(tube.from, m.degrees(at: s) + 1e-9, "\(id) covers its start (\(w) pt)")
                XCTAssertGreaterThanOrEqual(tube.to, m.degrees(at: e) - 1e-9, "\(id) covers its end (\(w) pt)")
                if i > 0 { XCTAssertGreaterThanOrEqual(tube.from, m.degrees(at: naps[i - 1].2) - 1e-9, "\(id) stays out of the nap before (\(w) pt)") }
                if i < naps.count - 1 { XCTAssertLessThanOrEqual(tube.to, m.degrees(at: naps[i + 1].1) + 1e-9, "\(id) stays out of the nap after (\(w) pt)") }
                XCTAssertLessThanOrEqual(tube.width, CGFloat((tube.to - tube.from) * .pi / 180) * l.radius + 1e-6, "\(id): width <= length (\(w) pt)")
                XCTAssertFalse(l.tubePath(tube).boundingRect.isEmpty)
            }
            let cutAB = m.degrees(at: t(16, 4).addingTimeInterval(30)), cutBC = m.degrees(at: t(16, 10).addingTimeInterval(30))
            XCTAssertEqual(spans[1].from, cutAB, accuracy: 1e-9, "the middle nap is cut at 4:04:30"); XCTAssertEqual(spans[1].to, cutBC, accuracy: 1e-9, "and at 4:10:30")
        }
    }

    /// A short nap right before an open sleep (nap 6:40 to 6:45, asleep again from 6:47, now 6:54): the open sleep's dot is cut at the
    /// gap's middle (6:46) and its tip stays at now.
    func testAShortNapRightBeforeAnOpenSleep() throws {
        let m = ring(events() + [sleep("nap", t(18, 40), t(18, 45)), sleep("open", t(18, 47), nil)])
        XCTAssertEqual(m.sleeps.last?.id, "open")
        for w in [230.0, 335.0, 362.0, 760.0] {
            let l = DayRingLayout(boxWidth: CGFloat(w))
            let nap = try span(m, l, "nap"), open = try span(m, l, "open")
            let cut = m.degrees(at: t(18, 46))
            XCTAssertEqual(open.from, cut, accuracy: 1e-9, "the open dot is cut at the gap's middle (\(w) pt)")
            XCTAssertEqual(nap.to, cut, accuracy: 1e-9, "the nap stops there too (\(w) pt)")
            XCTAssertEqual(open.to, m.degrees(at: now), accuracy: 1e-9, "its tip is now (\(w) pt)")
            XCTAssertLessThanOrEqual(open.width, CGFloat((open.to - open.from) * .pi / 180) * l.radius + 1e-6)
            let path = l.tubePath(open), nowD = m.degrees(at: now)
            XCTAssertFalse(path.contains(l.point(.degrees(nowD + 0.3), radius: l.radius)), "never past now (\(w) pt)")
            XCTAssertFalse(path.contains(l.point(.degrees(cut - 0.3), radius: l.radius)), "never before the cut (\(w) pt)")
        }
    }
}
