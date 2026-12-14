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

/// The bundled fonts are variable: a weight must move the weight axis (not fall back to one face or the system font).
@MainActor final class ThemeFontWeightTests: XCTestCase {
    /// The width of a text as SwiftUI draws it at the default text size.
    private func renderedWidth(_ font: Font, _ text: String) -> CGFloat {
        let r = ImageRenderer(content: Text(text).font(font).fixedSize().environment(\.dynamicTypeSize, .large))
        r.scale = 1
        return r.uiImage?.size.width ?? 0
    }
    /// The width of the same text in the descriptor font (what the app drew before Dynamic Type).
    private func descriptorWidth(_ family: String, _ size: CGFloat, _ weight: UIFont.Weight, _ text: String) -> CGFloat {
        let d = UIFontDescriptor(fontAttributes: [.family: family, .traits: [UIFontDescriptor.TraitKey.weight: weight]])
        let f = UIFont(descriptor: d, size: size)
        XCTAssertEqual(f.familyName, family, "the bundled \(family) is loaded")
        return ceil((text as NSString).size(withAttributes: [.font: f]).width)
    }

    func testInterWeightsRenderAsTheirOwnFace() {
        let t = "Asleep for 2 h 15 min"
        let regular = renderedWidth(Theme.ui(15), t), semi = renderedWidth(Theme.ui(15, weight: .semibold), t)
        XCTAssertEqual(regular, descriptorWidth("Inter", 15, .regular, t), accuracy: 1.5, "Inter regular")
        XCTAssertEqual(semi, descriptorWidth("Inter", 15, .semibold, t), accuracy: 1.5, "Inter semibold")
        XCTAssertGreaterThan(semi, regular, "semibold is wider than regular")
        XCTAssertGreaterThan(renderedWidth(Theme.ui(15, weight: .bold), t), semi, "and bold wider than semibold")
    }

    func testFrauncesWeightsRenderAsTheirOwnFace() {
        let t = "When did they fall asleep?"
        let regular = renderedWidth(Theme.display(26), t), semi = renderedWidth(Theme.display(26, weight: .semibold), t)
        XCTAssertEqual(regular, descriptorWidth("Fraunces", 26, .regular, t), accuracy: 1.5, "Fraunces regular")
        XCTAssertEqual(semi, descriptorWidth("Fraunces", 26, .semibold, t), accuracy: 1.5, "Fraunces semibold")
        XCTAssertGreaterThan(semi, regular + 2, "semibold is wider than regular")
    }

    func testTheBoldWeightsToo() {
        let t = "Feeding"
        XCTAssertEqual(renderedWidth(Theme.ui(19, weight: .bold), t), descriptorWidth("Inter", 19, .bold, t), accuracy: 1.5)
        XCTAssertEqual(renderedWidth(Theme.ui(16, weight: .medium), t), descriptorWidth("Inter", 16, .medium, t), accuracy: 1.5)
    }
}
