import XCTest
@testable import Lull

/// The status card's text is capped (the headline and the planner's line at 2 lines each); the full text opens from it only when it is
/// actually cut. Widths are the text's own: the screen less the card's margins (20 a side) and padding (14 a side).
@MainActor final class StatusFullTextTests: XCTestCase {
    let pro: CGFloat = 402 - 40 - 28, se: CGFloat = 375 - 40 - 28
    let long = "Mostly on track, though the morning nap ran 20 minutes short, so the next nap may come a little early; watch for sleepy cues from about 3:15 and aim to have him down by 3:45 so bedtime can stay at 7:00."
    let short = "Mostly on track. Nap near 3:45."
    let headline = "Next nap around 3:35pm for ~1 h 45 min."

    func testALongLineIsCutAtTwoLinesOnBothPhones() {
        for w in [pro, se] {
            XCTAssertTrue(StatusTruncation.isTruncated(long, size: 14, weight: .regular, width: w), "\(w)")
            XCTAssertFalse(StatusTruncation.isTruncated(short, size: 14, weight: .regular, width: w), "\(w)")
            XCTAssertFalse(StatusTruncation.isTruncated(headline, size: 17, weight: .semibold, width: w), "the usual headline fits")
        }
    }

    func testTheLimitIsTwoLines() {
        XCTAssertEqual(StatusTruncation.lineLimit, 2)
        // about three lines of text at the SE: cut; about two: not
        let three = "Wake by 5:35pm. He napped a little longer than planned, so the evening may run late; keep the room dim."
        XCTAssertTrue(StatusTruncation.isTruncated(three, size: 14, weight: .regular, width: se))
        XCTAssertFalse(StatusTruncation.isTruncated("Wake by 5:35pm. He napped a little longer than planned today.", size: 14, weight: .regular, width: se))
    }

    func testLargerTextIsCutSooner() {
        let mid = "He napped a little longer than planned, so the evening may run late tonight."
        XCTAssertFalse(StatusTruncation.isTruncated(mid, size: 14, weight: .regular, width: pro, category: .large))
        XCTAssertTrue(StatusTruncation.isTruncated(mid, size: 14, weight: .regular, width: pro, category: .accessibilityExtraLarge))
    }

    func testNoTextOrNoWidthIsNeverCut() {
        XCTAssertFalse(StatusTruncation.isTruncated("", size: 14, weight: .regular, width: pro))
        XCTAssertFalse(StatusTruncation.isTruncated(long, size: 14, weight: .regular, width: 0), "not measured yet")
    }
}
