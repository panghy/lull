import XCTest
import SwiftData
@testable import Lull

/// The Ask page's typed text lives in the store, so folding or unfolding the phone (which builds the page again) keeps it.
@MainActor final class ChatInputTests: XCTestCase {
    /// The store's context needs its container alive for the whole test.
    var containers: [ModelContainer] = []

    func testTheTypedTextSurvivesAPageRebuildAndGoesWithASignOut() throws {
        let c = try LullSchema.container(inMemory: true); containers.append(c)
        let session = SessionStore(useKeychain: false); session.token = "t1"
        let now = Date(timeIntervalSince1970: 1_796_000_000)
        let s = AppStore(api: MockAPIClient(clock: { now }, seed: false), context: c.mainContext, session: session, clock: { now })
        XCTAssertEqual(s.chatInput, "")
        s.chatInput = "is the nap on tra"
        XCTAssertEqual(s.chatInput, "is the nap on tra", "a rebuilt ChatView reads it back")
        s.wipeLocal()
        XCTAssertEqual(s.chatInput, "", "the next account does not inherit it")
    }
}
