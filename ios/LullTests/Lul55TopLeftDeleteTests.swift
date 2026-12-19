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

    private func components(_ c: Color) -> (r: Double, g: Double, b: Double) {
        let r = c.resolve(in: EnvironmentValues())
        return (Double(r.red), Double(r.green), Double(r.blue))
    }

    /// Relative luminance (WCAG) from the resolved (linear) components.
    private func luminance(_ c: Color) -> Double {
        let x = components(c)
        return 0.2126 * x.r + 0.7152 * x.g + 0.0722 * x.b
    }

    // MARK: Theme

    func testDestructiveRedIsADeeperCalmerRedThanCoral() {
        let red = components(Theme.destructiveRed), coral = components(Theme.coral)
        XCTAssertNotEqual(red.r, coral.r, accuracy: 0.0001)
        XCTAssertLessThan(luminance(Theme.destructiveRed), luminance(Theme.coral), "darker than coral")
        XCTAssertGreaterThan(red.r, red.g * 2, "still clearly a red")
        XCTAssertGreaterThan(red.r, red.b * 2)
    }

    func testDestructiveRedStaysLegibleOnTheDarkSheet() {
        // ≥ 3:1 against the darkest sheet background (a non-text icon on dark glass)
        let fg = luminance(Theme.destructiveRed), bg = luminance(TintPalette.night.bg)
        XCTAssertGreaterThanOrEqual((fg + 0.05) / (bg + 0.05), 3)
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
        for needle in ["Image(systemName: \"xmark\") }.accessibilityLabel(\"Cancel\")",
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

    /// The times sit in a glass card (as on the Log sheets): no longer flush with the section's rounded clip, which cut the "W" of "When".
    func testTheTimesSitInsideAGlassSection() throws {
        let s = try source("Lull/Log/EventForm.swift")
        let body = try section(s, from: "var body: some View", to: "@ViewBuilder private var fields")
        XCTAssertTrue(body.contains("GlassSection { TimeSelector(label: draft.hasEnd ? TimeSelector.startLabel"), "the start or When")
        XCTAssertTrue(body.contains("GlassSection { TimeSelector(label: draft.type == EventKind.sleep ? \"Woke up\""), "the end")
        XCTAssertFalse(body.contains("EdgeInsets(top: 6, leading: 0, bottom: 6, trailing: 0))\n            if draft.hasEnd"),
                       "no bare row flush with the clip")
    }

    // MARK: DecisionDetailView

    func testTheDecisionHasTheSameTopBarAndNoBottomBar() throws {
        let s = try section(try source("Lull/Log/LogViews.swift"), from: "struct DecisionDetailView", to: nil)
        for needle in ["Image(systemName: \"xmark\") }.accessibilityLabel(\"Done\").accessibilityIdentifier(\"closeDecision\")",
                       "EditorTrash.spacer", "EditorTrash(confirm: $confirmDelete)"] {
            XCTAssertTrue(s.contains(needle), needle)
        }
        XCTAssertLessThan(try XCTUnwrap(s.range(of: "xmark")).lowerBound, try XCTUnwrap(s.range(of: "EditorTrash(confirm:")).lowerBound)
        XCTAssertFalse(s.contains("safeAreaBar(edge: .bottom)"), "no Delete bar at the bottom")
        XCTAssertFalse(s.contains("BigButtonStyle"))
    }
}
