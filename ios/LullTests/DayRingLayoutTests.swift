import XCTest
import SwiftUI
@testable import Lull

/// The custom day ring: pure geometry first (the mock's numbers), then what is on the ring for the mock's sample day.
@MainActor final class DayRingLayoutTests: XCTestCase {
    var cal: Calendar = { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }()
    func t(_ h: Int, _ m: Int = 0) -> Date { cal.date(from: DateComponents(year: 2026, month: 12, day: 11, hour: h, minute: m))! }
    func deg(_ a: Angle) -> Double { var d = a.degrees.truncatingRemainder(dividingBy: 360); if d < 0 { d += 360 }; return d }

    // MARK: Units and frame

    func testTheBoxAndTheTracksUnits() {
        let l = DayRingLayout(boxWidth: 360)
        XCTAssertEqual(l.u, 1, accuracy: 1e-9)
        XCTAssertEqual(l.boxSize.width, 360, accuracy: 0.001); XCTAssertEqual(l.boxSize.height, 274, accuracy: 0.001)
        XCTAssertEqual(l.center.x, 180, accuracy: 0.001); XCTAssertEqual(l.center.y, 180, accuracy: 0.001, "the arc centre: 180 from the top")
        XCTAssertEqual(l.radius, 146); XCTAssertEqual(l.trackWidth, 28); XCTAssertEqual(l.pillWidth, 20)
        XCTAssertEqual(l.windowRadius, 126); XCTAssertEqual(l.labelRadius, 171)
        XCTAssertEqual(l.anchorRadius, 15); XCTAssertEqual(l.badgeRadius, 13)
        let wide = DayRingLayout(boxWidth: 362)   // iPhone 17 Pro: 402 less 40
        XCTAssertEqual(wide.u, 362.0 / 360.0, accuracy: 1e-9)
        XCTAssertEqual(wide.radius, 146 * 362.0 / 360.0, accuracy: 1e-9)
        XCTAssertEqual(wide.boxSize.height, 274 * 362.0 / 360.0, accuracy: 1e-9)
    }

    func testTheClearCircleInsideTheTrackIsWiderThanTheCentreBlock() {
        for w in [320.0, 335, 350, 362, 380] {
            let l = DayRingLayout(boxWidth: w)
            let clear = 2 * (l.radius - l.trackWidth / 2)   // 264 u
            XCTAssertEqual(clear, 264 * l.u, accuracy: 1e-6)
            XCTAssertLessThan(l.centerBlockWidth, clear, "the centre text block (62% of the box) fits inside the track")
            XCTAssertEqual(l.centerBlockWidth, 0.62 * w, accuracy: 1e-6)
        }
    }

    // MARK: Angles

    func testTheSweepIs230DegreesFrom155() {
        XCTAssertEqual(DayRingGeometry.startDegrees, 155); XCTAssertEqual(DayRingGeometry.sweep, 230)
        let g = DayRingGeometry(start: t(7, 5), end: t(19))
        XCTAssertEqual(g.degrees(at: t(7, 5)), 155, accuracy: 0.001, "left horizon")
        XCTAssertEqual(g.degrees(at: t(19)), 385, accuracy: 0.001, "right horizon: the gap is 130 degrees")
        XCTAssertEqual(g.degrees(at: t(11, 4)), 231.88, accuracy: 0.05, "321.9 in the mock convention (0 at 12 o'clock)")
        XCTAssertEqual(g.degrees(at: t(3)), 155); XCTAssertEqual(g.degrees(at: t(23)), 385)
    }

    func testPointsFollowTheScreenConvention() {
        let l = DayRingLayout(boxWidth: 360)
        let right = l.point(.degrees(0), radius: 100); XCTAssertEqual(right.x, 280, accuracy: 0.001); XCTAssertEqual(right.y, 180, accuracy: 0.001)
        let bottom = l.point(.degrees(90), radius: 100); XCTAssertEqual(bottom.y, 280, accuracy: 0.001)
        let start = l.point(.degrees(155), radius: l.radius)
        XCTAssertLessThan(start.x, l.center.x); XCTAssertGreaterThan(start.y, l.center.y, "the ring starts at the bottom left")
        let end = l.point(.degrees(385), radius: l.radius)
        XCTAssertGreaterThan(end.x, l.center.x); XCTAssertEqual(end.y, start.y, accuracy: 0.001, "and ends at the bottom right, level with it")
    }

    // MARK: Pills and arcs

    func testACappedArcEndsExactlyOnItsTimes() {
        let l = DayRingLayout(boxWidth: 360)
        let (a, b) = l.cappedAngles(from: .degrees(200), to: .degrees(230), width: 20)
        XCTAssertEqual(a.degrees, 200 + 3.92, accuracy: 0.01, "10 u of cap at radius 146 is 3.92 degrees")
        XCTAssertEqual(b.degrees, 230 - 3.92, accuracy: 0.01)
        // 8:56 to 9:50 on the sample day: 54 minutes, 21.9 degrees: shortened at both ends
        let g = DayRingGeometry(start: t(7, 5), end: t(19))
        let (s, e) = l.cappedAngles(from: .degrees(g.degrees(at: t(8, 56))), to: .degrees(g.degrees(at: t(9, 50))), width: 20)
        XCTAssertEqual(g.degrees(at: t(9, 50)) - g.degrees(at: t(8, 56)) - (e.degrees - s.degrees), 7.84, accuracy: 0.02)
        // a sleep shorter than its caps still gets a dot, not a negative arc
        let (c, d) = l.cappedAngles(from: .degrees(200), to: .degrees(203), width: 20)
        XCTAssertEqual(c.degrees, d.degrees, accuracy: 1e-9)
        XCTAssertEqual(c.degrees, 201.5, accuracy: 1e-9, "centred between the times")
    }

    func testAPillIs20UnitsWideAroundTheTrackRadius() {
        let l = DayRingLayout(boxWidth: 360)
        let p = l.pill(from: .degrees(200), to: .degrees(250))
        let mid = Angle.degrees(225)
        XCTAssertTrue(p.contains(l.point(mid, radius: l.radius)))
        XCTAssertTrue(p.contains(l.point(mid, radius: l.radius + 9)), "inside the 10 u half width")
        XCTAssertTrue(p.contains(l.point(mid, radius: l.radius - 9)))
        XCTAssertFalse(p.contains(l.point(mid, radius: l.radius + 11)), "the track shows 4 u on each side")
        XCTAssertFalse(p.contains(l.point(mid, radius: l.radius - 11)))
        XCTAssertFalse(p.contains(l.point(.degrees(260), radius: l.radius)), "past the end")
        XCTAssertTrue(p.contains(l.point(.degrees(201), radius: l.radius)), "the cap ends inside the time")
    }

    // MARK: Labels

    func testLabelsFollowTheRingAndTheLowerHalfIsFlipped() {
        let l = DayRingLayout(boxWidth: 360)
        // 11:04 on the sample day: swift angle 231.88, mock angle 321.88, upper half: not flipped
        let up = l.labelPlacement(at: .degrees(231.88))
        XCTAssertEqual(deg(up.rotation), 321.88, accuracy: 0.01)
        XCTAssertEqual(hypot(up.point.x - l.center.x, up.point.y - l.center.y), 171, accuracy: 0.001)
        // at the bottom (mock 180): flipped a further 180, so upright
        let bottom = l.labelPlacement(at: .degrees(90))
        XCTAssertEqual(deg(bottom.rotation), 0, accuracy: 0.01)
        // the flip applies for mock angles 100 to 260 (swift angles 10 to 170)
        XCTAssertEqual(deg(l.labelPlacement(at: .degrees(12)).rotation), 282, accuracy: 0.01, "mock 102: flipped")
        XCTAssertEqual(deg(l.labelPlacement(at: .degrees(-12)).rotation), 78, accuracy: 0.01, "mock 78: not flipped")
        XCTAssertEqual(deg(l.labelPlacement(at: .degrees(170)).rotation), 80, accuracy: 0.01, "mock 260: flipped")
        XCTAssertEqual(deg(l.labelPlacement(at: .degrees(172)).rotation), 262, accuracy: 0.01, "mock 262: not flipped")
    }

    func testLabelsSitJustAfterTheirTime() {
        XCTAssertEqual(DayRingLayout.labelOffset(.past), 5); XCTAssertEqual(DayRingLayout.labelOffset(.open), 5); XCTAssertEqual(DayRingLayout.labelOffset(.planned), 6)
        XCTAssertTrue(DayRingLayout.omitsPastLabel(atDegrees: 155 + 13), "within 14 degrees of the start: it would run into the anchor")
        XCTAssertFalse(DayRingLayout.omitsPastLabel(atDegrees: 155 + 15))
    }

    // MARK: The planning light

    func testThePlanningLightIs32DegreesLongAndFadesAtTheEnds() {
        XCTAssertEqual(PlanningLight.lengthDegrees, 32)
        XCTAssertEqual(PlanningLight.opacity(at: 0), 0, accuracy: 1e-9); XCTAssertEqual(PlanningLight.opacity(at: 1), 0, accuracy: 1e-9)
        XCTAssertEqual(PlanningLight.opacity(at: 0.5), 0.30, accuracy: 1e-9)
        XCTAssertGreaterThan(PlanningLight.opacity(at: 0.25), 0); XCTAssertLessThan(PlanningLight.opacity(at: 0.25), 0.30)
        // one trip from the start to the end: the light's head runs from 155 to 385 (its tail 32 degrees behind, held at the start)
        let a = PlanningLight.span(progress: 0), b = PlanningLight.span(progress: 1)
        XCTAssertEqual(a.upperBound, 155, accuracy: 0.01); XCTAssertEqual(b.upperBound, 385, accuracy: 0.01)
        XCTAssertGreaterThanOrEqual(PlanningLight.span(progress: 0.5).lowerBound, 155)
        XCTAssertLessThanOrEqual(PlanningLight.span(progress: 0.5).upperBound, 385)
    }

    func testByNightAnOpenSleepLabelIsMovedOffTheAnchorNotDropped() {
        let st = DayRingGeometry.startDegrees
        // 7:30 with the ring from 7:00 is 10 degrees on: shown, pushed clear of the anchor
        XCTAssertEqual(DayRingLayout.openLabelDegrees(timeAtDegrees: st + 10, night: true), st + 14 + DayRingLayout.labelOffset(.open), accuracy: 0.001)
        // far enough on: where it belongs
        XCTAssertEqual(DayRingLayout.openLabelDegrees(timeAtDegrees: st + 40, night: true), st + 40 + DayRingLayout.labelOffset(.open), accuracy: 0.001)
        // by day nothing moves
        XCTAssertEqual(DayRingLayout.openLabelDegrees(timeAtDegrees: st + 2, night: false), st + 2 + DayRingLayout.labelOffset(.open), accuracy: 0.001)
    }

    func testByNightAnOpenSleepLabelIsDroppedOnlyWithinTenMinutesOfTheStart() {
        XCTAssertTrue(DayRingLayout.dropsOpenLabel(minutesAfterStart: 0, night: true), "the anchor already says that time")
        XCTAssertTrue(DayRingLayout.dropsOpenLabel(minutesAfterStart: 9, night: true))
        XCTAssertFalse(DayRingLayout.dropsOpenLabel(minutesAfterStart: 11, night: true))
        XCTAssertFalse(DayRingLayout.dropsOpenLabel(minutesAfterStart: 2, night: false), "by day the anchor is the wake-up, not the sleep")
    }

    func testThePlanningLightIsOnlyDrawnWhereItsRingIsShown() {
        XCTAssertEqual(PlanningIndicator.mode(planning: true, reduceMotion: false, visible: true), .shimmer)
        XCTAssertEqual(PlanningIndicator.mode(planning: true, reduceMotion: true, visible: true), .label)
        XCTAssertEqual(PlanningIndicator.mode(planning: true, reduceMotion: false, visible: false), .none, "another tab is showing: nothing drawn")
        XCTAssertEqual(PlanningIndicator.mode(planning: true, reduceMotion: true, visible: false), .none)
        XCTAssertEqual(PlanningIndicator.mode(planning: false, reduceMotion: false, visible: true), .none)
        XCTAssertTrue(PlanningIndicator.isVisible(tabActive: true, scene: .active))
        XCTAssertFalse(PlanningIndicator.isVisible(tabActive: false, scene: .active), "Home kept alive behind another tab")
        XCTAssertFalse(PlanningIndicator.isVisible(tabActive: true, scene: .background), "the app is not on screen")
        XCTAssertTrue(PlanningIndicator.isVisible(tabActive: true, scene: .inactive), "still on screen (Control Centre over it)")
    }

    // MARK: The ghost's tint

    func ghost(likely: Date, latest: Date, due: Bool, now: Date) -> FeedPrediction {
        FeedPrediction(id: "f", method: .bottle, earliest: likely.addingTimeInterval(-900), likely: likely, latest: latest, isDueNow: due,
                       at: due ? now : likely, isOverdue: due && now >= likely.addingTimeInterval(LiveActivityProjection.overdueAfter))
    }

    func testTheGhostIsMintSandOrOverdueAmber() {
        let mint = GhostStyle(ghost(likely: t(14, 40), latest: t(14, 55), due: false, now: t(14)), now: t(14))
        XCTAssertEqual(mint.tint, .mint); XCTAssertFalse(mint.prominent); XCTAssertFalse(mint.halo)
        let sand = GhostStyle(ghost(likely: t(14, 40), latest: t(14, 55), due: true, now: t(14, 45)), now: t(14, 45))
        XCTAssertEqual(sand.tint, .sand); XCTAssertTrue(sand.prominent); XCTAssertFalse(sand.halo)
        let over = GhostStyle(ghost(likely: t(14, 40), latest: t(14, 55), due: true, now: t(14, 55)), now: t(14, 55))
        XCTAssertEqual(over.tint, .overdue); XCTAssertTrue(over.prominent); XCTAssertTrue(over.halo)
        XCTAssertEqual(over.color(in: .night), RingPalette.night.overdue)
        XCTAssertEqual(over.color(in: .day), RingPalette.day.overdue)
        XCTAssertEqual(sand.color(in: .day), RingPalette.day.sand)
        XCTAssertEqual(mint.color(in: .light), RingPalette.light.mint)
    }

    // MARK: The overdue accent: a calm warm amber-orange, apart from the destructive coral and the golden sand

    func testTheOverdueAccentIsAWarmAmberDistinctFromCoralAndSand() {
        func hex(_ v: UInt32) -> Color { Color(.sRGB, red: Double((v >> 16) & 0xFF) / 255, green: Double((v >> 8) & 0xFF) / 255, blue: Double(v & 0xFF) / 255, opacity: 1) }
        XCTAssertEqual(RingPalette.day.overdue, hex(0xF59342))
        XCTAssertEqual(RingPalette.night.overdue, hex(0xCC7D3B))
        XCTAssertEqual(RingPalette.light.overdue, hex(0xAD520E))
        for p in [RingPalette.day, .night, .light] {
            XCTAssertNotEqual(p.overdue, p.coral); XCTAssertNotEqual(p.overdue, p.sand)
        }
        XCTAssertNotEqual(RingPalette.night.overdue, RingPalette.day.overdue, "muted by night")
        XCTAssertEqual(Theme.overdue, Color(red: 0.961, green: 0.576, blue: 0.259))
        XCTAssertEqual(Theme.coral, Color(red: 1.0, green: 0.42, blue: 0.40), "coral (#FF6B66) stays for destructive actions and errors")
        XCTAssertNotEqual(Theme.overdue, Theme.coral)
    }
}
