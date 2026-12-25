import Foundation
import XCTest

/// LUL-171: guards the test-only fix for `HomeUITests.swift`'s `ringSummary` vs `stateTitle`
/// alignment check (`0.5 pt` sub-pixel tolerance, matching `LayoutHarness`) and ensures
/// `DayRing.swift` retains `.accessibilitySortPriority(1)` on `ringSummary`.
final class Lul171RingSummaryAlignmentTests: XCTestCase {
    private static let maxAllowedTolerance: Double = 0.5

    private func repoSource(_ relativePath: String) throws -> String {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent(relativePath)
        try XCTSkipUnless(
            FileManager.default.fileExists(atPath: url.path),
            "source tree not available on this runner"
        )
        return try String(contentsOf: url, encoding: .utf8)
    }

    private func extractMethod(named methodName: String, from source: String) throws -> String {
        let start = try XCTUnwrap(
            source.range(of: "func \(methodName)("),
            "Expected \(methodName) in source"
        )
        let afterStart = source[start.upperBound...]
        let end = afterStart.range(of: "func test")?.lowerBound ?? source.endIndex
        return String(source[start.lowerBound..<end])
    }

    private func stripCommentLines(_ code: String) -> String {
        code.components(separatedBy: "\n")
            .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
            .joined(separator: "\n")
    }

    func testHomeUITestsUsesHalfPointSubPixelToleranceForRingSummaryAlignment() throws {
        let source = try repoSource("LullUITests/HomeUITests.swift")
        let method = try extractMethod(
            named: "testWithinAnHourOfTheNextNapTheCentreCountsDownAndVoiceOverReadsIt",
            from: source
        )
        let code = stripCommentLines(method)

        XCTAssertFalse(
            code.contains("XCTAssertLessThanOrEqual(summary.frame.minY, title.frame.minY)"),
            "HomeUITests must not use the brittle exact minY comparison without sub-pixel tolerance"
        )

        let pattern = #"XCTAssertLessThanOrEqual\(\s*([A-Za-z0-9_.]+)\s*,\s*([A-Za-z0-9_.]+)\s*\+\s*([0-9]+(?:\.[0-9]+)?)\s*,\s*"([^"]*)"\s*\)"#
        let regex = try NSRegularExpression(pattern: pattern)
        let nsCode = code as NSString
        let fullRange = NSRange(location: 0, length: nsCode.length)
        let match = try XCTUnwrap(
            regex.firstMatch(in: code, range: fullRange),
            "Expected XCTAssertLessThanOrEqual with explicit <= 0.5 pt tolerance and diagnostic message in testWithinAnHourOfTheNextNapTheCentreCountsDownAndVoiceOverReadsIt"
        )

        let lhs = nsCode.substring(with: match.range(at: 1))
        let rhs = nsCode.substring(with: match.range(at: 2))
        let toleranceText = nsCode.substring(with: match.range(at: 3))
        let message = nsCode.substring(with: match.range(at: 4))

        let tolerance = try XCTUnwrap(Double(toleranceText), "Tolerance must be a valid number: \(toleranceText)")
        XCTAssertGreaterThan(tolerance, 0, "Sub-pixel tolerance must be positive")
        XCTAssertLessThanOrEqual(
            tolerance,
            Self.maxAllowedTolerance,
            "Sub-pixel tolerance must never be loosened past \(Self.maxAllowedTolerance) pt (found \(tolerance))"
        )

        XCTAssertTrue(
            lhs.contains("summary"),
            "Left-hand side of alignment assertion should be ringSummary minY (found \(lhs))"
        )
        XCTAssertTrue(
            rhs.contains("title"),
            "Right-hand side of alignment assertion should be stateTitle minY (found \(rhs))"
        )
        XCTAssertTrue(
            message.contains("\\(\(lhs))") && message.contains("\\(\(rhs))"),
            "Failure message must report both \(lhs) and \(rhs) values; found: \(message)"
        )
    }

    func testDayRingKeepsAccessibilitySortPriorityOneOnRingSummary() throws {
        let source = try repoSource("Lull/Home/DayRing.swift")
        let ringSummaryRange = try XCTUnwrap(
            source.range(of: #".accessibilityIdentifier("ringSummary")"#),
            "DayRing.swift must retain accessibilityIdentifier(\"ringSummary\")"
        )
        let blockStart = source[..<ringSummaryRange.lowerBound].lastIndex(of: "{") ?? source.startIndex
        let blockEnd = source[ringSummaryRange.upperBound...].firstIndex(of: "}") ?? source.endIndex
        let ringSummaryBlock = String(source[blockStart...blockEnd])

        XCTAssertTrue(
            ringSummaryBlock.contains(".accessibilitySortPriority(1)"),
            "ringSummary in DayRing.swift must keep .accessibilitySortPriority(1) so VoiceOver reads it before the centre elements"
        )
    }

    func testSubPixelToleranceAcceptsSubPixelRoundingAndRejectsTwoPointShift() {
        let tolerance = Self.maxAllowedTolerance
        let titleMinY = 255.197
        let subPixelRoundedSummaryMinY = 255.333 // 0.136 pt sub-pixel difference observed on iPhone 17 Pro
        let boundarySummaryMinY = titleMinY + tolerance
        let twoPointShiftedSummaryMinY = titleMinY + 2.0

        XCTAssertLessThanOrEqual(
            subPixelRoundedSummaryMinY,
            titleMinY + tolerance,
            "Sub-pixel rounding (255.333 vs 255.197, +0.136 pt) must pass within 0.5 pt tolerance"
        )
        XCTAssertLessThanOrEqual(
            boundarySummaryMinY,
            titleMinY + tolerance,
            "Exact 0.5 pt boundary must pass"
        )
        XCTAssertFalse(
            twoPointShiftedSummaryMinY <= titleMinY + tolerance,
            "A 2.0 pt downward shift (\(twoPointShiftedSummaryMinY) vs \(titleMinY)) must fail the 0.5 pt tolerance check"
        )
    }
}
