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

    /// LUL-62: only iOS 27, whose glass is lighter, shades the button glass; before it the tint is exactly the accent at its opacity.
    func testOnlyIOS27ShadesTheButtonGlass() {
        if #available(iOS 27, *) { XCTAssertEqual(ButtonGlass.shade, ButtonGlass.ios27Shade) } else { XCTAssertEqual(ButtonGlass.shade, 0) }
        XCTAssertEqual(rgba(ButtonGlass.tint(Theme.lavender, opacity: 0.32, shade: 0)), rgba(Theme.lavender.opacity(0.32)), "unshaded: as before")
        let shaded = rgba(ButtonGlass.tint(Theme.lavender, opacity: 0.32, shade: 0.5)), plain = rgba(Theme.lavender)
        for i in 0..<3 { XCTAssertLessThan(shaded[i], plain[i], "darker, the same hue mixed toward black") }
        XCTAssertEqual(shaded[3], 0.32 + 0.5 * 0.68, accuracy: 0.01, "and stronger by the same share")
    }

    /// LUL-140: iOS 27 content-layer glass scrims keep prominent (lavender-indigo Asleep, amber Awake), selected, and plain glass buttons
    /// above WCAG AA even against worst-case bright frosted glass and warm awake radial sun wash while preserving lavender hue and glass translucency.
    func testIOS27GlassContentScrimsClearWCAGAAOverWorstCaseWarmWash() {
        func ratio(_ a: [Double], _ b: [Double]) -> Double {
            let la = lum(a), lb = lum(b)
            return (max(la, lb) + 0.05) / (min(la, lb) + 0.05)
        }
        TintState.shared.set(.awake, animated: false)
        defer { TintState.shared.set(.asleep, animated: false) }
        let label = rgb(StateTint.awake.palette.text)
        let brightLavenderGlass = [0x9A / 255.0, 0x96 / 255.0, 0xB8 / 255.0]
        let brightWarmGlass = [0x8F / 255.0, 0x7C / 255.0, 0x66 / 255.0]
        let warmSunWash = [0x8C / 255.0, 0x64 / 255.0, 0x34 / 255.0]

        for (name, role, glassBehind, floor) in [
            ("asleep-prominent", GlassRole.prominent(HomeAction.asleep.tint), brightLavenderGlass, 5.5),
            ("awake-prominent", GlassRole.prominent(HomeAction.awake.tint), brightWarmGlass, 5.5),
            ("selected-lavender", GlassRole.selected(Theme.lavender), brightLavenderGlass, 4.7),
            ("plain-feeding", GlassRole.plain, brightWarmGlass, 5.8),
        ] {
            let scrim = rgba(role.ios27ContentScrim)
            let overGlass = blend(Array(scrim.prefix(3)), scrim[3], over: glassBehind)
            let overWash = blend(Array(scrim.prefix(3)), scrim[3], over: warmSunWash)
            XCTAssertGreaterThanOrEqual(ratio(label, overGlass), floor, "\(name) over bright iOS 27 frosted glass")
            XCTAssertGreaterThanOrEqual(ratio(label, overWash), 5.8, "\(name) over warm awake sun wash")
        }

        // Asleep prominent scrim stays visibly lavender-indigo (saturated blue > red/green, not near-black navy)
        let asleepScrim = rgba(GlassRole.prominent(HomeAction.asleep.tint).ios27ContentScrim)
        XCTAssertGreaterThan(asleepScrim[2], 0.55, "Asleep stays unmistakably lavender-indigo")
        XCTAssertGreaterThan(asleepScrim[2] - asleepScrim[0], 0.25, "Asleep preserves blue-violet lavender chroma")

        // Night prominent buttons still clear WCAG AA with calm dim night text
        TintState.shared.set(.night, animated: false)
        let nightLabel = rgb(StateTint.night.palette.text)
        let nightGlass = [0x30 / 255.0, 0x30 / 255.0, 0x48 / 255.0]
        for (name, tint) in [("night-asleep", HomeAction.asleep.tint), ("night-awake", HomeAction.awake.tint)] {
            let scrim = rgba(GlassRole.prominent(tint).ios27ContentScrim)
            let overNight = blend(Array(scrim.prefix(3)), scrim[3], over: nightGlass)
            XCTAssertGreaterThanOrEqual(ratio(nightLabel, overNight), 5.5, "\(name) clears AA at night")
        }
    }
    func rgba(_ c: Color) -> [Double] {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        UIColor(c).getRed(&r, green: &g, blue: &b, alpha: &a)
        return [r, g, b, a].map(Double.init)
    }
}
