import SwiftData
import SwiftUI
import UIKit
import XCTest
@testable import Lull

/// LUL-166 (Option A): on the folded iPhone Duo (`466×678`, 100 pt trailing vertical-bar strip), only the compact `+ Log`
/// menu (`LogSheet.menu`) expands across the horizontal container safe area — and only when its measured top clears the
/// Duo system vertical-bar `<` back control (`y = 222`, clearance `>= 230 pt`). Tall/confirm/timeline sheets keep SwiftUI's
/// native horizontal safe area so nothing collides with the permanent Duo clock, Wi-Fi/battery icons, or `<` back control.
@MainActor final class Lul166DuoBottomSheetWidthTests: XCTestCase {
    static var containers: [ModelContainer] = []
    var harness: LayoutHarness?

    var cal: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        c.firstWeekday = 1
        return c
    }()
    var clockNow = Date()

    override func setUp() async throws {
        clockNow = cal.date(from: DateComponents(year: 2026, month: 12, day: 8, hour: 14, minute: 10))!
    }

    override func tearDown() async throws {
        if let h = harness { await h.close() }
        harness = nil
    }

    func makeStore(seed: Bool = true) async throws -> AppStore {
        let mock = MockAPIClient(clock: { self.clockNow }, seed: seed)
        mock.calendar = cal
        mock.baby = BabyDTO(
            id: "9b1d2c3e-0000-4000-8000-0000000000b1",
            name: "Theo",
            birthDate: "2026-05-12",
            dueDate: nil,
            feedingTypes: ["breast", "formula"],
            pronoun: "he"
        )
        let c = try LullSchema.container(inMemory: true)
        Self.containers.append(c)
        let session = SessionStore(useKeychain: false)
        session.token = "mock-token"
        let store = AppStore(api: mock, context: c.mainContext, session: session, clock: { self.clockNow }, calendar: cal)
        store.prefs = LogPrefs(defaults: try XCTUnwrap(UserDefaults(suiteName: "lull.lul166.\(UUID().uuidString)")))
        await store.refresh()
        return store
    }

    func render(
        _ view: some View,
        settled ids: [String],
        device: LayoutHarness.Device,
        typeSize: DynamicTypeSize? = nil,
        file: StaticString = #filePath,
        line: UInt = #line
    ) async throws -> LayoutHarness {
        let h = try LayoutHarness(view, device: device, typeSize: typeSize)
        harness = h
        let settled = await h.settle(ids)
        XCTAssertTrue(settled, "\(device.name) settled with \(ids): \(h.frames)", file: file, line: line)
        return h
    }

    func closeHarness() async {
        if let h = harness { await h.close() }
        harness = nil
    }

    // MARK: 1. + Log menu full width on folded iPhone Duo (466×678, 100 pt side inset)

    func testLogMenuTilesSpanFullSheetWidthWithTrailingInsetOnFoldedDuo() async throws {
        let store = try await makeStore()
        let device = LayoutHarness.Device.foldedDuo(trailingInset: 100, leadingInset: 0, height: 678)
        let h = try await render(LogSheet(store: store), settled: ["tile.feed", "tile.sleep", "tile.diaper"], device: device, typeSize: .large)
        let feed = h.frame("tile.feed")
        let sleep = h.frame("tile.sleep")
        let diaper = h.frame("tile.diaper")
        await closeHarness()

        XCTAssertEqual(feed.minX, LogMenuLayout.horizontalPadding, accuracy: 1.0, "Feed tile starts 16 pt from leading edge: \(feed)")
        XCTAssertEqual(diaper.maxX, device.size.width - LogMenuLayout.horizontalPadding, accuracy: 1.0, "Diaper tile reaches 450 pt (466 - 16): \(diaper)")
        XCTAssertEqual(feed.minY, sleep.minY, accuracy: 1.0, "3 tiles on one row at .large")
        XCTAssertEqual(sleep.minY, diaper.minY, accuracy: 1.0, "3 tiles on one row at .large")
        XCTAssertEqual(feed.width, diaper.width, accuracy: 1.0, "equal tile widths across full sheet width")
    }

    func testLogMenuTilesSpanFullSheetWidthWithLeadingInsetOnFoldedDuo() async throws {
        let store = try await makeStore()
        let device = LayoutHarness.Device.foldedDuo(trailingInset: 0, leadingInset: 100, height: 678)
        let h = try await render(LogSheet(store: store), settled: ["tile.feed", "tile.sleep", "tile.diaper"], device: device, typeSize: .large)
        let feed = h.frame("tile.feed")
        let diaper = h.frame("tile.diaper")
        await closeHarness()

        XCTAssertEqual(feed.minX, LogMenuLayout.horizontalPadding, accuracy: 1.0, "leading-bar Duo: Feed tile starts at 16 pt: \(feed)")
        XCTAssertEqual(diaper.maxX, device.size.width - LogMenuLayout.horizontalPadding, accuracy: 1.0, "leading-bar Duo: Diaper tile reaches 450 pt: \(diaper)")
    }

    func testLogMenuTilesSpanFullSheetWidthUnderUIKitAdditionalSafeAreaInsets() async throws {
        let store = try await makeStore()
        // topInset: 62 matches iPhone 17 Pro's host screen top inset so LayoutHarness takes its UIKit `additionalSafeAreaInsets` path directly.
        for (name, trailing, leading) in [("trailing", CGFloat(100), CGFloat(0)), ("leading", CGFloat(0), CGFloat(100))] {
            let device = LayoutHarness.Device.foldedDuo(trailingInset: trailing, leadingInset: leading, topInset: 62, bottomInset: 34, height: 678)
            let h = try await render(LogSheet(store: store), settled: ["tile.feed", "tile.sleep", "tile.diaper"], device: device, typeSize: .large)
            let safe = h.safeArea
            let feed = h.frame("tile.feed")
            let diaper = h.frame("tile.diaper")
            await closeHarness()

            XCTAssertEqual(safe.right, trailing, accuracy: 1.0, "\(name): UIKit host.additionalSafeAreaInsets injected trailing=\(trailing) (got \(safe))")
            XCTAssertEqual(safe.left, leading, accuracy: 1.0, "\(name): UIKit host.additionalSafeAreaInsets injected leading=\(leading) (got \(safe))")
            XCTAssertGreaterThanOrEqual(safe.bottom, 33.5, "\(name): UIKit host preserves bottom safe area (got \(safe))")
            XCTAssertEqual(feed.minX, LogMenuLayout.horizontalPadding, accuracy: 1.0, "\(name) UIKit inset: Feed minX == 16 (\(feed))")
            XCTAssertEqual(diaper.maxX, device.size.width - LogMenuLayout.horizontalPadding, accuracy: 1.0, "\(name) UIKit inset: Diaper maxX == 450 (\(diaper))")
        }
    }

    func testLogMenuTilesSpanFullSheetWidthInPresentedModalSheetWithoutLeakingObservers() async throws {
        let store = try await makeStore()
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(origin: .zero, size: CGSize(width: 466, height: 678))
        let rootVC = UIViewController()
        window.rootViewController = rootVC
        window.isHidden = false
        window.layoutIfNeeded()

        var frames: [String: CGRect] = [:]
        var changes = 0
        let sink: (String, CGRect, UUID) -> Void = { id, frame, _ in
            if frame.isNull {
                frames[id] = nil
            } else if frames[id] != frame {
                frames[id] = frame
                changes += 1
            }
        }

        weak var weakSheetVC: UIViewController?
        do {
            defer {
                rootVC.dismiss(animated: false)
                window.isHidden = true
                window.rootViewController = nil
                window.windowScene = nil
            }
            let sheetVC = UIHostingController(rootView: AnyView(
                LogSheet(store: store)
                    .environment(\.dynamicTypeSize, .large)
                    .environment(\.layoutProbe, sink)
            ))
            sheetVC.modalPresentationStyle = .overCurrentContext
            sheetVC.additionalSafeAreaInsets = UIEdgeInsets(top: 0, left: 0, bottom: 34, right: 100)
            weakSheetVC = sheetVC
            rootVC.present(sheetVC, animated: false)
            window.layoutIfNeeded()

            let end = Date().addingTimeInterval(10)
            var seen = -1
            var quietSince = Date()
            while Date() < end {
                try? await Task.sleep(for: .milliseconds(50))
                window.layoutIfNeeded()
                if changes != seen {
                    seen = changes
                    quietSince = Date()
                } else if frames["tile.feed"] != nil && frames["tile.diaper"] != nil && Date().timeIntervalSince(quietSince) >= 0.5 {
                    break
                }
            }

            let feed = try XCTUnwrap(frames["tile.feed"], "modal sheet measured tile.feed")
            let diaper = try XCTUnwrap(frames["tile.diaper"], "modal sheet measured tile.diaper")
            XCTAssertEqual(feed.minX, LogMenuLayout.horizontalPadding, accuracy: 1.0, "modal sheet Feed minX == 16 (\(feed))")
            XCTAssertEqual(diaper.maxX, 466 - LogMenuLayout.horizontalPadding, accuracy: 1.0, "modal sheet Diaper maxX == 450 (\(diaper))")
        }

        let releaseDeadline = Date().addingTimeInterval(2)
        while weakSheetVC != nil && Date() < releaseDeadline {
            try? await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertNil(weakSheetVC, "presented modal sheet and its KVO observers must release cleanly on dismiss")
    }

    // MARK: 2. Tall AX + Log fallback when sheet rises above Duo trailing strip clearance

    func testAX3AndAX5LogMenuFallBackToNativeTrailingInsetOnFoldedDuo() async throws {
        let store = try await makeStore()

        // AX5 at full folded Duo height (466×678, 100 pt trailing inset, 34 pt bottom inset):
        // even without floating modal glass chrome, 3 stacked AX5 rows push sheetTopY < 230 and must fall back to 16...350.
        let device678 = LayoutHarness.Device.foldedDuo(trailingInset: 100, leadingInset: 0, topInset: 0, bottomInset: 34, height: 678)
        let nativeMaxX = device678.size.width - device678.safeArea.right - LogMenuLayout.horizontalPadding   // 466 - 100 - 16 = 350
        do {
            let h = try await render(LogSheet(store: store), settled: ["tile.feed", "tile.sleep", "tile.diaper"], device: device678, typeSize: .accessibility5)
            let feed = h.frame("tile.feed")
            let sleep = h.frame("tile.sleep")
            let diaper = h.frame("tile.diaper")
            await closeHarness()

            XCTAssertLessThan(feed.maxY, sleep.minY + 1.0, "AX5 renders stacked rows")
            XCTAssertLessThan(sleep.maxY, diaper.minY + 1.0, "AX5 renders stacked rows")
            for (name, rect) in [("feed", feed), ("sleep", sleep), ("diaper", diaper)] {
                XCTAssertEqual(rect.minX, LogMenuLayout.horizontalPadding, accuracy: 1.0, "AX5 fallback \(name) minX == 16 (\(rect))")
                XCTAssertEqual(rect.maxX, nativeMaxX, accuracy: 1.0, "AX5 fallback \(name) stays inside native trailing inset (\(nativeMaxX) pt, got \(rect))")
            }
        }

        // AX3 at 466×678: verify stacked rows and pin the measured 3-row stack height (>= 250 pt) so any future layout shrink fails loudly.
        // (On real Folded Duo modal `.sheet`, iOS 27's floating Liquid Glass chrome pushes AX3's presentedView top to y = 229 < 230,
        // triggering native fallback; non-modal LayoutHarness lacks floating glass chrome, so end-to-end AX3 fallback is also pinned below
        // at effective usable sheet height 560 pt.)
        do {
            let h = try await render(LogSheet(store: store), settled: ["tile.feed", "tile.sleep", "tile.diaper"], device: device678, typeSize: .accessibility3)
            let feed = h.frame("tile.feed")
            let sleep = h.frame("tile.sleep")
            let diaper = h.frame("tile.diaper")
            await closeHarness()

            XCTAssertLessThan(feed.maxY, sleep.minY + 1.0, "AX3 (678) renders stacked rows")
            XCTAssertLessThan(sleep.maxY, diaper.minY + 1.0, "AX3 (678) renders stacked rows")
            let stackHeight678 = diaper.maxY - feed.minY
            XCTAssertGreaterThanOrEqual(stackHeight678, 250, "AX3 3-row stack height on 466×678 must stay >= 250 pt (got \(stackHeight678))")

            // Pin the real Folded Duo AX3 modal sheet top (y = 229 < 230) through the clearance guard:
            // on a settled floating Liquid Glass sheet (`presentedSheetHeight` within the 40 pt chrome tolerance),
            // `resolvedSheetTopY` honors `229` and forces native trailing inset fallback.
            let measuredContentHeight = stackHeight678 + LogMenuLayout.topPadding + LogMenuLayout.bottomPadding
            let fittedHeight = SheetFit.height(content: measuredContentHeight, bottomInset: device678.safeArea.bottom)
            let settledGlassHeight = fittedHeight + 24
            let resolvedTopY = try XCTUnwrap(
                LogMenuLayout.resolvedSheetTopY(
                    measuredSheetTopY: 229,
                    presentedSheetHeight: settledGlassHeight,
                    windowHeight: device678.size.height,
                    fittedSheetHeight: fittedHeight
                )
            )
            XCTAssertLessThanOrEqual(resolvedTopY, 229, "real Folded Duo AX3 sheet top (y = 229) is honored when settled")
            XCTAssertFalse(
                LogMenuLayout.allowsFullWidthOverSideSafeArea(
                    measuredSheetTopY: 229,
                    presentedSheetHeight: settledGlassHeight,
                    fittedSheetHeight: fittedHeight,
                    windowHeight: device678.size.height,
                    sideSafeArea: device678.safeArea.right
                ),
                "real Folded Duo AX3 sheet top (229 < 230) must fall back to native trailing inset"
            )
        }

        // AX3 at 466×560 (effective usable sheet column height minus floating Liquid Glass chrome):
        // exercises LogSheet.menu end-to-end falling back to native 100 pt trailing inset (16...350).
        let device560 = LayoutHarness.Device.foldedDuo(trailingInset: 100, leadingInset: 0, topInset: 0, bottomInset: 34, height: 560)
        do {
            let h = try await render(LogSheet(store: store), settled: ["tile.feed", "tile.sleep", "tile.diaper"], device: device560, typeSize: .accessibility3)
            let feed = h.frame("tile.feed")
            let sleep = h.frame("tile.sleep")
            let diaper = h.frame("tile.diaper")
            await closeHarness()

            XCTAssertLessThan(feed.maxY, sleep.minY + 1.0, "AX3 (560) renders stacked rows")
            XCTAssertLessThan(sleep.maxY, diaper.minY + 1.0, "AX3 (560) renders stacked rows")
            let stackHeight560 = diaper.maxY - feed.minY
            XCTAssertGreaterThanOrEqual(stackHeight560, 250, "AX3 3-row stack height on 466×560 must stay >= 250 pt (got \(stackHeight560))")
            for (name, rect) in [("feed", feed), ("sleep", sleep), ("diaper", diaper)] {
                XCTAssertEqual(rect.minX, LogMenuLayout.horizontalPadding, accuracy: 1.0, "AX3 fallback \(name) minX == 16 (\(rect))")
                XCTAssertEqual(rect.maxX, nativeMaxX, accuracy: 1.0, "AX3 fallback \(name) stays inside native trailing inset (\(nativeMaxX) pt, got \(rect))")
            }
        }
    }

    // MARK: 3. Tall, confirm, and timeline sheets MUST keep native horizontal safe area on folded Duo

    func testTallConfirmAndTimelineSheetsKeepNativeHorizontalSafeAreaOnFoldedDuo() async throws {
        let store = try await makeStore()
        let device = LayoutHarness.Device.foldedDuo(trailingInset: 100, leadingInset: 0, height: 678)
        let safeMaxX = device.size.width - device.safeArea.right   // 366 pt

        // FeedEntry (ActionCard)
        do {
            let h = try await render(LogSheet(store: store, startRoute: .feed), settled: ["card.content.feed", "card.action.feed"], device: device, typeSize: .large)
            let content = h.frame("card.content.feed")
            let action = h.frame("card.action.feed")
            await closeHarness()
            XCTAssertEqual(content.maxX, safeMaxX - ActionCardLayout.horizontalPadding, accuracy: 1.0, "FeedEntry stays clear of Duo trailing strip: \(content)")
            XCTAssertEqual(action.maxX, safeMaxX - ActionCardLayout.horizontalPadding, accuracy: 1.0, "FeedEntry action stays clear of Duo trailing strip: \(action)")
        }

        // SleepEntry (ActionCard)
        do {
            let h = try await render(LogSheet(store: store, startRoute: .sleep), settled: ["card.content.sleep", "card.action.sleep"], device: device, typeSize: .large)
            let content = h.frame("card.content.sleep")
            let action = h.frame("card.action.sleep")
            await closeHarness()
            XCTAssertEqual(content.maxX, safeMaxX - ActionCardLayout.horizontalPadding, accuracy: 1.0, "SleepEntry stays clear of Duo trailing strip: \(content)")
            XCTAssertEqual(action.maxX, safeMaxX - ActionCardLayout.horizontalPadding, accuracy: 1.0, "SleepEntry action stays clear of Duo trailing strip: \(action)")
        }

        // DiaperEntry (standalone SwiftUI safeAreaPadding + inside LogSheet's NavigationStack via UIKit additionalSafeAreaInsets, matching real Folded Duo)
        do {
            let hDirect = try await render(DiaperEntry(store: store, close: {}), settled: ["diaper.content"], device: device, typeSize: .large)
            let directContent = hDirect.frame("diaper.content")
            await closeHarness()
            XCTAssertEqual(directContent.minX, 20, accuracy: 1.0, "DiaperEntry leading margin == 20: \(directContent)")
            XCTAssertEqual(directContent.maxX, safeMaxX - 20, accuracy: 1.0, "DiaperEntry stays clear of Duo trailing strip: \(directContent)")

            let uiKitDuo = LayoutHarness.Device.foldedDuo(trailingInset: 100, leadingInset: 0, topInset: 62, bottomInset: 34, height: 678)
            let hStack = try await render(LogSheet(store: store, startRoute: .diaper), settled: ["diaper.content"], device: uiKitDuo, typeSize: .large)
            let stackSafe = hStack.safeArea
            let stackContent = hStack.frame("diaper.content")
            await closeHarness()
            XCTAssertEqual(stackSafe.right, 100, accuracy: 1.0, "UIKit additionalSafeAreaInsets propagates trailing inset into NavigationStack (\(stackSafe))")
            XCTAssertEqual(stackContent.minX, 20, accuracy: 1.0, "LogSheet DiaperEntry leading margin == 20: \(stackContent)")
            XCTAssertEqual(stackContent.maxX, safeMaxX - 20, accuracy: 1.0, "LogSheet DiaperEntry inside NavigationStack stays clear of Duo trailing strip: \(stackContent)")
        }

        // AsleepConfirmSheet (ActionCard)
        do {
            let h = try await render(AsleepConfirmSheet(store: store), settled: ["card.content.asleep", "card.action.asleep"], device: device, typeSize: .large)
            let content = h.frame("card.content.asleep")
            let action = h.frame("card.action.asleep")
            await closeHarness()
            XCTAssertEqual(content.maxX, safeMaxX - ActionCardLayout.horizontalPadding, accuracy: 1.0, "AsleepConfirmSheet stays clear of Duo trailing strip: \(content)")
            XCTAssertEqual(action.maxX, safeMaxX - ActionCardLayout.horizontalPadding, accuracy: 1.0, "AsleepConfirmSheet action stays clear of Duo trailing strip: \(action)")
        }

        // TimelineEntriesSheet (RingEntriesPopover)
        do {
            let feedIDs = store.events.filter { $0.type == EventKind.bottle || $0.type == EventKind.breast }.map(\.id)
            XCTAssertFalse(feedIDs.isEmpty, "seeded mock store includes feed events for TimelineEntriesSheet")
            let h = try await render(TimelineEntriesSheet(store: store, ids: feedIDs, padDetail: false), settled: ["ringEntries.content"], device: device, typeSize: .large)
            let content = h.frame("ringEntries.content")
            await closeHarness()
            XCTAssertLessThanOrEqual(content.maxX, safeMaxX + 1.0, "TimelineEntriesSheet stays clear of Duo trailing strip: \(content)")
        }
    }

    // MARK: 4. Non-Duo regression (iPhone 17 Pro, iPhone SE) & bottom safe-area preservation

    func testNonDuoIPhone17ProAndSEUnchangedAndBottomInsetPreserved() async throws {
        XCTAssertEqual(SheetFit.height(content: 190, bottomInset: 34), 224, "SheetFit keeps bottomInset unchanged")
        XCTAssertEqual(SheetFit.height(content: 190, bottomInset: 0), 190, "SheetFit keeps zero bottomInset unchanged")
        XCTAssertEqual(EdgeMargins.side(.compact), 20)
        XCTAssertEqual(EdgeMargins.side(.rail), 28)

        let store = try await makeStore()

        for device in [LayoutHarness.Device.iPhone17Pro, .iPhoneSE] {
            let h = try await render(LogSheet(store: store), settled: ["tile.feed", "tile.diaper"], device: device, typeSize: .large)
            let feed = h.frame("tile.feed")
            let diaper = h.frame("tile.diaper")
            await closeHarness()

            XCTAssertEqual(feed.minX, LogMenuLayout.horizontalPadding, accuracy: 1.0, "\(device.name): Feed minX == 16 (\(feed))")
            XCTAssertEqual(diaper.maxX, device.size.width - LogMenuLayout.horizontalPadding, accuracy: 1.0, "\(device.name): Diaper maxX == \(device.size.width - 16) (\(diaper))")
        }

        // Bottom-pinned + Log on 466×440 with 100 pt trailing inset and 34 pt bottom inset:
        // sheetTopY (~260 >= 230) expands to full width while bottom edge stays above the 34 pt home-indicator inset.
        let sheetHeight: CGFloat = 440
        let bottomInset: CGFloat = 34
        let device = LayoutHarness.Device.foldedDuo(trailingInset: 100, leadingInset: 0, topInset: 0, bottomInset: bottomInset, height: sheetHeight)
        let pinned = VStack(spacing: 0) {
            Spacer(minLength: 0)
            LogSheet(store: store)
        }
        let h = try await render(pinned, settled: ["tile.feed", "tile.diaper"], device: device, typeSize: .large)
        let feed = h.frame("tile.feed")
        let diaper = h.frame("tile.diaper")
        await closeHarness()

        XCTAssertEqual(feed.minX, LogMenuLayout.horizontalPadding, accuracy: 1.0, "pinned menu spans full width leading")
        XCTAssertEqual(diaper.maxX, device.size.width - LogMenuLayout.horizontalPadding, accuracy: 1.0, "pinned menu spans full width trailing")
        XCTAssertLessThanOrEqual(feed.maxY, sheetHeight - bottomInset + 1.0, "LogSheet.menu tiles clear the 34 pt bottom safe area (\(feed))")
    }

    // MARK: 5. Pure Duo trailing-strip clearance rule & anti-oscillation latch

    func testDuoTrailingStripClearanceRuleBoundariesAndAntiOscillationLatch() {
        XCTAssertEqual(LogMenuLayout.duoTrailingStripBottomY, 222)
        XCTAssertEqual(LogMenuLayout.duoTrailingStripClearanceMargin, 8)
        XCTAssertEqual(LogMenuLayout.duoTrailingStripClearanceY, 230)
        XCTAssertEqual(LogMenuLayout.presentedSheetHeightTolerance, 40)

        // Exact boundary: sheetTopY == 230 clears the `<` back control by 8 pt; 229.9 falls back to native inset.
        XCTAssertTrue(LogMenuLayout.allowsFullWidthOverSideSafeArea(sheetTopY: 230, windowHeight: 678, sideSafeArea: 100))
        XCTAssertFalse(LogMenuLayout.allowsFullWidthOverSideSafeArea(sheetTopY: 229.9, windowHeight: 678, sideSafeArea: 100))
        // Non-Duo devices (sideSafeArea == 0) are always a complete no-op.
        XCTAssertFalse(LogMenuLayout.allowsFullWidthOverSideSafeArea(sheetTopY: 498, windowHeight: 874, sideSafeArea: 0))
        XCTAssertFalse(LogMenuLayout.allowsFullWidthOverSideSafeArea(sheetTopY: 498, windowHeight: 0, sideSafeArea: 100))

        // Unmeasured initial sheet (fittedSheetHeight == 0) NEVER returns measuredSheetTopY (no AX5 initial flash or premature latch).
        XCTAssertNil(LogMenuLayout.resolvedSheetTopY(measuredSheetTopY: 339, windowHeight: 678, fittedSheetHeight: 0))
        XCTAssertNil(LogMenuLayout.resolvedSheetTopY(measuredSheetTopY: nil, windowHeight: 678, fittedSheetHeight: 0))
        XCTAssertNil(LogMenuLayout.resolvedSheetTopY(measuredSheetTopY: 339, windowHeight: 0, fittedSheetHeight: 180))

        // Transient taller prior detent (e.g., returning via Back from `.large` Feed/Sleep/Diaper -> `.tiles`):
        // ignores stale `measuredSheetTopY` while `presentedSheetHeight > fittedSheetHeight + 40` and uses computed `windowHeight - fittedSheetHeight`.
        XCTAssertEqual(
            LogMenuLayout.resolvedSheetTopY(measuredSheetTopY: 58, presentedSheetHeight: 620, windowHeight: 678, fittedSheetHeight: 180),
            498,
            "transient .large detent during Back -> .tiles falls back to computed 678 - 180 = 498"
        )
        XCTAssertTrue(
            LogMenuLayout.allowsFullWidthOverSideSafeArea(measuredSheetTopY: 58, presentedSheetHeight: 620, fittedSheetHeight: 180, windowHeight: 678, sideSafeArea: 100)
        )

        // Real Folded Duo AX3 measured top (y = 229 < 230) vs exact clearance boundary (y = 230).
        XCTAssertEqual(
            LogMenuLayout.resolvedSheetTopY(measuredSheetTopY: 229, presentedSheetHeight: 434, windowHeight: 678, fittedSheetHeight: 410),
            229,
            "real Folded Duo AX3 modal sheet top (229) is honored within chrome tolerance"
        )
        XCTAssertFalse(
            LogMenuLayout.allowsFullWidthOverSideSafeArea(measuredSheetTopY: 229, presentedSheetHeight: 434, fittedSheetHeight: 410, windowHeight: 678, sideSafeArea: 100),
            "real Folded Duo AX3 (229 < 230) falls back to native trailing inset"
        )
        XCTAssertTrue(
            LogMenuLayout.allowsFullWidthOverSideSafeArea(measuredSheetTopY: 230, presentedSheetHeight: 434, fittedSheetHeight: 410, windowHeight: 678, sideSafeArea: 100),
            "sheet top at exact 230 pt boundary clears Duo trailing strip"
        )

        // Settled clamped/glass-inset sheet (`presentedSheetHeight <= fittedSheetHeight + 40`): honors tighter `measuredSheetTopY`.
        XCTAssertEqual(
            LogMenuLayout.resolvedSheetTopY(measuredSheetTopY: 220, presentedSheetHeight: 452, windowHeight: 678, fittedSheetHeight: 440),
            220,
            "settled glass-inset sheet honors tighter measured topY (220 < 238)"
        )
        XCTAssertFalse(
            LogMenuLayout.allowsFullWidthOverSideSafeArea(measuredSheetTopY: 220, presentedSheetHeight: 452, fittedSheetHeight: 440, windowHeight: 678, sideSafeArea: 100)
        )
        XCTAssertEqual(LogMenuLayout.resolvedSheetTopY(measuredSheetTopY: nil, windowHeight: 678, fittedSheetHeight: 180), 498)
        XCTAssertEqual(LogMenuLayout.resolvedSheetTopY(measuredSheetTopY: 490, presentedSheetHeight: 188, windowHeight: 678, fittedSheetHeight: 180), 490)
        XCTAssertEqual(LogMenuLayout.resolvedSheetTopY(measuredSheetTopY: 339, presentedSheetHeight: 339, windowHeight: 678, fittedSheetHeight: 470), 208)
        XCTAssertTrue(LogMenuLayout.allowsFullWidthOverSideSafeArea(fittedSheetHeight: 180, windowHeight: 678, sideSafeArea: 100))
        XCTAssertFalse(LogMenuLayout.allowsFullWidthOverSideSafeArea(fittedSheetHeight: 448.1, windowHeight: 678, sideSafeArea: 100))

        // Anti-oscillation latch: unmeasured pass never latches; fallback locks until reset(), dynamicTypeSize, or windowHeight changes.
        var latch = LogMenuLayout.FullWidthLatch()
        XCTAssertFalse(latch.update(dynamicTypeSize: .accessibility3, windowHeight: 678, sideSafeArea: 100, sheetTopY: nil))
        XCTAssertFalse(latch.fellBackToNative, "unmeasured sheet must not prematurely latch fallback")
        XCTAssertTrue(latch.update(dynamicTypeSize: .accessibility3, windowHeight: 678, sideSafeArea: 100, sheetTopY: 260))
        XCTAssertFalse(latch.update(dynamicTypeSize: .accessibility3, windowHeight: 678, sideSafeArea: 100, sheetTopY: 229.9))
        XCTAssertTrue(latch.fellBackToNative)
        XCTAssertFalse(latch.update(dynamicTypeSize: .accessibility3, windowHeight: 678, sideSafeArea: 100, sheetTopY: 245),
                       "once fallen back, must not oscillate back to full width at the same Dynamic Type size and window height")

        // Route transition reset() clears latch cleanly (e.g., returning to `.tiles` via Back).
        latch.reset()
        XCTAssertFalse(latch.fellBackToNative)
        XCTAssertTrue(latch.update(dynamicTypeSize: .accessibility3, windowHeight: 678, sideSafeArea: 100, sheetTopY: 260))

        // Dynamic Type change resets latch and re-evaluates cleanly.
        XCTAssertFalse(latch.update(dynamicTypeSize: .accessibility3, windowHeight: 678, sideSafeArea: 100, sheetTopY: 220))
        XCTAssertTrue(latch.fellBackToNative)
        XCTAssertTrue(latch.update(dynamicTypeSize: .large, windowHeight: 678, sideSafeArea: 100, sheetTopY: 498))
        XCTAssertFalse(latch.fellBackToNative)

        // Window height change (e.g., unfold / rotation) also resets latch cleanly.
        XCTAssertFalse(latch.update(dynamicTypeSize: .accessibility5, windowHeight: 678, sideSafeArea: 100, sheetTopY: 190))
        XCTAssertTrue(latch.fellBackToNative)
        XCTAssertTrue(latch.update(dynamicTypeSize: .accessibility5, windowHeight: 951, sideSafeArea: 100, sheetTopY: 460))
        XCTAssertFalse(latch.fellBackToNative)

        // LogTiles.usesRows with full folded Duo panel width (466 - 32 = 434 pt).
        let fullDuoPanelWidth = LogMenuLayout.panelWidth(containerWidth: 466)
        XCTAssertEqual(fullDuoPanelWidth, 434)
        for size in [DynamicTypeSize.xSmall, .small, .medium, .large, .xLarge, .xxLarge] {
            XCTAssertFalse(LogTiles.usesRows(size, width: fullDuoPanelWidth), "434 pt folded Duo uses 3-tile grid at \(size)")
        }
        for size in [DynamicTypeSize.xxxLarge, .accessibility1, .accessibility2, .accessibility3, .accessibility4, .accessibility5] {
            XCTAssertTrue(LogTiles.usesRows(size, width: fullDuoPanelWidth), "434 pt folded Duo uses rows at \(size)")
        }
    }
}
