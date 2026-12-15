import XCTest
@testable import Lull

/// The narrow undo capsule ("Diaper saved · Undo", "Now showing Mia · Undo"): one hugging glass capsule in the chip's row, trailing on the
/// iPhone, centred over the ring column on the iPad and the unfolded Duo, and just below the chip row, centred, when it does not fit.
final class UndoCapsuleTests: XCTestCase {
    func testTheShapeIsFortyFourTallAndAtMostThreeHundredSixtyWide() {
        XCTAssertEqual(UndoCapsuleFit.height, 44)
        XCTAssertEqual(UndoCapsuleFit.maxWidth, 360)
        XCTAssertEqual(UndoCapsuleFit.width(ideal: 200, row: 400), 200, "it hugs its content")
        XCTAssertEqual(UndoCapsuleFit.width(ideal: 500, row: 800), 360, "never wider than 360")
        XCTAssertEqual(UndoCapsuleFit.width(ideal: 500, row: 300), 300, "never wider than the row")
    }

    func testTheIPhoneTrailsTheChipAndTheRegularLayoutsCentreIt() {
        XCTAssertEqual(UndoCapsuleFit.alignment(.compact), .trailing)
        XCTAssertEqual(UndoCapsuleFit.alignment(.rail), .centred)
        XCTAssertEqual(UndoCapsuleFit.alignment(.wide), .centred)
    }

    func testTrailingFitsBesideTheChipWithAGap() {
        // a 17 Pro row (362 pt), a "Theo" chip (110) and "Diaper saved · Undo" (200): beside, at the trailing edge
        let p = UndoCapsuleFit.place(row: 362, chip: 110, capsule: 200, alignment: .trailing)
        XCTAssertEqual(p, .beside(x: 162))
        // exactly the gap: still beside
        XCTAssertEqual(UndoCapsuleFit.place(row: 318, chip: 110, capsule: 200, alignment: .trailing), .beside(x: 118))
        // a long name or a large text size: below the chip row, centred
        XCTAssertEqual(UndoCapsuleFit.place(row: 362, chip: 180, capsule: 200, alignment: .trailing), .below(x: 81))
    }

    func testCentredSitsOverTheColumnUnlessItWouldTouchTheChip() {
        // an iPad ring column (700 pt), the chip at its left (110), the capsule (220): centred over the column, clear of the chip
        XCTAssertEqual(UndoCapsuleFit.place(row: 700, chip: 110, capsule: 220, alignment: .centred), .beside(x: 240))
        // a narrow column (the unfolded Duo in portrait at a large size): centring would overlap the chip, so it drops below, centred
        XCTAssertEqual(UndoCapsuleFit.place(row: 420, chip: 150, capsule: 260, alignment: .centred), .below(x: 80))
    }

    /// Below the chip the capsule floats over the page: the header row keeps the chip's height, so Home does not move for it.
    func testBelowDoesNotGrowTheRow() {
        XCTAssertEqual(UndoCapsuleFit.rowHeight(chip: 40, capsule: 44, placement: .beside(x: 0)), 44, "beside: the taller of the two")
        XCTAssertEqual(UndoCapsuleFit.rowHeight(chip: 40, capsule: 44, placement: .below(x: 0)), 40, "below: the chip's row only")
        XCTAssertEqual(UndoCapsuleFit.belowY(chip: 40), 40 + UndoCapsuleFit.gap)
        XCTAssertEqual(UndoCapsuleFit.rowHeight(chip: 40, capsule: nil, placement: nil), 40, "no capsule: the chip row as it was")
    }

    /// The newer of the two messages shows: a switch after a log shows the switch, a log after a switch shows the log.
    func testTheNewerMessageWins() {
        let t0 = Date(timeIntervalSince1970: 1_000)
        XCTAssertEqual(UndoCapsuleFit.pick(savedAt: t0, toastAt: t0.addingTimeInterval(1)), .toast)
        XCTAssertEqual(UndoCapsuleFit.pick(savedAt: t0.addingTimeInterval(1), toastAt: t0), .saved)
        XCTAssertEqual(UndoCapsuleFit.pick(savedAt: t0, toastAt: nil), .saved)
        XCTAssertEqual(UndoCapsuleFit.pick(savedAt: nil, toastAt: t0), .toast)
        XCTAssertNil(UndoCapsuleFit.pick(savedAt: nil, toastAt: nil))
    }

    /// The header ticks once a second only while a message can show: the saved line or the toast, until both have run out.
    func testTheTimerRunsOnlyWhileAMessageCanShow() {
        let t0 = Date(timeIntervalSince1970: 1_000)
        XCTAssertNil(UndoCapsuleFit.deadline(savedAt: nil, savedSeconds: 8, toastAt: nil, toastSeconds: 5))
        XCTAssertEqual(UndoCapsuleFit.deadline(savedAt: t0, savedSeconds: 8, toastAt: nil, toastSeconds: 5), t0.addingTimeInterval(8))
        XCTAssertEqual(UndoCapsuleFit.deadline(savedAt: t0, savedSeconds: 8, toastAt: t0.addingTimeInterval(6), toastSeconds: 5),
                       t0.addingTimeInterval(11), "the later of the two")
        XCTAssertTrue(UndoCapsuleFit.ticks(deadline: t0.addingTimeInterval(8), now: t0))
        XCTAssertFalse(UndoCapsuleFit.ticks(deadline: t0.addingTimeInterval(8), now: t0.addingTimeInterval(8)))
        XCTAssertFalse(UndoCapsuleFit.ticks(deadline: nil, now: t0))
    }
}
