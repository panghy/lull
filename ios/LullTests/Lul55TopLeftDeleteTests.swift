import XCTest
import SwiftUI
@testable import Lull

/// LUL-55: Delete moves from the end of the form to a darker-red trash icon beside the × at the top left (`[ × ] [ 🗑 ]  Edit  [ Save ]`),
/// on the editor and the decision detail. The baby card keeps its own "Remove" button at the bottom.
@MainActor final class Lul55TopLeftDeleteTests: XCTestCase {
    private static let root = #filePath.replacingOccurrences(of: "LullTests/Lul55TopLeftDeleteTests.swift", with: "")
    private func source(_ path: String) throws -> String { try String(contentsOfFile: Self.root + path, encoding: .utf8) }

    private func section(_ s: String, from: String, to: String?) throws -> String {
        let lo = try XCTUnwrap(s.range(of: from), from)
        let rest = s[lo.lowerBound...]
        guard let to, let hi = rest.range(of: to) else { return String(rest) }
        return String(rest[..<hi.lowerBound])
    }

    /// WCAG 2 relative luminance: the resolved sRGB components, linearised.
    private func luminance(_ c: Color) -> Double {
        let r = c.resolve(in: EnvironmentValues())
        func lin(_ v: Float) -> Double { let x = Double(v); return x <= 0.04045 ? x / 12.92 : pow((x + 0.055) / 1.055, 2.4) }
        return 0.2126 * lin(r.red) + 0.7152 * lin(r.green) + 0.0722 * lin(r.blue)
    }
    private func contrast(_ a: Color, _ b: Color) -> Double {
        let x = luminance(a), y = luminance(b)
        return (max(x, y) + 0.05) / (min(x, y) + 0.05)
    }

    // MARK: Theme

    func testDestructiveRedIsADeeperCalmerRedThanCoral() {
        let r = Theme.destructiveRed.resolve(in: EnvironmentValues())
        XCTAssertLessThan(luminance(Theme.destructiveRed), luminance(Theme.coral), "darker than coral")
        XCTAssertGreaterThan(r.red, r.green * 2, "still clearly a red"); XCTAssertGreaterThan(r.red, r.blue * 2)
    }

    /// A non-text icon needs 3:1 (WCAG 1.4.11) on every background the bar sits over: each state's sky, top (bgTop) and bottom (bg).
    func testDestructiveRedIsAtLeastThreeToOneOnEveryPalette() {
        for (name, p) in [("awake", TintPalette.awake), ("asleep", TintPalette.asleep), ("night", TintPalette.night)] {
            XCTAssertGreaterThanOrEqual(contrast(Theme.destructiveRed, p.bgTop), 3, "\(name).bgTop")
            XCTAssertGreaterThanOrEqual(contrast(Theme.destructiveRed, p.bg), 3, "\(name).bg")
        }
    }

    // MARK: EventEditor

    /// The trash both editors share: darker red, labelled Delete, and its confirmation hangs off the button (an iPad popover points at it).
    func testTheTrashIsDarkerRedAndCarriesItsOwnConfirmation() throws {
        let s = try section(try source("Lull/Log/LogViews.swift"), from: "struct EditorTrash", to: "struct DecisionDetailView")
        for needle in ["Button(role: .destructive) { confirm = true }", "Image(systemName: \"trash\").foregroundStyle(Theme.destructiveRed)",
                       ".accessibilityLabel(\"Delete\")", ".accessibilityIdentifier(\"deleteEvent\")",
                       ".confirmationDialog(\"Delete this entry?\", isPresented: $confirm, titleVisibility: .visible)",
                       ".accessibilityIdentifier(\"confirmDelete\")", "ToolbarSpacer(.fixed, placement: .topBarLeading)"] {
            XCTAssertTrue(s.contains(needle), needle)
        }
        let trash = try XCTUnwrap(s.range(of: "Image(systemName: \"trash\")")), dialog = try XCTUnwrap(s.range(of: ".confirmationDialog("))
        XCTAssertLessThan(trash.lowerBound, dialog.lowerBound, "the dialog is attached to the trash button")
    }

    func testTheEditorHasCloseThenTrashOnTheLeftAndSaveOnTheRight() throws {
        let s = try section(try source("Lull/Log/LogViews.swift"), from: "struct EventEditor", to: "struct LogListView")
        for needle in ["Image(systemName: \"xmark\") }.accessibilityLabel(\"Cancel\").accessibilityIdentifier(\"closeEvent\")",
                       "EditorTrash.spacer", "ToolbarItem(placement: .topBarLeading)", "EditorTrash(confirm: $confirmDelete)",
                       ".accessibilityIdentifier(\"saveEvent\")", "placement: .confirmationAction"] {
            XCTAssertTrue(s.contains(needle), needle)
        }
        XCTAssertFalse(s.contains("onDelete:"), "the form no longer carries Delete")
        XCTAssertFalse(s.contains("Button(\"Cancel\")"), "an × now, labelled Cancel for VoiceOver")
        XCTAssertFalse(s.contains(".confirmationDialog("), "not on the whole form: on the trash")
        XCTAssertFalse(s.contains(".cancellationAction"), "the system puts that after the leading trash: the × is the first leading item")
        let x = try XCTUnwrap(s.range(of: "Image(systemName: \"xmark\")")), trash = try XCTUnwrap(s.range(of: "EditorTrash(confirm:"))
        let save = try XCTUnwrap(s.range(of: "Button(\"Save\")"))
        XCTAssertLessThan(x.lowerBound, trash.lowerBound, "× first, the trash beside it")
        XCTAssertLessThan(trash.lowerBound, save.lowerBound)
    }

    func testTheFormNoLongerEndsInADeleteButton() throws {
        let s = try source("Lull/Log/EventForm.swift")
        XCTAssertFalse(s.contains("deleteEvent"))
        XCTAssertFalse(s.contains("onDelete"))
    }

    func testTheBabyCardKeepsItsRemoveButton() throws {
        XCTAssertTrue(try source("Lull/Babies/BabiesViews.swift").contains("babyRemove"))
    }

    /// The times sit in a glass card (as on the Log sheets). The on-screen inset (the "W" of "When" clear of the clip) is checked by
    /// HistoryEditUITests.testTheEditorsTrashSitsBesideTheCloseAndAsksBeforeDeleting.
    func testTheTimesSitInsideAGlassSection() throws {
        let s = try source("Lull/Log/EventForm.swift")
        let body = try section(s, from: "var body: some View", to: "@ViewBuilder private var fields")
        XCTAssertTrue(body.contains("GlassSection { TimeSelector(label: draft.hasEnd ? TimeSelector.startLabel"), "the start or When")
        XCTAssertTrue(body.contains("TimeSelector(label: EventDraft.endLabel(type: draft.type)"), "the end, in the same card (LUL-78)")
    }

    // MARK: DecisionDetailView

    func testTheDecisionHasTheSameTopBarAndNoBottomBar() throws {
        let s = try section(try source("Lull/Log/LogViews.swift"), from: "struct DecisionDetailView", to: nil)
        for needle in ["Image(systemName: \"xmark\") }.accessibilityLabel(\"Close\").accessibilityIdentifier(\"closeDecision\")",
                       "EditorTrash.spacer", "EditorTrash(confirm: $confirmDelete)"] {
            XCTAssertTrue(s.contains(needle), needle)
        }
        XCTAssertLessThan(try XCTUnwrap(s.range(of: "xmark")).lowerBound, try XCTUnwrap(s.range(of: "EditorTrash(confirm:")).lowerBound)
        XCTAssertFalse(s.contains("safeAreaBar(edge: .bottom)"), "no Delete bar at the bottom")
        XCTAssertFalse(s.contains("BigButtonStyle"))
    }
}
