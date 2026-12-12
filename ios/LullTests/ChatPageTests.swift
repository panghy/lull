import XCTest
import SwiftData
@testable import Lull

/// The Ask page: the hook a silent sync push calls, the scroll key, and the state pill in the header.
@MainActor final class ChatPageTests: XCTestCase {
    var cal = Calendar.current
    var clockNow = Date()
    var containers: [ModelContainer] = []

    override func setUp() async throws {
        clockNow = cal.date(from: DateComponents(year: 2026, month: 12, day: 8, hour: 14, minute: 10))!
    }

    func makeStore() throws -> (AppStore, MockAPIClient) {
        let mock = MockAPIClient(clock: { self.clockNow }, seed: false)
        mock.calendar = cal
        let c = try LullSchema.container(inMemory: true)
        containers.append(c)
        let session = SessionStore(useKeychain: false)
        session.token = "t1"
        return (AppStore(api: mock, context: c.mainContext, session: session, clock: { self.clockNow }, calendar: cal), mock)
    }

    // MARK: Sync push hook

    func testASyncPushPullsTheThreadWhileAskIsShowing() async throws {
        let (store, mock) = try makeStore()
        let model = ChatModel()
        model.setShowing(true)
        mock.seedChat([ChatMessageDTO(id: "m1", kind: "model", text: "From the other phone", createdAt: clockNow)])
        let pulled = await model.refresh(store)
        XCTAssertTrue(pulled)
        XCTAssertEqual(mock.chatHistoryCalls, 1)
        XCTAssertEqual(store.chat.map(\.text), ["From the other phone"])
    }

    func testASyncPushDoesNothingWhileAskIsHidden() async throws {
        let (store, mock) = try makeStore()
        let model = ChatModel()
        mock.seedChat([ChatMessageDTO(id: "m1", kind: "model", text: "From the other phone", createdAt: clockNow)])
        let pulled = await model.refresh(store)
        XCTAssertFalse(pulled)
        XCTAssertEqual(mock.chatHistoryCalls, 0)
        XCTAssertTrue(store.chat.isEmpty)
        model.setShowing(true); model.setShowing(false)
        let again = await model.refresh(store)
        XCTAssertFalse(again, "the page was shown and hidden again")
        XCTAssertEqual(mock.chatHistoryCalls, 0)
    }

    func testTheSharedHookIsHiddenUntilThePageSaysSo() {
        XCTAssertFalse(ChatModel.shared.isShowing)
    }

    // MARK: Scroll key

    func testTheScrollKeyChangesWithEveryNewLastRow() {
        let t = clockNow
        let a = [ChatMessageDTO(id: "1", kind: "parent", text: "hi", createdAt: t),
                 ChatMessageDTO(id: "2", kind: "work", text: "Lull updated the plan", createdAt: t)]
        // a second work row replaces the first in the collapsed list: the count stays, the key must still change
        let b = a + [ChatMessageDTO(id: "3", kind: "work", text: "Lull updated the plan", createdAt: t)]
        XCTAssertEqual(ChatView.collapsed(a).count, ChatView.collapsed(b).count)
        XCTAssertNotEqual(ChatScroll.key(ChatView.collapsed(a), busy: false), ChatScroll.key(ChatView.collapsed(b), busy: false))
        XCTAssertNotEqual(ChatScroll.key(a, busy: false), ChatScroll.key(a, busy: true), "the typing indicator is a row too")
        XCTAssertEqual(ChatScroll.key(a, busy: false), ChatScroll.key(a, busy: false))
        XCTAssertNotEqual(ChatScroll.key([], busy: false), ChatScroll.key(a, busy: false))
    }

    // MARK: State pill

    func testThePillSaysTheStateAndHowLong() {
        let asleep = EventDTO(type: EventKind.sleep, start: clockNow.addingTimeInterval(-46 * 60))
        let h = HomeModel.make(events: [asleep], plan: nil, now: clockNow, calendar: cal)
        XCTAssertEqual(ChatHeader.pillText(h, now: clockNow), "Asleep 46 min")
        let long = EventDTO(type: EventKind.sleep, start: clockNow.addingTimeInterval(-(2 * 3600 + 12 * 60)))
        XCTAssertEqual(ChatHeader.pillText(HomeModel.make(events: [long], plan: nil, now: clockNow, calendar: cal), now: clockNow), "Asleep 2 h 12 min")
    }

    func testThePillWithoutAKnownStartIsTheStateAlone() {
        let h = HomeModel.make(events: [], plan: nil, now: clockNow, calendar: cal)
        XCTAssertFalse(h.sinceKnown)
        XCTAssertEqual(ChatHeader.pillText(h, now: clockNow), "Awake")
    }

    func testThePillWhileStirringIsTheStateAlone() {
        let s = EventDTO(type: EventKind.sleep, start: clockNow.addingTimeInterval(-52 * 60))
        let stir = EventDTO(type: EventKind.stir, start: clockNow.addingTimeInterval(-60), payload: ["level": "stirring"])
        let h = HomeModel.make(events: [s, stir], plan: nil, now: clockNow, calendar: cal)
        XCTAssertEqual(h.phase, .stirring)
        XCTAssertEqual(ChatHeader.pillText(h, now: clockNow), "Stirring")
    }
}
