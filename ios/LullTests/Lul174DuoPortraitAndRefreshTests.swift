import SwiftData
import SwiftUI
import UIKit
import XCTest
@testable import Lull

/// LUL-174:
/// 1. Unfolded iPhone Duo portrait (`669×951`, visible `~860 pt`) must anchor the hero near the top bar under ONE threshold
///    (`RailColumnFit.compactHeightThreshold = 700.0`, retiring `tallPortraitMinVisible`) so the status card sits directly
///    under the ring with no dead spacer gap, while keeping `RailColumnFit.side(...)` unchanged so the ring does not grow.
/// 2. `railColumnLayout` (alongside every other Home, History, and Stats main scroll/list) must support `.refreshable { await store.pullToRefresh() }`.
@MainActor final class Lul174DuoPortraitAndRefreshTests: XCTestCase {
    static var containers: [ModelContainer] = []
    var harness: LayoutHarness?

    override func tearDown() async throws {
        if let h = harness { await h.close() }
        harness = nil
    }

    private func mockStore(now: String = "2026-12-08T14:10") async throws -> AppStore {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd'T'HH:mm"
        f.locale = Locale(identifier: "en_US_POSIX")
        let base = try XCTUnwrap(f.date(from: now))
        let clock: () -> Date = { base }
        let mock = MockAPIClient(clock: clock)
        let c = try LullSchema.container(inMemory: true)
        Self.containers.append(c)
        let session = SessionStore(useKeychain: false)
        session.token = "mock-token"
        let store = AppStore(api: mock, context: c.mainContext, session: session, clock: clock)
        store.prefs = LogPrefs(defaults: try XCTUnwrap(UserDefaults(suiteName: "lull.lul174.\(UUID().uuidString)")))
        await store.refresh()
        return store
    }

    private func closeHarness() async {
        if let h = harness { await h.close() }
        harness = nil
    }

    private func repoSource(_ relativePath: String) throws -> String {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent(relativePath)
        try XCTSkipUnless(FileManager.default.fileExists(atPath: url.path), "source tree not available on this runner")
        return try String(contentsOf: url, encoding: .utf8)
    }

    // MARK: 1. RailColumnFit unified compactHeightThreshold (700 pt)

    func testCentresHeroUsesSingleCompactHeightThreshold700() {
        XCTAssertEqual(RailColumnFit.compactHeightThreshold, 700.0)
        // Below 700 pt (compact height, e.g. unfolded Duo landscape ~580 pt): stays centred.
        XCTAssertTrue(RailColumnFit.centresHero(visible: 580), "unfolded Duo landscape stays centred")
        XCTAssertTrue(RailColumnFit.centresHero(visible: 699), "just below 700 pt stays centred")
        // 0 (not measured) and >= 700 pt (unfolded Duo portrait ~860 pt, portrait iPads >= 1045 pt): anchored, never centred.
        XCTAssertFalse(RailColumnFit.centresHero(visible: 0), "unmeasured height never centres")
        XCTAssertFalse(RailColumnFit.centresHero(visible: 700), "threshold itself is anchored")
        XCTAssertFalse(RailColumnFit.centresHero(visible: 860), "unfolded Duo portrait must anchor without spacer gap")
        XCTAssertFalse(RailColumnFit.centresHero(visible: 960), "960 pt stays anchored")
        XCTAssertFalse(RailColumnFit.centresHero(visible: 1045), "iPad mini portrait stays anchored")
        XCTAssertFalse(RailColumnFit.centresHero(visible: 1120), "iPad 11 portrait stays anchored")
        XCTAssertFalse(RailColumnFit.centresHero(visible: 1285), "iPad 13 portrait stays anchored")

        // topGap follows centresHero: compactTopGap below 700, 0 at/above 700.
        XCTAssertEqual(RailColumnFit.topGap(visible: 580, leftover: 200), RailColumnFit.compactTopGap)
        XCTAssertEqual(RailColumnFit.topGap(visible: 699, leftover: 50), RailColumnFit.compactTopGap)
        XCTAssertEqual(RailColumnFit.topGap(visible: 0, leftover: 200), 0)
        XCTAssertEqual(RailColumnFit.topGap(visible: 700, leftover: 200), 0)
        XCTAssertEqual(RailColumnFit.topGap(visible: 860, leftover: 108), 0)
        XCTAssertEqual(RailColumnFit.topGap(visible: 960, leftover: 200), 0)
        XCTAssertEqual(RailColumnFit.topGap(visible: 1045, leftover: 300), 0)
    }

    func testRailColumnSideKeepsFirstScreenFitOnDuoPortraitAndLandscape() {
        // Duo portrait (visible 860 pt): side remains height-bounded by RailColumnFit.side so the ring never grows to push status off screen.
        let portraitWide = RailColumnFit.side(widthSide: 540, visible: 860, statusHeight: 300)
        let portraitRoom = RailColumnFit.heroMinHeight(visible: 860) - 300 - RailColumnFit.verticalOverhead(visible: 860) - HomeFit.externalChipHeight
        let expectedPortrait = min(540.0, max(min(540.0, HomeFit.minSide), portraitRoom * DayRingLayout.aspectRatio))
        XCTAssertEqual(portraitWide, expectedPortrait, accuracy: 0.001, "Duo portrait ring sizing must stay unchanged")
        // Tall status block (e.g. AX3 on Duo portrait): ring still shrinks below column width to keep status on the first screen.
        let portraitAX = RailColumnFit.side(widthSide: 540, visible: 860, statusHeight: 420)
        XCTAssertLessThan(portraitAX, 540, "tall status still bounds the ring on Duo portrait")
        XCTAssertGreaterThanOrEqual(portraitAX, HomeFit.minSide)

        // Duo landscape (visible 580 pt): compact height sizing is untouched.
        let landscapeSide = RailColumnFit.side(widthSide: 740, visible: 580, statusHeight: 230)
        let landscapeRoom = RailColumnFit.heroMinHeight(visible: 580) - 230 - RailColumnFit.verticalOverhead(visible: 580) - HomeFit.externalChipHeight
        XCTAssertEqual(landscapeSide, landscapeRoom * DayRingLayout.aspectRatio, accuracy: 0.001, "Duo landscape ring sizing must stay unchanged")
        XCTAssertGreaterThanOrEqual(landscapeSide, 355)

        // Portrait iPads stay untouched at full widthSide.
        for visible in [1045.0, 1120.0, 1285.0] {
            XCTAssertEqual(RailColumnFit.side(widthSide: 590, visible: visible, statusHeight: 300), 590)
        }
    }

    func testTallPortraitMinVisibleIsRetiredInHomeV2() throws {
        let source = try repoSource("Lull/Home/HomeV2.swift")
        XCTAssertFalse(source.contains("tallPortraitMinVisible"), "LUL-174 retires tallPortraitMinVisible in favor of compactHeightThreshold")
        let start = try XCTUnwrap(source.range(of: "static func centresHero("))
        let tail = String(source[start.lowerBound...].prefix(220))
        XCTAssertTrue(
            tail.contains("compactHeightThreshold") || tail.contains("isCompactHeight"),
            "centresHero must delegate to the single 700 pt compactHeightThreshold: \(tail)"
        )
    }

    // MARK: 2. Real LayoutHarness render of unfolded Duo portrait (no dead gap)

    func testUnfoldedDuoPortraitHomeViewAt669x860HasNoDeadGapUnderRing() async throws {
        let store = try await mockStore(now: "2026-12-08T14:10")
        let device = LayoutHarness.Device(
            name: "Unfolded Duo portrait (669x860)",
            size: CGSize(width: 669, height: 860),
            safeArea: .zero
        )
        let view = HomeView(store: store, openFeed: {}, openAsleep: {}, openAwake: {})
            .environment(\.layoutMode, .rail)
            .environment(\.contentWidth, 669)
        let h = try LayoutHarness(view, device: device, typeSize: .large)
        harness = h
        let settled = await h.settle(["homeScroll", "dayRing", "statusCard"])
        XCTAssertTrue(settled, "HomeView at 669x860 settled: \(h.frames)")

        let ring = h.frame("dayRing")
        let status = h.frame("statusCard")
        let zoneBarHeight = h.frames["zoneBar"]?.height ?? 0
        await closeHarness()

        let gap = status.minY - ring.maxY
        let maxAllowedGap = zoneBarHeight + 2 * RailColumnFit.spacing + 2
        XCTAssertGreaterThanOrEqual(gap, RailColumnFit.spacing - 1, "status card sits below ring without overlapping (gap=\(gap))")
        XCTAssertLessThanOrEqual(
            gap,
            maxAllowedGap,
            "unfolded Duo portrait (669x860) must have no dead spacer gap between ring (\(ring)) and statusCard (\(status)): gap=\(gap) > maxAllowed=\(maxAllowedGap)"
        )
    }

    func testUnfoldedDuoPortraitRootViewAt669x951HasNoDeadGapWithAndWithoutZoneBar() async throws {
        let device = LayoutHarness.Device(
            name: "Unfolded Duo portrait full (669x951)",
            size: CGSize(width: 669, height: 951),
            safeArea: UIEdgeInsets(top: 54, left: 0, bottom: 21, right: 0)
        )

        for (label, now, expectZoneBar) in [("no zone bar", "2026-12-08T14:10", false), ("with zone bar", "2026-12-08T14:40", true)] {
            let store = try await mockStore(now: now)
            let root = RootView(store: store) { _, _ in .done }
            let h = try LayoutHarness(root, device: device, typeSize: .large)
            harness = h
            let expectedProbes = expectZoneBar ? ["homeScroll", "dayRing", "zoneBar", "statusCard"] : ["homeScroll", "dayRing", "statusCard"]
            let settled = await h.settle(expectedProbes)
            XCTAssertTrue(settled, "\(label) settled: \(h.frames)")

            let ring = h.frame("dayRing")
            let status = h.frame("statusCard")
            let zoneBarHeight = h.frames["zoneBar"]?.height ?? 0
            await closeHarness()

            if expectZoneBar {
                XCTAssertGreaterThan(zoneBarHeight, 0, "\(label): zoneBar must be visible")
            } else {
                XCTAssertEqual(zoneBarHeight, 0, "\(label): no zoneBar at 14:10")
            }
            let gap = status.minY - ring.maxY
            let maxAllowedGap = zoneBarHeight + 2 * RailColumnFit.spacing + 2
            XCTAssertGreaterThanOrEqual(gap, RailColumnFit.spacing - 1, "\(label): status card below ring (gap=\(gap))")
            XCTAssertLessThanOrEqual(
                gap,
                maxAllowedGap,
                "\(label) on 669x951 must have no dead gap: gap=\(gap) > maxAllowed=\(maxAllowedGap) (ring=\(ring), status=\(status), zoneBarHeight=\(zoneBarHeight))"
            )
        }
    }

    // MARK: 3. Pull-to-refresh coverage across Home, History, and Stats

    func testAllHomeHistoryAndStatsScrollViewsHavePullToRefresh() throws {
        let refreshToken = ".refreshable { await store.pullToRefresh() }"

        let home = try repoSource("Lull/Home/HomeView.swift")
        let phoneStart = try XCTUnwrap(home.range(of: "private func phoneLayout("))
        let wideStart = try XCTUnwrap(home.range(of: "private func wideLayout("))
        let railStart = try XCTUnwrap(home.range(of: "private func railColumnLayout("))
        let topBarStart = try XCTUnwrap(home.range(of: "private var topBar:"))
        let feedStart = try XCTUnwrap(home.range(of: "struct HomeFeedPage:"))

        let phoneBody = String(home[phoneStart.lowerBound..<wideStart.lowerBound])
        let wideBody = String(home[wideStart.lowerBound..<railStart.lowerBound])
        let railBody = String(home[railStart.lowerBound..<topBarStart.lowerBound])
        let feedBody = String(home[feedStart.lowerBound...])

        XCTAssertTrue(phoneBody.contains(refreshToken), "HomeView.phoneLayout ScrollView must have pull-to-refresh")
        XCTAssertTrue(wideBody.contains(refreshToken), "HomeView.wideLayout ScrollView must have pull-to-refresh")
        XCTAssertTrue(railBody.contains(refreshToken), "HomeView.railColumnLayout ScrollView must have pull-to-refresh (LUL-174)")
        XCTAssertTrue(feedBody.contains(refreshToken), "HomeFeedPage ScrollView must have pull-to-refresh")

        let log = try repoSource("Lull/Log/LogViews.swift")
        let listPaneStart = try XCTUnwrap(log.range(of: "private var listPane:"))
        let editorTrashStart = try XCTUnwrap(log.range(of: "struct EditorTrash:"))
        let listPaneBody = String(log[listPaneStart.lowerBound..<editorTrashStart.lowerBound])
        XCTAssertTrue(listPaneBody.contains(refreshToken), "LogListView.listPane List must have pull-to-refresh")

        let stats = try repoSource("Lull/Stats/StatsView.swift")
        let statsStart = try XCTUnwrap(stats.range(of: "struct StatsView<"))
        let statsMemoStart = try XCTUnwrap(stats.range(of: "final class StatsMemo"))
        let statsBody = String(stats[statsStart.lowerBound..<statsMemoStart.lowerBound])
        XCTAssertTrue(statsBody.contains(refreshToken), "StatsView ScrollView must have pull-to-refresh")
    }
}
