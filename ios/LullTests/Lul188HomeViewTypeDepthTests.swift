import SwiftData
import SwiftUI
import UIKit
import XCTest
@testable import Lull

/// LUL-188: regression guard against main-thread 1 MB stack overflow (`EXC_BAD_ACCESS` / `SIGSEGV`)
/// in `HomeView.phoneLayout` -> `page(ringPage)` -> `swift_getTypeByMangledName` -> 33+ recursive
/// `TypeDecoder::decodeMangledType` frames when resuming from background on iOS 27.3.
///
/// Verifies that:
/// 1. `HomeView.Body` concrete SwiftUI generic nesting depth and reflected type size stay strictly bounded
///    (catching deep inline `@ViewBuilder` chains before they can blow the 1 MB main-thread stack).
/// 2. `HomeView` uses nominal `View` structs — never `AnyView` type erasure — and never passes an inline
///    `ringPage = VStack` directly into `page(...)`.
/// 3. `HomeView` mounts and settles cleanly inside a real `UIHostingController` / `LayoutHarness` across
///    compact (default + AX5 + SE decision/zone-bar), wide landscape, and single-column rail layouts.
@MainActor final class Lul188HomeViewTypeDepthTests: XCTestCase {
    static var containers: [ModelContainer] = []
    var harness: LayoutHarness?

    /// Maximum allowed angle-bracket generic nesting depth for `HomeView.Body` and `HomeFeedPage.Body`.
    /// Before LUL-188, `HomeView.Body` nested 50–70+ levels deep (33+ inside `page(ringPage)` alone);
    /// extracting nominal `View` structs and `ViewModifier`s drops `HomeView.Body` well below 16.
    static let maxAllowedBodyDepth = 16
    static let maxAllowedBodyBytes = 4_096

    override func tearDown() async throws {
        if let h = harness { await h.close() }
        harness = nil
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

    private func mockStore(now: String = "2026-12-08T14:10", decision: String? = nil) async throws -> AppStore {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd'T'HH:mm"
        f.locale = Locale(identifier: "en_US_POSIX")
        let base = try XCTUnwrap(f.date(from: now))
        let clock: () -> Date = { base }
        let mock = MockAPIClient(clock: clock, decision: decision == "1" || decision == "putdown")
        mock.decisionIsPutDown = decision == "putdown"
        let c = try LullSchema.container(inMemory: true)
        Self.containers.append(c)
        let session = SessionStore(useKeychain: false)
        session.token = "mock-token"
        let store = AppStore(api: mock, context: c.mainContext, session: session, clock: clock)
        store.prefs = LogPrefs(defaults: try XCTUnwrap(UserDefaults(suiteName: "lull.lul188.\(UUID().uuidString)")))
        await store.refresh()
        return store
    }

    private func renderHome(
        _ store: AppStore,
        device: LayoutHarness.Device,
        mode: LayoutMode,
        typeSize: DynamicTypeSize,
        settled ids: [String],
        withLeadingRail: Bool = false,
        file: StaticString = #filePath,
        line: UInt = #line
    ) async throws -> LayoutHarness {
        let contentWidth = withLeadingRail
            ? Double(device.size.width) - LayoutMode.railWidth
            : Double(device.size.width)
        let base = HomeView(
            store: store,
            openFeed: {},
            openAsleep: {},
            openAwake: {}
        )
        .environment(\.layoutMode, mode)
        .environment(\.headerTop, EdgeMargins.top(safeTop: device.safeArea.top, mode: mode))
        .environment(\.contentWidth, contentWidth)
        .environment(\.tabActive, true)

        let h: LayoutHarness
        if withLeadingRail {
            h = try LayoutHarness(
                base.safeAreaInset(edge: .leading, spacing: 0) {
                    Color.clear.frame(width: LayoutMode.railWidth)
                },
                device: device,
                typeSize: typeSize
            )
        } else {
            h = try LayoutHarness(base, device: device, typeSize: typeSize)
        }
        harness = h
        let settled = await h.settle(ids)
        XCTAssertTrue(settled, "\(device.name) (\(mode), \(typeSize)): settled \(ids), saw \(h.frames.keys.sorted())", file: file, line: line)
        return h
    }

    // MARK: 1. Type-depth parser self-check

    func testGenericNestingDepthHelperHandlesNestedGenericsAndFunctionArrows() {
        XCTAssertEqual(Self.genericNestingDepth("Lull.HomeView"), 0)
        XCTAssertEqual(Self.genericNestingDepth("SwiftUI.VStack<Lull.DayRing>"), 1)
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

    // MARK: 2. Bounded concrete SwiftUI generic nesting depth & byte size

    func testHomeViewBodyGenericNestingDepthAndReflectedSizeAreBounded() {
        let homeReflected = String(reflecting: HomeView.Body.self)
        let homeDepth = Self.genericNestingDepth(homeReflected)
        let homeBytes = homeReflected.utf8.count
        print("LUL-188 type-depth: HomeView.Body depth=\(homeDepth) bytes=\(homeBytes)")

        XCTAssertLessThanOrEqual(
            homeDepth,
            Self.maxAllowedBodyDepth,
            "HomeView.Body generic nesting depth (\(homeDepth)) exceeds safe cap (\(Self.maxAllowedBodyDepth)); extract inline @ViewBuilder trees into nominal View structs"
        )
        XCTAssertLessThanOrEqual(
            homeBytes,
            Self.maxAllowedBodyBytes,
            "HomeView.Body reflected type length (\(homeBytes) bytes) exceeds safe cap (\(Self.maxAllowedBodyBytes) bytes)"
        )
        XCTAssertFalse(
            homeReflected.contains("AnyView"),
            "HomeView.Body must break generic depth using nominal View structs, never AnyView type erasure"
        )

        let feedReflected = String(reflecting: HomeFeedPage.Body.self)
        let feedDepth = Self.genericNestingDepth(feedReflected)
        let feedBytes = feedReflected.utf8.count
        print("LUL-188 type-depth: HomeFeedPage.Body depth=\(feedDepth) bytes=\(feedBytes)")

        XCTAssertLessThanOrEqual(feedDepth, Self.maxAllowedBodyDepth, "HomeFeedPage.Body generic nesting depth (\(feedDepth)) must stay bounded")
        XCTAssertLessThanOrEqual(feedBytes, Self.maxAllowedBodyBytes, "HomeFeedPage.Body reflected type length (\(feedBytes) bytes) must stay bounded")
    }

    // MARK: 3. Source guard: no inline ringPage in page(...) and zero AnyView

    func testHomeViewSourceExtractsRingPageIntoNominalViewWithoutAnyView() throws {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Lull/Home/HomeView.swift")
        try XCTSkipUnless(FileManager.default.fileExists(atPath: url.path), "source tree not available on this runner")
        let src = try String(contentsOf: url, encoding: .utf8)

        XCTAssertFalse(
            src.contains("let ringPage = VStack"),
            "HomeView must extract ringPage into a nominal View struct instead of embedding an inline VStack into page<V>(_:)"
        )
        XCTAssertFalse(
            src.contains("AnyView("),
            "HomeView must use nominal View structs rather than AnyView type erasure"
        )
    }

    // MARK: 4. Real UIHostingController / LayoutHarness render across compact, wide, and rail modes

    func testHomeViewMountsAndSettlesAcrossCompactWideAndRailModes() async throws {
        // 4a. Compact iPhone default text
        do {
            let store = try await mockStore()
            let h = try await renderHome(
                store,
                device: .iPhone17Pro,
                mode: .compact,
                typeSize: .large,
                settled: ["homeScroll", "dayRing", "statusCard", "babyChip", "btn.asleep"]
            )
            XCTAssertGreaterThan(h.frame("dayRing").width, 200)
            XCTAssertGreaterThan(h.frame("btn.asleep").minY, h.frame("dayRing").maxY - 1)
            await closeHarness()
        }

        // 4b. Compact iPhone AX5
        do {
            let store = try await mockStore()
            let h = try await renderHome(
                store,
                device: .iPhone17Pro,
                mode: .compact,
                typeSize: .accessibility5,
                settled: ["homeScroll", "dayRing", "statusCard", "babyChip", "btn.asleep"]
            )
            XCTAssertGreaterThan(h.frame("dayRing").width, 200)
            await closeHarness()
        }

        // 4c. Compact iPhone SE with pinned zone bar + decision banner
        do {
            let store = try await mockStore(now: "2026-12-08T14:35", decision: "putdown")
            let h = try await renderHome(
                store,
                device: .iPhoneSE,
                mode: .compact,
                typeSize: .large,
                settled: ["homeScroll", "dayRing", "zoneBar", "decisionBanner"]
            )
            XCTAssertLessThanOrEqual(h.frame("dayRing").maxY, h.frame("zoneBar").minY + 0.5)
            XCTAssertLessThanOrEqual(h.frame("zoneBar").maxY, h.frame("decisionBanner").minY + 0.5)
            await closeHarness()
        }

        // 4d. Wide iPad Pro 13" landscape
        do {
            let iPadLandscape = LayoutHarness.Device(
                name: "iPad Pro 13-inch landscape",
                size: CGSize(width: 1376, height: 1032),
                safeArea: UIEdgeInsets(top: 24, left: 0, bottom: 20, right: 0)
            )
            let store = try await mockStore()
            let h = try await renderHome(
                store,
                device: iPadLandscape,
                mode: .wide,
                typeSize: .large,
                settled: ["dayRing", "statusCard", "babyChip", "btn.asleep"],
                withLeadingRail: true
            )
            XCTAssertGreaterThan(h.frame("btn.asleep").minX, h.frame("dayRing").maxX - 20)
            await closeHarness()
        }

        // 4e. Single-column rail layout (unfolded Duo portrait)
        do {
            let duoPortrait = LayoutHarness.Device(
                name: "Unfolded Duo portrait (669x860)",
                size: CGSize(width: 669, height: 860),
                safeArea: .zero
            )
            let store = try await mockStore()
            let h = try await renderHome(
                store,
                device: duoPortrait,
                mode: .rail,
                typeSize: .large,
                settled: ["homeScroll", "dayRing", "statusCard", "babyChip", "btn.asleep"]
            )
            XCTAssertGreaterThan(h.frame("statusCard").minY, h.frame("dayRing").maxY - 1)
            await closeHarness()
        }
    }
}
