import XCTest
import SwiftData
import SwiftUI
import UIKit
import Observation
@testable import Lull

/// The SSE parser, the stream's state machine, the streaming HTTP call and the store's handling of a streamed reply.
@MainActor final class ChatStreamTests: XCTestCase {
    // MARK: The parser

    private func parse(_ s: String, chunk: Int? = nil) -> [SSEEvent] {
        var p = SSEParser()
        let bytes = Array(s.utf8)
        guard let chunk else { return p.feed(bytes) }
        var out: [SSEEvent] = []
        for i in stride(from: 0, to: bytes.count, by: chunk) { out += p.feed(Array(bytes[i..<min(i + chunk, bytes.count)])) }
        return out
    }
    private let sample = "event: delta\ndata: {\"text\":\"Hel\"}\n\nevent: delta\ndata: {\"text\":\"lo\"}\n\n"

    func testTwoEvents() {
        XCTAssertEqual(parse(sample), [SSEEvent(name: "delta", data: #"{"text":"Hel"}"#), SSEEvent(name: "delta", data: #"{"text":"lo"}"#)])
    }

    func testChunksSplitAnywhereGiveTheSameEvents() {
        let whole = parse(sample)
        for size in 1...9 { XCTAssertEqual(parse(sample, chunk: size), whole, "chunks of \(size)") }
    }

    func testCRLFAndLoneCR() {
        let crlf = sample.replacingOccurrences(of: "\n", with: "\r\n")
        let cr = sample.replacingOccurrences(of: "\n", with: "\r")
        XCTAssertEqual(parse(crlf), parse(sample))
        XCTAssertEqual(parse(cr), parse(sample))
        for size in 1...7 { XCTAssertEqual(parse(crlf, chunk: size), parse(sample), "CRLF split in chunks of \(size)") }
    }

    func testCommentsAreIgnored() {
        XCTAssertEqual(parse(": ping\n\n: ping\n" + sample), parse(sample))
        XCTAssertEqual(parse("event: reset\n: a comment inside\ndata: {}\n\n"), [SSEEvent(name: "reset", data: "{}")])
    }

    func testMultiLineDataIsJoinedWithNewlines() {
        XCTAssertEqual(parse("event: delta\ndata: a\ndata: b\ndata:c\n\n"), [SSEEvent(name: "delta", data: "a\nb\nc")])
    }

    func testNoEventNameIsMessageAndNoDataIsNotDispatched() {
        XCTAssertEqual(parse("data: x\n\n"), [SSEEvent(name: "message", data: "x")])
        XCTAssertEqual(parse("event: delta\n\n"), [], "an event with no data is not dispatched")
        XCTAssertEqual(parse("id: 7\nretry: 100\nwhat\ndata: y\n\n"), [SSEEvent(name: "message", data: "y")], "other fields are ignored")
    }

    func testAnUnfinishedEventWaitsAndMultiByteCharactersSplitAcrossChunksSurvive() {
        var p = SSEParser()
        XCTAssertEqual(p.feed(Array("event: delta\ndata: {\"text\":\"caf".utf8)), [])
        let bytes = Array("é\"}\n\n".utf8)   // é is two bytes
        XCTAssertEqual(p.feed([bytes[0]]), [])
        XCTAssertEqual(p.feed(Array(bytes.dropFirst())), [SSEEvent(name: "delta", data: #"{"text":"café"}"#)])
    }

    func testTheNameIsForgottenAfterAnEvent() {
        XCTAssertEqual(parse("event: reset\ndata: {}\n\ndata: z\n\n"), [SSEEvent(name: "reset", data: "{}"), SSEEvent(name: "message", data: "z")])
    }

    func testALineOverTheCapIsAnOverflowAndNothingMoreIsParsed() {
        var p = SSEParser()
        XCTAssertFalse(p.overflowed)
        let big = [UInt8](repeating: 0x61, count: SSEParser.maxLineBytes + 1)
        _ = p.feed(Array("data: ".utf8))
        XCTAssertEqual(p.feed(big), [])
        XCTAssertTrue(p.overflowed, "a line that never ends is a dropped stream")
        XCTAssertEqual(p.feed(Array("\n\nevent: delta\ndata: {}\n\n".utf8)), [], "nothing is parsed after an overflow")
    }

    func testManyDataLinesOverTheCapAreAnOverflowToo() {
        var p = SSEParser()
        let line = Array(("data: " + String(repeating: "x", count: 1000) + "\n").utf8)
        var n = 0
        while !p.overflowed && n < 1000 { _ = p.feed(line); n += 1 }
        XCTAssertTrue(p.overflowed)
        XCTAssertLessThan(n, 400, "the event's data is capped as well")
    }

    func testAnEventJustUnderTheCapStillParses() {
        var p = SSEParser()
        let text = String(repeating: "y", count: SSEParser.maxLineBytes - 20)
        let out = p.feed(Array("data: \(text)\n\n".utf8))
        XCTAssertFalse(p.overflowed)
        XCTAssertEqual(out.first?.data.count, text.count)
    }

    // MARK: Decoding the events

    func testTheEventsDecode() throws {
        func dec(_ n: String, _ d: String) -> ChatStreamEvent? { ChatStreamEvent.decode(SSEEvent(name: n, data: d)) }
        guard case .delta("Hi")? = dec("delta", #"{"text":"Hi"}"#) else { return XCTFail("delta") }
        guard case .work("Lull updated the plan")? = dec("work", #"{"text":"Lull updated the plan"}"#) else { return XCTFail("work") }
        guard case .reset? = dec("reset", "{}") else { return XCTFail("reset") }
        guard case .error(let code, let msg)? = dec("error", #"{"code":"boom","message":"It broke"}"#) else { return XCTFail("error") }
        XCTAssertEqual(code, "boom"); XCTAssertEqual(msg, "It broke")
        let turn = #"{"turn":{"messages":[{"id":"m1","kind":"model","text":"Hello","createdAt":"2026-12-08T14:10:00.123Z"}]}}"#
        guard case .done(let t)? = dec("done", turn) else { return XCTFail("done") }
        XCTAssertEqual(t.messages.map(\.text), ["Hello"], "decoded with the app's decoder (milliseconds)")
        XCTAssertNil(dec("mystery", "{}"), "an unknown event is ignored")
        XCTAssertNil(dec("delta", "not json"), "so is one that does not decode")
    }

    // MARK: The state machine

    func testDotsThenTextThenReset() {
        var s = ChatStreamState()
        XCTAssertEqual(s.phase, .waiting); XCTAssertEqual(s.text, "")
        s.apply(.delta("Hel")); XCTAssertEqual(s.phase, .streaming); XCTAssertEqual(s.text, "Hel")
        s.apply(.delta("lo")); XCTAssertEqual(s.text, "Hello")
        s.apply(.work("Lull updated the plan")); XCTAssertEqual(s.activity, "Lull updated the plan"); XCTAssertEqual(s.text, "Hello", "work does not touch the text")
        s.apply(.reset); XCTAssertEqual(s.phase, .waiting, "back to the dots"); XCTAssertEqual(s.text, "")
        s.apply(.delta("New")); XCTAssertEqual(s.text, "New")
    }

    func testDoneEndsItAndLaterEventsAreIgnored() {
        var s = ChatStreamState()
        s.apply(.delta("Hi"))
        s.apply(.done(ChatTurn(messages: [ChatMessageDTO(id: "m", kind: "model", text: "Hi there")])))
        XCTAssertEqual(s.phase, .finished); XCTAssertEqual(s.turn?.messages.first?.text, "Hi there")
        s.apply(.delta("more")); s.apply(.reset)
        XCTAssertEqual(s.phase, .finished); XCTAssertEqual(s.text, "Hi", "ignored")
    }

    func testAnErrorEventFails() {
        var s = ChatStreamState()
        s.apply(.delta("Hi")); s.apply(.error(code: "x", message: "m"))
        XCTAssertEqual(s.phase, .failed); XCTAssertNil(s.turn)
    }

    // MARK: The streaming HTTP call

    private func http() -> HTTPAPIClient {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [HTTPStub.self]
        return HTTPAPIClient(session: URLSession(configuration: cfg), tokenProvider: { "tok" }, deviceProvider: { "dev1" })
    }
    private func collect(_ stream: AsyncThrowingStream<ChatStreamEvent, Error>) async -> (events: [String], error: Error?) {
        var names: [String] = []
        do {
            for try await e in stream {
                switch e {
                case .delta(let t): names.append("delta:\(t)")
                case .work(let t): names.append("work:\(t)")
                case .reset: names.append("reset")
                case .done(let t): names.append("done:\(t.messages.map(\.text).joined(separator: "|"))")
                case .error(let c, _): names.append("error:\(c)")
                }
            }
            return (names, nil)
        } catch { return (names, error) }
    }
    private let turnJSON = #"{"messages":[{"id":"m1","kind":"model","text":"Hello","createdAt":"2026-12-08T14:10:00Z"}]}"#
    private var doneBody: String { #"{"turn":"# + turnJSON + "}" }

    func testItAsksForAStreamWithTheUsualHeaders() async {
        HTTPStub.requests = []; HTTPStub.headers = ["Content-Type": "text/event-stream; charset=utf-8"]
        HTTPStub.respond = { _, _ in (200, ": ping\n\nevent: delta\ndata: {\"text\":\"Hel\"}\n\nevent: delta\ndata: {\"text\":\"lo\"}\n\nevent: done\ndata: \(self.doneBody)\n\n") }
        let r = await BabyScope.$current.withValue("baby-1") { await collect(http().streamChat("hi")) }
        XCTAssertNil(r.error)
        XCTAssertEqual(r.events, ["delta:Hel", "delta:lo", "done:Hello"])
        let req = HTTPStub.requests[0].request
        XCTAssertEqual(req.httpMethod, "POST"); XCTAssertEqual(req.url?.path, "/api/chat")
        XCTAssertEqual(req.value(forHTTPHeaderField: "Accept"), "text/event-stream")
        XCTAssertEqual(req.value(forHTTPHeaderField: "X-Lull-Baby"), "baby-1")
        XCTAssertEqual(req.value(forHTTPHeaderField: "X-Lull-Device"), "dev1")
        XCTAssertEqual(req.value(forHTTPHeaderField: "Authorization"), "Bearer tok")
        XCTAssertGreaterThanOrEqual(req.timeoutInterval, 60, "the 15 s pings keep the request alive")
        XCTAssertEqual(String(data: HTTPStub.requests[0].body, encoding: .utf8), #"{"text":"hi"}"#)
    }

    func testAnOlderServerThatAnswersJSONIsDecodedAsATurn() async {
        HTTPStub.headers = ["Content-Type": "application/json"]
        HTTPStub.respond = { _, _ in (200, self.turnJSON) }
        let r = await collect(http().streamChat("hi"))
        XCTAssertNil(r.error)
        XCTAssertEqual(r.events, ["done:Hello"])
    }

    func testPreStreamErrorsKeepTheirStatusAndBody() async {
        HTTPStub.headers = ["Content-Type": "application/json"]
        HTTPStub.respond = { _, _ in (409, #"{"error":{"code":"no_key","message":"x"}}"#) }
        let r = await collect(http().streamChat("hi"))
        guard case .server(409, let body)? = r.error as? APIError else { return XCTFail("\(String(describing: r.error))") }
        XCTAssertTrue(body.contains("no_key"))
        HTTPStub.respond = { _, _ in (401, "{}") }
        let u = await collect(http().streamChat("hi"))
        XCTAssertEqual(u.error as? APIError, .unauthorized)
    }

    func testAnEndlessLineIsADroppedConnection() async {
        HTTPStub.headers = ["Content-Type": "text/event-stream"]
        let huge = "data: " + String(repeating: "z", count: SSEParser.maxLineBytes + 5000) + "\n\n"
        HTTPStub.respond = { _, _ in (200, "event: delta\ndata: {\"text\":\"Hi\"}\n\n" + huge) }
        let r = await collect(http().streamChat("hi"))
        XCTAssertEqual(r.events, ["delta:Hi"])
        XCTAssertEqual(r.error as? ChatStreamFailure, .dropped)
    }

    func testAStreamThatEndsBeforeDoneIsADroppedConnection() async {
        HTTPStub.headers = ["Content-Type": "text/event-stream"]
        HTTPStub.respond = { _, _ in (200, "event: delta\ndata: {\"text\":\"Hel\"}\n\n") }
        let r = await collect(http().streamChat("hi"))
        XCTAssertEqual(r.events, ["delta:Hel"])
        XCTAssertEqual(r.error as? ChatStreamFailure, .dropped)
    }
}


/// What the store does with a streamed reply (the mock streams by script).
@MainActor final class ChatStreamStoreTests: XCTestCase {
    var cal: Calendar = { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "Europe/Amsterdam")!; return c }()
    var clockNow = Date(timeIntervalSince1970: 1_800_000_000)
    var containers: [ModelContainer] = []

    func make() throws -> (AppStore, MockAPIClient) {
        let mock = MockAPIClient(clock: { self.clockNow }, seed: false)
        mock.calendar = cal
        let c = try LullSchema.container(inMemory: true)
        containers.append(c)
        let session = SessionStore(useKeychain: false); session.token = "t1"
        let store = AppStore(api: mock, context: c.mainContext, session: session, clock: { self.clockNow }, calendar: cal)
        store.streamRecoveryDelays = [0, 0]
        return (store, mock)
    }

    func testDotsThenGrowingTextThenTheFinalTurnReplacesIt() async throws {
        let (store, mock) = try make()
        mock.streamScript = [.delta("Today "), .delta("he is "), .delta("on track.")]
        var seen: [String] = []
        mock.onStreamStep = { _ in seen.append(store.chatStream.map { "\($0.phase):\($0.text)" } ?? "none") }
        await store.send("how is the day going?")
        XCTAssertEqual(seen, ["waiting:", "streaming:Today ", "streaming:Today he is ", "streaming:Today he is on track."], "dots, then the text grows")
        XCTAssertNil(store.chatStream, "the streamed bubble is gone at the end")
        let models = store.chat.filter { $0.kind == "model" }
        XCTAssertEqual(models.count, 1, "the final turn replaces the streamed text, it does not add to it")
        XCTAssertTrue(models[0].text.hasPrefix("Today he is on track."))
        XCTAssertEqual(mock.chatSendCount, 1)
        XCTAssertFalse(store.chatBusy)
    }

    func testDoneIsAppliedLikeTheJSONPath() async throws {
        let (store, mock) = try make()
        mock.streamScript = [.delta("Got it.")]
        await store.send("he fell asleep at 1:20")
        XCTAssertTrue(store.chat.contains { $0.kind == "receipt" && $0.undo != nil }, "the receipt with its undo comes from done.turn")
        XCTAssertTrue(store.chat.contains { $0.kind == "work" })
        XCTAssertFalse(store.events.isEmpty, "the turn's events are applied")
    }

    func testResetGoesBackToTheDots() async throws {
        let (store, mock) = try make()
        mock.streamScript = [.delta("Let me"), .reset, .delta("Hi")]
        var seen: [String] = []
        mock.onStreamStep = { _ in seen.append(store.chatStream.map { "\($0.phase):\($0.text)" } ?? "none") }
        await store.send("hello")
        XCTAssertEqual(seen, ["waiting:", "streaming:Let me", "waiting:", "streaming:Hi"])
        XCTAssertEqual(store.chat.filter { $0.kind == "model" }.count, 1)
        // LUL-84 step 5 (from ChatStreamUITests.testAResetGoesBackToTheDots…): the withdrawn words are gone, the final reply arrives
        XCTAssertFalse(store.chat.contains { $0.text.contains("Let me") }, "the withdrawn words are not in the thread")
        XCTAssertNil(store.chatStream, "the streamed bubble is gone once the final reply is in")
        XCTAssertFalse(store.chatBusy)
    }

    /// The first words after a moment only (a fast server): the bubble still starts as the dots, and the words follow.
    /// LUL-84 step 5: replaces ChatStreamUITests.testBriefDotsAreStillRecorded (the page draws the dots while the text is empty:
    /// the kept testDotsThenGrowingTextThenTheFinalMessage and testADroppedConnection… check that on screen).
    func testAFastFirstWordStillStartsWithTheDots() async throws {
        let (store, mock) = try make()
        mock.streamFirstDelayMs = 150
        mock.streamScript = [.delta("Today "), .delta("he is on track.")]
        var seen: [String] = []
        mock.onStreamStep = { _ in seen.append(store.chatStream.map { "\($0.phase):\($0.text)" } ?? "none") }
        await store.send("how is the day going?")
        XCTAssertEqual(seen.first, "waiting:", "the dots first, however brief: \(seen)")
        XCTAssertEqual(seen.dropFirst().first, "streaming:Today ", "then the words: \(seen)")
        XCTAssertEqual(store.chat.filter { $0.kind == "model" }.count, 1, "the final reply")
    }

    /// A slow server: the dots hold (and the store stays busy) for the whole wait before the first words, then the words come.
    /// LUL-84 step 5: replaces ChatStreamUITests.testTheDotsStayWhileTheServerIsSlow.
    func testTheDotsHoldWhileTheServerIsSlow() async throws {
        let (store, mock) = try make()
        mock.streamFirstDelayMs = 2000   // the samples below span ~0.4 s: room for a busy runner
        mock.streamScript = [.delta("Today "), .delta("he is on track.")]
        let watch = Task { @MainActor () -> [String] in
            // look a few times inside the slow server's wait, before any word
            var seen: [String] = []
            for _ in 0..<4 {
                try? await Task.sleep(for: .milliseconds(100))
                seen.append(store.chatStream.map { "\($0.phase):\($0.text):\(store.chatBusy)" } ?? "none")
            }
            return seen
        }
        var first: String?
        mock.onStreamStep = { i in if i == 1 { first = store.chatStream.map { "\($0.phase):\($0.text)" } } }
        await store.send("how is the day going?")
        let during = await watch.value
        XCTAssertEqual(during, Array(repeating: "waiting::true", count: 4), "the dots all through the wait")
        XCTAssertEqual(first, "streaming:Today ", "then the words")
    }

    func testADroppedConnectionPullsTheSavedTurnAndNeverSendsAgain() async throws {
        let (store, mock) = try make()
        mock.streamScript = [.delta("Today ")]
        mock.streamEnd = .dropped   // the server finishes and saves the turn, the phone never hears
        await store.send("how is the day going?")
        XCTAssertEqual(mock.chatSendCount, 1, "the message is never sent twice")
        XCTAssertGreaterThanOrEqual(mock.chatHistoryCalls, 1, "the saved turn is pulled")
        XCTAssertEqual(store.chat.filter { $0.kind == "model" }.count, 1)
        XCTAssertTrue(store.chat.contains { $0.kind == "parent" && $0.text == "how is the day going?" })
        XCTAssertNil(store.chatStream)
    }

    /// LUL-62: once the saved reply is pulled, the dots are gone while the turn's events and plan are pulled (they showed together).
    func testAfterADropTheDotsGoAsSoonAsTheSavedReplyIsThere() async throws {
        let (store, mock) = try make()
        mock.streamScript = [.delta("Today ")]
        mock.streamEnd = .dropped
        var seen: [String] = []
        // what the page shows (store.shownReply), not only the stream state: the review found the dots drawn from chatBusy
        mock.onSync = { if store.chat.contains(where: { $0.kind == "model" }) { seen.append(store.shownReply == nil ? "no dots" : "dots") } }
        await store.send("how is the day going?")
        XCTAssertFalse(seen.isEmpty, "the pull after the reply ran")
        XCTAssertEqual(Set(seen), ["no dots"], "the reply never shows with the dots under it")
    }

    /// Answering a question shows the dots until the turn is back, and none after.
    func testAnsweringAQuestionShowsTheDotsUntilTheTurnIsBack() async throws {
        let mock = MockAPIClient(clock: { self.clockNow }, seed: false, question: true)
        mock.calendar = cal
        let c = try LullSchema.container(inMemory: true); containers.append(c)
        let session = SessionStore(useKeychain: false); session.token = "t1"
        let store = AppStore(api: mock, context: c.mainContext, session: session, clock: { self.clockNow }, calendar: cal)
        await store.refresh()
        let q = try XCTUnwrap(store.question)
        var during: ChatStreamState?
        mock.onAnswer = { during = store.shownReply }
        await store.answer(q, answers: [QuestionAnswer(itemId: "i1", option: "fever", text: nil, skipped: false)], on: .home)
        XCTAssertEqual(during?.text, "", "the dots while the answer is on its way")
        XCTAssertNil(store.shownReply, "and no bubble once it is back")
    }

    func testAnErrorEventAlsoPullsTheSavedTurn() async throws {
        let (store, mock) = try make()
        mock.streamScript = [.delta("Today ")]
        mock.streamEnd = .errorEvent
        await store.send("how is the day going?")
        XCTAssertEqual(mock.chatSendCount, 1)
        XCTAssertEqual(store.chat.filter { $0.kind == "model" }.count, 1)
    }

    func testWhenNothingWasSavedTheParentIsToldAndNothingIsResent() async throws {
        let (store, mock) = try make()
        mock.streamScript = [.delta("Today ")]
        mock.streamEnd = .droppedUnsaved
        await store.send("how is the day going?")
        XCTAssertEqual(mock.chatSendCount, 1)
        XCTAssertGreaterThanOrEqual(mock.chatHistoryCalls, 2, "it looked more than once")
        let last = try XCTUnwrap(store.chat.last)
        XCTAssertEqual(last.kind, "model")
        XCTAssertTrue(last.text.contains("lost the connection"), last.text)
        XCTAssertNil(store.chatStream)
    }

    func testOfflineBeforeTheStreamStartsIsTheUsualMessageWithoutPulling() async throws {
        let (store, mock) = try make()
        mock.failOnce["chat"] = .offline
        await store.send("hello")
        XCTAssertEqual(store.chat.last?.text, "I could not reach the server. Try again when you are online.")
        XCTAssertEqual(mock.chatHistoryCalls, 0)
        XCTAssertNil(store.chatStream)
    }

    func testTheReplyIsAnnouncedOnceOnDone() async throws {
        let (store, mock) = try make()
        mock.streamScript = [.delta("Today "), .delta("he is on track.")]
        XCTAssertNil(store.replyAnnouncement)
        await store.send("hello")
        let first = try XCTUnwrap(store.replyAnnouncement)
        XCTAssertTrue(first.text.hasPrefix("Today he is on track."))
        await store.send("and the next nap?")
        XCTAssertNotEqual(store.replyAnnouncement?.id, first.id, "a new reply, a new announcement")
    }

    func testAJSONAnswerFromAnOlderServerWorksAsBefore() async throws {
        let (store, mock) = try make()   // no script: the default stream is the JSON answer, as one done event
        await store.send("hello")
        XCTAssertEqual(store.chat.filter { $0.kind == "model" }.count, 1)
        XCTAssertEqual(mock.chatSendCount, 1)
    }

    // MARK: After a recovery

    func testAfterADropTheTurnsEventsAndPlanArriveToo() async throws {
        let (store, mock) = try make()
        mock.streamScript = [.delta("Got ")]
        mock.streamEnd = .dropped
        await store.send("he fell asleep at 1:10")
        XCTAssertTrue(store.chat.contains { $0.kind == "receipt" }, "the saved turn's messages")
        XCTAssertTrue(store.events.contains { $0.type == EventKind.sleep }, "and the event it logged, pulled by the normal refresh")
        XCTAssertGreaterThanOrEqual(mock.syncRequests.count, 1, "the sync pull ran")
    }

    func testTheLostConnectionLineGoesWhenTheReplyShowsUpLater() async throws {
        let (store, mock) = try make()
        mock.streamScript = [.delta("Today ")]
        mock.streamEnd = .droppedUnsaved
        await store.send("how is the day going")
        XCTAssertTrue(store.chat.contains { $0.text.contains("lost the connection") })
        _ = try await mock.sendChat("how is the day going")   // the server finishes and saves it after all
        await store.refreshChat()
        XCTAssertFalse(store.chat.contains { $0.text.contains("lost the connection") }, "the local line goes once the real reply is there")
        XCTAssertEqual(store.chat.filter { $0.kind == "model" }.count, 1)
    }

    func testAnEarlierReplyDoesNotRemoveTheLineAndDoesNotCountAsTheRecoveredReply() async throws {
        let (store, mock) = try make()
        let base = clockNow
        clockNow = base.addingTimeInterval(-30)
        _ = try await mock.sendChat("an earlier question")   // its reply was saved 30 s before this turn
        clockNow = base
        mock.streamScript = [.delta("Today ")]
        mock.streamEnd = .droppedUnsaved
        await store.send("how is the day going")
        // the earlier reply was pulled while looking, but it is not this turn's reply: the line says so
        XCTAssertTrue(store.chat.contains { $0.text.contains("lost the connection") }, "the earlier reply is not this turn's")
        await store.refreshChat()
        XCTAssertTrue(store.chat.contains { $0.text.contains("lost the connection") }, "still there after another pull")
        _ = try await mock.sendChat("how is the day going")   // this turn's reply is saved after all
        await store.refreshChat()
        XCTAssertFalse(store.chat.contains { $0.text.contains("lost the connection") }, "the real reply removes it")
    }

    func testANewerRowOfAnotherKindDoesNotRemoveTheLine() async throws {
        let (store, mock) = try make()
        mock.streamScript = [.delta("Today ")]
        mock.streamEnd = .droppedUnsaved
        await store.send("how is the day going")
        clockNow = clockNow.addingTimeInterval(20)
        mock.addChatRow(ChatMessageDTO(kind: "work", text: "Lull updated the plan", createdAt: clockNow))   // a newer row, no reply
        await store.refreshChat()
        XCTAssertTrue(store.chat.contains { $0.text.contains("lost the connection") }, "only a reply row removes it")
    }

    func testTheLostConnectionLineStaysWhileNoReplyIsThere() async throws {
        let (store, mock) = try make()
        mock.streamScript = [.delta("Today ")]
        mock.streamEnd = .droppedUnsaved
        await store.send("how is the day going")
        await store.refreshChat()
        XCTAssertTrue(store.chat.contains { $0.text.contains("lost the connection") })
    }

    // MARK: Another baby

    func testASwitchToAnotherBabyClearsTheStreamAndTheOldTurnDoesNotLandThere() async throws {
        let (store, mock) = try make()
        let a = BabyDTO(id: "aaaaaaaa-0000-4000-8000-000000000001", name: "Theo", birthDate: "2026-05-12", dueDate: nil, feedingTypes: ["breast"])
        let b = BabyDTO(id: "bbbbbbbb-0000-4000-8000-000000000002", name: "Mia", birthDate: "2026-02-14", dueDate: nil, feedingTypes: ["formula"])
        mock.baby = a; mock.addBaby(b)
        store.applyBabies(mock.allBabies); store.switchBaby(to: a.id)
        mock.streamScript = [.delta("Today "), .delta("he is "), .delta("fine.")]
        var inputBlockedAfterSwitch: Bool?
        mock.onStreamStep = { i in
            if i == 1 {
                store.switchBaby(to: b.id)
                inputBlockedAfterSwitch = store.chatBusy || store.chatStream != nil
            }
        }
        await store.send("how is the day going")
        XCTAssertEqual(inputBlockedAfterSwitch, false, "the new baby's input is not blocked by the old stream")
        XCTAssertNil(store.chatStream)
        XCTAssertFalse(store.chatBusy)
        XCTAssertFalse(store.chat.contains { $0.kind == "model" }, "the old baby's reply is not shown in the new baby's chat")
    }
}

private nonisolated final class ObservationFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var triggered = false
    func mark() { lock.withLock { triggered = true } }
    var value: Bool { lock.withLock { triggered } }
}

/// LUL-95: streaming tokens invalidate only the streaming bubble and its scroll observer,
/// leaving `ChatHistoryList` and the saved history rows untouched.
@MainActor final class ChatStreamingIsolationTests: XCTestCase {
    var cal: Calendar = { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "Europe/Amsterdam")!; return c }()
    var clockNow = Date(timeIntervalSince1970: 1_800_000_000)
    var containers: [ModelContainer] = []

    private func makeStore() throws -> (AppStore, MockAPIClient) {
        let mock = MockAPIClient(clock: { self.clockNow }, seed: false)
        mock.calendar = cal
        let c = try LullSchema.container(inMemory: true)
        containers.append(c)
        let session = SessionStore(useKeychain: false); session.token = "t1"
        let store = AppStore(api: mock, context: c.mainContext, session: session, clock: { self.clockNow }, calendar: cal)
        store.streamRecoveryDelays = [0, 0]
        return (store, mock)
    }

    func testHistoryListEqualityTracksOnlyHistoryInputs() {
        let t = clockNow
        let baseRows = [
            ChatMessageDTO(id: "m1", kind: "parent", text: "How is today?", createdAt: t),
            ChatMessageDTO(id: "m2", kind: "receipt", text: "Logged sleep", createdAt: t.addingTimeInterval(5), undone: false),
            ChatMessageDTO(id: "m3", kind: "model", text: "On track.", createdAt: t.addingTimeInterval(10))
        ]
        let me = MemberDTO(id: "m-me", displayName: "Alex", role: .owner)
        let sam = MemberDTO(id: "m-sam", displayName: "Sam", role: .caregiver)
        let samRenamed = MemberDTO(id: "m-sam", displayName: "Samuel", role: .caregiver)
        let account = AccountDTO(member: me, members: [me, sam])
        let updatedAccount = AccountDTO(member: me, members: [me, samRenamed])

        func list(
            rows: [ChatMessageDTO] = baseRows,
            retries: [String: String] = [:],
            account: AccountDTO? = account,
            answeredHere: Set<String> = [],
            answerAttempt: Int = 0,
            isFree: Bool = false,
            retryDisabled: Bool = false
        ) -> ChatHistoryList {
            ChatHistoryList(
                rows: rows,
                retries: retries,
                account: account,
                answeredHere: answeredHere,
                answerAttempt: answerAttempt,
                isFree: isFree,
                retryDisabled: retryDisabled,
                onUndo: { _ in },
                onAnswer: { _, _ in },
                onRetry: { _ in }
            )
        }

        let baseline = list()
        XCTAssertEqual(baseline, list(), "fresh closure instances do not break equality")
        XCTAssertEqual(baseline, list(retryDisabled: true), "chatBusy alone does not invalidate history when no retry button is shown")

        let appended = baseRows + [ChatMessageDTO(id: "m4", kind: "model", text: "Another reply", createdAt: t.addingTimeInterval(20))]
        XCTAssertNotEqual(baseline, list(rows: appended), "new message invalidates history")

        var undoneRows = baseRows
        undoneRows[1].undone = true
        XCTAssertNotEqual(baseline, list(rows: undoneRows), "toggling receipt undone state invalidates history")

        XCTAssertNotEqual(baseline, list(retries: ["m3": "How is today?"]), "new retry button invalidates history")
        XCTAssertNotEqual(list(retries: ["m3": "How is today?"], retryDisabled: false),
                          list(retries: ["m3": "How is today?"], retryDisabled: true),
                          "chatBusy change invalidates history when a retry button is visible")
        XCTAssertNotEqual(baseline, list(account: updatedAccount), "caregiver name change invalidates history")
        XCTAssertNotEqual(baseline, list(answeredHere: ["q1-0"]), "local question answer invalidates history")
        XCTAssertNotEqual(baseline, list(answerAttempt: 1), "answer retry attempt invalidates history")
        XCTAssertNotEqual(baseline, list(isFree: true), "plan change invalidates history")
    }

    func testStreamingTokensDoNotInvalidateHistoryInputsOrObservation() async throws {
        let (store, mock) = try makeStore()
        mock.streamScript = [.delta("One "), .delta("two "), .delta("three.")]

        let historyInvalidated = ObservationFlag()
        let slotInvalidated = ObservationFlag()
        let scrollObserverInvalidated = ObservationFlag()

        var historyBefore: ChatHistoryList?
        var historyDuring: ChatHistoryList?
        var historyInvalidatedAtStep2: Bool?
        var historyInvalidatedAtStep3: Bool?
        var slotInvalidatedDuringStream: Bool?
        var scrollInvalidatedDuringStream: Bool?

        mock.onStreamStep = { i in
            switch i {
            case 1:
                // Parent message is already appended and chatBusy is already true; subsequent steps mutate only chatStream.
                historyBefore = withObservationTracking {
                    let rows = ChatView.collapsed(store.chat)
                    _ = ChatScroll.key(rows, busy: store.chatBusy)
                    return ChatHistoryList.make(store: store, rows: rows, answeredHere: [], isFree: false)
                } onChange: {
                    historyInvalidated.mark()
                }
                _ = withObservationTracking {
                    ChatStreamingSlot.observedReply(in: store)
                } onChange: {
                    slotInvalidated.mark()
                }
                _ = withObservationTracking {
                    ChatStreamScrollObserver.observedKey(in: store)
                } onChange: {
                    scrollObserverInvalidated.mark()
                }
            case 2:
                historyInvalidatedAtStep2 = historyInvalidated.value
                slotInvalidatedDuringStream = slotInvalidated.value
                scrollInvalidatedDuringStream = scrollObserverInvalidated.value
                let rows = ChatView.collapsed(store.chat)
                historyDuring = ChatHistoryList.make(store: store, rows: rows, answeredHere: [], isFree: false)
            case 3:
                historyInvalidatedAtStep3 = historyInvalidated.value
            default:
                break
            }
        }

        await store.send("how is the day going?")

        XCTAssertEqual(historyInvalidatedAtStep2, false, "streaming delta must not invalidate history inputs")
        XCTAssertEqual(historyInvalidatedAtStep3, false, "multiple streaming deltas must not invalidate history inputs")
        XCTAssertEqual(slotInvalidatedDuringStream, true, "streaming slot must observe token updates")
        XCTAssertEqual(scrollInvalidatedDuringStream, true, "scroll observer must observe token updates")
        XCTAssertEqual(historyBefore, historyDuring, "history list stays equal across streaming tokens")
        XCTAssertTrue(historyInvalidated.value, "history observation still fires once the final reply lands in store.chat")
    }

    func testStreamScrollObserverHasZeroSize() throws {
        let (store, _) = try makeStore()
        let size = UIHostingController(rootView: ChatStreamScrollObserver(store: store, onStreamChange: {}))
            .sizeThatFits(in: CGSize(width: 402, height: 500))
        XCTAssertEqual(size, .zero, "zero-size observer never covers chatScroll or breaks row hittability")
    }

    /// M4-8 companion unit check: default `ThinkingDots()` renders three visible circles (36×22 pt, non-transparent pixels),
    /// never collapsing to `EmptyView()`. Live Reduce Motion (`-UIAccessibilityReduceMotionEnabled YES`) is guarded on-screen by
    /// `ChatStreamUITests.testReduceMotionKeepsTheDotsStillButShown`.
    func testThinkingDotsRenderVisibleCircles() async throws {
        let host = UIHostingController(rootView: ThinkingDots())
        host.view.backgroundColor = .clear
        host.safeAreaRegions = []
        let size = host.sizeThatFits(in: CGSize(width: 200, height: 100))
        XCTAssertGreaterThanOrEqual(size.width, 30, "ThinkingDots must reserve width for the 3 dots: \(size)")
        XCTAssertGreaterThanOrEqual(size.height, 20, "ThinkingDots must reserve 22 pt height: \(size)")

        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.overrideUserInterfaceStyle = .dark
        window.frame = CGRect(origin: .zero, size: size)
        window.rootViewController = host
        window.isHidden = false
        defer {
            window.isHidden = true
            window.rootViewController = nil
            window.windowScene = nil
        }
        host.view.frame = window.bounds
        window.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(100))

        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        format.opaque = false
        let image = UIGraphicsImageRenderer(size: size, format: format).image { _ in
            _ = host.view.drawHierarchy(in: host.view.bounds, afterScreenUpdates: true)
        }
        let cg = try XCTUnwrap(image.cgImage)
        let width = cg.width, height = cg.height
        var rgba = [UInt8](repeating: 0, count: width * height * 4)
        var drew = false
        rgba.withUnsafeMutableBytes { buf in
            guard let base = buf.baseAddress,
                  let ctx = CGContext(
                      data: base,
                      width: width,
                      height: height,
                      bitsPerComponent: 8,
                      bytesPerRow: width * 4,
                      space: CGColorSpaceCreateDeviceRGB(),
                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                  ) else { return }
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: width, height: height))
            drew = true
        }
        XCTAssertTrue(drew, "failed to create RGBA CGContext for ThinkingDots bitmap")
        var nonTransparentPixels = 0
        for i in stride(from: 3, to: rgba.count, by: 4) where rgba[i] > 20 {
            nonTransparentPixels += 1
        }
        XCTAssertGreaterThan(nonTransparentPixels, 20, "ThinkingDots must draw visible circles (got \(nonTransparentPixels) pixels)")
    }
}
