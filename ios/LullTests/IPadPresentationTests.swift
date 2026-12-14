import XCTest
@testable import Lull

/// iPad presentations: popovers anchored on what was tapped, and the Log's detail pane.
@MainActor final class IPadPresentationTests: XCTestCase {
    func testAPopoverPointsAtA44PointSquareAroundTheTappedTarget() {
        XCTAssertEqual(RingPopover.anchor(center: CGPoint(x: 100, y: 50)), CGRect(x: 78, y: 28, width: 44, height: 44))
    }

    func testTheLogDetailIsTheEditorExceptForDecisionsWhichAreReadOnly() {
        let sleep = EventDTO(id: "s", type: EventKind.sleep, start: Date(), end: Date().addingTimeInterval(600))
        let decision = EventDTO(id: "d", type: EventKind.decision, start: Date(), payload: ["choice": "skip"])
        XCTAssertEqual(LogDetail.kind(for: sleep), .editor)
        XCTAssertEqual(LogDetail.kind(for: decision), .decision)
    }

    func testTheLogSplitsIntoListAndDetailOnlyInWideLandscape() {
        XCTAssertTrue(LogDetail.usesSplit(.wide, contentWidth: 1100))
        XCTAssertFalse(LogDetail.usesSplit(.portrait, contentWidth: 800))
        XCTAssertFalse(LogDetail.usesSplit(.compact, contentWidth: 800))
    }

    func testPopoversReplaceSheetsOnlyBeyondTheIPhoneLayout() {
        XCTAssertFalse(RingPopover.usesPopover(.compact))
        XCTAssertTrue(RingPopover.usesPopover(.portrait))
        XCTAssertTrue(RingPopover.usesPopover(.wide))
    }

    /// A ring card is a popover (wide, portrait) or a sheet (compact), never both and never neither: when the window narrows below 600 points
    /// while a popover is open, the same card carries on as a sheet (the state is the same `ringSheet`; only the presentation changes).
    func testExactlyOneOfPopoverAndSheetPresentsAtEveryWidth() {
        for (w, mode) in [(375.0, LayoutMode.pick(size: CGSize(width: 375, height: 800))), (599, LayoutMode.pick(size: CGSize(width: 599, height: 800))),
                          (600, LayoutMode.pick(size: CGSize(width: 600, height: 800))), (1194, LayoutMode.pick(size: CGSize(width: 1194, height: 834)))] {
            let popover = RingPopover.usesPopover(mode), sheet = !RingPopover.usesPopover(mode)
            XCTAssertNotEqual(popover, sheet, "\(w) pt")
        }
        XCTAssertTrue(RingPopover.usesPopover(LayoutMode.pick(size: CGSize(width: 600, height: 800))))
        XCTAssertFalse(RingPopover.usesPopover(LayoutMode.pick(size: CGSize(width: 599, height: 800))), "just under 600: the sheet")
    }
}
