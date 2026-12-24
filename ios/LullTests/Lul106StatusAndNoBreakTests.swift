import SwiftUI
import UIKit
import XCTest
@testable import Lull

/// LUL-106: AX5 Home status headline wraps up to 3 lines with lightweight TextKit truncation detection,
/// AM/PM & en-dash time ranges stay joined across Home/NightLine/Timeline/History/Stats, and TodayTimeline
/// stacks rows vertically at AX sizes so iPad 340 pt side-column rows never split "10:20 AM" or "1 h 20".
@MainActor final class Lul106StatusAndNoBreakTests: XCTestCase {
    // MARK: - Helpers

    /// Breaks `text` into visual lines using TextKit with `font` at `width`.
    private func wrappedLines(_ text: String, font: UIFont, width: CGFloat) -> [String] {
        let storage = NSTextStorage(string: text, attributes: [.font: font])
        let layoutManager = NSLayoutManager()
        let container = NSTextContainer(size: CGSize(width: width, height: .greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        container.lineBreakMode = .byWordWrapping
        container.maximumNumberOfLines = 0
        layoutManager.addTextContainer(container)
        storage.addLayoutManager(layoutManager)
        layoutManager.ensureLayout(for: container)
        let nsText = text as NSString
        var lines: [String] = []
        let glyphRange = layoutManager.glyphRange(for: container)
        layoutManager.enumerateLineFragments(forGlyphRange: glyphRange) { _, _, _, lineGlyphRange, _ in
            let charRange = layoutManager.characterRange(forGlyphRange: lineGlyphRange, actualGlyphRange: nil)
            lines.append(nsText.substring(with: charRange).trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return lines
    }

    // MARK: - 1. Fmt.keepingTimesTogether & Fmt.keepingAmountsTogether

    func testKeepingTimesTogetherJoinsAmPmAndEnDashWithoutAffectingAmountsOr24h() {
        let nb = "\u{00A0}"
        XCTAssertEqual(Fmt.keepingTimesTogether("Next nap around 3:35 PM for ~1 h 45 min."),
                       "Next nap around 3:35\(nb)PM for ~1 h 45 min.")
        XCTAssertEqual(Fmt.keepingTimesTogether("9:10 AM – 10:20 AM · crib"),
                       "9:10\(nb)AM\(nb)– 10:20\(nb)AM · crib")
        XCTAssertEqual(Fmt.keepingTimesTogether("Stirred at 1:20 AM"),
                       "Stirred at 1:20\(nb)AM")
        XCTAssertEqual(Fmt.keepingTimesTogether("Awake since 4:55 AM. Up for good?"),
                       "Awake since 4:55\(nb)AM. Up for good?")
        XCTAssertEqual(Fmt.keepingTimesTogether("14:35 – 15:45 · crib"),
                       "14:35\(nb)– 15:45 · crib")
        XCTAssertEqual(Fmt.keepingTimesTogether("Good morning, AM radio"),
                       "Good morning, AM radio", "does not alter non-time AM/PM words")

        // Combined timeline display helper joins both times/en-dashes AND durations/amounts
        XCTAssertEqual(TodayTimelineView.displayText("9:10 AM – 10:20 AM · crib"),
                       "9:10\(nb)AM\(nb)– 10:20\(nb)AM · crib")
        XCTAssertEqual(TodayTimelineView.displayText("1 h 20"), "1\(nb)h\(nb)20")
        XCTAssertEqual(TodayTimelineView.displayText("1 h 10"), "1\(nb)h\(nb)10")
        XCTAssertEqual(TodayTimelineView.displayText("~3:35 PM for ~1 h 45 min"),
                       "~3:35\(nb)PM for ~1\(nb)h\(nb)45\(nb)min")

        // Fmt.keepingAmountsTogether itself keeps plain space before AM/PM (Lul79NoBoundedEndTests invariant)
        XCTAssertEqual(Fmt.keepingAmountsTogether("Nap in 55 min · 3:35 PM"), "Nap in 55\(nb)min · 3:35 PM")
    }

    // MARK: - 2. StatusTruncation 3-Line AX Headline & Lightweight TextKit

    func testStatusTruncationLineLimitsAndScaleFactors() {
        for size in DynamicTypeSize.allCases {
            if size.isAccessibilitySize {
                XCTAssertEqual(StatusTruncation.lineLimit(for: .headline, dynamicTypeSize: size), 3, "\(size) headline")
                XCTAssertEqual(StatusTruncation.minimumScaleFactor(for: .headline, dynamicTypeSize: size), 0.65, accuracy: 1e-6, "\(size) headline minScale")
            } else {
                XCTAssertEqual(StatusTruncation.lineLimit(for: .headline, dynamicTypeSize: size), 2, "\(size) headline")
                XCTAssertEqual(StatusTruncation.minimumScaleFactor(for: .headline, dynamicTypeSize: size), 1.0, accuracy: 1e-6, "\(size) headline minScale")
            }
            XCTAssertEqual(StatusTruncation.lineLimit(for: .detail, dynamicTypeSize: size), 2, "\(size) detail stays 2 lines")
            XCTAssertEqual(StatusTruncation.minimumScaleFactor(for: .detail, dynamicTypeSize: size), 1.0, accuracy: 1e-6, "\(size) detail minScale")
        }

        // Typical headline fits inside 3 lines at AX5 on iPhone 17 Pro status text width (330 pt)
        let proWidth = HomeView.statusTextWidth(screenWidth: 402)
        let headline = Fmt.keepingAmountsTogether("Next nap around 3:35 PM for ~1 h 45 min.")
        XCTAssertFalse(StatusTruncation.isTruncated(headline, style: .headline, width: proWidth, dynamicTypeSize: .accessibility5),
                       "typical headline must not truncate on iPhone 17 Pro at AX5")
    }

    func testCappedTextUsesLightweightTextKitAndReactsToDynamicTypeSize() throws {
        let root = #filePath.replacingOccurrences(of: "LullTests/Lul106StatusAndNoBreakTests.swift", with: "")
        let source = try String(contentsOfFile: root + "Lull/Home/StatusFullText.swift", encoding: .utf8)
        let start = try XCTUnwrap(source.range(of: "private struct CappedText"))
        let end = try XCTUnwrap(source.range(of: "struct StatusText: View"))
        let body = String(source[start.lowerBound..<end.lowerBound])

        XCTAssertFalse(body.contains("UIHostingController"), "CappedText must not instantiate offscreen UIHostingControllers inside layout callbacks")
        XCTAssertTrue(body.contains("StatusTruncation.isTruncatedByTextKit"), "CappedText uses lightweight TextKit truncation detection")
        XCTAssertTrue(body.contains(".onChange(of: dynamicTypeSize)"), "CappedText re-evaluates truncation when Dynamic Type changes without width change")
    }

    // MARK: - 3. Realistic Device Width Sweeps (No Stray AM/PM, No Orphan En-Dash, Single-Line Durations)

    func testHeadlineNeverOrphansAmPmAtRealisticAX5Widths() {
        let headlineFont = StatusTruncation.Style.headline.uiFont(for: .accessibility5)
        let scaledHeadlineFont = headlineFont.withSize(headlineFont.pointSize * StatusTruncation.axHeadlineMinScale)
        let samples = [
            "Next nap around 3:35 PM for ~1 h 45 min.",
            "Bedtime around 7:00 PM · ~11 h overnight.",
            "Nap due at 10:20 AM · put down by 10:40 AM.",
        ]
        // Realistic phone/iPad status card widths: SE 303 pt, iPad column 312 pt, 17 Pro 330 pt (sweep 280...360 pt)
        for raw in samples {
            let display = TodayTimelineView.displayText(raw)
            for width in stride(from: CGFloat(280), through: CGFloat(360), by: 20) {
                for font in [headlineFont, scaledHeadlineFont] {
                    let lines = wrappedLines(display, font: font, width: width)
                    for line in lines {
                        XCTAssertFalse(line == "AM" || line == "PM" || line.hasPrefix("AM ") || line.hasPrefix("PM "),
                                       "orphaned AM/PM at width \(width) ptSize \(font.pointSize): \(lines)")
                    }
                }
            }
        }
    }

    func testTimelineEarlierRowsNeverSplitAmPmOrDurationOnIPad340PtColumnAtAX5() {
        // iPad landscape side column is 340 pt; minus 28 pt horizontal padding = 312 pt full text width in stacked AX rows
        let iPadStackedTextWidth: CGFloat = CGFloat(LayoutMode.sideColumnWidth) - 28
        XCTAssertEqual(iPadStackedTextWidth, 312, accuracy: 0.5)

        let detailFont = StatusTruncation.Style.detail.uiFont(for: .accessibility5)
        let rangeSamples = [
            "9:10 AM – 10:20 AM · crib",
            "11:04 AM – 12:38 PM · crib",
            "~3:35 PM for ~1 h 45 min",
            "Stirred at 1:20 AM",
            "Awake since 4:55 AM. Up for good?",
        ]
        for raw in rangeSamples {
            let display = TodayTimelineView.displayText(raw)
            for width in [CGFloat(260), 280, 300, iPadStackedTextWidth, 340] {
                let lines = wrappedLines(display, font: detailFont, width: width)
                for line in lines {
                    XCTAssertFalse(line == "AM" || line == "PM" || line.hasPrefix("AM ") || line.hasPrefix("PM "),
                                   "stray AM/PM in '\(raw)' at width \(width): \(lines)")
                    XCTAssertNotEqual(line, "–", "orphaned en-dash in '\(raw)' at width \(width): \(lines)")
                }
            }
        }

        // Sleep durations in Earlier ("1 h 20", "1 h 10") stay on a single line at iPad stacked width
        for dur in ["1 h 20", "1 h 10", "54 min", "2 h"] {
            let display = TodayTimelineView.displayText(dur)
            let count = StatusTruncation.lineCount(display, font: detailFont, width: iPadStackedTextWidth)
            XCTAssertEqual(count, 1, "duration '\(dur)' must stay on 1 line at iPad stacked AX5 width \(iPadStackedTextWidth)")
        }
    }

    // MARK: - 4. NightLine & Stacked TodayTimelineView Coverage

    func testNightLineAndTodayTimelineApplyNoBreakHelpers() throws {
        let root = #filePath.replacingOccurrences(of: "LullTests/Lul106StatusAndNoBreakTests.swift", with: "")

        let nightSource = try String(contentsOfFile: root + "Lull/Home/NightCards.swift", encoding: .utf8)
        let nightStart = try XCTUnwrap(nightSource.range(of: "extension NightLine"))
        let nightEnd = try XCTUnwrap(nightSource.range(of: "struct BackAsleepSheet"))
        let nightBody = String(nightSource[nightStart.lowerBound..<nightEnd.lowerBound])
        XCTAssertTrue(nightBody.contains("Fmt.keepingTimesTogether(text)"), "NightLine keeps AM/PM joined")
        XCTAssertTrue(nightBody.contains(".accessibilityLabel(text)"), "NightLine exposes plain text to VoiceOver")

        let timelineSource = try String(contentsOfFile: root + "Lull/Home/TodayTimeline.swift", encoding: .utf8)
        let rowStart = try XCTUnwrap(timelineSource.range(of: "@ViewBuilder private func rowContent"))
        let rowEnd = try XCTUnwrap(timelineSource.range(of: "private struct TimelineIcon"))
        let rowBody = String(timelineSource[rowStart.lowerBound..<rowEnd.lowerBound])
        XCTAssertTrue(rowBody.contains("Theme.stacksRows(typeSize)"), "TodayTimelineView stacks rows vertically at AX sizes")
        XCTAssertTrue(rowBody.contains("Self.displayText(r.detail)"), "TodayTimelineView applies no-break helper to detail")
        XCTAssertTrue(rowBody.contains("Self.displayText(t)"), "TodayTimelineView applies no-break helper to trailing durations")
    }
}
