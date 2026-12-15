import XCTest
import SwiftUI
@testable import Lull

/// Liquid Glass: every button is see-through glass (ButtonGlass); only the main action is tinted, a picked option a little less, the rest plain.
@MainActor final class GlassTests: XCTestCase {
    func testTheMainActionIsTheOneThatChangesTheState() {
        XCTAssertEqual(HomeAction.main(for: .awake), .asleep)
        XCTAssertEqual(HomeAction.main(for: .asleep), .awake)
    }

    func testTheButtonsOfEachPhase() {
        XCTAssertEqual(HomeAction.buttons(for: .awake), [.asleep, .feeding])
        XCTAssertEqual(HomeAction.buttons(for: .asleep), [.stirring, .awake])
    }

    func testOnlyTheMainActionIsTintedAndWithTheColourOfItsMeaning() {
        for phase in [HomeModel.Phase.awake, .asleep] {
            let tinted = HomeAction.buttons(for: phase).filter { $0.isProminent(in: phase) }
            XCTAssertEqual(tinted, [HomeAction.main(for: phase)], "\(phase): one tinted button")
        }
        XCTAssertEqual(HomeAction.asleep.tint, Theme.lavender, "Asleep stays lavender")
        XCTAssertEqual(HomeAction.awake.tint, Theme.sun, "Awake stays sun yellow")
    }

    func testTheDecisionBannerIsLightlyTintedSandGlassWithFillButtons() {
        XCTAssertEqual(GlassStyle.bannerTint, Theme.sand.opacity(0.4))
        XCTAssertEqual(GlassStyle.bannerCornerRadius, 24)
    }

    func lum(_ c: [Double]) -> Double {
        func f(_ v: Double) -> Double { v <= 0.03928 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        return 0.2126 * f(c[0]) + 0.7152 * f(c[1]) + 0.0722 * f(c[2])
    }
    func rgb(_ c: Color) -> [Double] {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        UIColor(c).getRed(&r, green: &g, blue: &b, alpha: &a)
        return [Double(r), Double(g), Double(b)]
    }
    func blend(_ top: [Double], _ alpha: Double, over base: [Double]) -> [Double] { zip(top, base).map { $0 * alpha + $1 * (1 - alpha) } }

    // The labels' contrast on the real glass is measured on the screen: GlassContrastUITests.

    func testTheBrightSunIsTintedLessThanTheLavender() {
        XCTAssertLessThan(ButtonGlass.tintOpacity(for: Theme.sun), ButtonGlass.tintOpacity(for: Theme.lavender))
        XCTAssertEqual(ButtonGlass.tintOpacity(for: Theme.lavender), 0.32)
    }
}
