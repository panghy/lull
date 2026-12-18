import XCTest
@testable import LullWatch

/// LUL-34 on the Watch: the unit arrives strictly in the applicationContext and in `/api/sync`, steps in half ounces, reads in History,
/// the Bottle tile and the Undo pill, and goes back to ml when the Watch is wiped. The complication stays free of any volume.
@MainActor final class Lul34WatchVolumeUnitTests: XCTestCase {
    let now = Fixture.now
    private func awake() -> WatchNowState { WatchNowState.compute(events: [], plan: nil, now: now) }
    private func snap(ml: Int = 118, unit: VolumeUnit? = .oz) -> WatchSnapshot {
        var s = Fixture.snapshot(); s.lastMl = ml; s.lastMilk = "formula"; s.volumeUnit = unit; return s
    }
    private func ids() -> () -> String { var n = 0; return { n += 1; return "id-\(n)" } }
    private func bottle(_ ml: Double) -> EventDTO {
        EventDTO(id: "b1", type: EventKind.bottle, start: now, end: now, payload: ["takenMl": .number(ml), "offeredMl": .number(ml)], source: "tap", updatedAt: now)
    }

    // MARK: Hints

    func testTheContextUnitIsParsedStrictly() {
        XCTAssertEqual(WatchHints(["volumeUnit": "oz"]).volumeUnit, .oz)
        XCTAssertEqual(WatchHints(["volumeUnit": "ml"]).volumeUnit, .ml)
        XCTAssertNil(WatchHints(["volumeUnit": "OZ"]).volumeUnit); XCTAssertNil(WatchHints(["volumeUnit": 5]).volumeUnit)
        XCTAssertNil(WatchHints(["lastMl": 120]).volumeUnit, "a context without it changes nothing")
    }

    func testHintsSetTheUnitAndAnAbsentOneKeepsIt() {
        let store = Fixture.store()
        XCTAssertEqual(store.snapshot.unit, .ml)
        store.applyHints(WatchHints(volumeUnit: .oz)); XCTAssertEqual(store.snapshot.unit, .oz)
        store.applyHints(WatchHints(lastMl: 90)); XCTAssertEqual(store.snapshot.unit, .oz)
        store.applyHints(WatchHints(volumeUnit: .ml)); XCTAssertEqual(store.snapshot.unit, .ml)
    }

    func testAWipeGoesBackToMillilitres() {
        let store = Fixture.store()
        store.applyHints(WatchHints(volumeUnit: .oz))
        store.wipeEverything()
        XCTAssertEqual(store.snapshot.unit, .ml); XCTAssertNil(store.snapshot.volumeUnit)
        let store2 = Fixture.store()
        store2.applyHints(WatchHints(volumeUnit: .oz))
        store2.applyHints(WatchHints(signedIn: false))
        XCTAssertEqual(store2.snapshot.unit, .ml, "the iPhone's sign-out context wipes it too")
    }

    func testASnapshotSavedBeforeTheUnitStillLoads() throws {
        let json = #"{"babies":[],"events":{},"plans":{},"cursors":{},"lastMl":120,"lastMilk":"formula","lastLocation":"crib"}"#
        let s = try LullJSON.decoder.decode(WatchSnapshot.self, from: Data(json.utf8))
        XCTAssertNil(s.volumeUnit); XCTAssertEqual(s.unit, .ml)
    }

    // MARK: Standalone sync

    func testTheSyncAnswerKeepsAStandaloneWatchInStep() throws {
        let body = #"{"family":{"id":"f1","timeZone":"UTC","volumeUnit":"oz"},"events":[],"cursor":"0","hasMore":false}"#
        let r = try LullJSON.decoder.decode(WatchAPIClient.SyncResult.self, from: Data(body.utf8))
        XCTAssertEqual(r.family?.volumeUnit, "oz")
        let older = try LullJSON.decoder.decode(WatchAPIClient.SyncResult.self, from: Data(#"{"family":{"id":"f1","timeZone":"UTC"},"events":[],"cursor":"0","hasMore":false}"#.utf8))
        XCTAssertNil(older.family?.volumeUnit)
    }

    // MARK: Quick log and the sheet

    func testOunceRangeAndStepsAreHalfOunces() {
        XCTAssertEqual(WatchQuickLog.bottleRange(.ml), 5...500)
        XCTAssertEqual(WatchQuickLog.bottleRange(.oz), 15...488, "0.5 oz to 16.5 oz: 17 oz would pass the 500 ml ceiling")
        XCTAssertEqual(WatchQuickLog.steppedBottle(118, direction: 1, unit: .oz), 133)
        XCTAssertEqual(WatchQuickLog.steppedBottle(118, direction: -1, unit: .oz), 104)
        XCTAssertEqual(WatchQuickLog.steppedBottle(15, direction: -1, unit: .oz), 15, "the floor is 0.5 oz")
        XCTAssertEqual(WatchQuickLog.steppedBottle(488, direction: 1, unit: .oz), 488, "17 oz is 503 ml: the top is 16.5 oz")
        XCTAssertEqual(WatchQuickLog.steppedBottle(120, direction: 1, unit: .ml), 125)
        XCTAssertEqual(WatchQuickLog.steppedBottle(500, direction: 1, unit: .ml), 500)
        XCTAssertEqual(WatchQuickLog.steppedBottle(120, by: 1), 125, "the old stepper is unchanged")
    }

    func testTheSheetOpensOnTheLastAmountOnTheUnitsGrid() {
        XCTAssertEqual(WatchQuickLog.initialBottleMl(snap(ml: 120, unit: .oz)), 118)
        XCTAssertEqual(WatchQuickLog.initialBottleMl(snap(ml: 122, unit: .ml)), 120)
        XCTAssertEqual(WatchQuickLog.initialBottleMl(snap(ml: 900, unit: .oz)), 488)
        XCTAssertEqual(WatchQuickLog.initialBottleMl(snap(ml: 0, unit: .oz)), 15)
    }

    func testTheBottleTileAndTheUndoPillReadInOunces() throws {
        let slots = WatchQuickLog.slots(for: awake(), snapshot: snap(ml: 120), now: now)
        XCTAssertEqual(slots.first { $0.title == "Bottle" }?.subtitle, "4 oz", "120 ml is shown, and logged, as 4 oz")
        XCTAssertEqual(WatchQuickLog.slots(for: awake(), snapshot: snap(ml: 120, unit: .ml), now: now).first { $0.title == "Bottle" }?.subtitle, "120 ml")
        let p = try XCTUnwrap(WatchQuickLog.plan(.bottle, now: now, state: awake(), snapshot: snap(ml: 120), newId: ids()))
        guard case .upsert(let e) = p.ops[0] else { return XCTFail() }
        XCTAssertEqual(e.payload["takenMl"], 118); XCTAssertEqual(e.payload["offeredMl"], 118)
        XCTAssertEqual(p.detail, "4 oz")
        let custom = try XCTUnwrap(WatchQuickLog.plan(.bottleCustom(ml: 133, milk: "formula"), now: now, state: awake(), snapshot: snap(), newId: ids()))
        XCTAssertEqual(custom.detail, "4.5 oz")
        guard case .upsert(let c) = custom.ops[0] else { return XCTFail() }
        XCTAssertEqual(c.payload["takenMl"], 133, "whole ml on the wire")
    }

    func testHistoryReadsBottleInTheUnit() {
        XCTAssertEqual(WatchEventText.title(bottle(118), unit: .oz), "Bottle · 4 oz")
        XCTAssertEqual(WatchEventText.title(bottle(133), unit: .oz), "Bottle · 4.5 oz")
        XCTAssertEqual(WatchEventText.title(bottle(120)), "Bottle · 120 ml")
        XCTAssertEqual(WatchEventText.title(bottle(120), unit: .ml), "Bottle · 120 ml")
    }

    func testAMillilitreFamilyIsUnchanged() throws {
        let p = try XCTUnwrap(WatchQuickLog.plan(.bottle, now: now, state: awake(), snapshot: snap(ml: 150, unit: nil), newId: ids()))
        guard case .upsert(let e) = p.ops[0] else { return XCTFail() }
        XCTAssertEqual(e.payload["takenMl"], 150); XCTAssertEqual(p.detail, "150 ml")
    }

    /// R2: the crown stops on 16.5 oz (488 ml), never 16.9.
    func testTheOunceCrownStopsAtSixteenAndAHalf() {
        XCTAssertEqual(WatchQuickLog.bottleMaxOz, 16.5)
        XCTAssertEqual(WatchQuickLog.bottleRange(.oz).upperBound, 488)
        XCTAssertEqual(WatchQuickLog.bottleRange(.ml).upperBound, 500)
        XCTAssertEqual(WatchQuickLog.steppedBottle(488, direction: 1, unit: .oz), 488)
        XCTAssertEqual(WatchQuickLog.steppedBottle(473, direction: 1, unit: .oz), 488)
    }
}
