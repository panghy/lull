import XCTest
@testable import Lull

@MainActor final class ActionCardLayoutTests: XCTestCase {
    func testPadding() {
        XCTAssertEqual(ActionCardLayout.horizontalPadding, 24)
        XCTAssertEqual(ActionCardLayout.topPadding(scrolls: true, hasBack: false), 28)
        XCTAssertEqual(ActionCardLayout.topPadding(scrolls: true, hasBack: true), 20)
        XCTAssertEqual(ActionCardLayout.topPadding(scrolls: false, hasBack: false), 20)
        XCTAssertEqual(ActionCardLayout.bottomPadding(scrolls: true), 12)
        XCTAssertEqual(ActionCardLayout.bottomPadding(scrolls: false), 20)
    }

    func testFittedHeightWithAction() {
        let plain = ActionCardLayout.fittedHeight(headerHeight: 60.3, contentHeight: 100, actionHeight: 56, hasBack: false, hasAction: true)
        let expectedPlain: CGFloat = 28 + 60.3 + 8 + 100 + 20 + 56 + 12
        XCTAssertEqual(plain, expectedPlain.rounded(.up))
        let back = ActionCardLayout.fittedHeight(headerHeight: 60, contentHeight: 100, actionHeight: 56, hasBack: true, hasAction: true)
        let expectedBack: CGFloat = 20 + 60 + 8 + 100 + 20 + 56 + 12
        XCTAssertEqual(back, expectedBack)
    }

    func testFittedHeightWithoutActionAddsNoGap() {
        XCTAssertEqual(ActionCardLayout.fittedHeight(headerHeight: 60, contentHeight: 100, actionHeight: 56, hasBack: false, hasAction: false),
                       CGFloat(28 + 60 + 8 + 100 + 12))
        XCTAssertEqual(ActionCardLayout.fittedHeight(headerHeight: 60, contentHeight: 100, actionHeight: 0, hasBack: true, hasAction: false),
                       CGFloat(20 + 60 + 8 + 100 + 12))
    }

    func testFittedHeightIsLessThanTheOldDoubleCountedFormula() {
        let (h, c, a): (CGFloat, CGFloat, CGFloat) = (80, 90, 56)
        let old: CGFloat = 18 + h + 8 + c + 4 + 2 + 8 + a + 12 + 34
        XCTAssertLessThan(ActionCardLayout.fittedHeight(headerHeight: h, contentHeight: c, actionHeight: a, hasBack: false, hasAction: true), old)
    }

    func testOverflows() {
        XCTAssertFalse(ActionCardLayout.overflows(contentHeight: 70, viewportHeight: 70))
        XCTAssertFalse(ActionCardLayout.overflows(contentHeight: 70.5, viewportHeight: 70))
        XCTAssertTrue(ActionCardLayout.overflows(contentHeight: 200, viewportHeight: 150))
        XCTAssertFalse(ActionCardLayout.overflows(contentHeight: 70, viewportHeight: 0))
    }
}
