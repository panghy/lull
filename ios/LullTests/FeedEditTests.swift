import XCTest
import SwiftData
@testable import Lull

/// Editing a feed from History (or the ring's feed dots): every field a feed carries round-trips into the PATCH.
@MainActor final class FeedEditTests: XCTestCase {
    var cal: Calendar = { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }()
    var now = Date()
    var containers: [ModelContainer] = []

    override func setUp() async throws {
        now = cal.date(from: DateComponents(year: 2026, month: 12, day: 8, hour: 14, minute: 10))!
    }
    func min(_ m: Double) -> TimeInterval { m * 60 }

    func bottle() -> EventDTO {
        EventDTO(id: "b0000000-0000-4000-8000-000000000001", type: EventKind.bottle, start: now.addingTimeInterval(-min(60)), end: now.addingTimeInterval(-min(60)),
                 payload: ["milk": "formula", "offeredMl": 150, "takenMl": 120], updatedAt: now.addingTimeInterval(-min(60)))
    }
    func breast() -> EventDTO {
        let s = now.addingTimeInterval(-min(90))
        return EventDTO(id: "b0000000-0000-4000-8000-000000000002", type: EventKind.breast, start: s, end: s.addingTimeInterval(min(25)),
                        payload: ["sides": ["right", "left"], "activeSeconds": 1020, "sideSeconds": ["left": 600, "right": 420]], updatedAt: s)
    }

    // MARK: Bottle

    func testABottleOpensWithItsAmountsAndMilk() {
        let d = EventDraft(event: bottle())
        XCTAssertEqual(d.ml, "120")
        XCTAssertEqual(d.offered, "150")
        XCTAssertTrue(d.unfinished, "offered more than taken")
        XCTAssertEqual(d.milk, "formula")
    }

    func testEveryBottleFieldGoesIntoThePayload() {
        var d = EventDraft(event: bottle())
        d.ml = "125"; d.offered = "160"; d.milk = "breast milk"
        d.moveStart(to: now.addingTimeInterval(-min(45)))
        let e = d.event(id: bottle().id)
        XCTAssertEqual(e.payload["takenMl"], .number(125))
        XCTAssertEqual(e.payload["offeredMl"], .number(160))
        XCTAssertEqual(e.payload["milk"], "breast_milk")
        XCTAssertEqual(e.start, now.addingTimeInterval(-min(45)))
        XCTAssertEqual(e.end, e.start, "a bottle stays instant")
        XCTAssertNil(MockAPIClient.validate(e), "the server takes it")
    }

    func testFinishingTheBottleMakesOfferedEqualTaken() {
        var d = EventDraft(event: bottle())
        d.unfinished = false
        XCTAssertEqual(d.event().payload["offeredMl"], .number(120))
        XCTAssertEqual(d.event().payload["takenMl"], .number(120))
    }

    func testOfferedLessThanTakenIsRefusedPlainly() {
        var d = EventDraft(event: bottle())
        d.offered = "100"
        XCTAssertEqual(d.validationError(now: now, events: []), "Offered is less than what was taken.")
        d.offered = "abc"
        XCTAssertEqual(d.validationError(now: now, events: []), "The amount must be a number from 0 to 1000 ml.")
    }

    func testTheStepperMovesBy5Ml() {
        var d = EventDraft(event: bottle())
        d.stepTaken(by: 1); XCTAssertEqual(d.ml, "125")
        d.stepTaken(by: -2); XCTAssertEqual(d.ml, "115")
        d.stepOffered(by: 1); XCTAssertEqual(d.offered, "155")
        d.ml = "90.5"; d.stepTaken(by: 1); XCTAssertEqual(d.ml, "95", "an odd amount snaps to the 5 ml grid")
    }

    // MARK: Breast

    func testABreastFeedOpensWithItsSidesMinutesAndPause() {
        let d = EventDraft(event: breast())
        XCTAssertEqual(d.side, "both")
        XCTAssertEqual(d.endedOn, "left", "the last side in the list is where it ended")
        XCTAssertEqual(d.sideMinutes, ["left": 10, "right": 7])
        XCTAssertEqual(d.feedingMinutes, 17)
        XCTAssertEqual(d.pausedMinutes, 8, "25 min long, 17 feeding")
    }

    func testEveryBreastFieldGoesIntoThePayload() {
        var d = EventDraft(event: breast())
        d.endedOn = "right"
        d.sideMinutes["left"] = 12
        d.end = d.start.addingTimeInterval(min(30))
        let e = d.event(id: breast().id)
        XCTAssertEqual(e.payload["sides"], .array(["left", "right"]), "it ended on the right: right goes last")
        XCTAssertEqual(e.payload["sideSeconds"], .object(["left": .number(720), "right": .number(420)]))
        XCTAssertEqual(e.payload["activeSeconds"], .number(1140))
        XCTAssertEqual(e.end, d.start.addingTimeInterval(min(30)))
        XCTAssertEqual(d.pausedMinutes, 11)
        XCTAssertNil(MockAPIClient.validate(e))
    }

    /// Opening a breast feed rounds its seconds to minutes for the steppers; saving must not write that rounding back.
    func odd() -> EventDTO {
        let s = now.addingTimeInterval(-min(90))
        return EventDTO(id: "b0000000-0000-4000-8000-000000000003", type: EventKind.breast, start: s, end: s.addingTimeInterval(min(20)),
                        payload: ["sides": ["left", "right"], "activeSeconds": 802, "sideSeconds": ["left": 437, "right": 365]], updatedAt: s)
    }

    func testMovingOnlyTheTimeKeepsTheSecondsPerSide() {
        var d = EventDraft(event: odd())
        d.moveStart(to: odd().start.addingTimeInterval(-min(5)))
        let p = d.event(id: odd().id).payload
        XCTAssertEqual(p["sideSeconds"], .object(["left": .number(437), "right": .number(365)]))
        XCTAssertEqual(p["activeSeconds"], .number(802), "untouched, as the server had it")
    }

    func testChangingOneSidesMinutesKeepsTheOtherSidesSeconds() {
        var d = EventDraft(event: odd())
        XCTAssertEqual(d.sideMinutes, ["left": 7, "right": 6])
        d.stepMinutes("left", by: 1)
        let p = d.event(id: odd().id).payload
        XCTAssertEqual(p["sideSeconds"], .object(["left": .number(480), "right": .number(365)]))
        XCTAssertEqual(p["activeSeconds"], .number(845), "the sum of what is sent")
    }

    func testSteppingAwayAndBackKeepsTheSeconds() {
        var d = EventDraft(event: odd())
        d.stepMinutes("right", by: 1); d.stepMinutes("right", by: -1)
        XCTAssertEqual(d.event(id: odd().id).payload["sideSeconds"], .object(["left": .number(437), "right": .number(365)]))
    }

    func testDidNotFinishNeedsAnAmount() {
        var d = EventDraft(event: bottle())
        XCTAssertTrue(d.canMarkUnfinished)
        d.ml = ""
        XCTAssertFalse(d.canMarkUnfinished, "nothing to compare offered with")
        XCTAssertFalse(d.showsUnfinished, "and the switch shows off")
        d.ml = "abc"
        XCTAssertFalse(d.canMarkUnfinished)
        d.ml = "0"
        XCTAssertTrue(d.canMarkUnfinished, "offered and refused is a real bottle")
    }

    // MARK: A side without minutes

    /// A breast feed of `length` minutes on `sides`, with no minutes per side (a past feed, another phone).
    func untimed(_ sides: [String], length: Double = 25) -> EventDTO {
        let s = now.addingTimeInterval(-min(90))
        return EventDTO(id: "b0000000-0000-4000-8000-000000000004", type: EventKind.breast, start: s, end: s.addingTimeInterval(min(length)),
                        payload: ["sides": .array(sides.map { .string($0) })], updatedAt: s)
    }

    func testAddingMinutesToAnUntimedSideStartsFromWhatIsLeftOfTheFeed() {
        var d = EventDraft(event: untimed(["left"]))
        XCTAssertNil(d.sideMinutes["left"])
        XCTAssertEqual(d.suggestedMinutes("left"), 25, "one side: the whole feed")
        d.addMinutes("left")
        XCTAssertEqual(d.sideMinutes["left"], 25)

        var both = EventDraft(event: untimed(["left", "right"]))
        both.addMinutes("right")
        XCTAssertEqual(both.sideMinutes["right"], 25)
        XCTAssertEqual(both.suggestedMinutes("left"), 1, "nothing left of the feed: one minute")
        both.stepMinutes("right", by: -10)
        XCTAssertEqual(both.suggestedMinutes("left"), 10, "what the other side leaves")
    }

    func testSteppingASideToZeroMakesItUntimedAgain() {
        var d = EventDraft(event: untimed(["left"], length: 2))
        d.addMinutes("left")
        XCTAssertEqual(d.sideMinutes["left"], 2)
        d.stepMinutes("left", by: -1); d.stepMinutes("left", by: -1)
        XCTAssertNil(d.sideMinutes["left"], "back to Not timed")
        XCTAssertNil(d.event(id: untimed(["left"]).id).payload["sideSeconds"], "and none is saved")
    }

    func testOneSideDropsTheOtherSidesMinutes() {
        var d = EventDraft(event: breast())
        d.side = "left"
        let e = d.event()
        XCTAssertEqual(e.payload["sides"], .array(["left"]))
        XCTAssertEqual(e.payload["sideSeconds"], .object(["left": .number(600)]))
        XCTAssertEqual(e.payload["activeSeconds"], .number(600))
    }

    func testMinutesLongerThanTheFeedAreRefused() {
        var d = EventDraft(event: breast())
        d.sideMinutes["left"] = 30
        XCTAssertEqual(d.validationError(now: now, events: []), "The minutes on each side add up to more than the feed.")
    }

    func testAFeedWithoutMinutesGetsNoneInvented() {
        let s = now.addingTimeInterval(-min(60))
        let past = EventDTO(type: EventKind.breast, start: s, end: s.addingTimeInterval(min(20)), payload: ["sides": ["left"]], updatedAt: s)
        var d = EventDraft(event: past)
        XCTAssertEqual(d.sideMinutes, [:])
        XCTAssertNil(d.pausedMinutes)
        d.side = "both"
        let e = d.event()
        XCTAssertEqual(e.payload["sides"], .array(["left", "right"]))
        XCTAssertNil(e.payload["sideSeconds"]); XCTAssertNil(e.payload["activeSeconds"])
        d.stepMinutes("right", by: 1)
        XCTAssertEqual(d.sideMinutes, ["right": 1])
        XCTAssertNil(d.pausedMinutes, "an untimed side is not a pause")
        XCTAssertEqual(d.feedingMinutes, 1)
    }

    // MARK: Breast ↔ bottle

    func testABottleCanBecomeABreastFeedAndBack() {
        var d = EventDraft(event: bottle())
        d.setType(EventKind.breast, now: now)
        var e = d.event()
        XCTAssertEqual(e.type, EventKind.breast)
        XCTAssertNil(e.payload["milk"]); XCTAssertNil(e.payload["takenMl"]); XCTAssertNil(e.payload["offeredMl"])
        XCTAssertNotNil(e.payload["sides"])
        XCTAssertGreaterThan(try XCTUnwrap(e.end), e.start, "a breast feed has a length")
        XCTAssertNil(MockAPIClient.validate(e))
        d.setType(EventKind.bottle, now: now)
        e = d.event()
        XCTAssertNil(e.payload["sides"]); XCTAssertNil(e.payload["sideSeconds"]); XCTAssertNil(e.payload["activeSeconds"])
        XCTAssertEqual(e.end, e.start)
        XCTAssertEqual(e.payload["takenMl"], .number(120), "the amount typed before comes back")
    }

    // MARK: Saving

    func makeStore() throws -> (AppStore, MockAPIClient) {
        let mock = MockAPIClient(clock: { self.now }, seed: false)
        mock.calendar = cal
        let c = try LullSchema.container(inMemory: true); containers.append(c)
        let session = SessionStore(useKeychain: false); session.token = "t1"
        return (AppStore(api: mock, context: c.mainContext, session: session, clock: { self.now }, calendar: cal), mock)
    }

    func testSavingSendsAPatchWithEveryChangedField() async throws {
        let (store, mock) = try makeStore()
        mock.serverUpsert(breast())
        await store.refresh()
        var d = EventDraft(event: try XCTUnwrap(store.event(id: breast().id)))
        d.endedOn = "right"; d.sideMinutes["right"] = 9
        store.update(d.event(id: breast().id))
        await store.flush()
        let sent = try XCTUnwrap(mock.patchRequests.last)
        XCTAssertEqual(sent.id, breast().id)
        XCTAssertEqual(sent.payload["sides"], .array(["left", "right"]))
        XCTAssertEqual(sent.payload["sideSeconds"], .object(["left": .number(600), "right": .number(540)]))
        XCTAssertEqual(sent.payload["activeSeconds"], .number(1140))
        XCTAssertEqual(mock.events[breast().id]?.payload["activeSeconds"], .number(1140))
    }

    func testARefusedEditShowsTheServersWords() async throws {
        let (store, mock) = try makeStore()
        mock.serverUpsert(bottle())
        await store.refresh()
        mock.failOnce["patch"] = .server(400, #"{"error":{"code":"invalid_request","message":"payload.takenMl: must be a number from 0 to 1000"}}"#)
        var d = EventDraft(event: try XCTUnwrap(store.event(id: bottle().id)))
        d.ml = "130"
        store.update(d.event(id: bottle().id))
        await store.flush()
        XCTAssertEqual(store.lastError, "Lull could not save that change: payload.takenMl: must be a number from 0 to 1000")
    }
}
