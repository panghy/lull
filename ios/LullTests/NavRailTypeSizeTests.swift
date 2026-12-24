import SwiftUI
import XCTest
@testable import Lull

/// LUL-98 / LUL-140 / LUL-151: the iPad's sidebar (NavRailView) at the accessibility text sizes. All 5 rail labels scale uniformly up to
/// `NavRail.labelTypeLimit` (`.accessibility3`) inside the 72 × 68 AX item (64 × 62 at non-AX) so "Settings" matches its siblings with zero
/// truncation or icon overlap. The rail is rendered alone by LayoutHarness in an iPad Pro 13" window.
@MainActor final class NavRailTypeSizeTests: XCTestCase {
    var harness: LayoutHarness?

    override func tearDown() async throws {
        if let h = harness { await h.close() }
        harness = nil
    }

    struct Item { let item, icon, label: CGRect }

    func rail(_ size: DynamicTypeSize) async throws -> [RootView.Tab: Item] {
        let view = NavRailView(selection: .constant(.home), openLog: {}, safeInsets: EdgeInsets(top: 24, leading: 0, bottom: 20, trailing: 0))
        let h = try LayoutHarness(view, device: .iPadPro13, typeSize: size)
        harness = h
        let ids = NavRail.items.flatMap { ["rail.item.\($0.tab.rawValue)", "rail.icon.\($0.tab.rawValue)", "rail.label.\($0.tab.rawValue)"] }
        let settled = await h.settle(ids)
        XCTAssertTrue(settled, "the rail at \(size) settled with its items measured: \(h.frames)")
        var out: [RootView.Tab: Item] = [:]
        for i in NavRail.items {
            let t = i.tab.rawValue
            out[i.tab] = Item(item: h.frame("rail.item.\(t)"), icon: h.frame("rail.icon.\(t)"), label: h.frame("rail.label.\(t)"))
            print("LUL-98 rail: \(size) \(t) item=\(out[i.tab]!.item) icon=\(out[i.tab]!.icon) label=\(out[i.tab]!.label)")
        }
        await h.close()
        harness = nil
        return out
    }

    /// At AX5 each label is below its icon, sharing no point with it, and inside its item.
    func testALabelNeverOverlapsItsIconAtAX5() async throws {
        for (tab, i) in try await rail(.accessibility5) {
            let both = i.icon.intersection(i.label)
            XCTAssertTrue(both.isNull || both.height <= 0.5 || both.width <= 0.5, "\(tab): the icon \(i.icon) and the label \(i.label) overlap by \(both)")
            XCTAssertGreaterThanOrEqual(i.label.minY, i.icon.maxY - 0.5, "\(tab): the label starts below its icon")
            XCTAssertTrue(i.item.insetBy(dx: -0.5, dy: -0.5).contains(i.label), "\(tab): the label \(i.label) is inside its item \(i.item)")
            XCTAssertTrue(i.item.insetBy(dx: -0.5, dy: -0.5).contains(i.icon), "\(tab): the icon \(i.icon) is inside its item \(i.item)")
        }
    }

    /// LUL-140 / LUL-151: all 5 rail labels scale uniformly from `.large` → AX1 → `NavRail.labelTypeLimit` (`.accessibility3`), then hold at AX3
    /// through AX5 so "Settings" matches its siblings with zero shrinking or overflow inside the 76 pt rail pill.
    func testTheLabelsStopGrowingAtAX1() async throws {
        let def = try await rail(.large)
        let ax1 = try await rail(.accessibility1)
        let ax3 = try await rail(.accessibility3)
        let ax5 = try await rail(.accessibility5)
        for i in NavRail.items {
            let l = try XCTUnwrap(def[i.tab])
            let a1 = try XCTUnwrap(ax1[i.tab])
            let a3 = try XCTUnwrap(ax3[i.tab])
            let a5 = try XCTUnwrap(ax5[i.tab])
            XCTAssertGreaterThan(a1.label.height, l.label.height, "\(i.tab): scales up from .large to AX1")
            XCTAssertGreaterThan(a3.label.height, a1.label.height, "\(i.tab): continues scaling from AX1 to AX3")
            XCTAssertEqual(a5.label.height, a3.label.height, accuracy: 0.5, "\(i.tab): holds at AX3 through AX5 (\(a5.label) vs \(a3.label))")
            XCTAssertEqual(a5.label.width, a3.label.width, accuracy: 0.5, "\(i.tab): width holds at AX3 through AX5 (\(a5.label) vs \(a3.label))")
        }
        let homeAX5 = try XCTUnwrap(ax5[.home])
        let settingsAX5 = try XCTUnwrap(ax5[.settings])
        XCTAssertEqual(settingsAX5.label.height, homeAX5.label.height, accuracy: 0.5,
                       "Settings scales uniformly with Home at AX5 (\(settingsAX5.label) vs \(homeAX5.label))")
    }

    /// At the default size the rail is unchanged: 64 × 62 items, the label under the icon.
    func testTheDefaultSizeIsUnchanged() async throws {
        for (tab, i) in try await rail(.large) {
            XCTAssertEqual(i.item.size.width, 64, accuracy: 0.5, "\(tab)")
            XCTAssertEqual(i.item.size.height, 62, accuracy: 0.5, "\(tab)")
            XCTAssertGreaterThanOrEqual(i.label.minY, i.icon.maxY - 0.5, "\(tab)")
        }
    }

    /// LUL-155: on iPad mini landscape with the software keyboard up, `.safeAreaInset(edge: .leading)` only has ~320 pt of
    /// keyboard-avoided height. `NavRailView` must not force the inset container taller than that slot or push `rail.item.home`
    /// and the adjacent content upward above the slot's top edge.
    func testShortKeyboardAvoidedHeightDoesNotPushRailOrContentUpward() async throws {
        let safeInsets = EdgeInsets(top: 24, leading: 0, bottom: 20, trailing: 0)
        let metrics = NavRailMetrics.of(safeInsets: safeInsets, cornerFlow: false)
        let slotHeight: CGFloat = 320
        let view = VStack(spacing: 0) {
            Color.clear
                .layoutProbe("rail.content")
                .safeAreaInset(edge: .leading, spacing: 0) {
                    NavRailView(selection: .constant(.home), openLog: {}, safeInsets: safeInsets)
                        .layoutProbe("rail.container")
                }
                .frame(height: slotHeight)
                .layoutProbe("rail.slot")
            Spacer(minLength: 0)
        }
        let h = try LayoutHarness(view, device: .iPadPro13, typeSize: .large)
        harness = h
        let ids = ["rail.slot", "rail.container", "rail.content", "rail.item.home"]
        let settled = await h.settle(ids)
        XCTAssertTrue(settled, "the short-height rail settled with its frames measured: \(h.frames)")

        let slot = h.frame("rail.slot")
        let container = h.frame("rail.container")
        let content = h.frame("rail.content")
        let home = h.frame("rail.item.home")
        print("LUL-155 rail short: slot=\(slot) container=\(container) content=\(content) home=\(home)")

        XCTAssertEqual(slot.height, slotHeight, accuracy: 0.5, "slot height")
        XCTAssertLessThanOrEqual(container.height, slotHeight + 0.5, "NavRailView container \(container) must not exceed the \(slotHeight) pt keyboard-avoided slot \(slot)")
        XCTAssertGreaterThanOrEqual(container.minY, slot.minY - 0.5, "NavRailView container \(container) must not overflow above slot \(slot)")
        XCTAssertGreaterThanOrEqual(content.minY, slot.minY - 0.5, "adjacent content \(content) must not be pushed above slot \(slot)")
        XCTAssertLessThanOrEqual(content.maxY, slot.maxY + 0.5, "adjacent content \(content) must not be pushed below slot \(slot)")
        // Home sits 6 pt inside the pill, which starts `metrics.top` below the slot's top edge.
        let expectedHomeMinY = slot.minY + metrics.top + 6
        XCTAssertEqual(home.minY, expectedHomeMinY, accuracy: 1.5, "rail.item.home \(home) stays anchored at slot.minY + m.top + 6 (\(expectedHomeMinY))")
        XCTAssertGreaterThanOrEqual(home.minY, slot.minY, "rail.item.home \(home) never rises above the top edge \(slot.minY)")
    }
}
