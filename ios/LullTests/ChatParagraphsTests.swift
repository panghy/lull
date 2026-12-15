import XCTest
import SwiftUI
@testable import Lull

/// A chat reply is drawn one Text per paragraph (split at blank lines), so no single text grows to thousands of points and only the last
/// paragraph changes as a reply streams.
@MainActor final class ChatParagraphsTests: XCTestCase {
    func testSplitsAtBlankLines() {
        let parts = ChatParagraphs.split("First line.\n\nSecond, with\na line break.\n\n\nThird.")
        XCTAssertEqual(parts.map(\.text), ["First line.", "Second, with\na line break.", "Third."])
        XCTAssertEqual(parts.map(\.id), [0, 1, 2])
    }

    func testOneParagraphAndEmptyText() {
        XCTAssertEqual(ChatParagraphs.split("Just one.").map(\.text), ["Just one."])
        XCTAssertEqual(ChatParagraphs.split("").count, 0)
        XCTAssertEqual(ChatParagraphs.split("Ends with a break.\n\n").map(\.text), ["Ends with a break."], "no empty paragraph at the end")
    }

    /// As the reply streams, the paragraphs already there keep their text and id: only the last one grows, and new ones are added.
    func testAGrowingReplyKeepsItsEarlierParagraphs() {
        let a = ChatParagraphs.split("One.\n\nTwo is gro")
        let b = ChatParagraphs.split("One.\n\nTwo is growing.\n\nThree")
        XCTAssertEqual(Array(b.prefix(1)), Array(a.prefix(1)))
        XCTAssertEqual(b[1].id, a[1].id)
        XCTAssertEqual(b.map(\.id), [0, 1, 2])
    }

    /// VoiceOver reads the reply as one message, and Copy copies all of it: the whole text, paragraphs and all.
    func testTheWholeReplyIsWhatIsReadAndCopied() {
        let text = "One.\n\nTwo."
        XCTAssertEqual(ChatParagraphs.spoken(text), "One.\n\nTwo.")
    }

    /// The reply's bubble is drawn a slice per paragraph (no single layer thousands of points tall): the first slice has the bubble's top
    /// corners, the last its bottom corners, the ones between none; a one-paragraph reply is the whole bubble.
    func testEachSliceHasItsShareOfTheBubblesCorners() {
        let only = ReplySlice.radii(first: true, last: true)
        XCTAssertEqual([only.topLeading, only.topTrailing, only.bottomLeading, only.bottomTrailing], [20, 20, 6, 20])
        let top = ReplySlice.radii(first: true, last: false)
        XCTAssertEqual([top.topLeading, top.topTrailing, top.bottomLeading, top.bottomTrailing], [20, 20, 0, 0])
        let mid = ReplySlice.radii(first: false, last: false)
        XCTAssertEqual([mid.topLeading, mid.topTrailing, mid.bottomLeading, mid.bottomTrailing], [0, 0, 0, 0])
        let end = ReplySlice.radii(first: false, last: true)
        XCTAssertEqual([end.topLeading, end.topTrailing, end.bottomLeading, end.bottomTrailing], [0, 0, 6, 20])
    }

    /// A one-paragraph reply's bubble hugs its text; a reply of several paragraphs has slices that share the full width.
    func testAShortReplyHugsItsTextAndALongOneSharesTheWidth() {
        func width(_ text: String) -> CGFloat {
            UIHostingController(rootView: ReplyBubble(text: text)).sizeThatFits(in: CGSize(width: 300, height: CGFloat.greatestFiniteMagnitude)).width
        }
        XCTAssertLessThan(width("Okay."), 120, "hugs a short reply")
        XCTAssertEqual(width("Okay.\n\nAnd a second paragraph."), 300, accuracy: 0.5, "the slices share the width")
    }

    /// Slices overlap by a pixel so no hairline shows between them: each but the last draws its fill a pixel past its bottom.
    func testSlicesOverlapByAPixel() {
        XCTAssertEqual(ReplySlice.overlap(last: false, scale: 3), 1.0 / 3, accuracy: 0.0001)
        XCTAssertEqual(ReplySlice.overlap(last: true, scale: 3), 0)
    }

}
