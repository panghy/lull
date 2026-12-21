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
        for minutes in [23, 10, 1] {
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
    /// SE's ring (335 pt), the 17 Pro's (362), the smallest shrunk ring (230) and the iPad's largest (760), for a 23 and a 10 minute nap.
    func testTheLateNapDrawsPixelsOnEveryRingSize() throws {
        for minutes in [23, 10] {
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
}
