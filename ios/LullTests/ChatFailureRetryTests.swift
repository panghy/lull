import XCTest
import SwiftData
@testable import Lull

/// Retry under a chat reply that failed: which replies are failures, which message each one sends again, and that it goes once a reply works.
@MainActor final class ChatFailureRetryTests: XCTestCase {
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    func parent(_ id: String, _ text: String) -> ChatMessageDTO { ChatMessageDTO(id: id, kind: "parent", text: text, createdAt: t0) }
    func model(_ id: String, _ text: String) -> ChatMessageDTO { ChatMessageDTO(id: id, kind: "model", text: text, createdAt: t0) }

    func testTheServersAndThePhonesFailuresOfferRetryWithTheirMessage() {
        let chat = [parent("p1", "How is the day going?"), model("f1", ChatFailureRetry.serverFailed)]
        XCTAssertEqual(ChatFailureRetry.retries(chat, now: t0), ["f1": "How is the day going?"])
        XCTAssertEqual(ChatFailureRetry.retries([parent("p1", "Nap?"), model("f1", ChatFailureRetry.serverUnavailable)], now: t0), ["f1": "Nap?"])
        XCTAssertEqual(ChatFailureRetry.retries([parent("p1", "Nap?"), model("f1", ChatFailureRetry.clientOffline)], now: t0), ["f1": "Nap?"])
        XCTAssertTrue(ChatFailureRetry.isLocalOnly(model("f1", ChatFailureRetry.clientOffline)), "the phone's own line: the server never had it")
        XCTAssertFalse(ChatFailureRetry.isLocalOnly(model("f1", ChatFailureRetry.serverFailed)), "the server's line is in its thread")
    }

    /// Two failures in a row: Retry only on the latest (retrying the older one would send it after the newer, out of order).
    func testTwoFailuresInARowOnlyTheLatestOffersRetry() {
        let chat = [parent("p1", "First"), model("f1", ChatFailureRetry.serverFailed),
                    parent("p2", "Second"), model("f2", ChatFailureRetry.clientOffline)]
        XCTAssertEqual(ChatFailureRetry.retries(chat, now: t0), ["f2": "Second"])
    }

    /// Only while the failure is recent: "he just woke up" sent again hours later would log it at the wrong time.
    func testRetryIsOfferedForThirtyMinutes() {
        let chat = [parent("p1", "He just woke up"), model("f1", ChatFailureRetry.serverFailed)]
        XCTAssertEqual(ChatFailureRetry.retries(chat, now: t0.addingTimeInterval(29 * 60)), ["f1": "He just woke up"])
        XCTAssertEqual(ChatFailureRetry.retries(chat, now: t0.addingTimeInterval(30 * 60)), ["f1": "He just woke up"], "30 minutes exactly")
        XCTAssertEqual(ChatFailureRetry.retries(chat, now: t0.addingTimeInterval(30 * 60 + 1)), [:], "older: no Retry")
    }

    func testAReplyThatWorkedAfterThemRemovesEveryRetry() {
        let failed = [parent("p1", "First"), model("f1", ChatFailureRetry.serverFailed)]
        XCTAssertEqual(ChatFailureRetry.retries(failed + [parent("p2", "First"), model("r1", "He is on track.")], now: t0), [:], "the retry worked")
        let question = ChatMessageDTO(id: "q1", kind: "question", text: "A quick question.", createdAt: t0)
        XCTAssertEqual(ChatFailureRetry.retries(failed + [parent("p2", "Teething"), question], now: t0), [:], "a question is a reply too")
        // a later failure keeps its own Retry
        XCTAssertEqual(ChatFailureRetry.retries(failed + [parent("p2", "x"), model("r1", "Fine."), parent("p3", "y"), model("f3", ChatFailureRetry.serverFailed)], now: t0),
                       ["f3": "y"])
    }

    func testOtherRepliesNeverOfferRetry() {
        for text in ["Add an OpenRouter key in Settings to chat with Lull.", "Your OpenRouter account is out of credit.",
                     "AI chat is paused without an active Lull plan. You can still log events manually, or resume AI planning anytime.",
                     "Chat is not available yet. You can still log events and see them on Home.",
                     "I lost the connection before the reply finished. It will show here when it is ready.", "He is on track."] {
            XCTAssertFalse(ChatFailureRetry.isFailure(model("m", text)), text)
            XCTAssertEqual(ChatFailureRetry.retries([parent("p", "Hi"), model("m", text)], now: t0), [:], text)
        }
        var doctor = model("d", ChatFailureRetry.serverFailed); doctor.safety = "doctor"
        XCTAssertFalse(ChatFailureRetry.isFailure(doctor), "the doctor line is never a failure")
        XCTAssertEqual(ChatFailureRetry.retries([model("f1", ChatFailureRetry.serverFailed)], now: t0), [:], "no message before it: nothing to send")
    }

    // MARK: The store

    var containers: [ModelContainer] = []
    func makeStore() throws -> (AppStore, MockAPIClient) {
        let mock = MockAPIClient(clock: { self.t0 }, seed: false)
        let c = try LullSchema.container(inMemory: true); containers.append(c)
        let session = SessionStore(useKeychain: false); session.token = "t1"
        return (AppStore(api: mock, context: c.mainContext, session: session, clock: { self.t0 }), mock)
    }

    /// Offline, the phone wrote the failure itself and the server never had the message: Retry drops both and sends the message again.
    func testRetryAfterTheServerWasUnreachableSendsAgainWithoutDuplicates() async throws {
        let (store, mock) = try makeStore()
        mock.failOnce["chat"] = .offline
        await store.send("How is the day going?")
        let failure = try XCTUnwrap(store.chat.last)
        XCTAssertEqual(failure.text, ChatFailureRetry.clientOffline)
        XCTAssertEqual(ChatFailureRetry.retries(store.chat, now: t0)[failure.id], "How is the day going?")
        await store.retryChat(failureID: failure.id)
        XCTAssertEqual(store.chat.filter { $0.kind == "parent" }.map(\.text), ["How is the day going?"], "the message once")
        XCTAssertFalse(store.chat.contains { $0.text == ChatFailureRetry.clientOffline }, "the stale line is gone")
        XCTAssertTrue(store.chat.contains { $0.kind == "model" }, "the reply came")
        XCTAssertEqual(ChatFailureRetry.retries(store.chat, now: t0), [:], "no Retry left")
    }

    /// The server's failure is in its thread: Retry keeps it and sends the message again; the working reply then hides the Retry.
    func testRetryAfterTheServersFailureSendsAgain() async throws {
        let (store, mock) = try makeStore()
        mock.chatModelFailOnce = true
        await store.send("Nap?")
        let failure = try XCTUnwrap(store.chat.last(where: { $0.kind == "model" }))
        XCTAssertEqual(failure.text, ChatFailureRetry.serverFailed)
        await store.retryChat(failureID: failure.id)
        XCTAssertEqual(mock.chatSendCount, 2)
        XCTAssertTrue(store.chat.contains { $0.id == failure.id }, "the server's line stays")
        XCTAssertEqual(ChatFailureRetry.retries(store.chat, now: t0), [:])
    }

    // MARK: What send() writes when it fails

    /// The server answered with a refusal (409 no_key, a cap): its own words, and no Retry (sending again would get the same answer).
    func testAServerRefusalShowsItsMessageWithoutRetry() async throws {
        let (store, mock) = try makeStore()
        mock.failOnce["chat"] = .server(409, #"{"error":{"code":"no_key","message":"Add an OpenRouter key in Settings to chat with Lull."}}"#)
        await store.send("Nap?")
        XCTAssertEqual(store.chat.last?.text, "Add an OpenRouter key in Settings to chat with Lull.")
        XCTAssertEqual(ChatFailureRetry.retries(store.chat, now: t0), [:])
        XCTAssertFalse(store.chat.contains { $0.text == ChatFailureRetry.clientOffline }, "not the offline line: the server was reached")
    }

    /// A server error (5xx): Retry, but the message is kept (the server may have it).
    func testAServerErrorOffersRetryAndKeepsTheMessage() async throws {
        let (store, mock) = try makeStore()
        mock.failOnce["chat"] = .server(503, #"{"error":{"code":"model_unavailable","message":"The model is unavailable."}}"#)
        await store.send("Nap?")
        let failure = try XCTUnwrap(store.chat.last)
        XCTAssertEqual(failure.text, ChatFailureRetry.serverUnavailable)
        XCTAssertEqual(ChatFailureRetry.retries(store.chat, now: t0), [failure.id: "Nap?"])
        XCTAssertFalse(ChatFailureRetry.isLocalOnly(failure), "only a send that never reached the server is local")
    }

    /// No connection: the phone's own line, with Retry, and it is local.
    func testNoConnectionWritesTheOfflineLineWithRetry() async throws {
        let (store, mock) = try makeStore()
        mock.failOnce["chat"] = .offline
        await store.send("Nap?")
        let failure = try XCTUnwrap(store.chat.last)
        XCTAssertEqual(failure.text, ChatFailureRetry.clientOffline)
        XCTAssertTrue(ChatFailureRetry.isLocalOnly(failure))
        XCTAssertEqual(ChatFailureRetry.retries(store.chat, now: t0), [failure.id: "Nap?"])
    }
}
