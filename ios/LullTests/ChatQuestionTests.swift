import XCTest
import SwiftData
@testable import Lull

/// A model question is one entry in Chat: the card with its answer buttons. The server's message carries the first question's text
/// too; the app showed that text above the card, so the question read twice.
@MainActor final class ChatQuestionTests: XCTestCase {
    /// The stores' contexts need their containers alive for the whole test: a container that goes out of scope crashes the next fetch.
    var containers: [ModelContainer] = []
    let t = Date(timeIntervalSince1970: 1_796_731_200)
    func question() -> QuestionDTO {
        QuestionDTO(id: "q", items: [QuestionItem(id: "i1", text: "How many naps did he take?", options: ["3", "4"]),
                                      QuestionItem(id: "i2", text: "Did he feed before?", options: ["yes", "no"])],
                    askedAt: t, expiresAt: t.addingTimeInterval(3600))
    }

    func testAnOpenQuestionShowsOnlyTheCard() {
        let m = ChatMessageDTO(id: "m", kind: "question", text: "How many naps did he take?", createdAt: t, question: question())
        XCTAssertFalse(ChatQuestionLayout.showsLeadText(m, answered: false), "the card already says it")
    }

    func testAnAnsweredQuestionKeepsItsTextAsTheRecord() {
        let m = ChatMessageDTO(id: "m", kind: "question", text: "How many naps did he take?", createdAt: t, question: question())
        XCTAssertTrue(ChatQuestionLayout.showsLeadText(m, answered: true))
    }

    func testAnExpiredQuestionHasNoCardSoItsTextShows() {
        let m = ChatMessageDTO(id: "m", kind: "question", text: "How many naps did he take?", createdAt: t, question: nil)
        XCTAssertTrue(ChatQuestionLayout.showsLeadText(m, answered: false))
    }

    func testALeadTextThatIsNotTheFirstQuestionStillShowsAboveTheCard() {
        let m = ChatMessageDTO(id: "m", kind: "question", text: "A quick check before I plan.", createdAt: t, question: question())
        XCTAssertTrue(ChatQuestionLayout.showsLeadText(m, answered: false), "a different line is not a duplicate")
    }

    func testTheSameQuestionTurnIsAddedOnce() throws {
        let c = try LullSchema.container(inMemory: true)
        containers.append(c)
        let mock = MockAPIClient(clock: { self.t }, seed: false)
        let store = AppStore(api: mock, context: c.mainContext, session: SessionStore(useKeychain: false), clock: { self.t })
        let m = ChatMessageDTO(id: "m", kind: "question", text: "x", createdAt: t, question: question())
        let turn = ChatTurn(messages: [m], update: nil, events: [])
        store.receive(turn: turn); store.receive(turn: turn)
        XCTAssertEqual(store.chat.filter { $0.id == "m" }.count, 1)
    }

    func testAllItemsAnsweredOnThisPhoneCountsAsAnsweredEvenWithTheClockBehind() {
        // the phone's clock is behind the server's: the parent's own message looks older than the question
        let m = ChatMessageDTO(id: "m", kind: "question", text: "How many naps did he take?", createdAt: t, question: question())
        let parent = ChatMessageDTO(id: "p", kind: "parent", text: "ok", createdAt: t.addingTimeInterval(-120))
        XCTAssertFalse(ChatQuestionLayout.isAnswered(m, chat: [m, parent], answeredHere: []), "by the clock alone it looks unanswered")
        XCTAssertTrue(ChatQuestionLayout.isAnswered(m, chat: [m, parent], answeredHere: ["q-0"]), "answered here")
        let later = ChatMessageDTO(id: "p2", kind: "parent", text: "ok", createdAt: t.addingTimeInterval(5))
        XCTAssertTrue(ChatQuestionLayout.isAnswered(m, chat: [m, later], answeredHere: []))
    }
}
