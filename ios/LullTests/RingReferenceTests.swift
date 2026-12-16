import XCTest
import SwiftUI
@testable import Lull

/// Renders the ring for the Home v2 mock's sample day, in each of its states, at iPhone 17 Pro width (402 x 350 pt, 3x), to compare with the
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
        // overdue (coral), as the Live Activity: a nap past its down-by, a feed due (sand) and 25 minutes late (coral), a nap past must-wake,
        // and by night a dream feed and the morning wake past their time
        out.append(Scene(name: "overdue-nap", now: t(15, 32), events: [s1, s2done, f1, f2, f3], plan: plan))
        var feed = PlanRow(id: "pf", kind: PlanKind.feed, earliest: t(13, 45), likely: t(14, 0), latest: t(14, 15)); feed.method = "bottle"
        feed.volumeMl = VolumeRange(min: 110, max: 130)
        let feedPlan = day([nap1(), nap2(), bed(), feed])
        out.append(Scene(name: "due-feed", now: t(14, 8), events: [s1, s2done, f1, f2], plan: feedPlan))
        out.append(Scene(name: "overdue-feed", now: t(14, 25), events: [s1, s2done, f1, f2], plan: feedPlan))
        out.append(Scene(name: "overdue-wake", now: t(16, 22), events: [s1, s2done, sleep("s3", t(14, 56), nil), f1, f2, f3], plan: stirPlan))
        var dream = PlanRow(id: "df", kind: PlanKind.dreamFeed, earliest: t(22), likely: t(22, 30), latest: t(23)); dream.method = "bottle"
        dream.volumeMl = VolumeRange(min: 110, max: 130)
        out.append(Scene(name: "night-overdue-dream-feed", now: t(23, 0), events: [sleep("ns1", t(19, 10), nil)],
                         plan: PlanDTO(rows: [nightBed, dream], dayStart: t(7, 5), createdAt: t(19, 0))))
        out.append(Scene(name: "night-overdue-wake", now: t(31, 15), events: [sleep("ns1", t(19, 10), t(23, 40)), sleep("ns2", t(24, 5), nil), bottle("nf", t(23, 52))], plan: np))
        return out
    }

    func testRenderTheReferenceStates() throws {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("ringref")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var overdue: [UIImage] = []
        for sc in scenes() {
            let h = HomeModel.make(events: sc.events, plan: sc.plan, now: sc.now, calendar: cal)
            let ring = DayRingModel.make(events: sc.events, plan: sc.plan, now: sc.now, calendar: cal, home: h, feedPaused: sc.paused, planIsStale: sc.stale)
            let palette: RingPalette = h.isNight ? .night : .day
            let metrics = RingMetrics(width: 402)
            let backdrop = h.isNight ? Color(red: 7 / 255, green: 8 / 255, blue: 18 / 255) : Color(red: 0x14 / 255, green: 0x14 / 255, blue: 0x3C / 255)
            let view = ZStack(alignment: .topLeading) {
                backdrop
                VStack(spacing: 8) {
                ZStack {
                    DayRing(model: ring, palette: palette, boxWidth: CGFloat(metrics.side))
                    HorizonWaveView(model: ring, palette: palette, boxWidth: CGFloat(metrics.side), fixedPhase: HorizonWaveMotion.stillPhase)
                    HorizonQuoteView(boxWidth: CGFloat(metrics.side), isNight: ring.isNight, now: sc.now, palette: palette, calendar: cal)
                    if let p = sc.planningProgress { PlanningLightView(boxWidth: CGFloat(metrics.side), mode: .shimmer, palette: palette, fixedProgress: p) }
                    DayRingCenter(home: h, ring: ring, palette: palette, now: sc.now, stale: sc.stale, metrics: metrics, calendar: cal, plan: sc.plan)
                        .position(metrics.layout.centerBlockPosition)
                }
                .frame(width: metrics.layout.boxSize.width, height: metrics.layout.boxSize.height)
                DayRingChip(home: h, ring: ring, palette: palette, now: sc.now, stale: sc.stale, metrics: metrics, calendar: cal, plan: sc.plan)
                }
                .offset(x: 20, y: 20)
            }
            .frame(width: 402, height: 350)
            let r = ImageRenderer(content: view)
            r.scale = 3
            let image = try XCTUnwrap(r.uiImage, sc.name)
            let data = try XCTUnwrap(image.pngData())
            try data.write(to: dir.appendingPathComponent(sc.name + ".png"))
            XCTAssertEqual(image.size.width * image.scale, 1206, accuracy: 1, sc.name)
            XCTAssertEqual(image.size.height * image.scale, 1050, accuracy: 1, sc.name)
            if sc.name.contains("due-") { overdue.append(image) }
        }
        // the due and overdue states side by side, three to a row
        let cell = CGSize(width: 402, height: 350), cols = 3, rows = (overdue.count + cols - 1) / cols
        let format = UIGraphicsImageRendererFormat(); format.scale = 2
        let sheet = UIGraphicsImageRenderer(size: CGSize(width: cell.width * CGFloat(cols), height: cell.height * CGFloat(rows)), format: format).image { _ in
            for (i, im) in overdue.enumerated() { im.draw(in: CGRect(origin: CGPoint(x: CGFloat(i % cols) * cell.width, y: CGFloat(i / cols) * cell.height), size: cell)) }
        }
        try XCTUnwrap(sheet.pngData()).write(to: dir.appendingPathComponent("overdue-sheet.png"))
    }

    // MARK: Feed and diaper markers (revised Option A): the mock's four scenes and the three group kinds, dark and light

    func diaper(_ id: String, _ at: Date, _ kind: String) -> EventDTO { EventDTO(id: id, type: EventKind.diaper, start: at, end: at, payload: ["kind": .string(kind)], updatedAt: at) }
    func breast(_ id: String, _ s: Date, _ e: Date, side: String = "left") -> EventDTO { EventDTO(id: id, type: EventKind.breast, start: s, end: e, payload: ["sides": [.string(side)]], updatedAt: s) }
    func bottle(_ id: String, _ at: Date, ml: Double) -> EventDTO { EventDTO(id: id, type: EventKind.bottle, start: at, end: at, payload: ["takenMl": .number(ml), "milk": "formula"], updatedAt: at) }

    func markerScenes() -> [Scene] {
        let plan = day([nap1(), nap2(), bed()])
        let s1 = sleep("s1", t(8, 56), t(9, 50)), s2 = sleep("s2", t(11, 4), t(12, 30))
        let nightBed = PlanRow(id: "nb", kind: PlanKind.bedtime, earliest: t(19, 10), likely: t(19, 10), latest: t(19, 30),
                               gradient: Lull.Gradient(canWakeFrom: t(30, 30), shouldWakeBy: t(30, 50), mustWakeBy: t(31, 0)), sleepEventId: "ns1")
        let np = PlanDTO(rows: [nightBed], dayStart: t(7, 5), createdAt: t(19, 0))
        var out: [Scene] = []
        // busy afternoon: cluster feeding 12:40, 12:55, 1:10 (mint "…"), a wet diaper 1:40 alone, a bottle 2:12 and a diaper 2:16 (white "…");
        // a wet diaper 9:52 and a dirty one 10:00 (peach "…")
        out.append(Scene(name: "markers-busy-day", now: t(14, 50), events: [s1, s2, bottle("f0", t(7, 40), ml: 120), diaper("w1", t(9, 52), "wet"), diaper("w2", t(10, 0), "dirty"),
            bottle("c1", t(12, 40), ml: 60), breast("c2", t(12, 55), t(13, 5)), breast("c3", t(13, 10), t(13, 20), side: "right"), diaper("d1", t(13, 40), "wet"),
            bottle("f4", t(14, 12), ml: 60), diaper("d2", t(14, 16), "both")], plan: plan))
        // calm day: a bottle, a wet diaper, a breast feed, a bottle, a dirty diaper
        out.append(Scene(name: "markers-calm-day", now: t(16, 10), events: [s1, s2, bottle("a", t(7, 40), ml: 120), diaper("b", t(10, 30), "wet"),
            breast("c", t(12, 50), t(13, 5)), bottle("d", t(14, 20), ml: 150), diaper("e", t(15, 30), "dirty")], plan: plan))
        // busy night: a dream feed at 10:30 PM on the sleep and its 10:38 top-up (mint "…"), then a diaper, a breast feed and a top-up 11:42–11:58 (white "…")
        out.append(Scene(name: "markers-busy-night", now: t(26, 14), events: [sleep("ns1", t(19, 10), t(23, 40)), bottle("df", t(22, 30), ml: 90), bottle("tu", t(22, 38), ml: 30),
            diaper("nd", t(23, 42), "wet"), breast("nb", t(23, 48), t(23, 56)), bottle("nt", t(23, 58), ml: 30), sleep("ns2", t(24, 5), nil)], plan: np))
        // calm night: one breast feed
        out.append(Scene(name: "markers-calm-night", now: t(26, 30), events: [sleep("ns1", t(19, 10), t(25, 50)), breast("one", t(25, 55), t(26, 10)), sleep("ns2", t(26, 15), nil)], plan: np))
        // the three group kinds, one each on a calm day
        out.append(Scene(name: "markers-group-feeds", now: t(14, 0), events: [s1, s2, bottle("g1", t(12, 40), ml: 60), breast("g2", t(12, 55), t(13, 5))], plan: plan))
        out.append(Scene(name: "markers-group-diapers", now: t(14, 0), events: [s1, s2, diaper("g1", t(12, 40), "wet"), diaper("g2", t(12, 52), "dirty")], plan: plan))
        out.append(Scene(name: "markers-group-mixed", now: t(14, 0), events: [s1, s2, bottle("g1", t(12, 40), ml: 60), diaper("g2", t(12, 46), "both")], plan: plan))
        return out
    }

    func testRenderTheMarkerScenesDarkAndLight() throws {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("ringref")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for sc in markerScenes() {
            for light in [false, true] {
                let h = HomeModel.make(events: sc.events, plan: sc.plan, now: sc.now, calendar: cal)
                let ring = DayRingModel.make(events: sc.events, plan: sc.plan, now: sc.now, calendar: cal, home: h, feedPaused: false, planIsStale: false)
                XCTAssertFalse(ring.entries.isEmpty, sc.name)
                // night stays dim in either theme
                let palette: RingPalette = h.isNight ? .night : (light ? .light : .day)
                let backdrop = h.isNight ? Color(red: 7 / 255, green: 8 / 255, blue: 18 / 255)
                    : (light ? Color(red: 0xEF / 255, green: 0xEB / 255, blue: 0xFB / 255) : Color(red: 0x14 / 255, green: 0x14 / 255, blue: 0x3C / 255))
                let metrics = RingMetrics(width: 402)
                let view = ZStack(alignment: .topLeading) {
                    backdrop
                    VStack(spacing: 8) {
                    ZStack {
                        DayRing(model: ring, palette: palette, boxWidth: CGFloat(metrics.side))
                        HorizonWaveView(model: ring, palette: palette, boxWidth: CGFloat(metrics.side), fixedPhase: HorizonWaveMotion.stillPhase)
                        HorizonQuoteView(boxWidth: CGFloat(metrics.side), isNight: ring.isNight, now: sc.now, palette: palette, calendar: cal)
                        DayRingCenter(home: h, ring: ring, palette: palette, now: sc.now, stale: false, metrics: metrics, calendar: cal, plan: sc.plan)
                            .position(metrics.layout.centerBlockPosition)
                    }
                    .frame(width: metrics.layout.boxSize.width, height: metrics.layout.boxSize.height)
                    DayRingChip(home: h, ring: ring, palette: palette, now: sc.now, stale: false, metrics: metrics, calendar: cal, plan: sc.plan)
                    }
                    .offset(x: 20, y: 20)
                }
                .frame(width: 402, height: 350)
                let r = ImageRenderer(content: view)
                r.scale = 3
                let image = try XCTUnwrap(r.uiImage, sc.name)
                try XCTUnwrap(image.pngData()).write(to: dir.appendingPathComponent(sc.name + (light ? "-light" : "-dark") + ".png"))
            }
        }
    }

    // MARK: The centre: the countdown within the hour, the elapsed time otherwise (dark, day and night)

    func testRenderTheCentreStates() throws {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("ringref")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let plan = day([nap1(), nap2(), bed()])
        let s1 = sleep("s1", t(8, 56), t(9, 50)), s2 = sleep("s2", t(11, 4), t(12, 38))
        let nightBed = PlanRow(id: "nb", kind: PlanKind.bedtime, earliest: t(19, 10), likely: t(19, 10), latest: t(19, 30),
                               gradient: Lull.Gradient(canWakeFrom: t(30, 30), shouldWakeBy: t(30, 50), mustWakeBy: t(31, 0)), sleepEventId: "ns1")
        let np = PlanDTO(rows: [nightBed], dayStart: t(7, 5), createdAt: t(19, 0))
        let scenes: [Scene] = [
            Scene(name: "centre-nap-in", now: t(14, 37), events: [s1, s2], plan: plan),                       // Nap in 18 min
            Scene(name: "centre-awake-for", now: t(13, 20), events: [s1, s2], plan: plan),                    // Awake for 42 min
            Scene(name: "centre-wake-in", now: t(15, 20), events: [s1, s2, sleep("s3", t(14, 56), nil)], plan: plan),   // Wake in 25 min
            Scene(name: "centre-bedtime-in", now: t(18, 18), events: [s1, s2, sleep("s3", t(14, 56), t(15, 50))], plan: plan),
            Scene(name: "centre-night-asleep-for", now: t(26, 14), events: [sleep("ns1", t(19, 10), t(23, 40)), sleep("ns2", t(24, 5), nil)], plan: np),
            Scene(name: "centre-night-wake-in", now: t(30, 20), events: [sleep("ns1", t(19, 10), t(23, 40)), sleep("ns2", t(24, 5), nil)], plan: np),
        ]
        for sc in scenes {
            let h = HomeModel.make(events: sc.events, plan: sc.plan, now: sc.now, calendar: cal)
            let ring = DayRingModel.make(events: sc.events, plan: sc.plan, now: sc.now, calendar: cal, home: h, feedPaused: false, planIsStale: false)
            let palette: RingPalette = h.isNight ? .night : .day
            let backdrop = h.isNight ? Color(red: 7 / 255, green: 8 / 255, blue: 18 / 255) : Color(red: 0x14 / 255, green: 0x14 / 255, blue: 0x3C / 255)
            let metrics = RingMetrics(width: 402)
            let view = ZStack(alignment: .topLeading) {
                backdrop
                VStack(spacing: 8) {
                ZStack {
                    DayRing(model: ring, palette: palette, boxWidth: CGFloat(metrics.side))
                    HorizonWaveView(model: ring, palette: palette, boxWidth: CGFloat(metrics.side), fixedPhase: HorizonWaveMotion.stillPhase)
                    HorizonQuoteView(boxWidth: CGFloat(metrics.side), isNight: ring.isNight, now: sc.now, palette: palette, calendar: cal)
                    DayRingCenter(home: h, ring: ring, palette: palette, now: sc.now, stale: false, metrics: metrics, calendar: cal, plan: sc.plan)
                        .position(metrics.layout.centerBlockPosition)
                }
                .frame(width: metrics.layout.boxSize.width, height: metrics.layout.boxSize.height)
                DayRingChip(home: h, ring: ring, palette: palette, now: sc.now, stale: false, metrics: metrics, calendar: cal, plan: sc.plan)
                }
                .offset(x: 20, y: 20)
            }
            .frame(width: 402, height: 350)
            let r = ImageRenderer(content: view)
            r.scale = 3
            try XCTUnwrap(XCTUnwrap(r.uiImage, sc.name).pngData()).write(to: dir.appendingPathComponent(sc.name + ".png"))
        }
    }
}