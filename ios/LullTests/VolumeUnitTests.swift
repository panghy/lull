import XCTest
@testable import Lull

/// LUL-34: the shared ml / oz helper. Events stay whole millilitres; the unit only changes how a volume reads and steps.
final class VolumeUnitTests: XCTestCase {
    func testTheConstantAndTheCases() {
        XCTAssertEqual(VolumeUnit.mlPerOz, 29.5735)
        XCTAssertEqual(VolumeUnit.allCases, [.ml, .oz])
        XCTAssertEqual(VolumeUnit.ml.rawValue, "ml"); XCTAssertEqual(VolumeUnit.oz.rawValue, "oz")
    }

    func testEveryHalfOunceFromZeroTo34RoundTripsLosslessly() {
        for halves in 0...68 {
            let oz = Double(halves) / 2
            let ml = VolumeUnit.toMl(oz: oz)
            XCTAssertEqual(VolumeUnit.fromMl(Double(ml)), oz, "\(oz) oz -> \(ml) ml -> back")
            XCTAssertLessThanOrEqual(ml, 1007)
        }
        XCTAssertEqual(VolumeUnit.toMl(oz: 34), 1005)
        XCTAssertEqual(VolumeUnit.toMl(oz: 4), 118); XCTAssertEqual(VolumeUnit.toMl(oz: 4.5), 133); XCTAssertEqual(VolumeUnit.toMl(oz: 5), 148)
    }

    func testFromMlRoundsToATenthOfAnOunce() {
        XCTAssertEqual(VolumeUnit.fromMl(120), 4.1); XCTAssertEqual(VolumeUnit.fromMl(118), 4.0); XCTAssertEqual(VolumeUnit.fromMl(0), 0)
    }

    func testFormatDropsATrailingPointZero() {
        XCTAssertEqual(VolumeUnit.oz.format(118), "4 oz"); XCTAssertEqual(VolumeUnit.oz.format(133), "4.5 oz")
        XCTAssertEqual(VolumeUnit.oz.format(120), "4.1 oz"); XCTAssertEqual(VolumeUnit.oz.format(0), "0 oz")
        XCTAssertEqual(VolumeUnit.oz.format(118.4), "4 oz")
        XCTAssertEqual(VolumeUnit.ml.format(120), "120 ml"); XCTAssertEqual(VolumeUnit.ml.format(119.6), "120 ml")
        XCTAssertEqual(VolumeUnit.oz.number(133), "4.5"); XCTAssertEqual(VolumeUnit.ml.number(133), "133")
        XCTAssertEqual(VolumeUnit.oz.symbol, "oz")
    }

    func testRangesCollapseWhenBothEndsReadTheSame() {
        XCTAssertEqual(VolumeUnit.ml.formatRange(110, 130), "110–130 ml")
        XCTAssertEqual(VolumeUnit.oz.formatRange(118, 133), "4–4.5 oz")
        XCTAssertEqual(VolumeUnit.oz.formatRange(118, 119), "4 oz")
        XCTAssertEqual(VolumeUnit.ml.formatRange(120, 120), "120 ml")
    }

    func testSpokenForVoiceOver() {
        XCTAssertEqual(VolumeUnit.oz.spoken(133), "4.5 fluid ounces")
        XCTAssertEqual(VolumeUnit.oz.spoken(30), "1 fluid ounce")
        XCTAssertEqual(VolumeUnit.ml.spoken(120), "120 millilitres")
        XCTAssertEqual(VolumeUnit.ml.spoken(1), "1 millilitre")
    }

    func testMlSteppingKeepsTheFiveMlGridAndTheBounds() {
        XCTAssertEqual(VolumeUnit.ml.stepped(120, by: 5), 125); XCTAssertEqual(VolumeUnit.ml.stepped(120, by: -5), 115)
        XCTAssertEqual(VolumeUnit.ml.stepped(0, by: -5), 0); XCTAssertEqual(VolumeUnit.ml.stepped(1000, by: 5), 1000)
        XCTAssertEqual(VolumeUnit.ml.stepMl, 5); XCTAssertEqual(VolumeUnit.ml.stepDeltas, [-5, 5])
    }

    func testOunceSteppingSnapsToTheHalfOunceGrid() {
        XCTAssertEqual(VolumeUnit.oz.stepped(118, by: 0.5), 133); XCTAssertEqual(VolumeUnit.oz.stepped(118, by: 1), 148)
        XCTAssertEqual(VolumeUnit.oz.stepped(118, by: -1), 89); XCTAssertEqual(VolumeUnit.oz.stepped(118, by: -0.5), 104)
        XCTAssertEqual(VolumeUnit.oz.stepped(120, by: 0.5), 133, "an off-grid 120 ml (4.06 oz) steps from 4 oz")
        XCTAssertEqual(VolumeUnit.oz.snapped(120), 118)
        XCTAssertEqual(VolumeUnit.oz.stepDeltas, [-1, -0.5, 0.5, 1]); XCTAssertEqual(VolumeUnit.oz.stepMl, 15)
        // walking up and down never leaves the grid
        var ml = 0
        for _ in 0..<70 { ml = VolumeUnit.oz.stepped(ml, by: 0.5) }
        XCTAssertEqual(ml, 991, "34 oz is 1005 ml, over the 1000 ml the server takes: the top is 33.5 oz")
        XCTAssertEqual(VolumeUnit.oz.stepped(991, by: 1), 991); XCTAssertEqual(VolumeUnit.ml.stepped(1000, by: 5), 1000)
        XCTAssertEqual(VolumeUnit.oz.stepped(15, by: -1), 0); XCTAssertEqual(VolumeUnit.oz.stepped(0, by: -0.5), 0)
    }

    func testTheWatchTopIsClampedBackToAHalfOunceThatFits() {
        // 17 oz = 503 ml is over the Watch's 500 ml: it stops at 16.5 oz = 488 ml
        XCTAssertEqual(VolumeUnit.oz.stepped(488, by: 0.5, maxMl: 500), 488)
        XCTAssertEqual(VolumeUnit.oz.stepped(473, by: 0.5, maxMl: 500), 488)
        XCTAssertEqual(VolumeUnit.oz.stepped(473, by: 1, maxMl: 500), 488)
        XCTAssertEqual(VolumeUnit.oz.snapped(500, maxMl: 500), 488)
    }

    func testPresetsAndPlannedAmounts() {
        XCTAssertEqual(VolumeUnit.ml.presetsMl, [60, 90, 120, 150])
        XCTAssertEqual(VolumeUnit.oz.presetsMl, [59, 89, 118, 148, 177])
        XCTAssertEqual(VolumeUnit.oz.presetsMl.map { VolumeUnit.oz.format($0) }, ["2 oz", "3 oz", "4 oz", "5 oz", "6 oz"])
        XCTAssertEqual(VolumeUnit.ml.plannedAmountMl(min: 110, max: 130), 120)
        XCTAssertEqual(VolumeUnit.oz.plannedAmountMl(min: 110, max: 130), 118, "120 ml would read 4.1 oz")
        XCTAssertEqual(VolumeUnit.oz.plannedAmountMl(min: 125, max: 145), 133)
    }

    func testParseIsStrictAndCodableIsAString() throws {
        XCTAssertEqual(VolumeUnit.parse("oz"), .oz); XCTAssertEqual(VolumeUnit.parse("ml"), .ml)
        XCTAssertNil(VolumeUnit.parse("OZ")); XCTAssertNil(VolumeUnit.parse("cups")); XCTAssertNil(VolumeUnit.parse(nil))
        XCTAssertEqual(String(data: try JSONEncoder().encode(["u": VolumeUnit.oz]), encoding: .utf8), #"{"u":"oz"}"#)
    }

    func testLocaleDefaultIsOuncesOnlyForTheUS() {
        XCTAssertEqual(VolumeUnit.forLocale(Locale(identifier: "en_US")), .oz)
        XCTAssertEqual(VolumeUnit.forLocale(Locale(identifier: "en_GB")), .ml)
        XCTAssertEqual(VolumeUnit.forLocale(Locale(identifier: "fr_FR")), .ml)
    }
}
