import XCTest
import SwiftData
@testable import Lull

/// LUL-81: the bottle follow-up card on Home. When a bottle is logged as finished, Home asks "How did the 4:10 bottle go?" for 20 minutes
/// (gone earlier once answered or when the next feed starts; never for a bottle saved with "They didn't finish" on). Took it all and
/// Took less (at least half) are quiet facts; Took less (under half) and Didn't take it re-plan. The first answer wins for everyone.
@MainActor final class Lul81BottleFollowUpTests: XCTestCase {
    var cal: Calendar = { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }()
    var now = Date()
    var containers: [ModelContainer] = []

    override func setUp() async throws {
        now = cal.date(from: DateComponents(year: 2026, month: 12, day: 8, hour: 16, minute: 14))!
        Fmt.use24hOverride = false
    }
    override func tearDown() async throws { Fmt.use24hOverride = nil }
    func m(_ x: Double) -> TimeInterval { x * 60 }

    /// A bottle logged at 4:10, `ago` minutes before now when given.
    func bottle(id: String = "b0000000-0000-4000-8000-000000000081", at: Date? = nil, offered: Double = 120, taken: Double = 120,
                milk: String = "formula", followUp: String? = nil) -> EventDTO {
        let t = at ?? cal.date(from: DateComponents(year: 2026, month: 12, day: 8, hour: 16, minute: 10))!
        var p: [String: JSONValue] = ["milk": .string(milk), "offeredMl": .number(offered), "takenMl": .number(taken)]
        if let followUp { p["followUp"] = .string(followUp) }
        return EventDTO(id: id, type: EventKind.bottle, start: t, end: t, payload: p, updatedAt: t)
    }
    func breast(start: Date, end: Date?) -> EventDTO {
        EventDTO(id: "b0000000-0000-4000-8000-000000000082", type: EventKind.breast, start: start, end: end, payload: ["sides": ["left"]], updatedAt: start)
    }

    // MARK: Show / hide

    func testAFreshFinishedBottleIsAskedAbout() {
        let b = bottle()
        XCTAssertEqual(BottleFollowUp.bottle(events: [b], now: now)?.id, b.id)
    }

    func testItStaysTwentyMinutesThenGoes() {
        let b = bottle()
        XCTAssertNotNil(BottleFollowUp.bottle(events: [b], now: b.start.addingTimeInterval(m(19.9))))
        XCTAssertNil(BottleFollowUp.bottle(events: [b], now: b.start.addingTimeInterval(m(20))), "20 min: gone")
        XCTAssertNil(BottleFollowUp.bottle(events: [b], now: b.start.addingTimeInterval(m(45))))
    }

    func testABottleLoggedAheadOfNowIsNotAskedYet() {
        let b = bottle()
        XCTAssertNil(BottleFollowUp.bottle(events: [b], now: b.start.addingTimeInterval(-m(1))))
    }

    func testATimedBottleCountsFromItsEnd() {
        var b = bottle(); b.end = b.start.addingTimeInterval(m(15))
        XCTAssertNil(BottleFollowUp.bottle(events: [b], now: b.start.addingTimeInterval(m(10))), "still going")
        XCTAssertNotNil(BottleFollowUp.bottle(events: [b], now: b.start.addingTimeInterval(m(30))), "15 min after its end")
        XCTAssertNil(BottleFollowUp.bottle(events: [b], now: b.start.addingTimeInterval(m(35))))
        var open = bottle(); open.end = nil
        XCTAssertNil(BottleFollowUp.bottle(events: [open], now: now), "a running bottle is not finished yet")
    }

    func testNotShownWhenSavedWithDidntFinishOn() {
        XCTAssertNil(BottleFollowUp.bottle(events: [bottle(offered: 150, taken: 120)], now: now))
        XCTAssertTrue(BottleFollowUp.didntFinish(bottle(offered: 150, taken: 120)))
        XCTAssertFalse(BottleFollowUp.didntFinish(bottle()))
    }

    func testGoneOnceAnsweredHereOrOnAnotherPhone() {
        for a in ["all", "less", "none"] {
            XCTAssertNil(BottleFollowUp.bottle(events: [bottle(followUp: a)], now: now), a)
        }
    }

    func testGoneWhenTheNextFeedStarts() {
        let b = bottle()
        XCTAssertNil(BottleFollowUp.bottle(events: [b, breast(start: b.start.addingTimeInterval(m(2)), end: nil)], now: now), "a running breast feed")
        let next = bottle(id: "b0000000-0000-4000-8000-000000000083", at: b.start.addingTimeInterval(m(3)))
        XCTAssertEqual(BottleFollowUp.bottle(events: [b, next], now: now)?.id, next.id, "the newer bottle is the one asked about")
        let earlier = breast(start: b.start.addingTimeInterval(-m(40)), end: b.start.addingTimeInterval(-m(20)))
        XCTAssertEqual(BottleFollowUp.bottle(events: [b, earlier], now: now)?.id, b.id, "an earlier feed does not hide it")
    }

    func testADeletedBottleIsNotAskedAbout() {
        var b = bottle(); b.deleted = true
        XCTAssertNil(BottleFollowUp.bottle(events: [b], now: now))
    }

    // MARK: Words

    func testTheTitleAndDetail() {
        let b = bottle()
        XCTAssertEqual(BottleFollowUp.title(b, calendar: cal), "How did the 4:10 bottle go?")
        XCTAssertEqual(BottleFollowUp.detail(b, unit: .ml), "120 ml formula")
        XCTAssertEqual(BottleFollowUp.detail(bottle(offered: 90, taken: 90, milk: "breast_milk"), unit: .ml), "90 ml breast milk")
        XCTAssertEqual(BottleFollowUp.detail(BottleFollowUp.answered(b, .none), unit: .ml), "120 ml formula", "the bottle as given, not what was taken")
        XCTAssertEqual(BottleFollowUp.detail(BottleFollowUp.answered(b, .less, offered: 150, took: 90), unit: .ml), "150 ml formula")
        Fmt.use24hOverride = true
        XCTAssertEqual(BottleFollowUp.title(b, calendar: cal), "How did the 16:10 bottle go?")
    }

    func testTheMovedLine() {
        let next = cal.date(from: DateComponents(year: 2026, month: 12, day: 8, hour: 15, minute: 10))!
        XCTAssertEqual(BottleFollowUp.movedText(next: next, calendar: cal), "Got it. Next feed moved to ~3:10")
        XCTAssertEqual(BottleFollowUp.movedText(next: nil, calendar: cal), "Got it. The plan is updated.")
    }

    // MARK: The answers

    func testTookItAllKeepsTheAmountsAndIsQuiet() {
        let e = BottleFollowUp.answered(bottle(), .all)
        XCTAssertEqual(e.payload["followUp"], "all")
        XCTAssertEqual(e.payload["offeredMl"], .number(120))
        XCTAssertEqual(e.payload["takenMl"], .number(120))
        XCTAssertFalse(BottleFollowUp.replans(e))
        XCTAssertNil(MockAPIClient.validate(e))
    }

    func testTookLessSetsBothAndTurnsDidntFinishOn() {
        let e = BottleFollowUp.answered(bottle(), .less, offered: 150, took: 90)
        XCTAssertEqual(e.payload["followUp"], "less")
        XCTAssertEqual(e.payload["offeredMl"], .number(150))
        XCTAssertEqual(e.payload["takenMl"], .number(90))
        XCTAssertTrue(BottleFollowUp.didntFinish(e))
        XCTAssertNil(MockAPIClient.validate(e))
    }

    func testDidntTakeItIsZeroAndReplans() {
        let e = BottleFollowUp.answered(bottle(), .none)
        XCTAssertEqual(e.payload["followUp"], "none")
        XCTAssertEqual(e.payload["offeredMl"], .number(120))
        XCTAssertEqual(e.payload["takenMl"], .number(0))
        XCTAssertTrue(BottleFollowUp.replans(e))
    }

    func testTheReplanThresholdIsHalfOfOffered() {
        XCTAssertFalse(BottleFollowUp.replans(offered: 120, taken: 120))
        XCTAssertFalse(BottleFollowUp.replans(offered: 120, taken: 60), "exactly half: quiet")
        XCTAssertTrue(BottleFollowUp.replans(offered: 120, taken: 55), "under half: re-plan")
        XCTAssertTrue(BottleFollowUp.replans(offered: 120, taken: 0))
        XCTAssertFalse(BottleFollowUp.replans(offered: 125, taken: 62.5))
        XCTAssertTrue(BottleFollowUp.replans(offered: 125, taken: 62))
    }

    // MARK: The Took less editor

    func testTheEditorOpensWithTheLoggedAmountInBoth() {
        let d = TookLessDraft(event: bottle())
        XCTAssertEqual(d.offered, 120)
        XCTAssertEqual(d.took, 120)
        XCTAssertFalse(d.canSave, "Save is off until Took is under Offered")
    }

    func testTookCannotGoAboveOffered() {
        var d = TookLessDraft(event: bottle())
        d.stepTook(by: 5, unit: .ml)
        XCTAssertEqual(d.took, 120, "already at Offered")
        d.stepTook(by: -5, unit: .ml)
        XCTAssertEqual(d.took, 115)
        XCTAssertTrue(d.canSave)
        d.stepOffered(by: -10, unit: .ml)
        XCTAssertEqual(d.offered, 110)
        XCTAssertEqual(d.took, 110, "lowering Offered pulls Took down with it")
        XCTAssertFalse(d.canSave)
        d.stepOffered(by: 30, unit: .ml)
        XCTAssertEqual(d.offered, 140)
        XCTAssertEqual(d.took, 110)
        XCTAssertTrue(d.canSave)
    }

    func testTookStopsAtZero() {
        var d = TookLessDraft(event: bottle(offered: 10, taken: 10))
        d.stepTook(by: -5, unit: .ml); d.stepTook(by: -5, unit: .ml); d.stepTook(by: -5, unit: .ml)
        XCTAssertEqual(d.took, 0)
    }

    // MARK: The store

    func makeStore() throws -> (AppStore, MockAPIClient) {
        let mock = MockAPIClient(clock: { self.now }, seed: false)
        mock.calendar = cal
        let c = try LullSchema.container(inMemory: true); containers.append(c)
        let session = SessionStore(useKeychain: false); session.token = "t1"
        return (AppStore(api: mock, context: c.mainContext, session: session, clock: { self.now }, calendar: cal), mock)
    }

    func testTheStoreAsksAboutAFreshBottle() async throws {
        let (store, mock) = try makeStore()
        mock.serverUpsert(bottle())
        await store.refresh()
        XCTAssertEqual(store.bottleFollowUp(now: now)?.phase, .asking)
        XCTAssertEqual(store.bottleFollowUp(now: now)?.event.id, bottle().id)
    }

    func testTookItAllSaysNotedThenFoldsAfterTwoSeconds() async throws {
        let (store, mock) = try makeStore()
        mock.serverUpsert(bottle())
        await store.refresh()
        store.answerBottle(bottle(), .all)
        await store.flush()
        XCTAssertEqual(mock.patchRequests.last?.payload["followUp"], "all")
        XCTAssertEqual(store.bottleFollowUp(now: now)?.phase, .noted)
        XCTAssertNil(store.bottleFollowUp(now: now.addingTimeInterval(2)), "folds away after 2 s")
        XCTAssertNotNil(store.visibleSaved(now: now)?.canUndo, "an Undo")
    }

    func testFirstAnswerWinsOnThisPhone() async throws {
        let (store, mock) = try makeStore()
        // another phone answered first: its answer synced here
        mock.serverUpsert(bottle(followUp: "all"))
        await store.refresh()
        XCTAssertNil(store.bottleFollowUp(now: now))
        let before = mock.patchRequests.count
        store.answerBottle(bottle(), .none)
        await store.flush()
        XCTAssertEqual(mock.patchRequests.count, before, "a late second answer is not sent")
        XCTAssertEqual(store.event(id: bottle().id)?.payload["takenMl"], .number(120))
    }

    func testDidntTakeItWaitsForThePlanThenSaysTheNewTime() async throws {
        let (store, mock) = try makeStore()
        mock.serverUpsert(bottle())
        await store.refresh()
        store.answerBottle(bottle(), .none)
        XCTAssertEqual(store.bottleFollowUp(now: now)?.phase, .updating, "Updating the plan… while it waits")
        await store.flush()
        guard case .moved(let text)? = store.bottleFollowUp(now: now)?.phase else {
            return XCTFail("expected the moved line, got \(String(describing: store.bottleFollowUp(now: now)?.phase))")
        }
        XCTAssertTrue(text.hasPrefix("Got it. Next feed moved to ~"), text)
        XCTAssertEqual(store.event(id: bottle().id)?.payload["takenMl"], .number(0))
    }

    func testUndoPutsTheBottleBackAndAsksAgain() async throws {
        let (store, mock) = try makeStore()
        mock.serverUpsert(bottle())
        await store.refresh()
        store.answerBottle(bottle(), .less, offered: 120, took: 40)
        await store.flush()
        XCTAssertEqual(store.event(id: bottle().id)?.payload["takenMl"], .number(40))
        store.undoLastSaved()
        await store.flush()
        let back = try XCTUnwrap(store.event(id: bottle().id))
        XCTAssertNil(back.payload["followUp"])
        XCTAssertEqual(back.payload["takenMl"], .number(120))
        XCTAssertEqual(back.payload["offeredMl"], .number(120))
        XCTAssertEqual(store.bottleFollowUp(now: now)?.phase, .asking, "asked again")
        XCTAssertNil(mock.events[bottle().id]?.payload["followUp"], "the server has it back as logged")
    }
}
