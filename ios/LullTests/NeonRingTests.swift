import XCTest
@testable import Lull

/// The neon ring: the elapsed part of the track shaded up to now (no now knob), neon arcs, the planned-label rule and VoiceOver's summary.
@MainActor final class NeonRingTests: XCTestCase {
    var cal: Calendar = { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }()
    func t(_ h: Int, _ m: Int = 0) -> Date { cal.date(from: DateComponents(year: 2026, month: 12, day: 11, hour: h, minute: m))! }
    override func setUp() { Fmt.use24hOverride = false }
    override func tearDown() { Fmt.use24hOverride = nil }
    let l = DayRingLayout(boxWidth: 360)

    func sleep(_ id: String, _ s: Date, _ e: Date?) -> EventDTO { EventDTO(id: id, type: EventKind.sleep, start: s, end: e, updatedAt: s) }
    func bottle(_ id: String, _ at: Date) -> EventDTO { EventDTO(id: id, type: EventKind.bottle, start: at, end: at, payload: ["takenMl": 120], updatedAt: at) }
    func plan(_ rows: [PlanRow] = []) -> PlanDTO {
        let bed = PlanRow(id: "bed", kind: PlanKind.bedtime, earliest: t(18, 45), likely: t(19), latest: t(19, 20),
                          gradient: Lull.Gradient(cueFrom: t(18, 40), idealDown: t(19), mustDownBy: t(19, 20), canWakeFrom: t(30, 30), shouldWakeBy: t(30, 50), mustWakeBy: t(31)))
        return PlanDTO(rows: rows + [bed], dayStart: t(7, 5), createdAt: t(7))
    }
    func ring(_ ev: [EventDTO], now: Date, plan p: PlanDTO? = nil) -> DayRingModel {
        let p = p ?? plan()
        let h = HomeModel.make(events: ev, plan: p, now: now, calendar: cal)
        return DayRingModel.make(events: ev, plan: p, now: now, calendar: cal, home: h, feedPaused: false, planIsStale: false)
    }

    // MARK: The shading's end

    func testByDayTheShadingRunsFromTheRingsStartToNow() throws {
        let m = ring([sleep("s1", t(8, 56), t(9, 50))], now: t(14, 40))
        let s = try XCTUnwrap(m.shading)
        XCTAssertEqual(s.lowerBound, DayRingGeometry.startDegrees, accuracy: 1e-9)
        XCTAssertEqual(s.upperBound, m.degrees(at: t(14, 40)), accuracy: 1e-9)
        let share = (s.upperBound - s.lowerBound) / DayRingGeometry.sweep
        XCTAssertEqual(share, t(14, 40).timeIntervalSince(m.start) / m.end.timeIntervalSince(m.start), accuracy: 1e-9, "the share of the day gone")
    }

    func testBeforeTheDayStartsNothingIsShadedAndAfterItEndsAllOfIt() throws {
        let m = ring([], now: t(14, 40))
        var before = m; before.now = m.start.addingTimeInterval(-600)
        XCTAssertNil(before.shading)
        var after = m; after.now = m.end.addingTimeInterval(600)
        XCTAssertEqual(try XCTUnwrap(after.shading).upperBound, DayRingGeometry.startDegrees + DayRingGeometry.sweep, accuracy: 1e-9)
    }

    func testByNightTheShadingRunsAcrossMidnight() throws {
        let p = PlanDTO(rows: [plan().rows[0]], dayStart: t(7, 5), createdAt: t(19))
        let m = ring([sleep("n1", t(19, 10), t(23, 40)), sleep("n2", t(24, 5), nil)], now: t(25, 30), plan: p)   // 1:30 AM
        XCTAssertTrue(m.isNight)
        let s = try XCTUnwrap(m.shading)
        XCTAssertEqual(s.upperBound, m.degrees(at: t(25, 30)), accuracy: 1e-9)
        let share = (s.upperBound - DayRingGeometry.startDegrees) / DayRingGeometry.sweep
        XCTAssertEqual(share, t(25, 30).timeIntervalSince(m.start) / m.end.timeIntervalSince(m.start), accuracy: 1e-9)
        XCTAssertGreaterThan(share, 0); XCTAssertLessThan(share, 1)
    }

    // MARK: What is drawn

    func testNoNowKnobAndIncreaseContrastAddsATickAndDropsTheGlow() {
        let day = ring([], now: t(14, 40))
        let parts = DayRing.Style(model: day, increasedContrast: false)
        XCTAssertFalse(parts.drawsKnob, "the shading's edge is now")
        XCTAssertFalse(parts.drawsTick)
        XCTAssertEqual(parts.shadingOpacity, 0.6); XCTAssertEqual(parts.glow, 1)
        let contrast = DayRing.Style(model: day, increasedContrast: true)
        XCTAssertTrue(contrast.drawsTick); XCTAssertEqual(contrast.shadingOpacity, 0.7); XCTAssertEqual(contrast.glow, 0)
        var night = day; night.isNight = true
        let n = DayRing.Style(model: night, increasedContrast: false)
        XCTAssertEqual(n.shadingOpacity, 0.5); XCTAssertEqual(n.glow, 0.5, "halved at night")
    }

    // MARK: Planned labels near a badge

    func testAPlannedLabelNearABadgeMovesAsideOrIsHidden() throws {
        let w = l.badgeWidthDegrees
        XCTAssertEqual(DayRingLayout.plannedLabelDegrees(100, badges: [], width: w), 100, "nothing near: where it was")
        XCTAssertEqual(DayRingLayout.plannedLabelDegrees(100, badges: [100 + 2 * w], width: w), 100, "a badge further than one width: stays")
        let nudged = try XCTUnwrap(DayRingLayout.plannedLabelDegrees(100, badges: [100 - w / 2], width: w))
        XCTAssertEqual(nudged, 100 - w / 2 + w, accuracy: 1e-9, "away from the badge, one width from it")
        XCTAssertNil(DayRingLayout.plannedLabelDegrees(100, badges: [100 - w / 2, 100 + w * 0.9], width: w), "no room either side: hidden")
    }

    func testThePlannedNapsLabelClearsAPredictedBottleOnTheRing() throws {
        let nap = PlanRow(id: "n3", kind: PlanKind.nap, earliest: t(14, 40), likely: t(14, 55), latest: t(15, 10),
                          gradient: Lull.Gradient(cueFrom: t(14, 35), idealDown: t(14, 55), mustDownBy: t(15, 10), shouldWakeBy: t(15, 45)))
        var feed = PlanRow(id: "feed-1", kind: PlanKind.feed, earliest: t(14, 30), likely: t(14, 45), latest: t(15))
        feed.method = "bottle"
        let m = ring([sleep("s1", t(8, 56), t(9, 50)), sleep("s2", t(11, 4), t(12, 38))], now: t(14, 20), plan: plan([nap, feed]))
        let placed = m.placedLabels(layout: l)
        let ghost = m.degrees(at: t(14, 45))
        for p in placed where p.label.style == .planned {
            XCTAssertGreaterThanOrEqual(abs(p.degrees - ghost), l.badgeWidthDegrees - 1e-9, "the ~2:55 label is not on the bottle")
        }
    }

    // MARK: VoiceOver

    func testTheRingsSummaryLeadsWithTheTime() {
        let ev = [sleep("s1", t(8, 56), t(9, 50)), sleep("s2", t(11, 4), t(12, 38))]
        let nap = PlanRow(id: "n3", kind: PlanKind.nap, earliest: t(14, 40), likely: t(14, 55), latest: t(15, 10),
                          gradient: Lull.Gradient(cueFrom: t(14, 35), idealDown: t(14, 55), mustDownBy: t(15, 10), shouldWakeBy: t(15, 45)))
        let p = plan([nap])
        let h = HomeModel.make(events: ev, plan: p, now: t(14, 40), calendar: cal)
        let c = RingCentre(home: h, plan: p, now: t(14, 40), calendar: cal)
        XCTAssertEqual(DayRingCenter.summary(centre: c, home: h, now: t(14, 40), calendar: cal),
                       "2:40 PM. Awake for 2 hours 2 minutes. Nap in 15 minutes, ideal time 2:55, down by 3:10")
        let far = RingCentre(home: h, plan: p, now: t(13, 0), calendar: cal)
        XCTAssertEqual(DayRingCenter.summary(centre: far, home: h, now: t(13, 0), calendar: cal), "1:00 PM. Awake for 22 minutes")
    }
}
