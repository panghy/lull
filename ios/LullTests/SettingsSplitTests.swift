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

    /// TF31 round 2: the sections list and the detail start on one line, under the header margin (at least 16 pt), with matching 12 pt scroll
    /// margins, and the split sits beside the rail like every other tab (a 1 pt hairline gap, not the rail's 92 pt again).
    func testTheSplitsTwoColumnsShareOneTopAndNoSecondRailInset() {
        XCTAssertEqual(SettingsPart.splitTop(headerTop: 12), 16)
        XCTAssertEqual(SettingsPart.splitTop(headerTop: 0), 16)
        XCTAssertEqual(SettingsPart.splitTop(headerTop: 24), 24)
        XCTAssertEqual(SettingsPart.splitTop(headerTop: EdgeMargins.top(safeTop: 0)), 24, "a window with no status bar: 24 from the edge")
        XCTAssertEqual(SettingsPart.splitScrollTopMargin, 12)
        XCTAssertEqual(SettingsPart.splitLeadingInset, 1, "beside the rail, as the single list and History")
        XCTAssertLessThan(SettingsPart.splitLeadingInset, LayoutMode.railWidth)
    }

    /// LUL-17: on the Duo (iPhone idiom) the two columns touched; each side of the hairline keeps its own explicit inset.
    func testTheSplitsColumnsKeepAClearGutterAcrossTheHairline() {
        XCTAssertGreaterThanOrEqual(SettingsPart.splitDividerGutter, 12, "each side of the hairline")
        XCTAssertGreaterThanOrEqual(2 * SettingsPart.splitDividerGutter, 24, "card to card across the hairline")
        XCTAssertEqual(SettingsPart.splitLeadingInset, 1)
        XCTAssertEqual(SettingsPart.sidebarWidth, 340)
        XCTAssertEqual(SettingsPart.splitScrollTopMargin, 12)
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

    /// LUL-59: keeps `IPadUITests`'s portrait split-Settings threshold locked to production's `LayoutMode.secondPaneMinContent` / `SettingsPart.usesSplit`.
    func testUITestSplitThresholdMatchesProduction() {
        let threshold = SettingsSplitUITestThreshold.minContentWidth
        XCTAssertEqual(threshold, LayoutMode.secondPaneMinContent)
        XCTAssertTrue(SettingsPart.usesSplit(.rail, contentWidth: threshold))
        XCTAssertFalse(SettingsPart.usesSplit(.rail, contentWidth: threshold - 0.1))
    }
}
