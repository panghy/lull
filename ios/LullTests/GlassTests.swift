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
        XCTAssertEqual(GlassStyle.bannerTint, Theme.sand.opacity(0.25))
        XCTAssertEqual(GlassStyle.bannerCornerRadius, 24)
    }
}
