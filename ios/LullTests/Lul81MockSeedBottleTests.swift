import XCTest
@testable import Lull

/// LUL-81 round 4: the mock's seeded day has a 1:40 PM bottle. Seeded with `updatedAt: now`, BottleFollowUp read that as "logged just now"
/// and Home showed the follow-up card (in the headline's place) in every UI test at 2:10–2:50 PM that never asked for it. Seeded past
/// events carry their own time as their last write; only LULL_BOTTLE_FOLLOWUP seeds a bottle the card asks about.
@MainActor final class Lul81MockSeedBottleTests: XCTestCase {
    func testTheDefaultSeedHasNoBottleToAskAboutAtTheUITestTimes() async throws {
        XCTAssertNil(ProcessInfo.processInfo.environment["LULL_BOTTLE_FOLLOWUP"])
        let cal = Calendar.current
        for (h, m) in [(14, 10), (14, 30), (14, 40), (14, 50)] {
            let now = cal.date(from: DateComponents(year: 2026, month: 12, day: 8, hour: h, minute: m))!
            let mock = MockAPIClient(clock: { now })
            let page = try await mock.sync(since: nil, limit: 1000)
            XCTAssertTrue(page.events.contains { $0.id == "seed-bottle" }, "the seeded 1:40 PM bottle is there")
            XCTAssertNil(BottleFollowUp.bottle(events: page.events, now: now), "\(h):\(m): no follow-up card from the default seed")
        }
    }

    /// The seeded day's past events were written when they happened, not at launch.
    func testSeededPastBottlesWereLastWrittenAtTheirOwnTime() async throws {
        let now = Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 8, hour: 14, minute: 10))!
        let page = try await MockAPIClient(clock: { now }).sync(since: nil, limit: 1000)
        for e in page.events where e.type == EventKind.bottle {
            XCTAssertEqual(e.updatedAt, e.end ?? e.start, e.id)
        }
    }
}
