import SwiftUI
import UIKit
import XCTest
@testable import Lull

/// LUL-190: layout regression tests and optional BEFORE/AFTER snapshot capture for Settings → Stats "Day boundary"
/// at default (`.large`), AX5 (`.accessibility5`), and iPad Pro 13" landscape split-view.
///
/// - Pins `TintState.shared` (`.asleep`) and `StatsPrefs.boundaryKey` (`.midnight`) in `setUp`/`tearDown` so snapshots
///   and layout checks are 100% test-order-independent.
/// - Enable 3-pair snapshot capture via `TEST_RUNNER_LULL_LUL190_SHOT_DIR=/path/to/dir`:
///   - `1-settings-dayboundary-default.png`
///   - `2-settings-dayboundary-ax5.png`
///   - `3-settings-dayboundary-ipad-split.png`
@MainActor final class Lul190DayBoundaryAX5Tests: XCTestCase {
    private var harness: LayoutHarness?
    private var priorBoundary: Any?
    private var priorTint: StateTint = .asleep

    private static let probeIDs = ["stats.boundary.label", "stats.boundary.picker"]

    private static let iPadPro13Landscape = LayoutHarness.Device(
        name: "iPad Pro 13-inch landscape",
        size: CGSize(width: 1376, height: 1032),
        safeArea: UIEdgeInsets(top: 24, left: 0, bottom: 20, right: 0)
    )

    override func setUp() async throws {
        priorBoundary = UserDefaults.standard.object(forKey: StatsPrefs.boundaryKey)
        UserDefaults.standard.set(DayBoundary.midnight.rawValue, forKey: StatsPrefs.boundaryKey)
        priorTint = TintState.shared.current
        TintState.shared.set(.asleep, animated: false)
    }

    override func tearDown() async throws {
        await closeHarness()
        TintState.shared.set(priorTint, animated: false)
        if let priorBoundary {
            UserDefaults.standard.set(priorBoundary, forKey: StatsPrefs.boundaryKey)
        } else {
            UserDefaults.standard.removeObject(forKey: StatsPrefs.boundaryKey)
        }
        priorBoundary = nil
    }

    private func closeHarness() async {
        if let h = harness { await h.close() }
        harness = nil
    }

    // MARK: - Helpers

    private func mockDate(_ stamp: String = "2026-12-08T14:10") throws -> Date {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd'T'HH:mm"
        f.locale = Locale(identifier: "en_US_POSIX")
        return try XCTUnwrap(f.date(from: stamp))
    }

    private func makeSettingsHarness(
        device: LayoutHarness.Device,
        mode: LayoutMode,
        contentWidth: Double,
        typeSize: DynamicTypeSize,
        leadingRailInset: Bool = false,
        settleProbes: [String] = []
    ) async throws -> (harness: LayoutHarness, settled: Bool) {
        let fixedNow = try mockDate()
        let mock = MockAPIClient(clock: { fixedNow }, seed: true)
        let baseView = SettingsView(api: mock) { _, _ in .done }
            .environment(\.layoutMode, mode)
            .environment(\.headerTop, EdgeMargins.top(safeTop: device.safeArea.top, mode: mode))
            .environment(\.contentWidth, contentWidth)
            .environment(\.inTab, true)
            .environment(\.tabActive, true)
            .preferredColorScheme(.dark)

        let h: LayoutHarness
        if leadingRailInset {
            h = try LayoutHarness(
                baseView.safeAreaInset(edge: .leading, spacing: 0) {
                    Color.clear.frame(width: LayoutMode.railWidth)
                },
                device: device,
                typeSize: typeSize
            )
        } else {
            h = try LayoutHarness(baseView, device: device, typeSize: typeSize)
        }
        harness = h
        h.window.overrideUserInterfaceStyle = .dark
        // Allow async `.task` (`billing`, `model.load`, `notificationStatus`) to settle deterministically.
        let settled = await h.settle(settleProbes, quiet: 0.5, timeout: 6)
        try? await Task.sleep(for: .milliseconds(250))
        h.window.layoutIfNeeded()
        return (h, settled)
    }

    private func renderWindow(_ harness: LayoutHarness, scale: CGFloat = 2) throws -> UIImage {
        let root = try XCTUnwrap(harness.rootView, "rendered rootView")
        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        return UIGraphicsImageRenderer(size: harness.device.size, format: format).image { _ in
            _ = root.drawHierarchy(in: root.bounds, afterScreenUpdates: true)
        }
    }

    private func writeSnapshot(_ harness: LayoutHarness, filename: String, to dirURL: URL) throws {
        let image = try renderWindow(harness, scale: 2)
        let png = try XCTUnwrap(image.pngData(), "PNG encoding for \(filename)")
        XCTAssertGreaterThan(png.count, 1_000, "\(filename) rendered non-empty PNG")
        try png.write(to: dirURL.appendingPathComponent(filename))
    }

    private func measureSingleLineBody(_ text: String, typeSize: DynamicTypeSize) -> CGSize {
        UIHostingController(
            rootView: Text(text).fixedSize().environment(\.dynamicTypeSize, typeSize)
        ).sizeThatFits(in: CGSize(width: 2_000, height: 400))
    }

    private func measureWrappedBodyHeight(_ text: String, width: CGFloat, typeSize: DynamicTypeSize) -> CGFloat {
        UIHostingController(
            rootView: Text(text)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .frame(width: width, alignment: .leading)
                .environment(\.dynamicTypeSize, typeSize)
        ).sizeThatFits(in: CGSize(width: width, height: .greatestFiniteMagnitude)).height
    }

    // MARK: - 1. Default (.large) layout stays pixel-identical side-by-side

    func testDayBoundaryRowPreservesSideBySideLayoutAtDefaultSize() async throws {
        let device = LayoutHarness.Device.iPhone17Pro
        let (h, settled) = try await makeSettingsHarness(
            device: device,
            mode: .compact,
            contentWidth: Double(device.size.width),
            typeSize: .large,
            settleProbes: Self.probeIDs
        )
        XCTAssertTrue(settled, "default .large settled Day boundary probes: \(h.frames.keys.sorted())")
        guard settled else { await closeHarness(); return }
        let label = h.frame("stats.boundary.label")
        let picker = h.frame("stats.boundary.picker")
        await closeHarness()

        XCTAssertGreaterThanOrEqual(
            picker.minX,
            label.maxX - 1.0,
            "default .large keeps Day boundary label and picker side-by-side: label=\(label), picker=\(picker)"
        )
        XCTAssertEqual(
            picker.midY,
            label.midY,
            accuracy: 6.0,
            "default .large keeps Day boundary label and picker on one horizontal row: label=\(label), picker=\(picker)"
        )
        XCTAssertLessThan(label.height, 44, "default .large label stays on one line: \(label)")
        XCTAssertLessThanOrEqual(picker.height, 64, "default .large picker stays on one line: \(picker)")
        XCTAssertLessThanOrEqual(picker.maxX, device.size.width + 0.5, "default .large picker stays inside screen")
    }

    // MARK: - 2. AX5 (.accessibility5) stacks vertically, flush-aligned, and unclipped

    func testDayBoundaryRowStacksVerticallyUnclippedAndAlignedAtAX5() async throws {
        let boundaryWordSize = measureSingleLineBody("boundary", typeSize: .accessibility5)
        let midnightWordSize = measureSingleLineBody("Midnight", typeSize: .accessibility5)

        for device in [LayoutHarness.Device.iPhone17Pro, .iPhoneSE] {
            let (h, settled) = try await makeSettingsHarness(
                device: device,
                mode: .compact,
                contentWidth: Double(device.size.width),
                typeSize: .accessibility5,
                settleProbes: Self.probeIDs
            )
            XCTAssertTrue(settled, "\(device.name) AX5 settled Day boundary probes: \(h.frames.keys.sorted())")
            guard settled else { await closeHarness(); return }
            let label = h.frame("stats.boundary.label")
            let picker = h.frame("stats.boundary.picker")
            await closeHarness()

            // Confirm AX5 typography is actually active.
            XCTAssertGreaterThanOrEqual(
                label.height,
                35,
                "\(device.name) AX5: Day boundary label must render at AX5 height (got \(label))"
            )

            // Picker sits strictly below the label, flush with its leading edge (<= 4 pt delta), >= 44 pt hit target.
            XCTAssertGreaterThanOrEqual(
                picker.minY,
                label.maxY - 1.0,
                "\(device.name) AX5: Day boundary picker must stack below label (label=\(label), picker=\(picker))"
            )
            XCTAssertEqual(
                picker.minX,
                label.minX,
                accuracy: 4.0,
                "\(device.name) AX5: stacked picker aligns flush with label leading edge (label=\(label), picker=\(picker))"
            )
            XCTAssertGreaterThanOrEqual(
                picker.height,
                44 - 0.5,
                "\(device.name) AX5: picker meets 44 pt minimum hit target (picker=\(picker))"
            )

            // Explicit unclipped-height check: picker height must accommodate the full wrapped multi-line height of
            // "Midnight to midnight" at AX5 (prevents native .pickerStyle(.menu) top/bottom glyph clipping).
            let expectedWrappedHeight = measureWrappedBodyHeight(
                DayBoundary.midnight.title,
                width: picker.width,
                typeSize: .accessibility5
            )
            XCTAssertGreaterThanOrEqual(
                picker.height,
                expectedWrappedHeight - 1.0,
                "\(device.name) AX5: picker height (\(picker.height)) must not clip wrapped '\(DayBoundary.midnight.title)' (\(expectedWrappedHeight) pt at width \(picker.width))"
            )

            // Full column width guarantees whole-word wrapping without mid-word breaks.
            XCTAssertGreaterThanOrEqual(
                label.width,
                boundaryWordSize.width - 8.0,
                "\(device.name) AX5: label width (\(label.width)) must fit whole word 'boundary' (\(boundaryWordSize.width))"
            )
            XCTAssertLessThanOrEqual(
                label.height,
                boundaryWordSize.height * 2.4,
                "\(device.name) AX5: 'Day boundary' wraps in at most 2 whole-word lines (got height=\(label.height), 1-line=\(boundaryWordSize.height))"
            )
            XCTAssertGreaterThanOrEqual(
                picker.width,
                midnightWordSize.width - 8.0,
                "\(device.name) AX5: picker width (\(picker.width)) must fit whole word 'Midnight' (\(midnightWordSize.width)) without mid-word breaks"
            )
            XCTAssertLessThanOrEqual(
                picker.height,
                boundaryWordSize.height * 4.5,
                "\(device.name) AX5: picker wraps cleanly without narrow-column mid-word breaks (got height=\(picker.height), 1-line=\(boundaryWordSize.height))"
            )
            XCTAssertLessThanOrEqual(label.maxX, device.size.width + 0.5, "\(device.name) AX5: label stays inside screen")
            XCTAssertLessThanOrEqual(picker.maxX, device.size.width + 0.5, "\(device.name) AX5: picker stays inside screen")
        }
    }

    // MARK: - 3. iPad Pro 13" landscape split-view (.large) stays unchanged

    func testDayBoundaryRowPreservesSideBySideLayoutOnIPadSplitAtDefaultSize() async throws {
        let device = Self.iPadPro13Landscape
        let mode = LayoutMode.wide
        let contentWidth = Double(device.size.width) - LayoutMode.railWidth
        XCTAssertGreaterThanOrEqual(contentWidth, LayoutMode.secondPaneMinContent)
        XCTAssertTrue(SettingsPart.usesSplit(mode, contentWidth: contentWidth))

        let (h, settled) = try await makeSettingsHarness(
            device: device,
            mode: mode,
            contentWidth: contentWidth,
            typeSize: .large,
            leadingRailInset: true,
            settleProbes: Self.probeIDs
        )
        XCTAssertTrue(settled, "iPad split .large settled Day boundary probes: \(h.frames.keys.sorted())")
        guard settled else { await closeHarness(); return }
        let label = h.frame("stats.boundary.label")
        let picker = h.frame("stats.boundary.picker")
        await closeHarness()

        XCTAssertGreaterThanOrEqual(
            picker.minX,
            label.maxX - 1.0,
            "iPad split .large keeps Day boundary label and picker side-by-side: label=\(label), picker=\(picker)"
        )
        XCTAssertEqual(
            picker.midY,
            label.midY,
            accuracy: 6.0,
            "iPad split .large keeps Day boundary on one horizontal row: label=\(label), picker=\(picker)"
        )
        XCTAssertLessThan(label.height, 44, "iPad split .large label stays on one line: \(label)")
        XCTAssertLessThanOrEqual(picker.height, 64, "iPad split .large picker stays on one line: \(picker)")
    }

    // MARK: - 4. LUL-189 SettingsView.Body depth invariant check

    func testSettingsViewBodyStaysUnderFlattenedDepthAndSizeCap() {
        let reflected = String(reflecting: SettingsView.Body.self)
        let depth = Lul189TabBodyTypeDepthTests.genericNestingDepth(reflected)
        let bytes = reflected.utf8.count
        XCTAssertLessThanOrEqual(depth, Lul189TabBodyTypeDepthTests.maxFlattenedBodyDepth, "SettingsView.Body depth=\(depth)")
        XCTAssertLessThanOrEqual(bytes, Lul189TabBodyTypeDepthTests.maxFlattenedBodyBytes, "SettingsView.Body bytes=\(bytes)")
        XCTAssertFalse(reflected.contains("AnyView"), "SettingsView.Body must not introduce AnyView")
    }

    // MARK: - 5. Env-gated 3-pair BEFORE/AFTER snapshot capture (LULL_LUL190_SHOT_DIR)

    func testRenderLul190DayBoundarySnapshots() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let dirPath = env["LULL_LUL190_SHOT_DIR"], !dirPath.isEmpty else {
            throw XCTSkip("LULL_LUL190_SHOT_DIR not set")
        }
        let dirURL = URL(fileURLWithPath: dirPath, isDirectory: true)
        try FileManager.default.createDirectory(at: dirURL, withIntermediateDirectories: true)

        let savedTint = TintState.shared.current
        TintState.shared.set(.asleep, animated: false)
        defer { TintState.shared.set(savedTint, animated: false) }

        // 1. iPhone 17 Pro default (.large) — top of Settings, pixel-identical BEFORE vs AFTER
        do {
            let device = LayoutHarness.Device.iPhone17Pro
            let (h, _) = try await makeSettingsHarness(
                device: device,
                mode: .compact,
                contentWidth: Double(device.size.width),
                typeSize: .large
            )
            try writeSnapshot(h, filename: "1-settings-dayboundary-default.png", to: dirURL)
            await closeHarness()
        }

        // 2. iPhone 17 Pro AX5 (.accessibility5) — top of Settings (BABIES → Add baby → STATS / Day boundary front-and-center, zero scrolling)
        do {
            let device = LayoutHarness.Device.iPhone17Pro
            let (h, _) = try await makeSettingsHarness(
                device: device,
                mode: .compact,
                contentWidth: Double(device.size.width),
                typeSize: .accessibility5
            )
            try writeSnapshot(h, filename: "2-settings-dayboundary-ax5.png", to: dirURL)
            await closeHarness()
        }

        // 3. iPad Pro 13" landscape split-view (.large) — top of Settings, pixel-identical BEFORE vs AFTER
        do {
            let device = Self.iPadPro13Landscape
            let mode = LayoutMode.wide
            let contentWidth = Double(device.size.width) - LayoutMode.railWidth
            let (h, _) = try await makeSettingsHarness(
                device: device,
                mode: mode,
                contentWidth: contentWidth,
                typeSize: .large,
                leadingRailInset: true
            )
            try writeSnapshot(h, filename: "3-settings-dayboundary-ipad-split.png", to: dirURL)
            await closeHarness()
        }
    }
}
