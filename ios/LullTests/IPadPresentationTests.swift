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
        XCTAssertTrue(LogDetail.usesSplit(.wide))
        XCTAssertFalse(LogDetail.usesSplit(.portrait))
        XCTAssertFalse(LogDetail.usesSplit(.compact))
    }

    func testPopoversReplaceSheetsOnlyBeyondTheIPhoneLayout() {
        XCTAssertFalse(RingPopover.usesPopover(.compact))
        XCTAssertTrue(RingPopover.usesPopover(.portrait))
        XCTAssertTrue(RingPopover.usesPopover(.wide))
    }
}
