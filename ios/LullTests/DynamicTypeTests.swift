import XCTest
import SwiftUI
@testable import Lull

/// The app's text follows the iOS text size: every size maps to a text style, fonts scale by it, and the ring and zone bar are capped.
@MainActor final class DynamicTypeTests: XCTestCase {
    func testASizeMapsToTheTextStyleOfItsRole() {
        XCTAssertEqual(Theme.textStyle(forSize: 10), .caption2)
        XCTAssertEqual(Theme.textStyle(forSize: 11.5), .caption2)
        XCTAssertEqual(Theme.textStyle(forSize: 12), .caption1)
        XCTAssertEqual(Theme.textStyle(forSize: 12.5), .caption1)
        XCTAssertEqual(Theme.textStyle(forSize: 13), .footnote)
        XCTAssertEqual(Theme.textStyle(forSize: 14), .footnote)
        XCTAssertEqual(Theme.textStyle(forSize: 15), .subheadline)
        XCTAssertEqual(Theme.textStyle(forSize: 15.5), .subheadline)
        XCTAssertEqual(Theme.textStyle(forSize: 16), .callout)
        XCTAssertEqual(Theme.textStyle(forSize: 17), .body)
        XCTAssertEqual(Theme.textStyle(forSize: 19), .body)
        XCTAssertEqual(Theme.textStyle(forSize: 22), .title2)
        XCTAssertEqual(Theme.textStyle(forSize: 26), .title1)
        XCTAssertEqual(Theme.textStyle(forSize: 30), .title1)
        XCTAssertEqual(Theme.textStyle(forSize: 34), .largeTitle)
        XCTAssertEqual(Theme.textStyle(forSize: 64), .largeTitle)
    }

    func testSizesNeverMapToASmallerStyleThanASmallerSize() {
        let order: [UIFont.TextStyle] = [.caption2, .caption1, .footnote, .subheadline, .callout, .body, .title3, .title2, .title1, .largeTitle]
        var last = 0
        for s in stride(from: 9.0, through: 70.0, by: 0.5) {
            let i = order.firstIndex(of: Theme.textStyle(forSize: s))!
            XCTAssertGreaterThanOrEqual(i, last, "size \(s)")
            last = i
        }
    }

    func testTheScaledSizeGrowsWithTheCategoryAndKeepsTheDefault() {
        XCTAssertEqual(Theme.scaledSize(15, category: .large), 15, accuracy: 0.6, "the default size is the design size")
        let xxx = Theme.scaledSize(15, category: .extraExtraExtraLarge)
        let ax3 = Theme.scaledSize(15, category: .accessibilityExtraLarge)
        XCTAssertGreaterThan(xxx, 15); XCTAssertGreaterThan(ax3, xxx)
        XCTAssertLessThan(Theme.scaledSize(15, category: .small), 15)
    }

    func testTheRingAndZoneBarStopAtExtraExtraExtraLarge() {
        XCTAssertEqual(Theme.ringTypeLimit, DynamicTypeSize.xxxLarge)
        XCTAssertTrue(DynamicTypeSize.accessibility3 > Theme.ringTypeLimit)
        XCTAssertTrue(DynamicTypeSize.large <= Theme.ringTypeLimit)
    }

    func testAccessibilitySizesStackRowsAndAreTheOnesFromAccessibility1Up() {
        XCTAssertFalse(Theme.stacksRows(DynamicTypeSize.xxxLarge))
        XCTAssertTrue(Theme.stacksRows(DynamicTypeSize.accessibility1))
        XCTAssertTrue(Theme.stacksRows(DynamicTypeSize.accessibility5))
    }
}
