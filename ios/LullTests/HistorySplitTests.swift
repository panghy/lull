import XCTest
@testable import Lull

/// LUL-19: History's split (the twin of Settings' LUL-17) keeps an explicit gutter on each side of the hairline.
@MainActor final class HistorySplitTests: XCTestCase {
    func testTheHistorySplitKeepsAClearGutterAcrossTheHairline() {
        XCTAssertGreaterThanOrEqual(LogDetail.splitDividerGutter, 12, "each side of the hairline")
        XCTAssertGreaterThanOrEqual(2 * LogDetail.splitDividerGutter, 24, "card to card across the hairline")
        XCTAssertEqual(LogDetail.splitDividerGutter, SettingsPart.splitDividerGutter, "same gutter as the Settings split")
    }
}
