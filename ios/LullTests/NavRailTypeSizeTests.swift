import SwiftUI
import XCTest
@testable import Lull

/// LUL-98 (scope added by P&D): the iPad's sidebar (NavRailView) at the accessibility text sizes. At AX5 its labels truncated to "H…",
/// "S…", "C…" and ran into their icons (iPad Pro 13"). The rule: the labels stop growing at accessibility1, and a label never overlaps
/// its icon nor leaves its 64 × 62 item. The rail is rendered alone by LayoutHarness in an iPad Pro 13" window.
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

    /// The labels stop growing at accessibility1: at AX5 each is the size it is at AX1.
    func testTheLabelsStopGrowingAtAX1() async throws {
        let ax1 = try await rail(.accessibility1), ax5 = try await rail(.accessibility5)
        for i in NavRail.items {
            let a = try XCTUnwrap(ax1[i.tab]), b = try XCTUnwrap(ax5[i.tab])
            XCTAssertEqual(b.label.height, a.label.height, accuracy: 0.5, "\(i.tab): the label at AX5 \(b.label) vs AX1 \(a.label)")
            XCTAssertEqual(b.label.width, a.label.width, accuracy: 0.5, "\(i.tab): the label at AX5 \(b.label) vs AX1 \(a.label)")
        }
    }

    /// At the default size the rail is unchanged: 64 × 62 items, the label under the icon.
    func testTheDefaultSizeIsUnchanged() async throws {
        for (tab, i) in try await rail(.large) {
            XCTAssertEqual(i.item.size.width, 64, accuracy: 0.5, "\(tab)")
            XCTAssertEqual(i.item.size.height, 62, accuracy: 0.5, "\(tab)")
            XCTAssertGreaterThanOrEqual(i.label.minY, i.icon.maxY - 0.5, "\(tab)")
        }
    }
}
