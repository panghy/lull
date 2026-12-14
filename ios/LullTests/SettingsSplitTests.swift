import XCTest
@testable import Lull

/// Settings on the iPad in wide landscape: the sections on the left, the selected section's detail on the right. Elsewhere one list.
@MainActor final class SettingsSplitTests: XCTestCase {
    func testTheSectionsAndTheirNames() {
        XCTAssertEqual(SettingsPart.allCases.map(\.title), ["Babies", "Model & key", "Notifications", "Account"])
        XCTAssertEqual(SettingsPart.babies.id, "babies")
        XCTAssertEqual(Set(SettingsPart.allCases.map(\.id)).count, SettingsPart.allCases.count)
    }

    func testOnlyWideLandscapeSplits() {
        XCTAssertTrue(SettingsPart.usesSplit(.wide, contentWidth: 1100))
        XCTAssertFalse(SettingsPart.usesSplit(.portrait, contentWidth: 800))
        XCTAssertFalse(SettingsPart.usesSplit(.compact, contentWidth: 800), "the iPhone keeps today's single list")
    }

    func testTheSingleListHasEverySectionInTodaysOrder() {
        // Babies, Model & key, Notifications, Account: Notifications, then sign out: the order of the list before the split
        XCTAssertEqual(SettingsPart.listBlocks, [.babies, .modelKey, .notifications, .caregivers, .account])
        XCTAssertEqual(Set(SettingsPart.allCases.flatMap(\.blocks)), Set(SettingsPart.listBlocks), "every block is in some part")
        XCTAssertEqual(SettingsPart.modelKey.blocks, [.modelKey], "the model, the key and the cost are one card")
        XCTAssertEqual(SettingsPart.babies.blocks, [.babies])
    }

    func testTheSplitStartsOnBabies() {
        XCTAssertEqual(SettingsPart.initial, .babies)
    }

    func testTheSidebarIsAbout340PointsAndPortraitIsA640Column() {
        XCTAssertEqual(SettingsPart.sidebarWidth, 340)
        XCTAssertEqual(PadSettings.width(.portrait), 640)
    }

    func testAccountHoldsCaregiversAndAccountAndEveryBlockIsInSomePart() {
        XCTAssertEqual(SettingsPart.account.blocks, [.caregivers, .account])
        XCTAssertEqual(Set(SettingsPart.allCases.flatMap(\.blocks)), Set(SettingsPart.listBlocks))
    }
}
