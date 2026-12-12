import XCTest
import SwiftUI
@testable import Lull

/// iPad layouts of every tab: Chat with a Today-at-a-glance panel, Settings in a readable column, labels on the portrait bar, the status
/// beside the buttons in portrait, and the keyboard shortcuts.
@MainActor final class IPadTabsTests: XCTestCase {
    func testChatIsAColumnOf760PointsWithAGlancePanelInWideLandscape() {
        XCTAssertEqual(PadChat.layout(.compact), .plain)
        XCTAssertEqual(PadChat.layout(.portrait), .column)
        XCTAssertEqual(PadChat.layout(.wide), .columnWithGlance)
        XCTAssertEqual(PadChat.columnWidth, 760)
        XCTAssertEqual(PadChat.glanceWidth, 380)
    }

    func testSettingsIsAReadableColumnOnTheIPad() {
        XCTAssertNil(PadSettings.width(.compact))
        XCTAssertEqual(PadSettings.width(.portrait), 720)
        XCTAssertEqual(PadSettings.width(.wide), 720)
    }

    func testThePortraitBarHasLabelsAndThePortraitStatusSitsBesideTheButtons() {
        XCTAssertFalse(LayoutMode.compact.barShowsLabels)
        XCTAssertTrue(LayoutMode.portrait.barShowsLabels)
        XCTAssertFalse(LayoutMode.compact.statusBesideButtons)
        XCTAssertTrue(LayoutMode.portrait.statusBesideButtons)
        XCTAssertFalse(LayoutMode.wide.statusBesideButtons, "wide has its own column")
    }

    func testTheKeyboardShortcuts() {
        XCTAssertEqual(PadShortcuts.items.map(\.title), ["Log", "Asleep", "Awake", "Home", "Chat", "Log list", "Settings"])
        XCTAssertEqual(PadShortcuts.items.map(\.key), ["n", "s", "w", "1", "2", "3", "4"])
        XCTAssertEqual(Set(PadShortcuts.items.map { "\($0.key)\($0.shift)" }).count, PadShortcuts.items.count, "no two share a key")
        XCTAssertTrue(PadShortcuts.item(titled: "Asleep")!.shift, "⌘⇧S, so it is not mistaken for Save")
    }
}
