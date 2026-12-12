import XCTest
import SwiftUI
@testable import Lull

/// Liquid Glass: only the main action is tinted; the other is plain glass. Everything else on Home stays opaque content.
@MainActor final class GlassTests: XCTestCase {
    func testTheMainActionIsTheOneThatChangesTheState() {
        XCTAssertEqual(HomeAction.main(for: .awake), .asleep)
        XCTAssertEqual(HomeAction.main(for: .asleep), .awake)
        XCTAssertEqual(HomeAction.main(for: .stirring), .awake)
    }

    func testTheButtonsOfEachPhase() {
        XCTAssertEqual(HomeAction.buttons(for: .awake), [.asleep, .feeding])
        XCTAssertEqual(HomeAction.buttons(for: .asleep), [.stirring, .awake])
        XCTAssertEqual(HomeAction.buttons(for: .stirring), [.stirring, .awake])
    }

    func testOnlyTheMainActionIsTintedAndWithTheColourOfItsMeaning() {
        for phase in [HomeModel.Phase.awake, .asleep, .stirring] {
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

    /// The choice labels sit on a fill over the sand-tinted glass over the backdrop: at least 4.5:1 in every state, with the glass counted
    /// as lightening the backdrop by 25% (a cautious allowance for the system's own highlight).
    func testTheBannerChoiceLabelsAreReadableOnTheirFill() {
        for tint in [StateTint.awake, .asleep, .stirring, .night] {
            let p = tint.palette
            let glass = blend([1, 1, 1], 0.25, over: rgb(p.bgTop))
            let tinted = blend(rgb(Theme.sand), 0.4, over: glass)
            let fill = blend(rgb(GlassStyle.choiceFill), GlassStyle.choiceFillOpacity, over: tinted)
            let label = rgb(p.text)
            let (a, b) = (lum(label), lum(fill))
            XCTAssertGreaterThanOrEqual((max(a, b) + 0.05) / (min(a, b) + 0.05), 4.5, "\(tint): the label on its fill")
        }
    }
}
