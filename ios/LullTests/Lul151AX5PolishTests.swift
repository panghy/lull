import SwiftUI
import XCTest
@testable import Lull

/// LUL-151: AX5 polish for Onboarding pronoun chips (`StatsFlow` on narrow phones), stacked Birth date / Due date pickers
/// without duplicate VoiceOver labels, and uniform iPad rail label scaling ("Settings" matching all 4 siblings).
@MainActor final class Lul151AX5PolishTests: XCTestCase {
    var cal: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }()
    var harness: LayoutHarness?

    override func tearDown() async throws {
        if let h = harness { await h.close() }
        harness = nil
    }

    // MARK: - 1. PronounChips SE AX5 Flow Layout

    func testPronounChipsUseSingleRowAtDefaultAndWrapWholeInFlowAtSEAX5() async throws {
        XCTAssertEqual(PronounChips.axHorizontalPadding, 20)
        for size in DynamicTypeSize.allCases {
            XCTAssertEqual(PronounChips.usesFlowLayout(for: size), size.isAccessibilitySize, "\(size)")
        }

        let ids = ["pronoun.he", "pronoun.she", "pronoun.they"]

        // Default (.large) on iPhone SE: single row, all 3 chips share one midY
        let defaultView = VStack { PronounChips(selection: .constant(.they), idPrefix: "pronoun") }.padding(.horizontal, 24)
        let hDefault = try LayoutHarness(defaultView, device: .iPhoneSE, typeSize: .large)
        harness = hDefault
        let defaultSettled = await hDefault.settle(ids)
        XCTAssertTrue(defaultSettled, "PronounChips default settled: \(hDefault.frames)")
        let dHe = hDefault.frame("pronoun.he")
        let dShe = hDefault.frame("pronoun.she")
        let dThey = hDefault.frame("pronoun.they")
        await hDefault.close()
        harness = nil

        XCTAssertEqual(dHe.midY, dShe.midY, accuracy: 2.0, "default: He and She share one row")
        XCTAssertEqual(dShe.midY, dThey.midY, accuracy: 2.0, "default: She and They share one row")
        XCTAssertGreaterThanOrEqual(dThey.height, 44 - 0.5)

        // AX5 on iPhone SE: StatsFlow wraps chips whole with >= 44 pt height, zero overlap, inside SE width
        let singleLineTheyHeight = UIHostingController(
            rootView: Text("They").font(Theme.ui(15, weight: .medium)).fixedSize().environment(\.dynamicTypeSize, .accessibility5)
        ).sizeThatFits(in: CGSize(width: 1000, height: 400)).height

        let ax5View = ScrollView {
            VStack(alignment: .leading) {
                PronounChips(selection: .constant(.they), idPrefix: "pronoun")
            }
            .padding(.horizontal, 24)
        }
        let hAX5 = try LayoutHarness(ax5View, device: .iPhoneSE, typeSize: .accessibility5)
        harness = hAX5
        let ax5Settled = await hAX5.settle(ids)
        XCTAssertTrue(ax5Settled, "PronounChips SE AX5 settled: \(hAX5.frames)")
        let aHe = hAX5.frame("pronoun.he")
        let aShe = hAX5.frame("pronoun.she")
        let aThey = hAX5.frame("pronoun.they")
        await hAX5.close()
        harness = nil

        let chips = [aHe, aShe, aThey]
        for (idx, rect) in chips.enumerated() {
            XCTAssertLessThanOrEqual(rect.maxX, LayoutHarness.Device.iPhoneSE.size.width + 0.5, "chip \(idx) stays on SE screen \(rect)")
            XCTAssertGreaterThanOrEqual(rect.height, 44 - 0.5, "chip \(idx) meets 44 pt touch target")
            XCTAssertLessThanOrEqual(rect.height, singleLineTheyHeight + 22, "chip \(idx) stays single-line (no mid-word wrap): \(rect) vs line \(singleLineTheyHeight)")
        }
        for i in 0..<chips.count {
            for j in (i + 1)..<chips.count {
                let both = chips[i].intersection(chips[j])
                XCTAssertTrue(both.isNull || both.width <= 0.5 || both.height <= 0.5, "chips \(i) and \(j) must not overlap: \(both)")
            }
        }
    }

    // MARK: - 2. Stacked Birth Date & Due Date Pickers Without Double VoiceOver Label

    func testBirthDateAndDueDatePickersStackCenteredAtAX5WithoutDoubleVoiceOverLabel() async throws {
        for size in DynamicTypeSize.allCases {
            XCTAssertEqual(BabyCardFields.stacksDatePickers(for: size), size.isAccessibilitySize, "\(size)")
        }

        let now = cal.date(from: DateComponents(year: 2026, month: 12, day: 8, hour: 14, minute: 10))!
        var draft = BabyDraft(now: now, calendar: cal)
        draft.birthDateChosen = true
        draft.hasDueDate = true

        let view = ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                BabyCardFields(draft: .constant(draft), showsDreamFeed: false)
            }
            .padding(.horizontal, 24)
        }
        let h = try LayoutHarness(view, device: .iPhone17Pro, typeSize: .accessibility5)
        harness = h
        let ids = ["birthDate.label", "birthDate.picker", "dueDate.label", "dueDate.picker"]
        let settled = await h.settle(ids)
        XCTAssertTrue(settled, "BabyCardFields AX5 date pickers settled: \(h.frames)")
        let birthLabel = h.frame("birthDate.label")
        let birthPicker = h.frame("birthDate.picker")
        let dueLabel = h.frame("dueDate.label")
        let duePicker = h.frame("dueDate.picker")
        await h.close()
        harness = nil

        XCTAssertGreaterThanOrEqual(birthPicker.minY, birthLabel.maxY - 1.0, "Birth date picker stacks below its label (\(birthPicker) vs \(birthLabel))")
        XCTAssertGreaterThanOrEqual(duePicker.minY, dueLabel.maxY - 1.0, "Due date picker stacks below its label (\(duePicker) vs \(dueLabel))")
        XCTAssertLessThanOrEqual(birthPicker.maxX, LayoutHarness.Device.iPhone17Pro.size.width + 0.5, "Birth date picker fits on 17 Pro")
        XCTAssertLessThanOrEqual(duePicker.maxX, LayoutHarness.Device.iPhone17Pro.size.width + 0.5, "Due date picker fits on 17 Pro")

        // Verify stacked visual headings carry `.accessibilityHidden(true)` so VoiceOver does not double-read alongside DatePicker's `.accessibilityLabel`
        let root = #filePath.replacingOccurrences(of: "LullTests/Lul151AX5PolishTests.swift", with: "")
        let source = try String(contentsOfFile: root + "Lull/Onboarding/OnboardingView.swift", encoding: .utf8)
        let start = try XCTUnwrap(source.range(of: "struct BabyCardFields"))
        let end = try XCTUnwrap(source.range(of: "private struct KeyStep"))
        let body = String(source[start.lowerBound..<end.lowerBound])
        XCTAssertEqual(body.components(separatedBy: ".accessibilityHidden(true)").count - 1, 2,
                       "both stacked Birth date and Due date headings must hide from VoiceOver to prevent double-reading")
        XCTAssertTrue(body.contains(".accessibilityLabel(\"Birth date\")"))
        XCTAssertTrue(body.contains(".accessibilityLabel(\"Due date\")"))
    }

    // MARK: - 3. iPad Rail Uniform Label Scaling ("Settings" Matches Siblings at AX5)

    func testIPadRailSettingsLabelScalesUniformlyWithAllFourSiblingsAtAX5() async throws {
        let view = NavRailView(selection: .constant(.home), openLog: {}, safeInsets: EdgeInsets(top: 24, leading: 0, bottom: 20, trailing: 0))
        let h = try LayoutHarness(view, device: .iPadPro13, typeSize: .accessibility5)
        harness = h
        let ids = NavRail.items.flatMap { ["rail.item.\($0.tab.rawValue)", "rail.icon.\($0.tab.rawValue)", "rail.label.\($0.tab.rawValue)"] }
        let settled = await h.settle(ids)
        XCTAssertTrue(settled, "iPad rail AX5 settled: \(h.frames)")

        let homeLabel = h.frame("rail.label.home")
        for item in NavRail.items {
            let t = item.tab.rawValue
            let itemRect = h.frame("rail.item.\(t)")
            let iconRect = h.frame("rail.icon.\(t)")
            let labelRect = h.frame("rail.label.\(t)")
            XCTAssertEqual(labelRect.height, homeLabel.height, accuracy: 0.5,
                           "\(t) label height \(labelRect.height) must match Home \(homeLabel.height) at AX5 (no shrinking)")
            XCTAssertGreaterThanOrEqual(labelRect.minY, iconRect.maxY - 0.5, "\(t): label clears icon")
            XCTAssertTrue(itemRect.insetBy(dx: -0.5, dy: -0.5).contains(labelRect), "\(t): label fits inside AX item \(itemRect)")
        }
        await h.close()
        harness = nil
    }
}
