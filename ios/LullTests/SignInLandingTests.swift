import XCTest
import SwiftUI
@testable import Lull

/// LUL-45: the first-launch landing screen. The sky, the empty ring and the horizon quote follow the local clock (day 06:00–18:59, night
/// 19:00–05:59); the ring is sized from the window's width and height so the call to action always has room. LUL-56: the ring sits a
/// tight 22–36 pt above Sign in with Apple and grows to 520 pt on the iPad while the buttons stay in a 420 pt column.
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

    // MARK: 3. The adaptive ring size (LUL-45, LUL-56)

    static let iPhoneSE = CGSize(width: 375, height: 667)
    static let iPhone17Pro = CGSize(width: 402, height: 874)
    static let duoPortrait = CGSize(width: 669, height: 951)
    static let duoLandscape = CGSize(width: 951, height: 669)
    static let iPadMini = CGSize(width: 744, height: 1133)
    static let iPad11Portrait = CGSize(width: 834, height: 1194)
    static let iPad11Landscape = CGSize(width: 1194, height: 834)
    static let iPad13Portrait = CGSize(width: 1032, height: 1376)
    static let iPad13Landscape = CGSize(width: 1376, height: 1032)

    static let sizes: [(String, CGSize)] = [
        ("iPhone 17 Pro", iPhone17Pro),
        ("iPhone SE", iPhoneSE),
        ("Duo portrait", duoPortrait),
        ("Duo landscape", duoLandscape),
        ("iPad mini portrait", iPadMini),
        ("iPad Pro 11 portrait", iPad11Portrait),
        ("iPad Pro 11 landscape", iPad11Landscape),
        ("iPad Pro 13 portrait", iPad13Portrait),
        ("iPad Pro 13 landscape", iPad13Landscape),
    ]
    static let portraits: [(String, CGSize)] = sizes.filter { $0.1.height > $0.1.width }

    func testTheRingStaysWithinItsBoundsAndLeavesRoomForTheButtons() {
        for (name, size) in Self.sizes {
            let side = SignInLayout.ringSide(size: size)
            XCTAssertGreaterThanOrEqual(side, SignInLayout.minRing, name)
            XCTAssertLessThanOrEqual(side, SignInLayout.maxRing, name)
            XCTAssertLessThanOrEqual(side, size.width - 2 * SignInLayout.sideMargin, "\(name): inside the side margins")
            let ringHeight = DayRingLayout(boxWidth: side).boxSize.height
            XCTAssertLessThanOrEqual(ringHeight + SignInLayout.ctaReserve, size.height, "\(name): the buttons have room")
            let stack = ringHeight + SignInLayout.gapBelowRing(height: size.height) + SignInLayout.ctaBlock
                + SignInLayout.bottomFloor(size: size, ringSide: side)
            XCTAssertLessThanOrEqual(stack, size.height, "\(name): ring, gap, buttons and floor fit")
            XCTAssertGreaterThanOrEqual(SignInLayout.topSky(size: size, ringSide: side), 0, name)
        }
    }

    func testTheColumnIsCappedOnWideScreens() {
        XCTAssertEqual(SignInLayout.maxColumn, 420)
        XCTAssertEqual(SignInLayout.columnWidth(size: Self.iPhone17Pro), 346)
        XCTAssertEqual(SignInLayout.columnWidth(size: Self.iPhoneSE), 319)
        for size in [Self.duoPortrait, Self.duoLandscape, Self.iPadMini, Self.iPad11Landscape, Self.iPad13Portrait, Self.iPad13Landscape] {
            XCTAssertEqual(SignInLayout.columnWidth(size: size), 420, "\(size)")
        }
    }

    func testTheRingKeepsItsPhoneSizeAndShrinksOnASmallPhone() {
        XCTAssertEqual(SignInLayout.ringSide(size: Self.iPhone17Pro), 340)
        XCTAssertEqual(SignInLayout.ringSide(size: Self.iPhoneSE), 319, "the SE's column")
        // a very short window: the height decides, never under the minimum
        XCTAssertLessThan(SignInLayout.ringSide(size: CGSize(width: 700, height: 560)), 340)
        XCTAssertEqual(SignInLayout.ringSide(size: CGSize(width: 700, height: 300)), SignInLayout.minRing)
        XCTAssertEqual(SignInLayout.ringSide(size: .zero), SignInLayout.minRing)
    }

    func testTheRingScalesUpOnTheDuoAndTheiPad() {
        let duo = SignInLayout.ringSide(size: Self.duoPortrait)
        XCTAssertGreaterThanOrEqual(duo, 394); XCTAssertLessThanOrEqual(duo, 400)
        let mini = SignInLayout.ringSide(size: Self.iPadMini)
        XCTAssertGreaterThanOrEqual(mini, 436); XCTAssertLessThanOrEqual(mini, 438)
        XCTAssertEqual(SignInLayout.maxRing, 520)
        XCTAssertEqual(SignInLayout.ringSide(size: Self.iPad13Portrait), 520)
        XCTAssertEqual(SignInLayout.ringSide(size: Self.iPad11Portrait), 492, "the 11\" sits between the mini and the 13\"")
        // the 13" ring is wider than the button column, which stays at 420 pt
        XCTAssertGreaterThan(SignInLayout.ringSide(size: Self.iPad13Portrait), SignInLayout.maxColumn)
        XCTAssertEqual(SignInLayout.columnWidth(size: Self.iPad13Portrait), 420)
        // the sizes grow with the device: phone, Duo, iPad mini, 13"
        XCTAssertLessThan(SignInLayout.ringSide(size: Self.iPhone17Pro), duo)
        XCTAssertLessThan(duo, mini)
        XCTAssertLessThan(mini, SignInLayout.ringSide(size: Self.iPad13Portrait))
    }

    func testLandscapeRingsAreCappedByTheHeight() {
        for size in [Self.duoLandscape, Self.iPad11Landscape, Self.iPad13Landscape] {
            let side = SignInLayout.ringSide(size: size)
            let byHeight = (size.height - SignInLayout.ctaReserve) * DayRingLayout.designWidth / DayRingLayout.designHeight
            XCTAssertLessThanOrEqual(side, byHeight.rounded(.down), "\(size)")
            XCTAssertLessThanOrEqual(side, SignInLayout.maxRing, "\(size)")
        }
        // the Duo's short landscape height, not its width, decides the ring
        let duo = Self.duoLandscape
        let duoByHeight = ((duo.height - SignInLayout.ctaReserve) * DayRingLayout.designWidth / DayRingLayout.designHeight).rounded(.down)
        XCTAssertEqual(SignInLayout.ringSide(size: duo), duoByHeight)
        XCTAssertLessThan(SignInLayout.ringSide(size: duo), (duo.width * SignInLayout.ringWidthShare).rounded(.down))
    }

    func testTheGapUnderTheRingIsTightAndGrowsGently() {
        XCTAssertEqual(SignInLayout.gapBelowRing(height: Self.iPhoneSE.height), 22)
        XCTAssertEqual(SignInLayout.gapBelowRing(height: Self.iPhone17Pro.height), 24)
        let duo = SignInLayout.gapBelowRing(height: Self.duoPortrait.height)
        XCTAssertGreaterThanOrEqual(duo, 27); XCTAssertLessThanOrEqual(duo, 28)
        XCTAssertLessThanOrEqual(duo, 30, "regression: the Duo's old 200 pt void")
        XCTAssertEqual(SignInLayout.gapBelowRing(height: Self.duoLandscape.height), 22)
        XCTAssertEqual(SignInLayout.gapBelowRing(height: Self.iPadMini.height), 32)
        XCTAssertEqual(SignInLayout.gapBelowRing(height: Self.iPad13Portrait.height), 36)
        XCTAssertEqual(SignInLayout.gapBelowRing(height: 4000), 36)
        XCTAssertEqual(SignInLayout.gapBelowRing(height: 0), 22)
    }

    func testTheFloorUnderTheButtonsIsCalmOnPhonesAndGroundsTheButtonsOnAniPad() {
        for size in [Self.iPhoneSE, Self.iPhone17Pro, Self.duoPortrait, Self.duoLandscape] {
            let floor = SignInLayout.bottomFloor(size: size, ringSide: SignInLayout.ringSide(size: size))
            XCTAssertGreaterThanOrEqual(floor, 20, "\(size)"); XCTAssertLessThanOrEqual(floor, 24, "\(size)")
        }
        let mini = SignInLayout.bottomFloor(size: Self.iPadMini, ringSide: SignInLayout.ringSide(size: Self.iPadMini))
        XCTAssertGreaterThanOrEqual(mini, 80); XCTAssertLessThanOrEqual(mini, 110)
        let big = SignInLayout.bottomFloor(size: Self.iPad13Portrait, ringSide: SignInLayout.ringSide(size: Self.iPad13Portrait))
        XCTAssertGreaterThanOrEqual(big, 120); XCTAssertLessThanOrEqual(big, 145)
        XCTAssertEqual(SignInLayout.bottomFloor(size: .zero, ringSide: SignInLayout.minRing), 0, "no room: no floor")
        for (name, size) in Self.sizes {
            let floor = SignInLayout.bottomFloor(size: size, ringSide: SignInLayout.ringSide(size: size))
            XCTAssertEqual(floor, floor.rounded(), "\(name): whole points, so the measured window height cannot wobble and re-lay out")
        }
    }

    func testTheSkyAboveTheRingOutweighsTheFloorOnEveryPortraitDevice() {
        for (name, size) in Self.portraits {
            let side = SignInLayout.ringSide(size: size)
            let floor = SignInLayout.bottomFloor(size: size, ringSide: side)
            XCTAssertGreaterThan(SignInLayout.topSky(size: size, ringSide: side), floor * 2, name)
        }
    }

    func testTheWordmarkScalesWithTheRing() {
        XCTAssertEqual(SignInLayout.wordmarkSize(ringSide: 340), 58, accuracy: 0.5)
        XCTAssertLessThan(SignInLayout.wordmarkSize(ringSide: 220), SignInLayout.wordmarkSize(ringSide: 340))
        XCTAssertEqual(SignInLayout.wordmarkSize(ringSide: 520), 88.4, accuracy: 0.01)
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
        for side: CGFloat in [220, 340, 438, 520] {
            XCTAssertLessThan(SignInLayout.taglineWidth(ringSide: side), DayRingLayout(boxWidth: side).centerBlockWidth, "\(side)")
        }
    }

    func testTheTaglineFontGrowsGentlyWithTheRing() {
        XCTAssertEqual(SignInLayout.taglineFontSize(ringSide: 220), 15)
        XCTAssertEqual(SignInLayout.taglineFontSize(ringSide: 340), 15.3, accuracy: 0.01)
        XCTAssertEqual(SignInLayout.taglineFontSize(ringSide: 438), 19.71, accuracy: 0.01)
        XCTAssertEqual(SignInLayout.taglineFontSize(ringSide: 520), 20)
    }

    // MARK: 4. Motion

    func testReduceMotionHoldsTheWaterStill() {
        XCTAssertTrue(HorizonWaveMotion.isStill(reduceMotion: true, environment: [:]))
        XCTAssertFalse(HorizonWaveMotion.isStill(reduceMotion: false, environment: [:]))
        let start = Date(timeIntervalSince1970: 0)
        XCTAssertEqual(HorizonWaveMotion.phase(at: start.addingTimeInterval(3.3), since: start, still: true), HorizonWaveMotion.stillPhase)
    }
}
