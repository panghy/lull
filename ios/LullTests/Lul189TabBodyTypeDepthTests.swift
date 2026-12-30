import SwiftData
import SwiftUI
import UIKit
import XCTest
@testable import Lull

/// LUL-189: regression guard against main-thread 1 MB stack overflow (`EXC_BAD_ACCESS` / `SIGSEGV`)
/// in SwiftUI generic type-metadata decoding (`swift_getTypeByMangledName` / `TypeDecoder::decodeMangledType`)
/// across `SettingsView`, `RootView`, and sibling root tab views (leaving `HomeView` to LUL-188).
///
/// Enforces two tiers of depth/size bounds:
/// 1. Strict flattened cap (`depth <= 16`, reflected type `<= 4_096` bytes) on `SettingsView.Body` and
///    `RootView.Body` (MUST FAIL RED on `origin/main` before nominal view/modifier extraction and PASS
///    GREEN after).
/// 2. Regression ceiling guard (`depth <= 55`, reflected type `<= 40_960` bytes) on untouched sibling
///    root tabs (`ChatView`, `StatsView`, `LogListView`), preventing them from drifting toward the
///    fatal 80+ KB / 90+ depth cliff while passing cleanly without modifying untouched sibling files.
///
/// Also verifies source-level nominal extraction (no new `AnyView`, `@State` retained on root views)
/// and real `LayoutHarness` rendering with optional before/after PNG capture via `LULL_LUL189_SHOT_DIR`.
@MainActor final class Lul189TabBodyTypeDepthTests: XCTestCase {
    static var containers: [ModelContainer] = []
    var harness: LayoutHarness?

    /// Tier 1: strict cap for flattened views (`SettingsView`, `RootView`).
    static let maxFlattenedBodyDepth = 16
    static let maxFlattenedBodyBytes = 4_096

    /// Tier 2: regression ceiling for untouched sibling root tabs (`ChatView`, `StatsView`, `LogListView`).
    /// Sits safely above their `origin/main` depths (~20–42) and well below `HomeView`'s fatal ~95 / 82 KB cliff.
    static let maxSiblingTabBodyDepth = 55
    static let maxSiblingTabBodyBytes = 40_960

    private static let iPadPro13Landscape = LayoutHarness.Device(
        name: "iPad Pro 13-inch landscape",
        size: CGSize(width: 1376, height: 1032),
        safeArea: UIEdgeInsets(top: 24, left: 0, bottom: 20, right: 0)
    )

    override func tearDown() async throws {
        await closeHarness()
    }

    private func closeHarness() async {
        if let h = harness { await h.close() }
        harness = nil
    }

    /// Computes maximum generic `<...>` nesting depth of a Swift reflected type string,
    /// ignoring function-type arrows (`->`) so closure parameters never skew the depth count.
    static func genericNestingDepth(_ reflectedTypeName: String) -> Int {
        let chars = Array(reflectedTypeName)
        var depth = 0
        var maxDepth = 0
        for i in chars.indices {
            let ch = chars[i]
            if ch == "<" {
                depth += 1
                if depth > maxDepth { maxDepth = depth }
            } else if ch == ">" {
                let isFunctionArrow = i > 0 && chars[i - 1] == "-"
                if !isFunctionArrow {
                    depth = max(0, depth - 1)
                }
            }
        }
        return maxDepth
    }

    private static func countOccurrences(of needle: String, in haystack: String) -> Int {
        guard !needle.isEmpty else { return 0 }
        var count = 0
        var searchStart = haystack.startIndex
        while let range = haystack.range(of: needle, range: searchStart..<haystack.endIndex) {
            count += 1
            searchStart = range.upperBound
        }
        return count
    }

    /// Scans all `private struct ... { ... }` declarations in a Swift source file and returns
    /// any `@State` or `@AppStorage` lines found inside them (extracted child views must never own
    /// root `@State` properties).
    private static func stateDeclarationsInsidePrivateStructs(in source: String) -> [String] {
        var hits: [String] = []
        var inPrivateStruct = false
        var braceDepth = 0
        var sawOpeningBrace = false

        for rawLine in source.components(separatedBy: "\n") {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("//") { continue }

            if !inPrivateStruct, trimmed.hasPrefix("private struct ") {
                inPrivateStruct = true
                braceDepth = 0
                sawOpeningBrace = false
            }

            if inPrivateStruct {
                if sawOpeningBrace,
                   trimmed.hasPrefix("@State ") || trimmed.hasPrefix("@AppStorage(") {
                    hits.append(trimmed)
                }
                for ch in rawLine {
                    if ch == "{" {
                        braceDepth += 1
                        sawOpeningBrace = true
                    } else if ch == "}" {
                        braceDepth -= 1
                    }
                }
                if sawOpeningBrace && braceDepth <= 0 {
                    inPrivateStruct = false
                    sawOpeningBrace = false
                }
            }
        }
        return hits
    }

    private static func iosSourceURL(_ relativePath: String) -> URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent(relativePath)
    }

    private func mockDate(_ stamp: String = "2026-12-08T14:10") throws -> Date {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd'T'HH:mm"
        f.locale = Locale(identifier: "en_US_POSIX")
        return try XCTUnwrap(f.date(from: stamp))
    }

    private func mockStore(now: String = "2026-12-08T14:10") async throws -> AppStore {
        let base = try mockDate(now)
        let clock: () -> Date = { base }
        let mock = MockAPIClient(clock: clock, seed: true)
        let c = try LullSchema.container(inMemory: true)
        Self.containers.append(c)
        let session = SessionStore(useKeychain: false)
        session.token = "mock-token"
        let store = AppStore(api: mock, context: c.mainContext, session: session, clock: clock)
        store.prefs = LogPrefs(defaults: try XCTUnwrap(UserDefaults(suiteName: "lull.lul189.\(UUID().uuidString)")))
        await store.refresh()
        return store
    }

    private func allScrollViews(in root: UIView) -> [UIScrollView] {
        var result: [UIScrollView] = []
        var stack: [UIView] = [root]
        while let v = stack.popLast() {
            if let sv = v as? UIScrollView { result.append(sv) }
            stack.append(contentsOf: v.subviews)
        }
        return result
    }

    private func renderWindow(_ harness: LayoutHarness, scale: CGFloat = 2) throws -> UIImage {
        let root = try XCTUnwrap(harness.rootView, "rendered rootView")
        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        return UIGraphicsImageRenderer(size: harness.device.size, format: format).image { _ in
            _ = root.drawHierarchy(in: root.bounds, afterScreenUpdates: true)
        }
    }

    private func writeSnapshotIfRequested(_ harness: LayoutHarness, filename: String, to dirURL: URL?) throws {
        guard let dirURL else { return }
        let image = try renderWindow(harness, scale: 2)
        let png = try XCTUnwrap(image.pngData(), "PNG encoding for \(filename)")
        XCTAssertGreaterThan(png.count, 1_000, "\(filename) rendered non-empty PNG")
        try png.write(to: dirURL.appendingPathComponent(filename))
    }

    // MARK: 1. Type-depth parser self-check

    func testGenericNestingDepthHelperHandlesNestedGenericsAndFunctionArrows() {
        XCTAssertEqual(Self.genericNestingDepth("Lull.SettingsView"), 0)
        XCTAssertEqual(Self.genericNestingDepth("SwiftUI.VStack<Lull.Backdrop>"), 1)
        XCTAssertEqual(
            Self.genericNestingDepth("SwiftUI.ModifiedContent<SwiftUI.VStack<() -> ()>, SwiftUI.ActionModifier<(Swift.Int) -> Swift.Bool>>"),
            2,
            "function arrows (->) must not decrement generic nesting depth"
        )
        XCTAssertEqual(
            Self.genericNestingDepth("A<B<C<D<() -> ()>>, E<F>>>"),
            4
        )
    }

    // MARK: 2. Tier 1 — Strict flattened caps on SettingsView.Body & RootView.Body (RED on origin/main)

    func testSettingsViewAndRootViewBodyDepthAndReflectedSizeAreBounded() {
        let checks: [(name: String, reflected: String)] = [
            ("SettingsView.Body", String(reflecting: SettingsView.Body.self)),
            ("RootView.Body", String(reflecting: RootView.Body.self)),
        ]

        for check in checks {
            let depth = Self.genericNestingDepth(check.reflected)
            let bytes = check.reflected.utf8.count
            print("LUL189_DEPTH \(check.name) depth=\(depth) bytes=\(bytes)")

            XCTAssertLessThanOrEqual(
                depth,
                Self.maxFlattenedBodyDepth,
                "\(check.name) generic nesting depth (\(depth)) exceeds flattened cap (\(Self.maxFlattenedBodyDepth)); extract inline @ViewBuilder trees and modifier chains into nominal View/ViewModifier structs"
            )
            XCTAssertLessThanOrEqual(
                bytes,
                Self.maxFlattenedBodyBytes,
                "\(check.name) reflected type length (\(bytes) bytes) exceeds flattened cap (\(Self.maxFlattenedBodyBytes) bytes)"
            )
            XCTAssertFalse(
                check.reflected.contains("AnyView"),
                "\(check.name) must flatten generic depth using nominal View/ViewModifier structs, never AnyView type erasure"
            )
        }
    }

    // MARK: 3. Tier 2 — Regression ceiling guards on untouched sibling root tabs (PASS on origin/main & GREEN)

    func testSiblingRootTabBodiesStayUnderRegressionCeiling() {
        // Tier 2 ceiling guard for untouched sibling root tabs mounted by RootView
        // (HomeView is guarded separately by LUL-188).
        let checks: [(name: String, reflected: String)] = [
            ("ChatView.Body", String(reflecting: ChatView.Body.self)),
            ("StatsView<EmptyView>.Body", String(reflecting: StatsView<EmptyView>.Body.self)),
            ("StatsView<BabyChip>.Body", String(reflecting: StatsView<BabyChip>.Body.self)),
            ("LogListView.Body", String(reflecting: LogListView.Body.self)),
        ]

        for check in checks {
            let depth = Self.genericNestingDepth(check.reflected)
            let bytes = check.reflected.utf8.count
            print("LUL189_DEPTH \(check.name) depth=\(depth) bytes=\(bytes)")

            XCTAssertLessThanOrEqual(
                depth,
                Self.maxSiblingTabBodyDepth,
                "\(check.name) generic nesting depth (\(depth)) exceeds sibling regression ceiling (\(Self.maxSiblingTabBodyDepth))"
            )
            XCTAssertLessThanOrEqual(
                bytes,
                Self.maxSiblingTabBodyBytes,
                "\(check.name) reflected type length (\(bytes) bytes) exceeds sibling regression ceiling (\(Self.maxSiblingTabBodyBytes) bytes)"
            )
        }
    }

    // MARK: 4. Source-structure guard: nominal extraction, zero new AnyView, @State kept on root views (RED on origin/main)

    func testSettingsViewAndRootViewExtractNominalViewsWithoutAddingAnyView() throws {
        let settingsURL = Self.iosSourceURL("Lull/Settings/SettingsView.swift")
        let rootURL = Self.iosSourceURL("Lull/App/RootView.swift")
        try XCTSkipUnless(
            FileManager.default.fileExists(atPath: settingsURL.path) &&
                FileManager.default.fileExists(atPath: rootURL.path),
            "source tree not available on this runner"
        )

        let settingsSrc = try String(contentsOf: settingsURL, encoding: .utf8)
        let rootSrc = try String(contentsOf: rootURL, encoding: .utf8)

        // SettingsView.swift: zero AnyView and nominal extraction of titled/form/splitDetail/block/modifiers.
        XCTAssertFalse(
            settingsSrc.contains("AnyView("),
            "SettingsView.swift must not use AnyView type erasure"
        )
        XCTAssertFalse(
            settingsSrc.contains("private func titled<V: View>("),
            "SettingsView.swift must replace generic titled<V: View> wrapper with a nominal ViewModifier"
        )
        XCTAssertFalse(
            settingsSrc.contains("private func form("),
            "SettingsView.swift must extract form(_:) into a nominal View struct"
        )
        XCTAssertFalse(
            settingsSrc.contains("private func splitDetail("),
            "SettingsView.swift must extract splitDetail(_:) into a nominal View struct"
        )
        XCTAssertFalse(
            settingsSrc.contains("private func block("),
            "SettingsView.swift must extract block(_:) into nominal View structs"
        )
        XCTAssertGreaterThanOrEqual(
            Self.countOccurrences(of: ": ViewModifier", in: settingsSrc),
            3,
            "SettingsView.swift must group chained body modifiers into nominal ViewModifier structs"
        )
        XCTAssertGreaterThanOrEqual(
            Self.countOccurrences(of: "private struct ", in: settingsSrc),
            8,
            "SettingsView.swift must extract sections, layout, and modifier chains into nominal private structs"
        )
        XCTAssertTrue(
            Self.stateDeclarationsInsidePrivateStructs(in: settingsSrc).isEmpty,
            "SettingsView must keep all @State / @AppStorage ownership on SettingsView itself"
        )

        // RootView.swift: keep only the existing logPanel() -> AnyView bridge required by TabBarView/NavRailView/VerticalBarTabs,
        // and extract the 28 chained body modifiers + tab content into nominal ViewModifier / View structs.
        XCTAssertLessThanOrEqual(
            Self.countOccurrences(of: "AnyView(", in: rootSrc),
            1,
            "RootView.swift must not introduce any new AnyView beyond the existing logPanel() API bridge"
        )
        XCTAssertGreaterThanOrEqual(
            Self.countOccurrences(of: ": ViewModifier", in: rootSrc),
            4,
            "RootView.swift must group its chained body modifiers into nominal ViewModifier structs"
        )
        XCTAssertGreaterThanOrEqual(
            Self.countOccurrences(of: "private struct ", in: rootSrc),
            7,
            "RootView.swift must extract root content, tabs, and modifier groups into nominal private structs"
        )
        XCTAssertTrue(
            Self.stateDeclarationsInsidePrivateStructs(in: rootSrc).isEmpty,
            "RootView must keep all @State ownership on RootView itself"
        )
    }

    // MARK: 5. Layout & optional before/after PNG snapshot verification across SettingsView & RootView

    func testSettingsAndRootViewLayoutAndOptionalSnapshots() async throws {
        let env = ProcessInfo.processInfo.environment
        let shotDirURL: URL?
        if let dirPath = env["LULL_LUL189_SHOT_DIR"], !dirPath.isEmpty {
            let url = URL(fileURLWithPath: dirPath, isDirectory: true)
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            shotDirURL = url
        } else {
            shotDirURL = nil
        }

        let fixedNow = try mockDate()

        // 1. SettingsView on iPhone 17 Pro (.large)
        do {
            let device = LayoutHarness.Device.iPhone17Pro
            let mode = LayoutMode.compact
            let contentWidth = Double(device.size.width)
            XCTAssertFalse(SettingsPart.usesSplit(mode, contentWidth: contentWidth))

            let mock = MockAPIClient(clock: { fixedNow }, seed: true)
            let view = SettingsView(api: mock) { _, _ in .done }
                .environment(\.layoutMode, mode)
                .environment(\.headerTop, EdgeMargins.top(safeTop: device.safeArea.top, mode: mode))
                .environment(\.contentWidth, contentWidth)
                .environment(\.inTab, true)
                .environment(\.tabActive, true)
                .preferredColorScheme(.dark)

            let h = try LayoutHarness(view, device: device, typeSize: .large)
            harness = h
            h.window.overrideUserInterfaceStyle = .dark
            _ = await h.settle([], quiet: 0.4, timeout: 6)

            let root = try XCTUnwrap(h.rootView)
            XCTAssertEqual(h.viewSize, device.size)
            let scrollViews = allScrollViews(in: root).filter { !$0.isHidden && $0.bounds.width > 100 && $0.bounds.height > 100 }
            XCTAssertFalse(scrollViews.isEmpty, "SettingsView default renders a non-empty scrollable form")
            try writeSnapshotIfRequested(h, filename: "1-settings-default.png", to: shotDirURL)
            await closeHarness()
        }

        // 2. SettingsView on iPhone 17 Pro (.accessibility5)
        do {
            let device = LayoutHarness.Device.iPhone17Pro
            let mode = LayoutMode.compact
            let contentWidth = Double(device.size.width)
            let mock = MockAPIClient(clock: { fixedNow }, seed: true)
            let view = SettingsView(api: mock) { _, _ in .done }
                .environment(\.layoutMode, mode)
                .environment(\.headerTop, EdgeMargins.top(safeTop: device.safeArea.top, mode: mode))
                .environment(\.contentWidth, contentWidth)
                .environment(\.inTab, true)
                .environment(\.tabActive, true)
                .preferredColorScheme(.dark)

            let h = try LayoutHarness(view, device: device, typeSize: .accessibility5)
            harness = h
            h.window.overrideUserInterfaceStyle = .dark
            _ = await h.settle([], quiet: 0.4, timeout: 6)

            let root = try XCTUnwrap(h.rootView)
            XCTAssertEqual(h.viewSize, device.size)
            let scrollViews = allScrollViews(in: root).filter { !$0.isHidden && $0.bounds.width > 100 && $0.bounds.height > 100 }
            XCTAssertFalse(scrollViews.isEmpty, "SettingsView AX5 renders a non-empty scrollable form")
            try writeSnapshotIfRequested(h, filename: "2-settings-ax5.png", to: shotDirURL)
            await closeHarness()
        }

        // 3. SettingsView on iPad Pro 13" landscape (split-view mode)
        do {
            let device = Self.iPadPro13Landscape
            let mode = LayoutMode.wide
            let contentWidth = Double(device.size.width) - LayoutMode.railWidth
            XCTAssertGreaterThanOrEqual(contentWidth, LayoutMode.secondPaneMinContent)
            XCTAssertTrue(SettingsPart.usesSplit(mode, contentWidth: contentWidth), "iPad Pro 13\" landscape enters Settings split-view mode")

            let mock = MockAPIClient(clock: { fixedNow }, seed: true)
            let view = SettingsView(api: mock) { _, _ in .done }
                .environment(\.layoutMode, mode)
                .environment(\.headerTop, EdgeMargins.top(safeTop: device.safeArea.top, mode: mode))
                .environment(\.contentWidth, contentWidth)
                .environment(\.inTab, true)
                .environment(\.tabActive, true)
                .preferredColorScheme(.dark)
                .safeAreaInset(edge: .leading, spacing: 0) {
                    Color.clear.frame(width: LayoutMode.railWidth)
                }

            let h = try LayoutHarness(view, device: device, typeSize: .large)
            harness = h
            h.window.overrideUserInterfaceStyle = .dark
            _ = await h.settle([], quiet: 0.4, timeout: 6)

            let root = try XCTUnwrap(h.rootView)
            XCTAssertEqual(h.viewSize, device.size)
            let scrollViews = allScrollViews(in: root).filter { !$0.isHidden && $0.bounds.width > 100 && $0.bounds.height > 100 }
            XCTAssertGreaterThanOrEqual(scrollViews.count, 2, "SettingsView split mode renders both sidebar and detail scroll views")
            try writeSnapshotIfRequested(h, filename: "3-settings-ipad-split.png", to: shotDirURL)
            await closeHarness()
        }

        // 4. RootView on iPhone 17 Pro (.large — Home + bottom tab bar)
        do {
            let store = try await mockStore()
            let root = RootView(store: store) { _, _ in .done }
                .preferredColorScheme(.dark)
            let h = try LayoutHarness(root, device: .iPhone17Pro, typeSize: .large)
            harness = h
            h.window.overrideUserInterfaceStyle = .dark
            let settled = await h.settle(["homeScroll", "dayRing", "babyChip", RootView.harnessLaunchProbe])
            XCTAssertTrue(settled, "RootView iPhone 17 Pro settled: \(h.frames.keys.sorted())")
            XCTAssertGreaterThan(h.frame("dayRing").width, 200)
            XCTAssertGreaterThan(h.frame("homeScroll").height, 200)
            try writeSnapshotIfRequested(h, filename: "4-root-tabbar-default.png", to: shotDirURL)
            await closeHarness()
        }

        // 5. RootView on iPad Pro 13" (leading vertical rail + tab chrome)
        // On an iPhone simulator host, landscape wide windows route to PhoneDockView, while iPad Pro 13"
        // portrait (1032x1376, .rail) mounts the real leading NavRailView; on an iPad host, use 13" landscape.
        do {
            let device = UIDevice.current.userInterfaceIdiom == .pad
                ? Self.iPadPro13Landscape
                : LayoutHarness.Device.iPadPro13
            let mode = LayoutMode.pick(size: device.size)
            let usesDock = LayoutMode.usesBottomRightPhoneDock(
                mode: mode,
                idiom: UIDevice.current.userInterfaceIdiom,
                isLandscape: device.size.width > device.size.height,
                usesVerticalBar: false
            )
            XCTAssertTrue(
                LayoutMode.showsLeftRail(mode, usesVerticalBar: false, usesDock: usesDock),
                "Scenario 5 must exercise RootView's leading NavRailView"
            )

            let store = try await mockStore()
            let root = RootView(store: store) { _, _ in .done }
                .preferredColorScheme(.dark)
            let h = try LayoutHarness(root, device: device, typeSize: .large)
            harness = h
            h.window.overrideUserInterfaceStyle = .dark
            let settled = await h.settle(["dayRing", "statusCard", "babyChip", "rail.item.home", "rail.item.settings", RootView.harnessLaunchProbe])
            XCTAssertTrue(settled, "RootView iPad rail settled: \(h.frames.keys.sorted())")
            XCTAssertGreaterThan(h.frame("dayRing").width, 200)
            XCTAssertGreaterThan(h.frame("rail.item.home").width, 20)
            XCTAssertGreaterThan(h.frame("dayRing").minX, h.frame("rail.item.home").maxX - 1)
            try writeSnapshotIfRequested(h, filename: "5-root-ipad-rail.png", to: shotDirURL)
            await closeHarness()
        }
    }
}
