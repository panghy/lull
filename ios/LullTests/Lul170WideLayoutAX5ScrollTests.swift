import SwiftData
import SwiftUI
import UIKit
import XCTest
@testable import Lull

/// LUL-170: iPad landscape (wideLayout) Home right-column scroll reachability across Dynamic Type sizes.
/// - Default up to and including `.xxxLarge` (`!dynamicTypeSize.isAccessibilitySize`): `statusBlock` stays pinned above `homeScroll`.
/// - Accessibility sizes (`.accessibility1` and larger, `dynamicTypeSize.isAccessibilitySize`): `statusBlock` moves inside `homeScroll`
///   as its first item so it scrolls with `scrollingCards` and `TodayTimelineView`.
/// - At EVERY text size, `homeScroll`'s `UIScrollView` frame MUST end at the window's bottom edge (`maxY <= windowHeight + 1`,
///   preserving LUL-44 bottom bleed) and its entire content (including the last timeline card and `wideBottomPadding`) MUST be reachable
///   inside the visible window.
/// - Left column (ring), iPad portrait, iPhone, and unfolded Duo (portrait & landscape) remain unaffected.
@MainActor final class Lul170WideLayoutAX5ScrollTests: XCTestCase {
    /// Keep every hosted SwiftData container alive for the test process (TestHygieneTests).
    static var containers: [ModelContainer] = []
    var harness: LayoutHarness?

    override func tearDown() async throws {
        await closeHarness()
    }

    private func closeHarness() async {
        if let h = harness { await h.close() }
        harness = nil
    }

    private static let iPadPro13Landscape = LayoutHarness.Device(
        name: "iPad Pro 13-inch landscape (1366x1024)",
        size: CGSize(width: 1366, height: 1024),
        safeArea: UIEdgeInsets(top: 24, left: 0, bottom: 20, right: 0)
    )

    private static let iPadPro13M5Landscape = LayoutHarness.Device(
        name: "iPad Pro 13-inch M5 landscape (1376x1032)",
        size: CGSize(width: 1376, height: 1032),
        safeArea: UIEdgeInsets(top: 24, left: 0, bottom: 20, right: 0)
    )

    private static let iPadMiniLandscape = LayoutHarness.Device(
        name: "iPad mini landscape (1133x744)",
        size: CGSize(width: 1133, height: 744),
        safeArea: UIEdgeInsets(top: 24, left: 0, bottom: 20, right: 0)
    )

    private static let iPhoneCompact = LayoutHarness.Device(
        name: "iPhone compact (393x852)",
        size: CGSize(width: 393, height: 852),
        safeArea: UIEdgeInsets(top: 59, left: 0, bottom: 34, right: 0)
    )

    private static let unfoldedDuoPortrait = LayoutHarness.Device(
        name: "Unfolded Duo portrait (669x951)",
        size: CGSize(width: 669, height: 951),
        safeArea: UIEdgeInsets(top: 54, left: 0, bottom: 21, right: 0)
    )

    private static let unfoldedDuoLandscape = LayoutHarness.Device(
        name: "Unfolded Duo landscape (951x669)",
        size: CGSize(width: 951, height: 669),
        safeArea: UIEdgeInsets(top: 20, left: 0, bottom: 21, right: 0)
    )

    private func mockStore(now: String = "2026-12-08T14:10", planNight: String? = nil, seedNightHistory: Bool = false) async throws -> AppStore {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd'T'HH:mm"
        f.locale = Locale(identifier: "en_US_POSIX")
        let base = try XCTUnwrap(f.date(from: now))
        let clock: () -> Date = { base }
        let mock = MockAPIClient(clock: clock, planNight: planNight)
        if seedNightHistory {
            let cal = Calendar.current
            func at(_ h: Int, _ m: Int, dayOffset: Int) -> Date {
                let startOfToday = cal.startOfDay(for: base)
                let day = cal.date(byAdding: .day, value: dayOffset, to: startOfToday)!
                return cal.date(bySettingHour: h, minute: m, second: 0, of: day)!
            }
            // Open night sleep (asleep now) plus yesterday's sleeps/bottle so Yesterday + Woke up appear at the foot of the timeline.
            mock.serverUpsert(EventDTO(id: MockAPIClient.seedNightID, type: EventKind.sleep, start: at(19, 45, dayOffset: -1), end: nil, payload: ["location": "crib"], updatedAt: base))
            mock.serverUpsert(EventDTO(id: "seed-y-wake-sleep", type: EventKind.sleep, start: at(19, 30, dayOffset: -2), end: at(6, 50, dayOffset: -1), payload: ["location": "crib"], updatedAt: base))
            mock.serverUpsert(EventDTO(id: "seed-y-nap0", type: EventKind.sleep, start: at(9, 10, dayOffset: -1), end: at(10, 20, dayOffset: -1), payload: ["location": "crib"], updatedAt: base))
            mock.serverUpsert(EventDTO(id: "seed-y-nap1", type: EventKind.sleep, start: at(12, 5, dayOffset: -1), end: at(13, 25, dayOffset: -1), payload: ["location": "crib"], updatedAt: base))
            mock.serverUpsert(EventDTO(id: "seed-y-bottle", type: EventKind.bottle, start: at(13, 40, dayOffset: -1), end: at(13, 40, dayOffset: -1),
                                       payload: ["milk": "formula", "offeredMl": 120, "takenMl": 120], updatedAt: at(13, 40, dayOffset: -1)))
        }
        let c = try LullSchema.container(inMemory: true)
        Self.containers.append(c)
        let session = SessionStore(useKeychain: false)
        session.token = "mock-token"
        let store = AppStore(api: mock, context: c.mainContext, session: session, clock: clock)
        store.prefs = LogPrefs(defaults: try XCTUnwrap(UserDefaults(suiteName: "lull.lul170.\(UUID().uuidString)")))
        await store.refresh()
        return store
    }

    /// Renders `HomeView` with the exact leading rail inset and environment that `RootView` provides on a real iPad / two-pane landscape
    /// window (avoiding `RootView`'s iPhone-host `PhoneDockView` branch when `LullTests` runs on an iPhone simulator).
    private func renderWideHome(
        _ store: AppStore,
        device: LayoutHarness.Device,
        mode: LayoutMode = .wide,
        typeSize: DynamicTypeSize,
        settled ids: [String],
        file: StaticString = #filePath,
        line: UInt = #line
    ) async throws -> LayoutHarness {
        let contentWidth = Double(device.size.width) - LayoutMode.railWidth
        let view = HomeView(
            store: store,
            openFeed: {},
            openAsleep: {},
            openAwake: {}
        )
        .environment(\.layoutMode, mode)
        .environment(\.headerTop, EdgeMargins.top(safeTop: device.safeArea.top, mode: mode))
        .environment(\.contentWidth, contentWidth)
        .environment(\.tabActive, true)
        .safeAreaInset(edge: .leading, spacing: 0) {
            Color.clear.frame(width: LayoutMode.railWidth)
        }
        let h = try LayoutHarness(view, device: device, typeSize: typeSize)
        harness = h
        let settled = await h.settle(ids)
        XCTAssertTrue(settled, "\(device.name) \(typeSize): settled \(ids), saw \(h.frames.keys.sorted())", file: file, line: line)
        return h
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

    private func findWideHomeScrollView(in harness: LayoutHarness, file: StaticString = #filePath, line: UInt = #line) throws -> UIScrollView {
        let root = try XCTUnwrap(harness.rootView, "harness rootView", file: file, line: line)
        let candidates = allScrollViews(in: root).filter { !$0.isHidden && $0.bounds.width > 1 && $0.bounds.height > 1 }
        if let identified = candidates.first(where: { $0.accessibilityIdentifier == "homeScroll" }) {
            return identified
        }
        if let rightColumn = candidates.first(where: { sv in
            let frame = sv.convert(sv.bounds, to: harness.window)
            return frame.midX > harness.window.bounds.midX && abs(frame.width - LayoutMode.sideColumnWidth) < 40
        }) {
            return rightColumn
        }
        return try XCTUnwrap(candidates.first, "expected a visible UIScrollView for wideLayout homeScroll", file: file, line: line)
    }

    private func findPrimaryVerticalScrollView(in harness: LayoutHarness, file: StaticString = #filePath, line: UInt = #line) throws -> UIScrollView {
        let root = try XCTUnwrap(harness.rootView, "harness rootView", file: file, line: line)
        let candidates = allScrollViews(in: root).filter { !$0.isHidden && $0.bounds.width > 1 && $0.bounds.height > 1 }
        if let identified = candidates.first(where: { $0.accessibilityIdentifier == "homeScroll" }) {
            return identified
        }
        let vertical = candidates.first { $0.contentSize.height >= $0.bounds.height - 1 && $0.contentSize.width <= $0.bounds.width + 2 }
        return try XCTUnwrap(vertical ?? candidates.first, "expected a visible UIScrollView", file: file, line: line)
    }

    // MARK: 1. Wide landscape scroll frame, pinning/unpinning, and full content reachability

    func testWideLayoutScrollFrameAndReachabilityAcrossDevicesAndDynamicTypeSizes() async throws {
        let devices = [Self.iPadPro13Landscape, Self.iPadPro13M5Landscape, Self.iPadMiniLandscape]
        let typeSizes: [DynamicTypeSize] = [.large, .xxxLarge, .accessibility1, .accessibility3, .accessibility5]

        for device in devices {
            for typeSize in typeSizes {
                let store = try await mockStore()
                let h = try await renderWideHome(
                    store,
                    device: device,
                    typeSize: typeSize,
                    settled: ["dayRing", "headline", "btn.asleep", "btn.feeding", "timeline.card.earlier"]
                )
                let scrollView = try findWideHomeScrollView(in: h)
                let scrollFrame = scrollView.convert(scrollView.bounds, to: h.window)
                let headlineBefore = h.frame("headline")
                let asleepBefore = h.frame("btn.asleep")
                let feedingBefore = h.frame("btn.feeding")
                let earlierBefore = h.frame("timeline.card.earlier")
                let label = "\(device.name) @ \(typeSize)"

                // 1) Frame bound & LUL-44 bottom bleed: homeScroll ends at the window's bottom edge, never pushed below it.
                XCTAssertLessThanOrEqual(
                    scrollFrame.maxY,
                    device.size.height + 1.0,
                    "\(label): homeScroll frame \(scrollFrame) must not overflow window height \(device.size.height)"
                )
                XCTAssertGreaterThanOrEqual(
                    scrollFrame.maxY,
                    device.size.height - 1.0,
                    "\(label): homeScroll frame \(scrollFrame) must preserve LUL-44 bleed to window bottom \(device.size.height)"
                )

                // 2) Pinning vs unpinning: <= .xxxLarge stays pinned outside homeScroll; >= .accessibility1 lives inside homeScroll.
                if typeSize.isAccessibilitySize {
                    let expectedTop = device.safeArea.top + EdgeMargins.top(safeTop: device.safeArea.top, mode: .wide) + 14
                    XCTAssertEqual(
                        scrollFrame.minY,
                        expectedTop,
                        accuracy: 2.0,
                        "\(label): at AX sizes homeScroll starts at the top of the right column (\(expectedTop)), got \(scrollFrame.minY)"
                    )
                    XCTAssertGreaterThanOrEqual(
                        headlineBefore.minY,
                        scrollFrame.minY - 1.0,
                        "\(label): status headline (\(headlineBefore)) must live inside homeScroll (\(scrollFrame))"
                    )
                    XCTAssertGreaterThanOrEqual(
                        asleepBefore.minY,
                        scrollFrame.minY - 1.0,
                        "\(label): Asleep button (\(asleepBefore)) must live inside homeScroll (\(scrollFrame))"
                    )
                    XCTAssertGreaterThanOrEqual(
                        feedingBefore.minY,
                        scrollFrame.minY - 1.0,
                        "\(label): Feeding button (\(feedingBefore)) must live inside homeScroll (\(scrollFrame))"
                    )
                    XCTAssertLessThanOrEqual(
                        feedingBefore.maxY,
                        earlierBefore.minY + 1.0,
                        "\(label): statusBlock must sit above the timeline inside homeScroll"
                    )
                    XCTAssertGreaterThan(
                        scrollView.contentSize.height,
                        scrollView.bounds.height,
                        "\(label): AX content (\(scrollView.contentSize.height)) must exceed viewport (\(scrollView.bounds.height))"
                    )
                } else {
                    XCTAssertLessThanOrEqual(
                        headlineBefore.maxY,
                        scrollFrame.minY + 1.0,
                        "\(label): status headline (\(headlineBefore)) must stay pinned above homeScroll (\(scrollFrame))"
                    )
                    XCTAssertLessThanOrEqual(
                        asleepBefore.maxY,
                        scrollFrame.minY + 1.0,
                        "\(label): Asleep button (\(asleepBefore)) must stay pinned above homeScroll (\(scrollFrame))"
                    )
                    XCTAssertLessThanOrEqual(
                        feedingBefore.maxY,
                        scrollFrame.minY + 1.0,
                        "\(label): Feeding button (\(feedingBefore)) must stay pinned above homeScroll (\(scrollFrame))"
                    )
                }

                // 3) Full content reachability: contentSize includes wideBottomPadding and scrolling to maxOffsetY brings the bottom
                //    of the last timeline card cleanly inside the visible window above the home indicator.
                let y0 = scrollView.contentOffset.y
                let maxOffsetY = max(
                    -scrollView.adjustedContentInset.top,
                    scrollView.contentSize.height + scrollView.adjustedContentInset.bottom - scrollView.bounds.height
                )
                let scrollRange = max(0, maxOffsetY - y0)
                let earlierBottomAtMaxScroll = earlierBefore.maxY - scrollRange
                XCTAssertLessThanOrEqual(
                    earlierBottomAtMaxScroll,
                    device.size.height - device.safeArea.bottom + 1.0,
                    "\(label): last timeline card bottom at max scroll (\(earlierBottomAtMaxScroll)) must clear home indicator (maxY <= \(device.size.height - device.safeArea.bottom)); scrollFrame=\(scrollFrame) contentSize=\(scrollView.contentSize) bounds=\(scrollView.bounds) maxOffsetY=\(maxOffsetY)"
                )
                let expectedMinContentHeight = (earlierBefore.maxY - scrollFrame.minY) + y0
                    + HomeScrollBleed.wideBottomPadding(safeBottom: Double(device.safeArea.bottom)) - 2.0
                XCTAssertGreaterThanOrEqual(
                    scrollView.contentSize.height,
                    expectedMinContentHeight,
                    "\(label): contentSize.height (\(scrollView.contentSize.height)) must include last timeline card + wideBottomPadding (\(expectedMinContentHeight))"
                )

                // 4) Programmatically scroll to bottom and confirm live global frames update as expected.
                if scrollRange > 20 {
                    scrollView.setContentOffset(CGPoint(x: scrollView.contentOffset.x, y: maxOffsetY), animated: false)
                    h.window.layoutIfNeeded()
                    try? await Task.sleep(for: .milliseconds(250))
                    h.window.layoutIfNeeded()

                    let earlierAfter = h.frame("timeline.card.earlier")
                    XCTAssertLessThanOrEqual(
                        earlierAfter.maxY,
                        device.size.height - device.safeArea.bottom + 1.5,
                        "\(label): after scrolling to maxOffsetY=\(maxOffsetY), last timeline card (\(earlierAfter)) must be visible above home indicator"
                    )
                    XCTAssertGreaterThanOrEqual(
                        earlierAfter.maxY,
                        scrollFrame.minY + 20,
                        "\(label): last timeline card (\(earlierAfter)) must remain below scroll top (\(scrollFrame.minY))"
                    )
                    if typeSize.isAccessibilitySize {
                        XCTAssertLessThan(
                            h.frame("btn.asleep").minY,
                            asleepBefore.minY - 15,
                            "\(label): at AX sizes btn.asleep must scroll upward with content"
                        )
                    } else {
                        XCTAssertEqual(
                            h.frame("btn.asleep").minY,
                            asleepBefore.minY,
                            accuracy: 1.5,
                            "\(label): at non-AX sizes btn.asleep must stay pinned while scrolling"
                        )
                        XCTAssertEqual(
                            h.frame("headline").minY,
                            headlineBefore.minY,
                            accuracy: 1.5,
                            "\(label): at non-AX sizes status headline must stay pinned while scrolling"
                        )
                    }
                }

                await closeHarness()
            }
        }
    }

    // MARK: 2. Night state at AX5 (Stirring / Wake buttons + Yesterday timeline card reachable)

    func testWideLayoutNightStateAX5ReachesLastTimelineCard() async throws {
        for device in [Self.iPadPro13Landscape, Self.iPadMiniLandscape] {
            let store = try await mockStore(now: "2026-12-08T02:50", planNight: "open", seedNightHistory: true)
            let h = try await renderWideHome(
                store,
                device: device,
                typeSize: .accessibility5,
                settled: ["dayRing", "headline", "btn.stirring", "btn.awake", "timeline.card.day"]
            )
            let scrollView = try findWideHomeScrollView(in: h)
            let scrollFrame = scrollView.convert(scrollView.bounds, to: h.window)
            let awakeBefore = h.frame("btn.awake")
            let dayCardBefore = h.frame("timeline.card.day")
            let label = "\(device.name) night @ AX5"

            XCTAssertLessThanOrEqual(scrollFrame.maxY, device.size.height + 1.0, "\(label): scrollFrame ends at window bottom")
            XCTAssertGreaterThanOrEqual(scrollFrame.maxY, device.size.height - 1.0, "\(label): preserves LUL-44 bleed")
            XCTAssertGreaterThanOrEqual(awakeBefore.minY, scrollFrame.minY - 1.0, "\(label): night action buttons live inside homeScroll")
            XCTAssertGreaterThan(scrollView.contentSize.height, scrollView.bounds.height, "\(label): night timeline overflows viewport")

            let maxOffsetY = max(
                -scrollView.adjustedContentInset.top,
                scrollView.contentSize.height + scrollView.adjustedContentInset.bottom - scrollView.bounds.height
            )
            let scrollRange = max(0, maxOffsetY - scrollView.contentOffset.y)
            XCTAssertLessThanOrEqual(
                dayCardBefore.maxY - scrollRange,
                device.size.height - device.safeArea.bottom + 1.0,
                "\(label): Yesterday card bottom (\(dayCardBefore.maxY - scrollRange)) must be reachable above home indicator"
            )

            scrollView.setContentOffset(CGPoint(x: scrollView.contentOffset.x, y: maxOffsetY), animated: false)
            h.window.layoutIfNeeded()
            try? await Task.sleep(for: .milliseconds(250))
            h.window.layoutIfNeeded()
            XCTAssertLessThanOrEqual(h.frame("timeline.card.day").maxY, device.size.height - device.safeArea.bottom + 1.5, "\(label): Yesterday card visible at bottom")
            XCTAssertLessThan(h.frame("btn.awake").minY, awakeBefore.minY - 15, "\(label): night buttons scrolled upward")

            await closeHarness()
        }
    }

    // MARK: 3. Left column (ring) invariance across Dynamic Type sizes

    func testWideLayoutLeftColumnRingIsUnaffectedByAccessibilitySizes() async throws {
        let storeDefault = try await mockStore()
        let hDefault = try await renderWideHome(
            storeDefault,
            device: Self.iPadPro13Landscape,
            typeSize: .large,
            settled: ["dayRing", "babyChip", "btn.asleep"]
        )
        let defaultRing = hDefault.frame("dayRing")
        await closeHarness()

        let storeAX5 = try await mockStore()
        let hAX5 = try await renderWideHome(
            storeAX5,
            device: Self.iPadPro13Landscape,
            typeSize: .accessibility5,
            settled: ["dayRing", "babyChip", "btn.asleep"]
        )
        let ax5Ring = hAX5.frame("dayRing")
        await closeHarness()

        XCTAssertEqual(ax5Ring.minX, defaultRing.minX, accuracy: 1.0, "left column dayRing minX unchanged")
        XCTAssertEqual(ax5Ring.minY, defaultRing.minY, accuracy: 1.0, "left column dayRing minY unchanged")
        XCTAssertEqual(ax5Ring.width, defaultRing.width, accuracy: 1.0, "left column dayRing width unchanged")
        XCTAssertEqual(ax5Ring.height, defaultRing.height, accuracy: 1.0, "left column dayRing height unchanged")
    }

    // MARK: 4. Regression guards: iPad portrait, iPhone compact, Duo portrait & Duo landscape

    func testRegressionGuardsForPortraitPhoneAndDuoLayouts() async throws {
        // 4a. iPad Pro 13" portrait (1032x1376): single-column railColumnLayout
        XCTAssertEqual(LayoutMode.pick(size: LayoutHarness.Device.iPadPro13.size), .rail)
        XCTAssertFalse(LayoutMode.homeHasSecondPane(.rail, contentWidth: Double(LayoutHarness.Device.iPadPro13.size.width) - LayoutMode.railWidth, isLandscape: false))
        do {
            let store = try await mockStore()
            let root = RootView(store: store) { _, _ in .done }
            let h = try LayoutHarness(root, device: .iPadPro13, typeSize: .large)
            harness = h
            let settled = await h.settle(["dayRing", "headline", "btn.asleep", "timeline.card.earlier"])
            XCTAssertTrue(settled, "iPad portrait settled: \(h.frames.keys.sorted())")
            let ring = h.frame("dayRing")
            let asleep = h.frame("btn.asleep")
            let scrollView = try findPrimaryVerticalScrollView(in: h)
            let scrollFrame = scrollView.convert(scrollView.bounds, to: h.window)
            XCTAssertGreaterThan(asleep.minY, ring.maxY, "iPad portrait keeps status/buttons under ring in one column")
            XCTAssertLessThanOrEqual(scrollFrame.maxY, LayoutHarness.Device.iPadPro13.size.height + 1.0, "iPad portrait scroll bounded by window")
            await closeHarness()
        }

        // 4b. iPhone compact (393x852): phoneLayout at default and AX5
        XCTAssertEqual(LayoutMode.pick(size: Self.iPhoneCompact.size), .compact)
        for typeSize in [DynamicTypeSize.large, .accessibility5] {
            let store = try await mockStore()
            let root = RootView(store: store) { _, _ in .done }
            let h = try LayoutHarness(root, device: Self.iPhoneCompact, typeSize: typeSize)
            harness = h
            let settled = await h.settle(["dayRing", "homeScroll", "btn.asleep"])
            XCTAssertTrue(settled, "iPhone (\(typeSize)) settled: \(h.frames.keys.sorted())")
            let ring = h.frame("dayRing")
            let asleep = h.frame("btn.asleep")
            XCTAssertGreaterThan(asleep.minY, ring.maxY - 1, "iPhone (\(typeSize)): buttons sit below ring")
            XCTAssertLessThanOrEqual(asleep.maxY, Self.iPhoneCompact.size.height + 1.0, "iPhone (\(typeSize)): buttons remain inside window")
            await closeHarness()
        }

        // 4c. Unfolded Duo portrait (669x951): single-column railColumnLayout
        XCTAssertEqual(LayoutMode.pick(size: Self.unfoldedDuoPortrait.size), .rail)
        XCTAssertFalse(LayoutMode.homeHasSecondPane(.rail, contentWidth: Double(Self.unfoldedDuoPortrait.size.width) - LayoutMode.railWidth, isLandscape: false))
        do {
            let store = try await mockStore()
            let root = RootView(store: store) { _, _ in .done }
            let h = try LayoutHarness(root, device: Self.unfoldedDuoPortrait, typeSize: .large)
            harness = h
            let settled = await h.settle(["dayRing", "headline", "btn.asleep", "timeline.card.earlier"])
            XCTAssertTrue(settled, "Duo portrait settled: \(h.frames.keys.sorted())")
            let ring = h.frame("dayRing")
            let asleep = h.frame("btn.asleep")
            let scrollView = try findPrimaryVerticalScrollView(in: h)
            let scrollFrame = scrollView.convert(scrollView.bounds, to: h.window)
            XCTAssertGreaterThan(asleep.minY, ring.maxY, "Duo portrait keeps single column with buttons under ring")
            XCTAssertLessThanOrEqual(scrollFrame.maxY, Self.unfoldedDuoPortrait.size.height + 1.0, "Duo portrait scroll bounded by window")
            await closeHarness()
        }

        // 4d. Unfolded Duo landscape (951x669): two-pane wideLayout beside rail; default keeps status pinned, AX5 scrolls status
        XCTAssertEqual(LayoutMode.pick(size: Self.unfoldedDuoLandscape.size), .rail)
        XCTAssertTrue(LayoutMode.homeHasSecondPane(.rail, contentWidth: Double(Self.unfoldedDuoLandscape.size.width) - LayoutMode.railWidth, isLandscape: true))
        for typeSize in [DynamicTypeSize.large, .accessibility5] {
            let store = try await mockStore()
            let h = try await renderWideHome(
                store,
                device: Self.unfoldedDuoLandscape,
                mode: .rail,
                typeSize: typeSize,
                settled: ["dayRing", "headline", "btn.asleep", "timeline.card.earlier"]
            )
            let ring = h.frame("dayRing")
            let asleep = h.frame("btn.asleep")
            let earlier = h.frame("timeline.card.earlier")
            let scrollView = try findWideHomeScrollView(in: h)
            let scrollFrame = scrollView.convert(scrollView.bounds, to: h.window)
            XCTAssertGreaterThan(asleep.minX, ring.maxX - 20, "Duo landscape (\(typeSize)): buttons sit in right column")
            XCTAssertLessThanOrEqual(scrollFrame.maxY, Self.unfoldedDuoLandscape.size.height + 1.0, "Duo landscape (\(typeSize)): homeScroll bounded")
            if typeSize.isAccessibilitySize {
                XCTAssertGreaterThanOrEqual(asleep.minY, scrollFrame.minY - 1.0, "Duo landscape AX5: buttons inside homeScroll")
            } else {
                XCTAssertLessThanOrEqual(asleep.maxY, scrollFrame.minY + 1.0, "Duo landscape default: buttons stay pinned above homeScroll")
            }
            let maxOffsetY = max(
                -scrollView.adjustedContentInset.top,
                scrollView.contentSize.height + scrollView.adjustedContentInset.bottom - scrollView.bounds.height
            )
            let scrollRange = max(0, maxOffsetY - scrollView.contentOffset.y)
            XCTAssertLessThanOrEqual(
                earlier.maxY - scrollRange,
                Self.unfoldedDuoLandscape.size.height - Self.unfoldedDuoLandscape.safeArea.bottom + 1.0,
                "Duo landscape (\(typeSize)): last timeline card reachable above home indicator"
            )
            await closeHarness()
        }
    }
}
