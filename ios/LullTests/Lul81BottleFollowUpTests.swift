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
    }

    /// Review nit (b): a bottle with no end (bottles are instant) counts from its start.
    func testABottleWithNoEndCountsFromItsStart() {
        var b = bottle(); b.end = nil
        XCTAssertEqual(BottleFollowUp.bottle(events: [b], now: now)?.id, b.id)
        XCTAssertNil(BottleFollowUp.bottle(events: [b], now: b.start.addingTimeInterval(m(20))))
    }

    /// Review nit (c): a bottle logged late (back-filled) on this phone still gets its 20 minutes, from when it was logged here.
    func testABackFilledBottleGetsItsTwentyMinutesFromWhenItWasLogged() {
        let b = bottle(at: now.addingTimeInterval(-m(45)))
        let here: (String) -> Date? = { $0 == b.id ? self.now.addingTimeInterval(-self.m(1)) : nil }
        XCTAssertEqual(BottleFollowUp.bottle(events: [b], now: now, loggedHere: here)?.id, b.id, "logged a minute ago")
        XCTAssertNil(BottleFollowUp.bottle(events: [b], now: now.addingTimeInterval(m(19)), loggedHere: here), "20 min after it was logged")
    }

    /// Round 4 (CEO): the card's window is the bottle's end (or start), plus a log or an amount/time edit on this phone. Its last write
    /// (`updatedAt`) says nothing: a sync, a server re-save, a note edit or another phone's edit moves it.
    func testALaterWriteAloneDoesNotBringTheCardBack() {
        var b = bottle(at: now.addingTimeInterval(-m(45)))
        b.updatedAt = now.addingTimeInterval(-m(1))
        XCTAssertNil(BottleFollowUp.bottle(events: [b], now: now), "written a minute ago, not logged or edited here")
    }

    /// Review round 3, should-fix B: a later write that is not the logging (a note edit at 11:00 on an unanswered 9:00 bottle) does
    /// not bring the card back. The last write counts as when it was logged only within an hour of the bottle.
    func testANoteEditOnAnOldBottleDoesNotBringTheCardBack() {
        let nine = cal.date(from: DateComponents(year: 2026, month: 12, day: 8, hour: 9, minute: 0))!
        let eleven = cal.date(from: DateComponents(year: 2026, month: 12, day: 8, hour: 11, minute: 0))!
        var b = bottle(at: nine)
        b.payload["note"] = "spat up a little"
        b.updatedAt = eleven
        XCTAssertNil(BottleFollowUp.bottle(events: [b], now: eleven), "the note edit")
        XCTAssertNil(BottleFollowUp.bottle(events: [b], now: eleven.addingTimeInterval(m(5))))
    }

    /// Must-fix 3: a bottle with no positive amount has nothing to ask about.
    func testABottleWithNoPositiveAmountIsNotAskedAbout() {
        XCTAssertNil(BottleFollowUp.bottle(events: [bottle(offered: 0, taken: 0)], now: now))
        var none = bottle(); none.payload = ["milk": "formula"]
        XCTAssertNil(BottleFollowUp.bottle(events: [none], now: now))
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
        XCTAssertEqual(d.answer, .all, "Took = Offered: Save is Took it all")
        XCTAssertEqual(d.saveTitle, "Took it all")
    }

    /// P&D (c): Took = 0 saves as Didn't take it; anything between is Took less.
    func testTheEditorsAnswerFollowsTook() {
        var d = TookLessDraft(event: bottle(offered: 10, taken: 10))
        d.stepTook(by: -5, unit: .ml)
        XCTAssertEqual(d.answer, .less)
        XCTAssertEqual(d.saveTitle, "Save")
        d.stepTook(by: -5, unit: .ml)
        XCTAssertEqual(d.took, 0)
        XCTAssertEqual(d.answer, .none)
    }

    func testSavingTheEditorAtFullOrZeroIsTheSameAsThoseAnswers() async throws {
        let (store, mock) = try makeStore()
        mock.serverUpsert(bottle())
        await store.refresh()
        var d = TookLessDraft(event: bottle())
        d.stepTook(by: -200, unit: .ml)
        store.answerBottle(bottle(), d.answer, offered: d.offered, took: d.took)
        await store.flush()
        XCTAssertEqual(mock.patchRequests.last?.payload["followUp"], "none")
        XCTAssertEqual(mock.patchRequests.last?.payload["takenMl"], .number(0))
    }

    func testTookCannotGoAboveOffered() {
        var d = TookLessDraft(event: bottle())
        d.stepTook(by: 5, unit: .ml)
        XCTAssertEqual(d.took, 120, "already at Offered")
        d.stepTook(by: -5, unit: .ml)
        XCTAssertEqual(d.took, 115)
        XCTAssertEqual(d.answer, .less)
        d.stepOffered(by: -10, unit: .ml)
        XCTAssertEqual(d.offered, 110)
        XCTAssertEqual(d.took, 110, "lowering Offered pulls Took down with it")
        XCTAssertEqual(d.answer, .all)
        d.stepOffered(by: 30, unit: .ml)
        XCTAssertEqual(d.offered, 140)
        XCTAssertEqual(d.took, 110)
        XCTAssertEqual(d.answer, .less)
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

    /// P&D (d): the result line stays as long as the Undo (8 s), then the card goes.
    func testTookItAllSaysNotedUntilUndoExpires() async throws {
        let (store, mock) = try makeStore()
        mock.serverUpsert(bottle())
        await store.refresh()
        store.answerBottle(bottle(), .all)
        await store.flush()
        XCTAssertEqual(mock.patchRequests.last?.payload["followUp"], "all")
        XCTAssertEqual(store.bottleFollowUp(now: now)?.phase, .noted)
        XCTAssertNotNil(store.visibleSaved(now: now)?.canUndo, "an Undo")
        XCTAssertEqual(store.bottleFollowUp(now: now.addingTimeInterval(7.9))?.phase, .noted, "still there while Undo is")
        XCTAssertNotNil(store.visibleSaved(now: now.addingTimeInterval(7.9)))
        XCTAssertNil(store.visibleSaved(now: now.addingTimeInterval(8.1)))
        XCTAssertNil(store.bottleFollowUp(now: now.addingTimeInterval(8.1)), "gone with the Undo")
    }

    func testTheMovedLineStaysUntilUndoExpires() async throws {
        let (store, mock) = try makeStore()
        mock.serverUpsert(bottle())
        await store.refresh()
        store.answerBottle(bottle(), .none)
        await store.flush()
        guard case .moved? = store.bottleFollowUp(now: now.addingTimeInterval(7.9))?.phase else {
            return XCTFail("the moved line while Undo lasts")
        }
        XCTAssertNil(store.bottleFollowUp(now: now.addingTimeInterval(8.1)), "gone with the Undo")
    }

    /// Review nit (d): "Updating the plan…" ends when a plan that saw the answer arrives, even one whose rows did not change.
    func testUpdatingEndsOnPlanArrivalNotOnRowsChanging() async throws {
        let (store, mock) = try makeStore()
        mock.serverUpsert(bottle())
        await store.refresh()
        store.answerBottle(bottle(), .none)
        await store.flush()
        store.undoLastSaved()
        await store.flush()
        // the mock keeps the moved feed row: the second re-plan brings a plan with the same rows
        let rows = store.plan?.rows
        // a second later (the mock's plan is stamped with its clock; this phone's writes are stamped after its earlier ones)
        now = now.addingTimeInterval(1)
        store.answerBottle(bottle(), .none)
        XCTAssertEqual(store.bottleFollowUp(now: now)?.phase, .updating)
        await store.flush()
        XCTAssertEqual(store.plan?.rows, rows, "the same rows")
        guard case .moved? = store.bottleFollowUp(now: now)?.phase else {
            return XCTFail("expected the moved line, got \(String(describing: store.bottleFollowUp(now: now)?.phase))")
        }
    }

    /// Review nit (g): editing a bottle's amounts by hand clears its follow-up answer (it no longer says how that bottle went).
    func testEditingTheAmountsByHandClearsTheAnswer() {
        var f = EventDraft(event: BottleFollowUp.answered(bottle(), .all))
        XCTAssertEqual(f.payload["followUp"], "all", "an edit that keeps the amounts keeps the answer")
        f.ml = "90"
        XCTAssertNil(f.payload["followUp"])
        XCTAssertEqual(f.payload["takenMl"], .number(90))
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

    // MARK: Round 4 (CEO): only this phone's log or amount/time edit restarts the window

    /// A bottle at 3:29, 45 minutes before now: past its 20 minutes.
    func oldBottle() -> EventDTO { bottle(at: now.addingTimeInterval(-m(45))) }

    func testASyncThatBumpsUpdatedAtDoesNotBringTheCardBack() async throws {
        let (store, mock) = try makeStore()
        mock.serverUpsert(oldBottle())
        await store.refresh()
        XCTAssertNil(store.bottleFollowUp(now: now))
        var b = oldBottle(); b.updatedAt = now.addingTimeInterval(-m(1))   // the server re-sent it with a new updated_at
        mock.serverUpsert(b)
        await store.refresh()
        XCTAssertEqual(store.event(id: b.id)?.updatedAt, b.updatedAt, "the sync merged it")
        XCTAssertNil(store.bottleFollowUp(now: now))
    }

    func testAServerReSaveDoesNotBringTheCardBack() async throws {
        let (store, mock) = try makeStore()
        // first seen here only after a server re-save (a migration, a chat edit of another field): updated_at is now
        var b = oldBottle(); b.updatedAt = now
        mock.serverUpsert(b)
        await store.refresh()
        XCTAssertNil(store.bottleFollowUp(now: now))
    }

    func testAnotherPhonesAmountEditDoesNotBringTheCardBack() async throws {
        let (store, mock) = try makeStore()
        mock.serverUpsert(oldBottle())
        await store.refresh()
        var b = oldBottle(); b.payload["offeredMl"] = 150; b.payload["takenMl"] = 150; b.updatedAt = now.addingTimeInterval(-m(1))
        mock.serverUpsert(b)
        await store.refresh()
        XCTAssertEqual(store.event(id: b.id)?.payload["takenMl"], .number(150))
        XCTAssertNil(store.bottleFollowUp(now: now), "asked on the phone that edited it, not here")
    }

    func testANoteOnlyEditHereDoesNotBringTheCardBack() async throws {
        let (store, mock) = try makeStore()
        mock.serverUpsert(oldBottle())
        await store.refresh()
        var b = try XCTUnwrap(store.event(id: oldBottle().id)); b.payload["note"] = "spat up a little"
        store.update(b)
        await store.flush()
        XCTAssertNil(store.bottleFollowUp(now: now))
    }

    func testAMilkOnlyEditHereDoesNotBringTheCardBack() async throws {
        let (store, mock) = try makeStore()
        mock.serverUpsert(oldBottle())
        await store.refresh()
        var b = try XCTUnwrap(store.event(id: oldBottle().id)); b.payload["milk"] = "breast_milk"
        store.update(b)
        XCTAssertNil(store.bottleFollowUp(now: now))
    }

    func testAnAmountEditHereWithinTheHourAsksAgain() async throws {
        let (store, mock) = try makeStore()
        mock.serverUpsert(oldBottle())
        await store.refresh()
        XCTAssertNil(store.bottleFollowUp(now: now))
        var b = try XCTUnwrap(store.event(id: oldBottle().id)); b.payload["offeredMl"] = 150; b.payload["takenMl"] = 150
        store.update(b)
        await store.flush()
        XCTAssertEqual(store.bottleFollowUp(now: now)?.event.id, b.id, "edited here: asked for 20 minutes")
        XCTAssertNil(store.bottleFollowUp(now: now.addingTimeInterval(m(20))))
    }

    func testATimeEditHereAsksAgain() async throws {
        let (store, mock) = try makeStore()
        mock.serverUpsert(oldBottle())
        await store.refresh()
        var b = try XCTUnwrap(store.event(id: oldBottle().id))
        b.start = now.addingTimeInterval(-m(40)); b.end = b.start
        store.update(b)
        XCTAssertEqual(store.bottleFollowUp(now: now)?.event.id, b.id)
    }

    func testAnEditOfAnHourOldBottleDoesNotAsk() async throws {
        let (store, mock) = try makeStore()
        let b0 = bottle(at: now.addingTimeInterval(-m(75)))
        mock.serverUpsert(b0)
        await store.refresh()
        var b = try XCTUnwrap(store.event(id: b0.id)); b.payload["offeredMl"] = 150; b.payload["takenMl"] = 150
        store.update(b)
        XCTAssertNil(store.bottleFollowUp(now: now), "past the hour an edit is a correction")
    }

    func testABottleBackFilledHereIsAskedAbout() async throws {
        let (store, _) = try makeStore()
        let e = store.log(EventKind.bottle, start: now.addingTimeInterval(-m(45)), end: now.addingTimeInterval(-m(45)),
                          payload: ["milk": "formula", "offeredMl": 120, "takenMl": 120])
        XCTAssertEqual(store.bottleFollowUp(now: now)?.event.id, e.id, "logged here just now")
        await store.flush()
        await store.refresh()
        XCTAssertEqual(store.bottleFollowUp(now: now)?.event.id, e.id, "still, after the server's copy synced back")
        XCTAssertNil(store.bottleFollowUp(now: now.addingTimeInterval(m(20))))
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

    // MARK: Round 5 (reviewer): the editor normalises on save, so a note or milk edit must not look like an amount/time edit

    /// A bottle as chat logs it, 45 minutes ago: no end, one amount.
    func chatBottle(offeredOnly: Bool) -> EventDTO {
        let t = now.addingTimeInterval(-m(45))
        let key = offeredOnly ? "offeredMl" : "takenMl"
        return EventDTO(id: bottle().id, type: EventKind.bottle, start: t, end: nil,
                        payload: ["milk": .string("formula"), key: .number(90)], updatedAt: t)
    }

    /// An edit saved the way the editor saves it: through EventDraft, which sets end = start and fills the other amount.
    func editInEditor(_ store: AppStore, _ edit: (inout EventDraft) -> Void) async throws {
        let e = try XCTUnwrap(store.event(id: bottle().id))
        var d = EventDraft(event: e); edit(&d)
        store.update(d.event(id: e.id))
        await store.flush()
    }

    func runEditorCases(offeredOnly: Bool) async throws {
        for (name, edit, asks) in [
            ("note", { (d: inout EventDraft) in d.note = "spat up a little" }, false),
            ("milk", { (d: inout EventDraft) in d.milk = "breast milk" }, false),
            ("amount", { (d: inout EventDraft) in d.ml = "150" }, true),
        ] as [(String, (inout EventDraft) -> Void, Bool)] {
            let (store, mock) = try makeStore()
            mock.serverUpsert(chatBottle(offeredOnly: offeredOnly))
            await store.refresh()
            XCTAssertNil(store.bottleFollowUp(now: now), "\(name): past its window before the edit")
            try await editInEditor(store, edit)
            XCTAssertEqual(store.bottleFollowUp(now: now) != nil, asks, "\(name) edit of a chat-logged bottle (offeredOnly \(offeredOnly))")
        }
    }

    func testEditorEditsOfAChatBottleWithTakenOnly() async throws { try await runEditorCases(offeredOnly: false) }
    func testEditorEditsOfAChatBottleWithOfferedOnly() async throws { try await runEditorCases(offeredOnly: true) }

    // MARK: Slot order and hand-back (P&D): decision, bottle card, question card, headline; the slot never goes blank

    func makeSlotStore(decision: Bool = false, question: Bool = false) throws -> (AppStore, MockAPIClient) {
        let mock = MockAPIClient(clock: { self.now }, seed: false, decision: decision, question: question)
        mock.calendar = cal
        // a plan, so the planner's status line (the headline's fallback) comes with it
        let later = now.addingTimeInterval(m(300))
        mock.usePlan(PlanDTO(rows: [PlanRow(id: "bed", kind: PlanKind.bedtime, earliest: later, likely: later, latest: later)], dayStart: now.addingTimeInterval(-m(540)), createdAt: now))
        let c = try LullSchema.container(inMemory: true); containers.append(c)
        let session = SessionStore(useKeychain: false); session.token = "t1"
        return (AppStore(api: mock, context: c.mainContext, session: session, clock: { self.now }, calendar: cal), mock)
    }

    /// The slot at `t` (the store's clock stays; the card's own times run off `t`). A headline exists throughout, so it is never `.none`.
    func slot(_ store: AppStore, at t: TimeInterval = 0, file: StaticString = #filePath, line: UInt = #line) -> HomeSlot {
        let s = store.homeSlot(home: store.home, now: now.addingTimeInterval(t))
        XCTAssertNotEqual(s, .none, "the slot is never empty while a headline exists (+\(t) s)", file: file, line: line)
        return s
    }

    func testSlotOrderDecisionThenBottleThenQuestionThenHeadline() async throws {
        let (store, mock) = try makeSlotStore(decision: true, question: true)
        mock.serverUpsert(bottle())
        await store.refresh()
        XCTAssertNotNil(store.homeDecision(now: now), "the mock's decision shows")
        XCTAssertEqual(slot(store), .decision, "the decision beats the bottle card")
        let (s2, m2) = try makeSlotStore(question: true)
        m2.serverUpsert(bottle())
        await s2.refresh()
        XCTAssertEqual(slot(s2).isBottle, true, "the bottle card beats the question card")
        let (s3, m3) = try makeSlotStore(question: true)
        m3.serverUpsert(oldBottle())
        await s3.refresh()
        XCTAssertEqual(slot(s3), .question, "the question beats the headline")
        let (s4, m4) = try makeSlotStore()
        m4.serverUpsert(bottle())
        await s4.refresh()
        XCTAssertEqual(slot(s4).isBottle, true, "the bottle card beats the headline")
        let (s5, _) = try makeSlotStore()
        await s5.refresh()
        XCTAssertEqual(slot(s5), .headline)
    }

    func testTookItAllHandsBackToTheQuestionOrHeadlineWhenUndoExpires() async throws {
        for withQuestion in [true, false] {
            let (store, mock) = try makeSlotStore(question: withQuestion)
            mock.serverUpsert(bottle())
            await store.refresh()
            store.answerBottle(bottle(), .all)
            XCTAssertEqual(slot(store, at: 7.9), .bottle(BottleFollowUpCard(event: try XCTUnwrap(store.event(id: bottle().id)), phase: .noted)))
            XCTAssertEqual(slot(store, at: 8.1), withQuestion ? .question : .headline, "the same evaluation hands back")
        }
    }

    func testDidntTakeItHandsBackAfterTheMovedLine() async throws {
        for withQuestion in [true, false] {
            let (store, mock) = try makeSlotStore(question: withQuestion)
            mock.serverUpsert(bottle())
            await store.refresh()
            store.answerBottle(bottle(), .none)
            XCTAssertEqual(store.bottleFollowUp(now: now)?.phase, .updating)
            XCTAssertEqual(slot(store, at: 1).isBottle, true, "updating")
            now = now.addingTimeInterval(6)          // (the times below count from there)
            // the plan that saw the answer comes 6 s later: moved until max(at + 8, plan + 3) = +9
            await store.flush()
            XCTAssertEqual(slot(store, at: 2.5).isBottle, true, "moved, held to plan + 3 s")
            XCTAssertEqual(slot(store, at: 3.1), withQuestion ? .question : .headline)
        }
    }

    func testTheWindowExpiringTheNextFeedAndUndoHandBackOrBringTheCardBack() async throws {
        let (store, mock) = try makeSlotStore()
        mock.serverUpsert(bottle())
        await store.refresh()
        XCTAssertEqual(slot(store, at: m(15.9)).isBottle, true)
        XCTAssertEqual(slot(store, at: m(16)), .headline, "the 20 minutes ran out")
        // the next feed started
        mock.serverUpsert(breast(start: now.addingTimeInterval(m(1)), end: nil))
        await store.refresh()
        XCTAssertEqual(slot(store, at: m(2)), .headline, "a feed started since")
        // Undo of an answer asks again
        let (s2, m2) = try makeSlotStore()
        m2.serverUpsert(bottle())
        await s2.refresh()
        s2.answerBottle(bottle(), .all)
        XCTAssertEqual(slot(s2, at: 9), .headline)
        s2.undoLastSaved()
        XCTAssertEqual(slot(s2, at: 9).isBottle, true, "Undo: asking again")
        XCTAssertEqual(s2.bottleFollowUp(now: now)?.phase, .asking)
    }

    /// Nit: the asking card has no redraw of its own when its 20 minutes run out (only the minute timeline), so one is scheduled for it.
    func testTheAskingCardSchedulesItsOwnRedrawForWhenTheWindowRunsOut() async throws {
        let (store, mock) = try makeStore()
        mock.serverUpsert(bottle())
        await store.refresh()
        XCTAssertNil(store.bottleRedrawFor)
        XCTAssertEqual(store.bottleFollowUp(now: now)?.phase, .asking)
        XCTAssertEqual(store.bottleRedrawFor, bottle().start.addingTimeInterval(BottleFollowUp.window), "redrawn when it runs out")
        let tick = store.bottleTick
        _ = store.bottleFollowUp(now: now)
        XCTAssertEqual(store.bottleTick, tick, "drawing again does not stack another")
    }
}

private extension HomeSlot { var isBottle: Bool { if case .bottle = self { true } else { false } } }
