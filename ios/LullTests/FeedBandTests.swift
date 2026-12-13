import XCTest
import SwiftUI
@testable import Lull

/// A predicted feed is drawn as its ghost badge only: no mint band across the track for its window (the approved mock).
@MainActor final class FeedBandTests: XCTestCase {
    var cal: Calendar = { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }()
    func t(_ h: Int, _ m: Int = 0) -> Date { cal.date(from: DateComponents(year: 2026, month: 12, day: 11, hour: h, minute: m))! }

    /// The ring's pixel at a time on the middle of the track, rendered at 1x.
    func pixel(_ image: CGImage, _ p: CGPoint) -> [UInt8] {
        var px = [UInt8](repeating: 0, count: 4)
        let ctx = CGContext(data: &px, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.draw(image, in: CGRect(x: -p.x, y: p.y - CGFloat(image.height) + 1, width: CGFloat(image.width), height: CGFloat(image.height)))
        return px
    }

    func testAPredictedFeedDrawsNoWindowBandOnlyItsGhost() throws {
        var feed = PlanRow(id: "feed-1", kind: PlanKind.feed, earliest: t(15), likely: t(15, 30), latest: t(16))
        feed.method = "bottle"; feed.volumeMl = VolumeRange(min: 110, max: 130)
        let bed = PlanRow(id: "bed", kind: PlanKind.bedtime, earliest: t(18, 45), likely: t(19), latest: t(19, 20),
                          gradient: Lull.Gradient(cueFrom: t(18, 40), idealDown: t(19), mustDownBy: t(19, 20)))
        let plan = PlanDTO(rows: [feed, bed], dayStart: t(7, 5), createdAt: t(7))
        let ev = [EventDTO(id: "s1", type: EventKind.sleep, start: t(9), end: t(10), updatedAt: t(10))]
        let h = HomeModel.make(events: ev, plan: plan, now: t(14, 20), calendar: cal)
        let m = DayRingModel.make(events: ev, plan: plan, now: t(14, 20), calendar: cal, home: h, feedPaused: false, planIsStale: false)
        XCTAssertEqual(m.predictedFeeds.map(\.id), ["feed-1"], "the ghost is there")
        let l = DayRingLayout(boxWidth: 360)
        let r = ImageRenderer(content: DayRing(model: m, palette: .day, boxWidth: 360)); r.scale = 1
        let image = try XCTUnwrap(r.cgImage)
        // inside the window (3:05, clear of the ghost at 3:30) and on plain track (5:00, no window): the same colour
        let inWindow = pixel(image, l.point(.degrees(m.degrees(at: t(15, 5))), radius: l.radius))
        let plain = pixel(image, l.point(.degrees(m.degrees(at: t(17))), radius: l.radius))
        XCTAssertGreaterThan(plain[3], 0, "the track is drawn there")
        XCTAssertEqual(inWindow, plain, "no band across the track for the feed's window")
    }
}
