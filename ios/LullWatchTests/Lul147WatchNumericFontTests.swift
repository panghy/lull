import XCTest
@testable import LullWatch

/// LUL-147: Watch Bottle amount and Breast timer numerals use SF Rounded bold with monospaced digits
/// rather than Fraunces (`LullActivityFont.display`), matching Watch Now and Watch AOD timers while
/// keeping Inter unit and subline labels unchanged.
final class Lul147WatchNumericFontTests: XCTestCase {
    private static let root = #filePath.replacingOccurrences(of: "LullWatchTests/Lul147WatchNumericFontTests.swift", with: "")
    private func source(_ path: String) throws -> String { try String(contentsOfFile: Self.root + path, encoding: .utf8) }
    private func section(_ s: String, from: String, to: String?) throws -> String {
        let lo = try XCTUnwrap(s.range(of: from), from)
        let rest = s[lo.lowerBound...]
        guard let to, let hi = rest.range(of: to) else { return String(rest) }
        return String(rest[..<hi.lowerBound])
    }

    func testBottleAmountUsesRoundedBoldNumericFontAndKeepsUnitLabel() throws {
        let src = try source("LullWatch/Views/BottleSheet.swift")
        let readout = try section(src, from: "Text(unit.number(amount))", to: "stepButton(\"plus\"")
        XCTAssertTrue(
            readout.contains(".font(.system(size: 34, weight: .bold, design: .rounded))"),
            "Bottle amount readout must use 34pt SF Rounded bold"
        )
        XCTAssertTrue(
            readout.contains(".monospacedDigit().lineLimit(1).minimumScaleFactor(0.6)"),
            "Bottle amount readout must keep monospaced digits and 0.6 minimum scale factor"
        )
        XCTAssertTrue(
            readout.contains("Text(unit.symbol).font(LullActivityFont.ui(10, .medium))"),
            "Bottle unit label must remain Inter 10pt medium"
        )
        XCTAssertFalse(
            readout.contains("LullActivityFont.display"),
            "Bottle amount readout must not use Fraunces display font"
        )
        XCTAssertFalse(
            src.contains("LullActivityFont.display"),
            "BottleSheet must not use Fraunces display font for numerals"
        )
    }

    func testBreastTimerUsesRoundedBoldNumericFontAndKeepsSublineLabel() throws {
        let src = try source("LullWatch/Views/BreastSheet.swift")
        let nursing = try section(src, from: "private func nursing(_ feed: EventDTO) -> some View {", to: "Button {")
        XCTAssertTrue(
            nursing.contains(".font(.system(size: 30, weight: .bold, design: .rounded)).monospacedDigit().foregroundStyle(LullPalette.text)"),
            "Breast timer readout must use 30pt SF Rounded bold with monospaced digits"
        )
        XCTAssertTrue(
            nursing.contains(".lineLimit(1).minimumScaleFactor(0.75)"),
            "Breast timer readout must keep single-line 0.75 minimum scale factor"
        )
        XCTAssertTrue(
            nursing.contains("LullActivityFont.ui(12, .medium)"),
            "Breast feeding subline must remain Inter 12pt medium"
        )
        XCTAssertFalse(
            nursing.contains("LullActivityFont.display"),
            "Breast timer readout must not use Fraunces display font"
        )
        XCTAssertFalse(
            src.contains("LullActivityFont.display"),
            "BreastSheet must not use Fraunces display font for numerals"
        )
    }
}
