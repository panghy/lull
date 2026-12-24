import XCTest
import SwiftUI
@testable import Lull

/// The status card's text is capped (the headline and the planner's line at 2 lines each); the full text opens from it only when it is
/// actually cut. Cut is measured by SwiftUI itself: the same Text at the line limit and with no limit, at the text's width on Home.
@MainActor final class StatusFullTextTests: XCTestCase {
    /// The text's width on Home: the screen less the page's margins and the status card's padding (HomeView's constants).
    let pro = HomeView.statusTextWidth(screenWidth: 402), se = HomeView.statusTextWidth(screenWidth: 375)
    let long = "Mostly on track, though the morning nap ran 20 minutes short, so the next nap may come a little early; watch for sleepy cues from about 3:15 and aim to have him down by 3:45 so bedtime can stay at 7:00."
    let short = "Mostly on track. Nap near 3:45."
    let headline = "Next nap around 3:35 PM for ~1 h 45 min."

    func testTheWidthsFollowHomesPadding() {
        XCTAssertEqual(pro, 402 - 2 * HomeView.pageMargin - 2 * HomeView.statusPadding)
        XCTAssertLessThan(se, pro)
    }

    func testALongLineIsCutAtTwoLinesOnBothPhones() {
        for w in [pro, se] {
            XCTAssertTrue(StatusTruncation.isTruncated(long, style: .detail, width: w), "\(w)")
            XCTAssertFalse(StatusTruncation.isTruncated(short, style: .detail, width: w), "\(w)")
            XCTAssertFalse(StatusTruncation.isTruncated(headline, style: .headline, width: w), "the usual headline fits")
        }
    }

    func testTheLimitIsTwoLines() {
        XCTAssertEqual(StatusTruncation.lineLimit, 2)
        // about three lines of text at the SE: cut; about two: not
        let three = "Wake by 5:35 PM. He napped a little longer than planned, so the evening may run late; keep the room dim."
        XCTAssertTrue(StatusTruncation.isTruncated(three, style: .detail, width: se))
        XCTAssertFalse(StatusTruncation.isTruncated("Wake by 5:35 PM. He napped a little longer than planned today.", style: .detail, width: se))
    }

    func testLargerTextIsCutSooner() {
        let mid = "He napped a little longer than planned, so the evening may run late tonight."
        XCTAssertFalse(StatusTruncation.isTruncated(mid, style: .detail, width: pro, dynamicTypeSize: .large))
        XCTAssertTrue(StatusTruncation.isTruncated(mid, style: .detail, width: pro, dynamicTypeSize: .accessibility3))
    }

    func testNoTextOrNoWidthIsNeverCut() {
        XCTAssertFalse(StatusTruncation.isTruncated("", style: .detail, width: pro))
        XCTAssertFalse(StatusTruncation.isTruncated(long, style: .detail, width: 0), "not measured yet")
    }

    /// The view's rule: cut only when the text with no limit is taller than the text as drawn.
    func testCutIsTheUnlimitedHeightAboveTheShownOne() {
        XCTAssertFalse(StatusTruncation.cut(shown: 0, full: 0), "not measured yet")
        XCTAssertFalse(StatusTruncation.cut(shown: 40, full: 40))
        XCTAssertFalse(StatusTruncation.cut(shown: 40, full: 40.4), "rounding")
        XCTAssertTrue(StatusTruncation.cut(shown: 40, full: 60))
    }

    /// A short planner line is never cut on either phone width, so `StatusText` renders a plain group rather than a tappable button.
    func testAShortStatusIsNotCutAndNotTappable() {
        let short = "On track for the afternoon."
        XCTAssertFalse(StatusTruncation.isTruncated(short, style: .detail, width: se))
        XCTAssertFalse(StatusTruncation.isTruncated(short, style: .detail, width: pro))
    }
}
