import Observation
import SwiftUI
import UIKit
import XCTest
@testable import Lull

/// LUL-184: rendered-view regression guard for LUL-30 (`24f7b57a`).
///
/// The iOS 27.3 simulator does not reproduce the iOS 27.1 system vertical bar's duplicate-`+` symptom when hidden tabs retain
/// `.bottomBar` toolbar items, so this unit test hosts the real `VerticalBarTabs` inside a `UIWindow` and inspects every
/// realized tab `UINavigationController`'s UIKit bottom-bar `UIBarButtonItem`s directly across all tabs and mode transitions.
@MainActor final class VerticalBarTabsTests: XCTestCase {
    @MainActor @Observable final class HarnessState {
        var selection: RootView.Tab
        var mode: LayoutMode
        var logPopover: Bool

        init(selection: RootView.Tab = .home, mode: LayoutMode = .compact, logPopover: Bool = false) {
            self.selection = selection
            self.mode = mode
            self.logPopover = logPopover
        }
    }

    @MainActor private struct HarnessView: View {
        @Bindable var state: HarnessState

        var body: some View {
            VerticalBarTabs(
                selection: $state.selection,
                mode: state.mode,
                openLog: {},
                logPopover: $state.logPopover,
                logPanel: { AnyView(Text("LogPanel")) },
                sky: { _ in Color.clear },
                content: { tab in Text(tab.rawValue) }
            )
        }
    }

    @MainActor private struct TabBarSnapshot {
        @MainActor struct NavEntry {
            let isShown: Bool
            let items: [UIBarButtonItem]
        }

        let navEntries: [NavEntry]

        var realizedNavCount: Int { navEntries.count }
        var totalButtonItems: Int { navEntries.reduce(0) { $0 + $1.items.count } }
        var shownEntries: [NavEntry] { navEntries.filter(\.isShown) }
        var hiddenEntries: [NavEntry] { navEntries.filter { !$0.isShown } }

        var debugSummary: String {
            navEntries.enumerated().map { idx, entry in
                let role = entry.isShown ? "shown" : "hidden"
                let labels = entry.items.map { item in
                    let id = item.accessibilityIdentifier ?? "-"
                    let label = item.accessibilityLabel ?? "-"
                    let title = item.title ?? "-"
                    let custom = item.customView != nil ? "customView" : "noCustomView"
                    return "(\(id)|\(label)|\(title)|\(custom))"
                }.joined(separator: ",")
                return "nav[\(idx):\(role)]=\(entry.items.count)[\(labels)]"
            }.joined(separator: " ")
        }
    }

    private func makeHostedWindow(state: HarnessState) throws -> (UIWindow, UIHostingController<HarnessView>) {
        let scene = try XCTUnwrap(
            UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first,
            "the test host's active UIWindowScene"
        )
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(origin: .zero, size: LayoutHarness.Device.iPhone17Pro.size)
        let host = UIHostingController(rootView: HarnessView(state: state))
        window.rootViewController = host
        window.isHidden = false
        window.layoutIfNeeded()
        pump(window: window)
        return (window, host)
    }

    private func tearDownWindow(_ window: UIWindow) {
        window.rootViewController?.dismiss(animated: false)
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        window.isHidden = true
        window.rootViewController = nil
        window.windowScene = nil
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
    }

    private func pump(window: UIWindow, iterations: Int = 6, step: TimeInterval = 0.05) {
        for _ in 0..<iterations {
            window.layoutIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(step))
        }
        window.layoutIfNeeded()
    }

    /// True for any non-hidden button item (filtering out pure flexibleSpace/fixedSpace spacer items).
    /// Counts labeled (`logButton`, `logButton.<tab>`) AND unlabeled button items alike.
    private static func isActionBarButtonItem(_ item: UIBarButtonItem) -> Bool {
        guard !item.isHidden else { return false }
        if item.customView != nil || item.image != nil || item.action != nil || item.primaryAction != nil || item.menu != nil {
            return true
        }
        if let title = item.title, !title.isEmpty { return true }
        if let label = item.accessibilityLabel, !label.isEmpty { return true }
        if let identifier = item.accessibilityIdentifier, !identifier.isEmpty { return true }
        return false
    }

    /// Collects all non-spacer bottom-bar `UIBarButtonItem`s owned by a realized tab `UINavigationController`,
    /// checking every `vc.toolbarItems` in its stack and its active `nav.toolbar?.items` without double-counting
    /// the same `ObjectIdentifier(item)`.
    private static func bottomBarActionItems(in nav: UINavigationController) -> [UIBarButtonItem] {
        var seen: Set<ObjectIdentifier> = []
        var result: [UIBarButtonItem] = []

        func record(_ items: [UIBarButtonItem]?) {
            guard let items else { return }
            for item in items where isActionBarButtonItem(item) {
                if seen.insert(ObjectIdentifier(item)).inserted {
                    result.append(item)
                }
            }
        }

        for vc in nav.viewControllers {
            record(vc.toolbarItems)
        }
        if !nav.isToolbarHidden {
            record(nav.toolbar?.items)
        }
        return result
    }

    /// Traverses all child view controllers recursively (`children`, `UITabBarController.viewControllers`,
    /// `UITabBarController.selectedViewController`, `UITabBarController.tabs`, and `UINavigationController.viewControllers`)
    /// to find every realized tab `UINavigationController` and inspect its bottom-bar items.
    private static func inspectBottomBar(root: UIViewController) -> TabBarSnapshot {
        var visitedVCs: Set<ObjectIdentifier> = []
        var tabBarController: UITabBarController?
        var navControllers: [UINavigationController] = []
        var seenNavs: Set<ObjectIdentifier> = []

        func collectTabVCs(from tabs: [UITab]) -> [UIViewController] {
            var out: [UIViewController] = []
            for tab in tabs {
                if let vc = tab.viewController {
                    out.append(vc)
                }
                if let group = tab as? UITabGroup {
                    out.append(contentsOf: collectTabVCs(from: group.children))
                }
            }
            return out
        }

        func walk(_ vc: UIViewController) {
            guard visitedVCs.insert(ObjectIdentifier(vc)).inserted else { return }
            if let tbc = vc as? UITabBarController {
                if tabBarController == nil {
                    tabBarController = tbc
                }
                for child in tbc.viewControllers ?? [] {
                    walk(child)
                }
                if let selected = tbc.selectedViewController {
                    walk(selected)
                }
                for tabVC in collectTabVCs(from: tbc.tabs) {
                    walk(tabVC)
                }
            }
            if let nav = vc as? UINavigationController {
                if seenNavs.insert(ObjectIdentifier(nav)).inserted {
                    navControllers.append(nav)
                }
                for stackVC in nav.viewControllers {
                    walk(stackVC)
                }
            }
            for child in vc.children {
                walk(child)
            }
        }

        walk(root)

        var shownRoots: Set<ObjectIdentifier> = []
        if let tbc = tabBarController {
            if let selected = tbc.selectedViewController {
                shownRoots.insert(ObjectIdentifier(selected))
            }
            if let selectedTabVC = tbc.selectedTab?.viewController {
                shownRoots.insert(ObjectIdentifier(selectedTabVC))
            }
        }

        func isUnderShownRoot(_ vc: UIViewController) -> Bool {
            var cur: UIViewController? = vc
            while let c = cur {
                if shownRoots.contains(ObjectIdentifier(c)) { return true }
                cur = c.parent
            }
            return false
        }

        let entries = navControllers.map { nav in
            TabBarSnapshot.NavEntry(isShown: isUnderShownRoot(nav), items: bottomBarActionItems(in: nav))
        }
        return TabBarSnapshot(navEntries: entries)
    }

    private func assertSingleBottomBarPlus(
        root: UIViewController,
        context: String,
        minRealizedNavs: Int = 1,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let snap = Self.inspectBottomBar(root: root)
        XCTAssertGreaterThanOrEqual(
            snap.realizedNavCount, minRealizedNavs,
            "\(context): expected at least \(minRealizedNavs) realized tab nav controller(s), got \(snap.realizedNavCount) (\(snap.debugSummary))",
            file: file, line: line
        )
        XCTAssertEqual(
            snap.totalButtonItems, 1,
            "\(context): expected exactly 1 bottom-bar button item across all realized tabs (\(snap.debugSummary))",
            file: file, line: line
        )
        XCTAssertEqual(
            snap.shownEntries.count, 1,
            "\(context): expected exactly 1 shown tab nav controller (\(snap.debugSummary))",
            file: file, line: line
        )
        XCTAssertEqual(
            snap.shownEntries.first?.items.count, 1,
            "\(context): shown tab must mount exactly 1 bottom-bar button item (\(snap.debugSummary))",
            file: file, line: line
        )
        for (idx, hidden) in snap.hiddenEntries.enumerated() {
            XCTAssertEqual(
                hidden.items.count, 0,
                "\(context): hidden realized tab #\(idx) must mount 0 bottom-bar button items (\(snap.debugSummary))",
                file: file, line: line
            )
        }
    }

    /// Visiting all 4 compact tabs realizes every tab `UINavigationController`; only the shown tab mounts the single `+`
    /// item and every hidden realized tab mounts 0 bottom-bar button items.
    func testCompactModeMountsSingleBottomBarPlusAcrossAllRealizedTabs() throws {
        let state = HarnessState(selection: .home, mode: .compact, logPopover: false)
        let (window, host) = try makeHostedWindow(state: state)
        defer { tearDownWindow(window) }

        let compactTabs = VerticalBar.tabs(for: .compact)
        XCTAssertEqual(compactTabs, [.home, .chat, .history, .settings])

        assertSingleBottomBarPlus(root: host, context: "compact initial .home")

        for tab in compactTabs {
            state.selection = tab
            pump(window: window)
            assertSingleBottomBarPlus(root: host, context: "compact tab .\(tab.rawValue)")
        }

        // All 4 compact tabs have been visited and realized; verify returning to .home keeps total == 1 and 0 on all hidden tabs.
        state.selection = .home
        pump(window: window)
        assertSingleBottomBarPlus(root: host, context: "compact return to .home", minRealizedNavs: compactTabs.count)
    }

    /// Switching to `.rail` realizes all 5 tabs (`[.home, .stats, .chat, .history, .settings]`) with exactly one `+`
    /// across all realized tabs at every step, and switching back to `.compact` while on `.stats` (mapped to `.home`)
    /// preserves the single-`+` invariant.
    func testRailModeAndModeTransitionsMountSingleBottomBarPlusAcrossAllRealizedTabs() throws {
        let state = HarnessState(selection: .home, mode: .compact, logPopover: false)
        let (window, host) = try makeHostedWindow(state: state)
        defer { tearDownWindow(window) }

        let railTabs = VerticalBar.tabs(for: .rail)
        XCTAssertEqual(railTabs, [.home, .stats, .chat, .history, .settings])

        state.mode = .rail
        pump(window: window)
        assertSingleBottomBarPlus(root: host, context: "rail initial .home")

        for tab in railTabs {
            state.selection = tab
            pump(window: window)
            assertSingleBottomBarPlus(root: host, context: "rail tab .\(tab.rawValue)")
        }

        // All 5 rail tabs are realized; select .stats and verify before folding back to .compact.
        state.selection = .stats
        pump(window: window)
        assertSingleBottomBarPlus(root: host, context: "rail settled on .stats", minRealizedNavs: railTabs.count)

        // Fold back to .compact while selection == .stats (VerticalBar.shown(.stats, mode: .compact) == .home).
        state.mode = .compact
        pump(window: window)
        XCTAssertEqual(VerticalBar.shown(state.selection, mode: state.mode), .home)
        assertSingleBottomBarPlus(root: host, context: "rail(.stats) -> compact(.home)")

        // Revisit all compact tabs after the fold transition to verify all 4 tabs remain clean.
        let compactTabs = VerticalBar.tabs(for: .compact)
        for tab in compactTabs {
            state.selection = tab
            pump(window: window)
            assertSingleBottomBarPlus(root: host, context: "post-fold compact tab .\(tab.rawValue)")
        }
        state.selection = .home
        pump(window: window)
        assertSingleBottomBarPlus(root: host, context: "post-fold compact return to .home", minRealizedNavs: compactTabs.count)
    }

    /// Opening the log popover and switching tabs resets `logPopover` to `false`.
    func testLogPopoverResetsOnTabSwitch() throws {
        let animationsWereEnabled = UIView.areAnimationsEnabled
        UIView.setAnimationsEnabled(false)
        defer { UIView.setAnimationsEnabled(animationsWereEnabled) }

        let state = HarnessState(selection: .home, mode: .compact, logPopover: false)
        let (window, _) = try makeHostedWindow(state: state)
        defer { tearDownWindow(window) }

        state.logPopover = true
        pump(window: window)
        XCTAssertTrue(state.logPopover, "logPopover stays open before tab switch")

        state.selection = .chat
        pump(window: window)
        XCTAssertFalse(state.logPopover, "switching tabs must reset logPopover")
    }

    /// Opening the log popover and changing layout mode resets `logPopover` to `false`.
    func testLogPopoverResetsOnModeChange() throws {
        let animationsWereEnabled = UIView.areAnimationsEnabled
        UIView.setAnimationsEnabled(false)
        defer { UIView.setAnimationsEnabled(animationsWereEnabled) }

        let state = HarnessState(selection: .home, mode: .compact, logPopover: false)
        let (window, _) = try makeHostedWindow(state: state)
        defer { tearDownWindow(window) }

        state.logPopover = true
        pump(window: window)
        XCTAssertTrue(state.logPopover, "logPopover stays open before mode change")

        state.mode = .rail
        pump(window: window)
        XCTAssertFalse(state.logPopover, "changing layout mode must reset logPopover")
    }
}
