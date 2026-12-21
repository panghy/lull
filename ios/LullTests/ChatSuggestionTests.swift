import XCTest
import SwiftData
@testable import Lull

/// The one suggested follow-up above the composer: how it arrives from the server (old and new), when the chip shows, and the store.
@MainActor final class ChatSuggestionTests: XCTestCase {
    var cal: Calendar = {
        var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c
    }()
    var clockNow: Date!
    var containers: [ModelContainer] = []

    override func setUp() async throws {
        clockNow = cal.date(from: DateComponents(year: 2026, month: 12, day: 11, hour: 14, minute: 50))!
    }

    private func decode<T: Decodable>(_ t: T.Type, _ json: String) throws -> T { try LullJSON.decoder.decode(t, from: Data(json.utf8)) }
    private let msg = #"{"id":"m1","kind":"model","text":"On track.","createdAt":"2026-12-11T14:50:00Z"}"#
    private let msgWith = #"{"id":"m1","kind":"model","text":"On track.","createdAt":"2026-12-11T14:50:00Z","suggestion":"When is bedtime?"}"#

    // MARK: Decoding

    func testATurnWithASuggestion() throws {
        let t = try decode(ChatTurn.self, #"{"messages":[\#(msg)],"suggestion":"Why is the nap late?"}"#)
        XCTAssertEqual(t.suggestion, "Why is the nap late?")
    }

    func testATurnFromAnOlderServerHasNone() throws {
        let t = try decode(ChatTurn.self, #"{"messages":[\#(msg)]}"#)
        XCTAssertNil(t.suggestion)
        XCTAssertEqual(t.messages.count, 1)
    }

    func testTheStreamsDoneEventCarriesIt() throws {
        let e = ChatStreamEvent.decode(SSEEvent(name: "done", data: #"{"turn":{"messages":[\#(msg)],"suggestion":"How long should he nap?"}}"#))
        guard case .done(let t)? = e else { return XCTFail("a done event") }
        XCTAssertEqual(t.suggestion, "How long should he nap?")
    }

    func testAMessageCarriesItsSuggestion() throws {
        XCTAssertEqual(try decode(ChatMessageDTO.self, msgWith).suggestion, "When is bedtime?")
        XCTAssertNil(try decode(ChatMessageDTO.self, msg).suggestion)
    }

    /// `GET /chat`: today a bare array; an object with `messages` and `suggestion` is read too.
    func testTheHistoryAsAnArrayOrAnObject() throws {
        let old = try decode(ChatHistoryDTO.self, "[\(msg)]")
        XCTAssertEqual(old.messages.count, 1); XCTAssertNil(old.suggestion)
        let inMessage = try decode(ChatHistoryDTO.self, "[\(msgWith)]")
        XCTAssertEqual(inMessage.suggestion, "When is bedtime?", "the newest reply's own suggestion")
        let object = try decode(ChatHistoryDTO.self, #"{"messages":[\#(msg)],"suggestion":"Is he sleeping enough?"}"#)
        XCTAssertEqual(object.messages.count, 1); XCTAssertEqual(object.suggestion, "Is he sleeping enough?")
        let objectOld = try decode(ChatHistoryDTO.self, #"{"messages":[\#(msg)]}"#)
        XCTAssertNil(objectOld.suggestion)
    }

    /// Only the last turn's reply counts: a later reply without one means none (the default chip), never an older reply's.
    func testAnOlderRepliesSuggestionDoesNotComeBack() throws {
        let newer = #"{"id":"m2","kind":"model","text":"Noted.","createdAt":"2026-12-11T14:55:00Z"}"#
        let parent = #"{"id":"p3","kind":"parent","text":"thanks","createdAt":"2026-12-11T14:56:00Z"}"#
        XCTAssertNil(try decode(ChatHistoryDTO.self, "[\(msgWith),\(newer)]").suggestion)
        XCTAssertNil(try decode(ChatHistoryDTO.self, "[\(msgWith),\(parent)]").suggestion, "a new turn, its reply not in yet: none")
    }

    /// The server keeps the suggestion on the turn's model row: a question card after it (same turn) does not hide it on a reload.
    func testAQuestionCardTurnReadsTheSameLiveAndAfterAReload() throws {
        let parent = #"{"id":"p0","kind":"parent","text":"I think he is teething","createdAt":"2026-12-11T14:49:00Z"}"#
        let question = #"{"id":"q1","kind":"question","text":"A quick question.","createdAt":"2026-12-11T14:50:01Z"}"#
        let reload = try decode(ChatHistoryDTO.self, "[\(parent),\(msgWith),\(question)]")
        XCTAssertEqual(reload.suggestion, "When is bedtime?")
        let live = try decode(ChatTurn.self, #"{"messages":[\#(msgWith),\#(question)],"suggestion":"When is bedtime?"}"#)
        XCTAssertEqual(live.suggestion, ChatHistoryDTO.latest(in: live.messages))
    }

    // MARK: When the chip shows

    func testAnEmptyThreadShowsTheDefault() {
        XCTAssertEqual(ChatSuggestion.chip(suggestion: "When is bedtime?", threadEmpty: true, busy: false, input: ""), ChatSuggestion.fallback)
        XCTAssertEqual(ChatSuggestion.fallback, "What can you do?")
    }

    func testAfterAReplyItsSuggestionShows() {
        XCTAssertEqual(ChatSuggestion.chip(suggestion: "When is bedtime?", threadEmpty: false, busy: false, input: ""), "When is bedtime?")
        XCTAssertEqual(ChatSuggestion.chip(suggestion: "  When is bedtime?\n", threadEmpty: false, busy: false, input: ""), "When is bedtime?")
    }

    func testNoSuggestionShowsTheDefault() {
        XCTAssertEqual(ChatSuggestion.chip(suggestion: nil, threadEmpty: false, busy: false, input: ""), ChatSuggestion.fallback)
        XCTAssertEqual(ChatSuggestion.chip(suggestion: "  ", threadEmpty: false, busy: false, input: ""), ChatSuggestion.fallback)
    }

    func testHiddenWhileAReplyStreamsOrTheComposerHasText() {
        XCTAssertNil(ChatSuggestion.chip(suggestion: "When is bedtime?", threadEmpty: false, busy: true, input: ""))
        XCTAssertNil(ChatSuggestion.chip(suggestion: "When is bedtime?", threadEmpty: false, busy: false, input: "he"))
        // LUL-84 step 5 (from ChatSuggestionUITests.testHiddenWhileTheComposerHasText): back once the field is empty again
        XCTAssertEqual(ChatSuggestion.chip(suggestion: "When is bedtime?", threadEmpty: false, busy: false, input: ""), "When is bedtime?")
        XCTAssertNil(ChatSuggestion.chip(suggestion: nil, threadEmpty: true, busy: false, input: "he"))
        XCTAssertEqual(ChatSuggestion.chip(suggestion: "When is bedtime?", threadEmpty: false, busy: false, input: " \n"), "When is bedtime?",
                       "only spaces: nothing typed")
    }

    /// The label is the visible text (so Voice Control's "Tap <text>" works); the hint says what it is.
    func testTheAccessibilityHint() {
        XCTAssertEqual(ChatSuggestion.hint, "Suggested question; sends it")
    }

    // MARK: The store

    func makeStore(mock: MockAPIClient? = nil, container: ModelContainer? = nil) throws -> (AppStore, MockAPIClient) {
        let mock = mock ?? MockAPIClient(clock: { self.clockNow }, seed: false)
        mock.calendar = cal
        let c = try container ?? LullSchema.container(inMemory: true); containers.append(c)
        let session = SessionStore(useKeychain: false); session.token = "t1"
        return (AppStore(api: mock, context: c.mainContext, session: session, clock: { self.clockNow }, calendar: cal), mock)
    }

    func testAReplyBringsItsSuggestionAndTheNextReplyReplacesIt() async throws {
        let (store, mock) = try makeStore()
        XCTAssertNil(store.chatSuggestion)
        mock.chatSuggestions = ["When is bedtime?", "Is he napping enough?"]
        await store.send("how is the day going")
        XCTAssertEqual(store.chatSuggestion, "When is bedtime?")
        await store.send("thanks")
        XCTAssertEqual(store.chatSuggestion, "Is he napping enough?", "varied: the next one")
    }

    /// What the chat passes the chip while a reply streams: the store is busy, so the chip is hidden; it is back with the reply.
    /// LUL-84 step 5: replaces ChatSuggestionUITests.testHiddenWhileAReplyStreams (ChatView: busy = store.chatBusy || the send gate).
    func testTheChipIsHiddenWhileAReplyStreamsAndBackAfter() async throws {
        let (store, mock) = try makeStore()
        mock.chatSuggestions = ["When is bedtime?"]
        mock.streamScript = [.delta("Today "), .delta("he is on track.")]
        func chip() -> String? { ChatSuggestion.chip(suggestion: store.chatSuggestion, threadEmpty: store.chat.isEmpty, busy: store.chatBusy, input: "") }
        XCTAssertEqual(chip(), ChatSuggestion.fallback, "the default on an empty thread")
        var during: [String?] = []
        mock.onStreamStep = { _ in during.append(chip()) }
        await store.send("how is the day going")
        XCTAssertFalse(during.isEmpty)
        XCTAssertEqual(during, Array(repeating: nil, count: during.count), "hidden at every step of the stream")
        XCTAssertEqual(chip(), "When is bedtime?", "back with the reply, with its suggestion")
    }

    /// An older server sends no suggestion: the default stays after a reply, and a question still comes by typing.
    /// LUL-84 step 5: replaces ChatSuggestionUITests.testAnOlderServerKeepsTheDefault.
    func testAnOlderServerKeepsTheDefaultAndTheQuestionStillComes() async throws {
        let (store, mock) = try makeStore()
        mock.chatSuggestions = []
        await store.send("I think he is teething")
        XCTAssertTrue(store.chat.contains { $0.kind == "question" }, "the teething question still comes")
        XCTAssertNil(store.chatSuggestion)
        XCTAssertEqual(ChatSuggestion.chip(suggestion: store.chatSuggestion, threadEmpty: store.chat.isEmpty, busy: store.chatBusy, input: ""),
                       "What can you do?")
    }

    func testAReplyWithoutOneClearsTheLastOne() async throws {
        let (store, mock) = try makeStore()
        mock.chatSuggestions = ["When is bedtime?"]
        await store.send("how is the day going")
        XCTAssertEqual(store.chatSuggestion, "When is bedtime?")
        mock.chatSuggestions = []   // an older server
        await store.send("thanks")
        XCTAssertNil(store.chatSuggestion)
    }

    func testTheHistoryBringsTheLatest() async throws {
        let (store, mock) = try makeStore()
        mock.chatSuggestions = ["When is bedtime?"]
        _ = try await mock.sendChat("how is the day going")
        await store.refreshChat()
        XCTAssertEqual(store.chatSuggestion, "When is bedtime?")
    }

    /// Signing out (or leaving the family): the next account starts without the last one's suggestion.
    func testWipingLocalDataClearsIt() async throws {
        let (store, mock) = try makeStore()
        mock.chatSuggestions = ["When is bedtime?"]
        await store.send("how is the day going")
        XCTAssertEqual(store.chatSuggestion, "When is bedtime?")
        store.wipeLocal()
        XCTAssertNil(store.chatSuggestion)
    }

    /// A relaunch shows the cached thread's suggestion at once, before any pull.
    func testARelaunchRestoresItFromTheCachedChat() async throws {
        let (store, mock) = try makeStore()
        mock.chatSuggestions = ["When is bedtime?"]
        await store.send("how is the day going")
        mock.offline = true
        let (again, _) = try makeStore(mock: mock, container: containers.last)
        XCTAssertEqual(again.chat.count, store.chat.count, "the cached thread")
        XCTAssertEqual(again.chatSuggestion, "When is bedtime?")
    }
}
