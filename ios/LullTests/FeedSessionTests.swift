import XCTest
import SwiftData
@testable import Lull

/// The breast-feed timer (one shared timer), the quick entries, Undo, and what the Log sheet remembers.
@MainActor final class FeedSessionTests: XCTestCase {
    var cal: Calendar = {
        var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c
    }()
    var clockNow: Date!
    var containers: [ModelContainer] = []
    var suite: String!

    override func setUp() async throws {
        clockNow = cal.date(from: DateComponents(year: 2026, month: 12, day: 11, hour: 14, minute: 50))!
        suite = "lull.feed.\(UUID().uuidString)"
    }

    func minutes(_ m: Double) -> TimeInterval { m * 60 }

    func makeStore(container: ModelContainer? = nil, mock: MockAPIClient? = nil) throws -> (AppStore, MockAPIClient, ModelContainer) {
        let mock = mock ?? MockAPIClient(clock: { self.clockNow }, seed: false)
        mock.calendar = cal
        let c = try container ?? LullSchema.container(inMemory: true)
        containers.append(c)
        let session = SessionStore(useKeychain: false); session.token = "t1"
        let store = AppStore(api: mock, context: c.mainContext, session: session, clock: { self.clockNow }, calendar: cal)
        store.prefs = LogPrefs(defaults: UserDefaults(suiteName: suite)!)
        return (store, mock, c)
    }

    // MARK: Starting, switching, pausing, finishing

    func testStartingAFeedLogsAnOpenBreastEventOnThatSide() throws {
        let (store, _, _) = try makeStore()
        let e = store.startFeed(side: "right", at: clockNow.addingTimeInterval(-minutes(5)))
        XCTAssertEqual(e.type, EventKind.breast)
        XCTAssertNil(e.end, "open: it survives a restart and syncs like any event")
        XCTAssertEqual(e.payload["sides"]?.arrayValue?.compactMap(\.stringValue), ["right"])
        XCTAssertEqual(store.home.phase, .feeding)
        XCTAssertEqual(store.feed?.currentSide, "right")
        XCTAssertEqual(store.feed?.startedAt, clockNow.addingTimeInterval(-minutes(5)))
        XCTAssertEqual(store.pendingCount, 1)
    }

    func testSwitchingSideAddsTheOtherSideOnce() throws {
        let (store, _, _) = try makeStore()
        store.startFeed(side: "right", at: clockNow)
        store.switchFeedSide(to: "left")
        XCTAssertEqual(store.feed?.currentSide, "left")
        XCTAssertEqual(store.feed?.sides, ["right", "left"])
        store.switchFeedSide(to: "right")
        XCTAssertEqual(store.feed?.sides, ["right", "left"], "no side twice")
        XCTAssertEqual(store.feed?.currentSide, "right")
        let stored = try XCTUnwrap(store.home.openFeed)
        XCTAssertEqual(stored.payload["sides"]?.arrayValue?.compactMap(\.stringValue), ["right", "left"])
    }

    func testTheTimerCountsActiveTimeAndPauseStopsIt() throws {
        let (store, _, _) = try makeStore()
        store.startFeed(side: "left", at: clockNow)
        clockNow = clockNow.addingTimeInterval(minutes(4))
        XCTAssertEqual(store.feed?.activeElapsed(now: clockNow), minutes(4))
        store.pauseFeed()
        XCTAssertEqual(store.feed?.isPaused, true)
        clockNow = clockNow.addingTimeInterval(minutes(10))
        XCTAssertEqual(store.feed?.activeElapsed(now: clockNow), minutes(4), "paused: the clock stands still")
        store.resumeFeed()
        clockNow = clockNow.addingTimeInterval(minutes(3))
        XCTAssertEqual(store.feed?.activeElapsed(now: clockNow), minutes(7))
        XCTAssertEqual(store.feed?.isPaused, false)
    }

    func testDoneEndsTheFeedAfterTheActiveTime() throws {
        let (store, _, _) = try makeStore()
        let start = clockNow!
        store.startFeed(side: "left", at: start)
        clockNow = start.addingTimeInterval(minutes(4)); store.pauseFeed()
        clockNow = start.addingTimeInterval(minutes(14)); store.resumeFeed()
        clockNow = start.addingTimeInterval(minutes(17))
        let done = try XCTUnwrap(store.finishFeed())
        XCTAssertEqual(done.end, start.addingTimeInterval(minutes(7)), "4 + 3 min of feeding, not the 10 min pause")
        XCTAssertNil(store.feed)
        XCTAssertEqual(store.home.phase, .awake)
    }

    func testDoneWhilePausedEndsAtTheActiveTime() throws {
        let (store, _, _) = try makeStore()
        let start = clockNow!
        store.startFeed(side: "left", at: start)
        clockNow = start.addingTimeInterval(minutes(6)); store.pauseFeed()
        clockNow = start.addingTimeInterval(minutes(30))
        let done = try XCTUnwrap(store.finishFeed())
        XCTAssertEqual(done.end, start.addingTimeInterval(minutes(6)))
    }

    func testDoneWithoutAPauseEndsNow() throws {
        let (store, _, _) = try makeStore()
        store.startFeed(side: "left", at: clockNow.addingTimeInterval(-minutes(9)))
        let done = try XCTUnwrap(store.finishFeed())
        XCTAssertEqual(done.end, clockNow)
    }

    func testTheRunningFeedSurvivesARestart() async throws {
        let (store, mock, c) = try makeStore()
        let start = clockNow!
        store.startFeed(side: "right", at: start)
        store.switchFeedSide(to: "left")
        clockNow = start.addingTimeInterval(minutes(5)); store.pauseFeed()
        await store.flush()
        // the app starts again on the same cache
        let (again, _, _) = try makeStore(container: c, mock: mock)
        XCTAssertEqual(again.home.phase, .feeding)
        XCTAssertEqual(again.feed?.currentSide, "left")
        XCTAssertEqual(again.feed?.sides, ["right", "left"])
        XCTAssertEqual(again.feed?.isPaused, true)
        clockNow = start.addingTimeInterval(minutes(20))
        XCTAssertEqual(again.feed?.activeElapsed(now: clockNow), minutes(5))
    }

    func testAFeedStartedOnAnotherPhoneIsStillShown() async throws {
        let (first, mock, _) = try makeStore()
        first.startFeed(side: "left", at: clockNow.addingTimeInterval(-minutes(3)))
        await first.flush()
        let (other, _, _) = try makeStore(mock: mock) // another phone: its own cache, no pause state
        await other.refresh()
        XCTAssertEqual(other.feed?.currentSide, "left")
        XCTAssertEqual(other.feed?.isPaused, false)
        XCTAssertEqual(other.feed?.activeElapsed(now: clockNow), minutes(3))
    }

    // MARK: What the sheet suggests and remembers

    func testTheSuggestedSideIsTheOneNotUsedLast() throws {
        let (store, _, _) = try makeStore()
        XCTAssertNil(store.suggestedSide)
        store.startFeed(side: "left", at: clockNow.addingTimeInterval(-minutes(60)))
        store.finishFeed(at: clockNow.addingTimeInterval(-minutes(50)))
        XCTAssertEqual(store.lastSide, "left")
        XCTAssertEqual(store.suggestedSide, "right")
        store.startFeed(side: "right", at: clockNow.addingTimeInterval(-minutes(30)))
        store.switchFeedSide(to: "left")
        store.finishFeed(at: clockNow.addingTimeInterval(-minutes(20)))
        XCTAssertEqual(store.lastSide, "left", "the side the feed ended on")
        XCTAssertEqual(store.suggestedSide, "right")
    }

    func testTheSheetOpensOnTheKindUsedLast() throws {
        let (store, _, _) = try makeStore()
        XCTAssertEqual(store.prefs.feedKind, .breast, "the first time")
        store.logBottle(ml: 90, milk: "formula", offered: nil, at: clockNow)
        XCTAssertEqual(store.prefs.feedKind, .bottle)
        XCTAssertEqual(store.prefs.lastMl, 90)
        XCTAssertEqual(store.prefs.lastMilk, "formula")
        store.startFeed(side: "left", at: clockNow)
        XCTAssertEqual(store.prefs.feedKind, .breast)
    }

    func testTheFeedEntryOpensOnTheKindUsedLastFromBothWays() throws {
        let (store, _, _) = try makeStore()
        XCTAssertEqual(LogPrefs.openingKind(feedRunning: false, last: store.prefs.feedKind), .breast, "the first time")
        store.logBottle(ml: 90, milk: "formula", offered: nil, at: clockNow)
        XCTAssertEqual(LogPrefs.openingKind(feedRunning: false, last: store.prefs.feedKind), .bottle,
                       "Feeding and the Feed tile both open on Bottle when it was used last")
        XCTAssertEqual(LogPrefs.openingKind(feedRunning: true, last: .bottle), .breast, "a running timer is always shown")
    }

    func testTheTilesPutTheLastUsedTypeFirst() throws {
        let (store, _, _) = try makeStore()
        XCTAssertEqual(store.prefs.tileOrder, [.feed, .sleep, .diaper])
        store.logDiaper(kind: "wet", at: clockNow)
        XCTAssertEqual(store.prefs.tileOrder, [.diaper, .feed, .sleep])
        _ = store.logSleep(start: clockNow, end: nil, location: "crib")
        XCTAssertEqual(store.prefs.tileOrder, [.sleep, .diaper, .feed])
    }

    // MARK: Bottle

    func testABottleHasTypedFieldsAndTheStepIsFiveMl() throws {
        XCTAssertEqual(BottleAmount.step, 5)
        XCTAssertEqual(BottleAmount.presets, [60, 90, 120, 150])
        XCTAssertEqual(BottleAmount.stepped(120, by: 1), 125)
        XCTAssertEqual(BottleAmount.stepped(120, by: -1), 115)
        XCTAssertEqual(BottleAmount.stepped(0, by: -1), 0, "not below zero")
        XCTAssertEqual(BottleAmount.stepped(1000, by: 1), 1000, "the server takes up to 1000")
        let (store, _, _) = try makeStore()
        let e = store.logBottle(ml: 120, milk: "breast milk", offered: nil, at: clockNow)
        XCTAssertEqual(e.type, EventKind.bottle)
        XCTAssertEqual(e.payload["takenMl"]?.doubleValue, 120)
        XCTAssertEqual(e.payload["offeredMl"]?.doubleValue, 120)
        XCTAssertEqual(e.payload["milk"]?.stringValue, "breast_milk")
        XCTAssertEqual(e.end, e.start, "an instant, like the server's other quick entries")
    }

    func testHeDidNotFinishKeepsOfferedAndTaken() throws {
        let (store, _, _) = try makeStore()
        let e = store.logBottle(ml: 70, milk: "formula", offered: 120, at: clockNow)
        XCTAssertEqual(e.payload["offeredMl"]?.doubleValue, 120)
        XCTAssertEqual(e.payload["takenMl"]?.doubleValue, 70)
        let more = store.logBottle(ml: 150, milk: "formula", offered: 120, at: clockNow)
        XCTAssertEqual(more.payload["offeredMl"]?.doubleValue, 150, "offered is never less than taken")
    }

    // MARK: Quick entries and Undo

    func testADiaperIsOneTapAndUndoDeletesIt() async throws {
        let (store, mock, _) = try makeStore()
        let e = store.logDiaper(kind: "both", at: clockNow.addingTimeInterval(-minutes(5)))
        XCTAssertEqual(e.payload["kind"]?.stringValue, "both")
        XCTAssertEqual(store.lastSaved?.text, "Diaper saved")
        XCTAssertEqual(store.lastSaved?.eventIDs, [e.id])
        await store.flush()
        store.undoLastSaved()
        XCTAssertNil(store.lastSaved)
        XCTAssertNil(store.event(id: e.id), "gone from Home and History")
        await store.flush()
        XCTAssertEqual(mock.deleteCalls, [e.id])
    }

    func testStirringLogsAtOnceWithUndo() throws {
        let (store, _, _) = try makeStore()
        let sleep = store.logSleep(start: clockNow.addingTimeInterval(-minutes(30)), end: nil, location: "crib")
        let stir = store.logStir(sleepID: sleep.id)
        XCTAssertEqual(stir.payload["level"]?.stringValue, "stirring")
        XCTAssertEqual(store.lastSaved?.text, "Stirring saved")
        store.undoLastSaved()
        XCTAssertNil(store.event(id: stir.id))
        XCTAssertNotNil(store.event(id: sleep.id), "only the stir")
    }

    func testTheSavedLineGoesAfterAWhile() throws {
        let (store, _, _) = try makeStore()
        store.logDiaper(kind: "wet", at: clockNow)
        XCTAssertNotNil(store.lastSaved)
        clockNow = clockNow.addingTimeInterval(AppStore.savedLineSeconds + 1)
        XCTAssertNil(store.visibleSaved(now: clockNow))
    }

    // MARK: Sleep: the entry, the overlap check, the confirm sheets

    func testASleepWithAnEndAndALocation() throws {
        let (store, _, _) = try makeStore()
        let e = store.logSleep(start: clockNow.addingTimeInterval(-minutes(90)), end: clockNow.addingTimeInterval(-minutes(30)), location: "stroller")
        XCTAssertEqual(e.payload["location"]?.stringValue, "stroller")
        XCTAssertEqual(e.end, clockNow.addingTimeInterval(-minutes(30)))
        XCTAssertEqual(store.prefs.lastLocation, "stroller", "the next sleep starts on the last place")
    }

    func testOverlapWithAnotherSleepIsFoundAndHasAOneTapFix() {
        let a = EventDTO(id: "a", type: EventKind.sleep, start: clockNow.addingTimeInterval(-minutes(120)), end: clockNow.addingTimeInterval(-minutes(60)), updatedAt: clockNow)
        // starts before a ends
        let o = SleepOverlap.find(start: clockNow.addingTimeInterval(-minutes(90)), end: clockNow.addingTimeInterval(-minutes(30)), among: [a])
        XCTAssertEqual(o?.event.id, "a")
        XCTAssertEqual(o?.fixedStart, a.end, "fix: start where the other sleep ended")
        // no overlap
        XCTAssertNil(SleepOverlap.find(start: clockNow.addingTimeInterval(-minutes(50)), end: clockNow.addingTimeInterval(-minutes(20)), among: [a]))
        // a sleep that started before the other and runs through it
        let enclosing = SleepOverlap.find(start: clockNow.addingTimeInterval(-minutes(150)), end: clockNow.addingTimeInterval(-minutes(10)), among: [a])
        XCTAssertEqual(enclosing?.fixedEnd, a.start, "fix: end where the other sleep started")
        // a deleted sleep and an open sleep
        var gone = a; gone.deleted = true
        XCTAssertNil(SleepOverlap.find(start: clockNow.addingTimeInterval(-minutes(90)), end: clockNow.addingTimeInterval(-minutes(30)), among: [gone]))
        let open = EventDTO(id: "o", type: EventKind.sleep, start: clockNow.addingTimeInterval(-minutes(40)), end: nil, updatedAt: clockNow)
        XCTAssertEqual(SleepOverlap.find(start: clockNow.addingTimeInterval(-minutes(20)), end: nil, among: [open])?.event.id, "o", "still asleep overlaps an open sleep")
    }

    func testConfirmAsleepLogsNothingUntilConfirmed() throws {
        let (store, _, _) = try makeStore()
        var confirm = SleepConfirm.asleep(now: clockNow, location: store.prefs.lastLocation)
        XCTAssertEqual(confirm.start, clockNow)
        XCTAssertEqual(store.events.count, 0, "opening the sheet logs nothing")
        confirm.start = clockNow.addingTimeInterval(-minutes(5))
        let e = store.confirm(confirm)
        XCTAssertEqual(e?.start, clockNow.addingTimeInterval(-minutes(5)))
        XCTAssertNil(e?.end)
        XCTAssertEqual(store.home.phase, .asleep)
    }

    func testConfirmAwakeEndsTheOpenSleepAtTheChosenTime() throws {
        let (store, _, _) = try makeStore()
        let sleep = store.logSleep(start: clockNow.addingTimeInterval(-minutes(46)), end: nil, location: "crib")
        var confirm = try XCTUnwrap(SleepConfirm.awake(sleep: sleep, now: clockNow))
        XCTAssertEqual(confirm.earliest, sleep.start, "he cannot wake before he fell asleep")
        confirm.start = clockNow.addingTimeInterval(-minutes(2))
        let e = store.confirm(confirm)
        XCTAssertEqual(e?.id, sleep.id)
        XCTAssertEqual(e?.end, clockNow.addingTimeInterval(-minutes(2)))
        XCTAssertEqual(store.home.phase, .awake)
    }
}
