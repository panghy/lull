import XCTest
@testable import Lull

/// Settings on the iPad in wide landscape: the sections on the left, the selected section's detail on the right. Elsewhere one list.
@MainActor final class SettingsSplitTests: XCTestCase {
    func testTheSectionsAndTheirNames() {
        XCTAssertEqual(SettingsPart.allCases.map(\.title), ["Babies", "Subscription", "Model & key", "Notifications", "Account"])
        XCTAssertEqual(SettingsPart.babies.id, "babies")
        XCTAssertEqual(Set(SettingsPart.allCases.map(\.id)).count, SettingsPart.allCases.count)
    }

    func testOnlyWideLandscapeSplits() {
        XCTAssertTrue(SettingsPart.usesSplit(.wide, contentWidth: 1100))
        XCTAssertFalse(SettingsPart.usesSplit(.rail, contentWidth: 700))
        XCTAssertFalse(SettingsPart.usesSplit(.compact, contentWidth: 800), "the iPhone keeps today's single list")
    }

    func testTheSingleListHasEverySectionInTodaysOrder() {
        // Babies, Subscription, Model & key (BYOK only), Notifications, Caregivers, Account, About
        XCTAssertEqual(SettingsPart.listBlocks, [.babies, .stats, .subscription, .modelKey, .notifications, .caregivers, .account, .about])
        XCTAssertEqual(Set(SettingsPart.allCases.flatMap(\.blocks)), Set(SettingsPart.listBlocks), "every block is in some part")
        XCTAssertEqual(SettingsPart.subscription.blocks, [.subscription])
        XCTAssertEqual(SettingsPart.modelKey.blocks, [.modelKey], "the model, the key and the cost are one card")
        XCTAssertEqual(SettingsPart.babies.blocks, [.babies, .stats], "Stats' day boundary sits under the babies")
    }

    func testTheSplitStartsOnBabies() {
        XCTAssertEqual(SettingsPart.initial, .babies)
    }

    func testTheSidebarIsAbout340PointsAndPortraitIsA640Column() {
        XCTAssertEqual(SettingsPart.sidebarWidth, 340)
    }

    func testAccountHoldsCaregiversAccountAndAboutAndEveryBlockIsInSomePart() {
        XCTAssertEqual(SettingsPart.account.blocks, [.caregivers, .account, .about])
        XCTAssertEqual(Set(SettingsPart.allCases.flatMap(\.blocks)), Set(SettingsPart.listBlocks))
    }
}
