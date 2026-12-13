import XCTest
@testable import Lull

/// Settings on the iPad in wide landscape: the sections on the left, the selected section's detail on the right. Elsewhere one list.
@MainActor final class SettingsSplitTests: XCTestCase {
    func testTheSectionsAndTheirNames() {
        XCTAssertEqual(SettingsPart.allCases.map(\.title), ["Babies", "Model & key", "Night mode", "Notifications", "Account"])
        XCTAssertEqual(SettingsPart.babies.id, "babies")
        XCTAssertEqual(Set(SettingsPart.allCases.map(\.id)).count, SettingsPart.allCases.count)
    }

    func testOnlyWideLandscapeSplits() {
        XCTAssertTrue(SettingsPart.usesSplit(.wide))
        XCTAssertFalse(SettingsPart.usesSplit(.portrait))
        XCTAssertFalse(SettingsPart.usesSplit(.compact), "the iPhone keeps today's single list")
    }

    func testTheSingleListHasEverySectionInTodaysOrder() {
        // Babies, the key, the model, Night, Cost, Notifications, then sign out: the order of the list before the split
        XCTAssertEqual(SettingsPart.listBlocks, [.babies, .key, .model, .night, .cost, .notifications, .account])
        XCTAssertEqual(Set(SettingsPart.allCases.flatMap(\.blocks)), Set(SettingsPart.listBlocks), "every block is in some part")
        XCTAssertEqual(SettingsPart.modelKey.blocks, [.key, .model, .cost])
        XCTAssertEqual(SettingsPart.babies.blocks, [.babies])
    }

    func testTheSplitStartsOnBabies() {
        XCTAssertEqual(SettingsPart.initial, .babies)
    }
}
