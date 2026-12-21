import XCTest
@testable import Lull

/// LUL-67: LULL_SEED_CHAT_COUNT (the mock's long seeded thread) is a count of messages: a negative one seeds none, where it used to
/// build the range 0..<-n and trap.
@MainActor final class MockSeedChatTests: XCTestCase {
    func testTheSeedCountIsNeverNegative() {
        XCTAssertEqual(MockAPIClient.longSeedChatCount("-1"), 0)
        XCTAssertEqual(MockAPIClient.longSeedChatCount("-300"), 0)
        XCTAssertEqual(MockAPIClient.longSeedChatCount("0"), 0)
    }

    func testTheSeedCountKeepsAValidCountAndDefaultsTo24() {
        XCTAssertEqual(MockAPIClient.longSeedChatCount("300"), 300)
        XCTAssertEqual(MockAPIClient.longSeedChatCount(nil), 24)
        XCTAssertEqual(MockAPIClient.longSeedChatCount("many"), 24)
    }
}
