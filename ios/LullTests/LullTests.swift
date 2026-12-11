import XCTest
import SwiftData
@testable import Lull

final class LullTests: XCTestCase {
    var cal = Calendar.current
    var now: Date!
    var clockNow: Date!
    var containers: [ModelContainer] = []

    override func setUp() async throws {
        now = date(2026, 12, 8, 14, 10)
        clockNow = now
    }

    func date(_ y: Int, _ mo: Int, _ d: Int, _ h: Int, _ m: Int) -> Date {
        cal.date(from: DateComponents(year: y, month: mo, day: d, hour: h, minute: m))!
    }

    @MainActor func makeStore(api: MockAPIClient? = nil, offline: Bool = false) throws -> (AppStore, MockAPIClient) {
        let mock = api ?? MockAPIClient(clock: { self.clockNow }, offline: offline)
        mock.calendar = cal
        let container = try LullSchema.container(inMemory: true)
        containers.append(container)
        let session = SessionStore(useKeychain: false)
        session.token = "t1"
        let store = AppStore(api: mock, context: container.mainContext, session: session, clock: { self.clockNow }, calendar: cal)
        return (store, mock)
    }

    // MARK: Home model

    @MainActor func testAwakeStateAndNextLine() throws {
        let (_, mock) = try makeStore()
        let snap = mock.plan
        let h = HomeModel.make(events: [], plan: snap, now: now, calendar: cal)
        XCTAssertEqual(h.phase, .awake)
        XCTAssertEqual(h.nextLine, "Next: nap ~3:45 · bed ~7:10")
    }

    @MainActor func testAsleepAndStirringPhases() {
        let s = EventDTO(type: EventKind.sleep, start: now.addingTimeInterval(-52 * 60))
        XCTAssertEqual(HomeModel.make(events: [s], plan: nil, now: now, calendar: cal).phase, .asleep)
        let stir = EventDTO(type: EventKind.stir, start: now.addingTimeInterval(-60), payload: ["level": "stirring"])
        XCTAssertEqual(HomeModel.make(events: [s, stir], plan: nil, now: now, calendar: cal).phase, .stirring)
    }

    @MainActor func testARunningFeedDoesNotChangeTheState() {
        let f = EventDTO(type: EventKind.breast, start: now.addingTimeInterval(-300))
        let h = HomeModel.make(events: [f], plan: nil, now: now, calendar: cal)
        XCTAssertEqual(h.phase, .awake, "Home stays Awake for ...: the feed adds its bar, nothing else")
        XCTAssertEqual(h.openFeed?.id, f.id)
    }

    @MainActor func testWakeZoneShowsLabelOnlyAfterCanWake() throws {
        let (_, mock) = try makeStore()
        let row = mock.napRow(id: "r", likely: date(2026, 12, 8, 15, 45))
        let plan = PlanDTO(rows: [row])
        let start = date(2026, 12, 8, 15, 45)
        let s = EventDTO(type: EventKind.sleep, start: start)
        let early = HomeModel.make(events: [s], plan: plan, now: start.addingTimeInterval(20 * 60), calendar: cal)
        XCTAssertNil(early.zone?.label)
        let late = HomeModel.make(events: [s], plan: plan, now: start.addingTimeInterval(52 * 60), calendar: cal)
        XCTAssertEqual(late.zone?.label, "Wake by 5:20")
        XCTAssertEqual(late.zone?.kind, .wake)
    }

    // MARK: Time shift

    @MainActor func testLocalShiftMovesLaterRowsWhenSleepStartsEarly() async throws {
        let (store, _) = try makeStore()
        await store.refresh()
        let before = store.plan!
        store.log(EventKind.sleep, start: now)
        let after = store.plan!
        XCTAssertEqual(after.status, "shifted")
        XCTAssertLessThan(after.rows[0].likely, before.rows[0].likely)
        XCTAssertLessThan(after.rows[1].likely, before.rows[1].likely)
        XCTAssertTrue(store.updating)
    }

    @MainActor func testModelPlanReplacesLocalShift() async throws {
        let (store, _) = try makeStore()
        await store.refresh()
        store.log(EventKind.sleep, start: now)
        XCTAssertEqual(store.plan?.status, "shifted")
        await store.flush()
        XCTAssertEqual(store.plan?.status, "fresh")
        XCTAssertFalse(store.updating)
        XCTAssertEqual(store.pendingCount, 0)
    }

    // MARK: Stir ladder

    @MainActor func testLadderPicksStepByElapsed() {
        let l = MockAPIClient.ladder
        XCTAssertEqual(LadderPicker.step(ladder: l, elapsedMin: 5)?.effort, "minimal")
        XCTAssertEqual(LadderPicker.step(ladder: l, elapsedMin: 35)?.effort, "real")
        XCTAssertEqual(LadderPicker.step(ladder: l, elapsedMin: 60)?.effort, "light")
        XCTAssertEqual(LadderPicker.step(ladder: l, elapsedMin: 95)?.effort, "none")
    }

    @MainActor func testStirCardShowsAtOnceFromCache() async throws {
        let (store, _) = try makeStore()
        await store.refresh()
        let napStart = date(2026, 12, 8, 15, 45)
        clockNow = napStart.addingTimeInterval(35 * 60)
        store.log(EventKind.sleep, start: napStart)
        store.log(EventKind.stir, start: clockNow, payload: ["level": "stirring"])
        let card = store.stirCard(home: store.home, now: clockNow)
        XCTAssertNotNil(card)
        XCTAssertTrue(card!.hasPrefix("35 min in. Worth a real try"), card ?? "")
    }

    // MARK: Offline queue

    @MainActor func testOfflineQueuesThenSyncs() async throws {
        let (store, mock) = try makeStore(offline: true)
        store.log(EventKind.diaper, payload: ["kind": "wet"])
        await store.flush()
        XCTAssertEqual(store.pendingCount, 1)
        XCTAssertTrue(store.planNotRefreshed)
        XCTAssertEqual(store.events.filter { $0.type == EventKind.diaper }.count, 1)
        XCTAssertFalse(mock.events.values.contains { $0.type == EventKind.diaper })
        mock.offline = false
        await store.flush()
        XCTAssertEqual(store.pendingCount, 0)
        XCTAssertFalse(store.planNotRefreshed)
        XCTAssertTrue(mock.events.values.contains { $0.type == EventKind.diaper })
    }

    @MainActor func testEditAcrossMidnightMovesDay() throws {
        clockNow = date(2026, 12, 8, 0, 30)
        let (store, _) = try makeStore()
        let e = store.log(EventKind.diaper, start: clockNow, payload: ["kind": "wet"])
        var edited = store.event(id: e.id)!
        edited.start = edited.start.addingTimeInterval(-3600)
        store.update(edited)
        let moved = store.event(id: e.id)!
        XCTAssertEqual(cal.component(.day, from: moved.start), 7)
        XCTAssertEqual(cal.component(.hour, from: moved.start), 23)
    }

    @MainActor func testDeleteRemovesFromCacheAndQueuesDelete() async throws {
        let (store, mock) = try makeStore()
        let e = store.log(EventKind.note, payload: ["text": "x"])
        await store.flush()
        XCTAssertNotNil(mock.events[e.id])
        store.delete(id: e.id)
        XCTAssertNil(store.event(id: e.id))
        await store.flush()
        XCTAssertEqual(mock.events[e.id]?.deleted, true)
    }

    // MARK: Notification action

    @MainActor func testWakingNowActionEndsOpenSleepAndLogsDecision() async throws {
        let (store, _) = try makeStore()
        store.log(EventKind.sleep, start: now.addingTimeInterval(-3000))
        XCTAssertEqual(store.home.phase, .asleep)
        await store.handleNotificationAction("WAKING_NOW")
        XCTAssertEqual(store.home.phase, .awake)
        XCTAssertTrue(store.events.contains { $0.type == EventKind.decision && $0.payload["choice"] == "waking_now" })
        let s = store.events.first { $0.type == EventKind.sleep && $0.start < now }!
        XCTAssertNotNil(s.end)
    }

    @MainActor func testLetSleepActionOnlyLogsDecision() async throws {
        let (store, _) = try makeStore()
        store.log(EventKind.sleep, start: now.addingTimeInterval(-3000))
        await store.handleNotificationAction("LET_SLEEP")
        XCTAssertEqual(store.home.phase, .asleep)
        XCTAssertTrue(store.events.contains { $0.payload["choice"] == "let_sleep" })
    }

    // MARK: Chat

    @MainActor func testChatLogsEventWithReceiptAndUndo() async throws {
        let (store, mock) = try makeStore()
        await store.send("he fell asleep at 2:10")
        let receipt = store.chat.first { $0.kind == "receipt" }
        XCTAssertNotNil(receipt)
        XCTAssertEqual(store.home.phase, .asleep)
        store.undo(receipt!)
        XCTAssertEqual(store.home.phase, .awake)
        XCTAssertTrue(store.chat.first { $0.kind == "receipt" }!.undone)
        await store.flush()
        XCTAssertFalse(mock.liveEvents.contains { $0.source == "chat" })
    }

    @MainActor func testCollapsedWorkRows() {
        let t = now!
        let msgs = [ChatMessageDTO(id: "1", kind: "work", text: "Lull updated the plan", createdAt: t),
                    ChatMessageDTO(id: "2", kind: "work", text: "Lull updated the plan", createdAt: t.addingTimeInterval(60)),
                    ChatMessageDTO(id: "3", kind: "receipt", text: "Logged", createdAt: t.addingTimeInterval(61)),
                    ChatMessageDTO(id: "4", kind: "parent", text: "hi", createdAt: t.addingTimeInterval(90)),
                    ChatMessageDTO(id: "5", kind: "work", text: "Lull updated the plan", createdAt: t.addingTimeInterval(95))]
        let c = ChatView.collapsed(msgs)
        XCTAssertEqual(c.map(\.id), ["2", "3", "4", "5"])
    }

    // MARK: Local backup notifications

    @MainActor func testLocalNudgePointsFromPlan() throws {
        let (_, mock) = try makeStore()
        let pts = LocalNudges().points(plan: mock.plan, now: now)
        XCTAssertTrue(pts.contains { $0.category == NudgeCategory.putDown && $0.act })
        XCTAssertTrue(pts.contains { $0.category == NudgeCategory.wake && !$0.act })
        XCTAssertEqual(pts, pts.sorted { $0.date < $1.date })
    }

    @MainActor func testJSONDatesAcceptWithAndWithoutFractions() throws {
        let a = try LullJSON.decoder.decode(EventDTO.self, from: Data(#"{"id":"1","type":"note","startAt":"2026-12-08T14:10:00Z"}"#.utf8))
        let b = try LullJSON.decoder.decode(EventDTO.self, from: Data(#"{"id":"1","type":"note","startAt":"2026-12-08T14:10:00.250Z"}"#.utf8))
        XCTAssertEqual(a.start.timeIntervalSince1970 + 0.25, b.start.timeIntervalSince1970, accuracy: 0.001)
    }
}
