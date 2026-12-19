import XCTest
import SwiftUI
@testable import Lull

/// LUL-45: the first-launch landing screen. The sky, the empty ring and the horizon quote follow the local clock (day 06:00–18:59, night
/// 19:00–05:59); the ring is sized from the window's width and height so the call to action always has room.
@MainActor final class SignInLandingTests: XCTestCase {
    var cal: Calendar = { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "America/Los_Angeles")!; return c }()
    func t(_ h: Int, _ m: Int) -> Date { cal.date(from: DateComponents(year: 2026, month: 12, day: 19, hour: h, minute: m))! }

    // MARK: 1. The time-of-day scene

    func testTheSceneTurnsAtSixInTheMorningAndSevenAtNight() {
        let s0559 = SignInScene.of(date: t(5, 59), calendar: cal)
        XCTAssertTrue(s0559.isNight)
        XCTAssertEqual(s0559.quote, "Morning always arrives.")
        XCTAssertEqual(s0559.ambientState, .nightAsleep)
        XCTAssertEqual(s0559.ringPalette, .night)

        let s0600 = SignInScene.of(date: t(6, 0), calendar: cal)
        XCTAssertFalse(s0600.isNight)
        XCTAssertEqual(s0600.quote, "Meet the day as it unfolds.")
        XCTAssertEqual(s0600.ambientState, .dayAwake)
        XCTAssertEqual(s0600.ringPalette, .day)

        let s1859 = SignInScene.of(date: t(18, 59), calendar: cal)
        XCTAssertFalse(s1859.isNight)
        XCTAssertEqual(s1859.quote, "Meet the day as it unfolds.")

        let s1900 = SignInScene.of(date: t(19, 0), calendar: cal)
        XCTAssertTrue(s1900.isNight)
        XCTAssertEqual(s1900.quote, "Morning always arrives.")
        XCTAssertEqual(s1900.ambientState, .nightAsleep)
    }

    func testTheSceneUsesTheCalendarsLocalHour() {
        // 14:00 UTC is 06:00 in Los Angeles (day) but 23:00 in Tokyo (night)
        var utc = Calendar(identifier: .gregorian); utc.timeZone = TimeZone(identifier: "UTC")!
        let instant = utc.date(from: DateComponents(year: 2026, month: 12, day: 19, hour: 14))!
        var tokyo = Calendar(identifier: .gregorian); tokyo.timeZone = TimeZone(identifier: "Asia/Tokyo")!
        XCTAssertFalse(SignInScene.of(date: instant, calendar: cal).isNight)
        XCTAssertTrue(SignInScene.of(date: instant, calendar: tokyo).isNight)
    }

    func testTheSceneQuotesAreTheHorizonsOwnLines() {
        XCTAssertTrue(HorizonQuote.dayLines.contains(SignInScene.day.quote))
        XCTAssertTrue(HorizonQuote.nightLines.contains(SignInScene.night.quote))
    }

    func testTheDebugOverrideForcesDayOrNight() {
        let night = t(23, 0), day = t(12, 0)
        XCTAssertFalse(SignInScene.current(date: night, calendar: cal, environment: ["LULL_SIGNIN_SCENE": "day"]).isNight)
        XCTAssertTrue(SignInScene.current(date: day, calendar: cal, environment: ["LULL_SIGNIN_SCENE": "night"]).isNight)
        XCTAssertTrue(SignInScene.current(date: night, calendar: cal, environment: [:]).isNight, "no override: the clock")
        XCTAssertFalse(SignInScene.current(date: day, calendar: cal, environment: ["LULL_SIGNIN_SCENE": "bogus"]).isNight, "unknown: the clock")
    }

    // MARK: 2. The empty ring

    func testTheLandingRingIsEmpty() {
        for night in [false, true] {
            let m = DayRingModel.landing(isNight: night)
            XCTAssertEqual(m.isNight, night)
            XCTAssertEqual(m.now, m.start, "no elapsed sweep")
            XCTAssertNil(m.shading, "a clean, uniform track")
            XCTAssertLessThan(m.start, m.end)
            XCTAssertTrue(m.sleeps.isEmpty)
            XCTAssertTrue(m.plannedNaps.isEmpty)
            XCTAssertTrue(m.windows.isEmpty)
            XCTAssertTrue(m.feeds.isEmpty)
            XCTAssertTrue(m.diapers.isEmpty)
            XCTAssertTrue(m.stirs.isEmpty)
            XCTAssertTrue(m.labels.isEmpty)
            XCTAssertTrue(m.predictedFeeds.isEmpty)
            XCTAssertNil(m.runningFeed)
            XCTAssertNil(m.overrun)
            XCTAssertNil(m.openSleepExpectedEnd)
            XCTAssertNil(m.bedtimeRowID)
            XCTAssertFalse(m.planIsStale)
            XCTAssertEqual(m.startAnchor.text, "")
            XCTAssertEqual(m.endAnchor.text, "")
            XCTAssertEqual(m.startAnchor.kind, night ? .sunset : .sun)
            XCTAssertEqual(m.endAnchor.kind, night ? .sun : .sunset)
            XCTAssertTrue(m.markers(layout: DayRingLayout(boxWidth: 340)).isEmpty, "no badges")
            XCTAssertTrue(m.placedLabels(layout: DayRingLayout(boxWidth: 340)).isEmpty)
        }
    }

    func testTheEmptyRingDrawsWithoutAnchorText() {
        XCTAssertFalse(DayRing.drawsAnchorText(DayRingModel.landing(isNight: false).startAnchor))
        XCTAssertTrue(DayRing.drawsAnchorText(.init(kind: .sun, time: Date(), isEstimate: false, text: "7:05 AM")))
    }

    // MARK: 3. The adaptive ring size

    static let sizes: [(String, CGSize)] = [
        ("iPhone 17 Pro", CGSize(width: 402, height: 874)),
        ("iPhone SE", CGSize(width: 375, height: 667)),
        ("Duo portrait", CGSize(width: 669, height: 951)),
        ("Duo landscape", CGSize(width: 951, height: 669)),
        ("iPad Pro 11 portrait", CGSize(width: 834, height: 1194)),
        ("iPad Pro 11 landscape", CGSize(width: 1194, height: 834)),
    ]

    func testTheRingStaysWithinItsBoundsAndLeavesRoomForTheButtons() {
        for (name, size) in Self.sizes {
            let side = SignInLayout.ringSide(size: size)
            XCTAssertGreaterThanOrEqual(side, SignInLayout.minRing, name)
            XCTAssertLessThanOrEqual(side, SignInLayout.maxRing, name)
            XCTAssertLessThanOrEqual(side, SignInLayout.columnWidth(size: size), "\(name): inside the column")
            let ringHeight = DayRingLayout(boxWidth: side).boxSize.height
            XCTAssertLessThanOrEqual(ringHeight + SignInLayout.ctaReserve, size.height, "\(name): the buttons have room")
        }
    }

    func testTheColumnIsCappedOnWideScreens() {
        XCTAssertEqual(SignInLayout.columnWidth(size: CGSize(width: 402, height: 874)), 346)
        XCTAssertEqual(SignInLayout.columnWidth(size: CGSize(width: 951, height: 669)), 420)
        XCTAssertEqual(SignInLayout.columnWidth(size: CGSize(width: 1194, height: 834)), 420)
    }

    func testTheRingIsFullSizeWhereThereIsRoomAndShrinksOnASmallPhone() {
        XCTAssertEqual(SignInLayout.ringSide(size: CGSize(width: 402, height: 874)), 340)
        XCTAssertEqual(SignInLayout.ringSide(size: CGSize(width: 669, height: 951)), 340)
        XCTAssertEqual(SignInLayout.ringSide(size: CGSize(width: 1194, height: 834)), 340)
        XCTAssertEqual(SignInLayout.ringSide(size: CGSize(width: 375, height: 667)), 319, "the SE's column")
        // a very short window: the height decides, never under the minimum
        XCTAssertLessThan(SignInLayout.ringSide(size: CGSize(width: 700, height: 560)), 340)
        XCTAssertEqual(SignInLayout.ringSide(size: CGSize(width: 700, height: 300)), SignInLayout.minRing)
        XCTAssertEqual(SignInLayout.ringSide(size: .zero), SignInLayout.minRing)
    }

    func testTheWordmarkScalesWithTheRing() {
        XCTAssertEqual(SignInLayout.wordmarkSize(ringSide: 340), 58, accuracy: 0.5)
        XCTAssertLessThan(SignInLayout.wordmarkSize(ringSide: 220), SignInLayout.wordmarkSize(ringSide: 340))
    }

    func testTheLandingSkyIsOpenAcrossTheWholeWindow() {
        // Home's iPad and unfolded-Duo landscape leave room for the rail and a second pane; the landing has neither, so the sun and the
        // moon sit in the window's own upper right, never over the centred ring
        for size in [CGSize(width: 951, height: 669), CGSize(width: 1194, height: 834), CGSize(width: 669, height: 951)] {
            let home = AmbientSkyFrame.of(AmbientSkyMetrics(size: size, contentWidth: Double(size.width)))
            let landing = AmbientSkyFrame.of(AmbientSkyMetrics(size: size, contentWidth: Double(size.width), chromeless: true))
            XCTAssertFalse(landing.twoPane, "\(size)")
            XCTAssertEqual(landing.skyLeft, 0, "\(size)")
            XCTAssertEqual(landing.skyRight, Double(size.width), "\(size)")
            XCTAssertGreaterThanOrEqual(landing.skyWidth, home.skyWidth, "\(size)")
        }
    }

    func testTheTaglineBreaksInsideTheRing() {
        XCTAssertEqual(SignInLayout.taglineWidth(ringSide: 340), 163.2, accuracy: 0.01)
        XCTAssertLessThan(SignInLayout.taglineWidth(ringSide: 340), DayRingLayout(boxWidth: 340).centerBlockWidth)
    }

    // MARK: 4. Motion

    func testReduceMotionHoldsTheWaterStill() {
        XCTAssertTrue(HorizonWaveMotion.isStill(reduceMotion: true, environment: [:]))
        XCTAssertFalse(HorizonWaveMotion.isStill(reduceMotion: false, environment: [:]))
        let start = Date(timeIntervalSince1970: 0)
        XCTAssertEqual(HorizonWaveMotion.phase(at: start.addingTimeInterval(3.3), since: start, still: true), HorizonWaveMotion.stillPhase)
    }
}
