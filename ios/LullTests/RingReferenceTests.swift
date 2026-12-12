import XCTest
import SwiftUI
@testable import Lull

/// Renders the ring for the Home v2 mock's sample day, in each of its states, at iPhone 17 Pro width (402 x 382 pt, 3x), to compare with the
/// mock's reference images by eye. The PNGs go to the test's temporary directory under `ringref/`.
@MainActor final class RingReferenceTests: XCTestCase {
    var cal: Calendar = { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }()
    func t(_ h: Int, _ m: Int = 0) -> Date { cal.date(from: DateComponents(year: 2026, month: 12, day: 11, hour: h, minute: m))! }
    override func setUp() { Fmt.use24hOverride = false }
    override func tearDown() { Fmt.use24hOverride = nil }

    func sleep(_ id: String, _ s: Date, _ e: Date?) -> EventDTO { EventDTO(id: id, type: EventKind.sleep, start: s, end: e, updatedAt: s) }
    func bottle(_ id: String, _ at: Date) -> EventDTO { EventDTO(id: id, type: EventKind.bottle, start: at, end: at, updatedAt: at) }

    func day(_ rows: [PlanRow]) -> PlanDTO { PlanDTO(rows: rows, dayStart: t(7, 5), createdAt: t(7)) }
    func nap1() -> PlanRow {
        PlanRow(id: "n1", kind: PlanKind.nap, earliest: t(11), likely: t(11, 4), latest: t(11, 30),
                gradient: Lull.Gradient(cueFrom: t(10, 40), idealDown: t(11, 0), mustDownBy: t(11, 30), canWakeFrom: t(12, 5), shouldWakeBy: t(12, 35), mustWakeBy: t(13, 10)), sleepEventId: "s2")
    }
    func nap2(sleep: String? = nil, wake: Lull.Gradient? = nil) -> PlanRow {
        PlanRow(id: "n2", kind: PlanKind.nap, earliest: t(14, 55), likely: t(14, 55), latest: t(15, 10),
                gradient: wake ?? Lull.Gradient(cueFrom: t(14, 35), idealDown: t(14, 55), mustDownBy: t(15, 10), canWakeFrom: t(15, 40), shouldWakeBy: t(15, 45)), sleepEventId: sleep)
    }
    func bed() -> PlanRow { PlanRow(id: "bed", kind: PlanKind.bedtime, earliest: t(19), likely: t(19), latest: t(19, 20)) }

    struct Scene { var name: String; var now: Date; var events: [EventDTO]; var plan: PlanDTO; var stale = false; var paused = false; var planningProgress: Double? }

    func scenes() -> [Scene] {
        let s1 = sleep("s1", t(8, 56), t(9, 50)), s2done = sleep("s2", t(11, 4), t(12, 38)), s2open = sleep("s2", t(11, 4), nil)
        let f1 = bottle("f1", t(7, 40)), f2 = bottle("f2", t(10, 20)), f3 = bottle("f3", t(12, 55)), f3far = bottle("f3", t(12, 50))
        let plan = day([nap1(), nap2(), bed()])
        var out: [Scene] = []
        out.append(Scene(name: "awake-far", now: t(13, 20), events: [s1, s2done, f1, f2, f3far], plan: plan))
        out.append(Scene(name: "awake-window", now: t(14, 50), events: [s1, s2done, f1, f2, f3], plan: plan))
        out.append(Scene(name: "asleep", now: t(11, 50), events: [s1, s2open, f1, f2], plan: plan))
        let stirPlan = day([PlanRow(id: "n1", kind: PlanKind.nap, earliest: t(11), likely: t(11, 4), latest: t(11, 30), sleepEventId: "s2"),
                            nap2(sleep: "s3", wake: Gradient(cueFrom: t(14, 35), idealDown: t(14, 55), mustDownBy: t(15, 10), canWakeFrom: t(15, 25), shouldWakeBy: t(15, 45), mustWakeBy: t(16, 0))), bed()])
        let stir = EventDTO(id: "st", type: EventKind.stir, start: t(15, 38), end: nil, updatedAt: t(15, 38))
        out.append(Scene(name: "stirring", now: t(15, 38), events: [s1, s2done, sleep("s3", t(14, 56), nil), stir, f1, f2, f3], plan: stirPlan))
        out.append(Scene(name: "stale", now: t(11, 50), events: [s1, s2open, f1, f2], plan: plan, stale: true))
        let run = EventDTO(id: "run", type: EventKind.breast, start: t(14, 38), end: nil, updatedAt: t(14, 38))
        out.append(Scene(name: "feed-running", now: t(14, 50), events: [s1, s2done, f1, f2, f3, run], plan: plan))
        out.append(Scene(name: "feed-paused", now: t(14, 50), events: [s1, s2done, f1, f2, f3, run], plan: plan, paused: true))
        out.append(Scene(name: "planning", now: t(13, 20), events: [s1, s2done, f1, f2, f3far], plan: plan, planningProgress: 0.866))
        // night: 7:10 PM to 7:00 AM; asleep 7:10 to 11:40 PM, a feed at 11:52, asleep again since 12:05 AM, now 2:14 AM
        let nightBed = PlanRow(id: "nb", kind: PlanKind.bedtime, earliest: t(19, 10), likely: t(19, 10), latest: t(19, 30),
                               gradient: Lull.Gradient(canWakeFrom: t(30, 30), shouldWakeBy: t(30, 50), mustWakeBy: t(31, 0)), sleepEventId: "ns1")
        let np = PlanDTO(rows: [nightBed], dayStart: t(7, 5), createdAt: t(19, 0))
        out.append(Scene(name: "night", now: t(26, 14), events: [sleep("ns1", t(19, 10), t(23, 40)), sleep("ns2", t(24, 5), nil), bottle("nf", t(23, 52))], plan: np))
        // two night cases the mock does not have: asleep from 7:05 PM with the ring starting at 7:00 PM, and awake at 3:00 AM
        let early = PlanDTO(rows: [PlanRow(id: "nb2", kind: PlanKind.bedtime, earliest: t(19, 0), likely: t(19, 0), latest: t(19, 20),
                                           gradient: Lull.Gradient(canWakeFrom: t(30, 30), shouldWakeBy: t(30, 50), mustWakeBy: t(31, 0)), sleepEventId: "es1")],
                            dayStart: t(7, 5), createdAt: t(19, 0))
        let lateBed = PlanRow(id: "bl", kind: PlanKind.bedtime, earliest: t(19, 0), likely: t(19, 0), latest: t(19, 20),
                              gradient: Lull.Gradient(canWakeFrom: t(31, 15), shouldWakeBy: t(31, 30), mustWakeBy: t(31, 45)), sleepEventId: "ls1")
        out.append(Scene(name: "night-late-morning", now: t(23, 0), events: [sleep("ls1", t(19, 10), nil)],
                         plan: PlanDTO(rows: [lateBed], dayStart: t(7, 5), createdAt: t(19, 0))))
        out.append(Scene(name: "night-start", now: t(21, 0), events: [sleep("es1", t(19, 5), nil)], plan: early))
        out.append(Scene(name: "night-awake", now: t(27, 0), events: [sleep("ns1", t(19, 10), t(26, 0)), bottle("nf", t(23, 52))], plan: np))
        // feeds: three within 20 minutes merge into one "…" marker (one on the nap), a lone one is a dot, and two bottles logged in chat
        // (no end, as the server stores them) are dots, not a running feed
        let chatBottle = { (id: String, at: Date) in EventDTO(id: id, type: EventKind.bottle, start: at, end: nil, payload: ["takenMl": 90], updatedAt: at) }
        out.append(Scene(name: "feeds-cluster", now: t(14, 50), events: [s1, s2done, f1, bottle("c1", t(11, 50)), bottle("c2", t(12, 0)), bottle("c3", t(12, 8)),
                                                                          chatBottle("cb1", t(13, 30)), chatBottle("cb2", t(14, 10))], plan: plan))
        return out
    }

    func testRenderTheReferenceStates() throws {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("ringref")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for sc in scenes() {
            let h = HomeModel.make(events: sc.events, plan: sc.plan, now: sc.now, calendar: cal)
            let ring = DayRingModel.make(events: sc.events, plan: sc.plan, now: sc.now, calendar: cal, home: h, feedPaused: sc.paused, planIsStale: sc.stale)
            let palette: RingPalette = h.isNight ? .night : .day
            let metrics = RingMetrics(width: 402)
            let backdrop = h.isNight ? Color(red: 7 / 255, green: 8 / 255, blue: 18 / 255) : Color(red: 0x14 / 255, green: 0x14 / 255, blue: 0x3C / 255)
            let view = ZStack(alignment: .topLeading) {
                backdrop
                ZStack {
                    DayRing(model: ring, palette: palette, boxWidth: CGFloat(metrics.side))
                    if let p = sc.planningProgress { PlanningLightView(boxWidth: CGFloat(metrics.side), mode: .shimmer, palette: palette, fixedProgress: p) }
                    DayRingCenter(home: h, ring: ring, palette: palette, now: sc.now, stale: sc.stale, metrics: metrics, calendar: cal)
                        .position(x: metrics.layout.center.x, y: metrics.layout.center.y)
                }
                .frame(width: metrics.layout.boxSize.width, height: metrics.layout.boxSize.height)
                .offset(x: 20, y: 20)
            }
            .frame(width: 402, height: 382)
            let r = ImageRenderer(content: view)
            r.scale = 3
            let image = try XCTUnwrap(r.uiImage, sc.name)
            let data = try XCTUnwrap(image.pngData())
            try data.write(to: dir.appendingPathComponent(sc.name + ".png"))
            XCTAssertEqual(image.size.width * image.scale, 1206, accuracy: 1, sc.name)
            XCTAssertEqual(image.size.height * image.scale, 1146, accuracy: 1, sc.name)
        }
    }
}
