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
        XCTAssertEqual(PadSettings.width(.portrait), 640)
        XCTAssertNil(PadSettings.width(.wide), "wide is a split view that fills the page")
    }

    func testOnlyThePortraitBarHasLabels() {
        XCTAssertFalse(LayoutMode.compact.barShowsLabels)
        XCTAssertTrue(LayoutMode.portrait.barShowsLabels)
    }

    func testTheKeyboardShortcuts() {
        XCTAssertEqual(PadShortcuts.items.map(\.title), ["Log", "Asleep", "Awake", "Home", "Chat", "Log list", "Settings"])
        XCTAssertEqual(PadShortcuts.items.map(\.key), ["n", "s", "w", "1", "2", "3", "4"])
        XCTAssertEqual(Set(PadShortcuts.items.map { "\($0.key)\($0.shift)" }).count, PadShortcuts.items.count, "no two share a key")
        XCTAssertTrue(PadShortcuts.item(titled: "Asleep")!.shift, "⌘⇧S, so it is not mistaken for Save")
        // ⌘⇧W's menu item says what the wake button says: Night waking at night, Up for the day near the morning
        let w = PadShortcuts.item(titled: "Awake")!
        XCTAssertEqual(PadShortcuts.title(w, wake: .awake), "Awake")
        XCTAssertEqual(PadShortcuts.title(w, wake: .nightWaking), "Night waking")
        XCTAssertEqual(PadShortcuts.title(w, wake: .upForTheDay), "Up for the day")
        XCTAssertEqual(PadShortcuts.title(PadShortcuts.item(titled: "Asleep")!, wake: .nightWaking), "Asleep")
    }

    // MARK: the shortcuts respect the sleep lock and an open sheet

    func testAsleepAndAwakeShortcutsWaitForTheLockAndNeverReplaceASheet() {
        // Asleep: only while awake, not locked, no sheet
        XCTAssertTrue(PadShortcuts.allows("Asleep", phase: .awake, sheetOpen: false, locked: false))
        XCTAssertFalse(PadShortcuts.allows("Asleep", phase: .awake, sheetOpen: false, locked: true), "the 15 s lock")
        XCTAssertFalse(PadShortcuts.allows("Asleep", phase: .awake, sheetOpen: true, locked: false), "a sheet is open")
        XCTAssertFalse(PadShortcuts.allows("Asleep", phase: .asleep, sheetOpen: false, locked: false), "already asleep")
        // Awake: only while asleep
        XCTAssertTrue(PadShortcuts.allows("Awake", phase: .asleep, sheetOpen: false, locked: false))
        XCTAssertFalse(PadShortcuts.allows("Awake", phase: .asleep, sheetOpen: false, locked: true))
        XCTAssertFalse(PadShortcuts.allows("Awake", phase: .asleep, sheetOpen: true, locked: false))
        XCTAssertFalse(PadShortcuts.allows("Awake", phase: .awake, sheetOpen: false, locked: false))
        // Log does not replace a sheet either; the tabs are always allowed
        XCTAssertTrue(PadShortcuts.allows("Log", phase: .awake, sheetOpen: false, locked: false))
        XCTAssertFalse(PadShortcuts.allows("Log", phase: .awake, sheetOpen: true, locked: false))
        XCTAssertTrue(PadShortcuts.allows("Chat", phase: .asleep, sheetOpen: true, locked: true))
    }

    func testTheGlanceHasTheSameButtonsAsHome() {
        XCTAssertEqual(HomeAction.buttons(for: .awake), [.asleep, .feeding])
        XCTAssertEqual(HomeAction.buttons(for: .asleep), [.stirring, .awake])
        XCTAssertTrue(HomeAction.stirring.isSleepControl); XCTAssertTrue(HomeAction.asleep.isSleepControl); XCTAssertTrue(HomeAction.awake.isSleepControl)
        XCTAssertFalse(HomeAction.feeding.isSleepControl, "Feeding is never locked")
    }
}
