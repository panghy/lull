import SwiftUI
import UIKit
import XCTest
@testable import Lull

/// LUL-179: env-gated BEFORE/AFTER snapshot capture fixture for `Settings → About` across
/// iPhone 17 Pro, iPhone SE, iPad, and iPhone 17 Pro AX5.
/// Intentionally depends only on existing `SettingsView(api:onSignOut:)` and `LayoutHarness` APIs
/// so it compiles cleanly on `origin/main` (for BEFORE shots) as well as on the feature branch (AFTER shots).
///
/// Enable via `TEST_RUNNER_LULL_LUL179_SHOT_DIR=/tmp/lul179-shots` and
/// `TEST_RUNNER_LULL_LUL179_SHOT_TAG=before|after` (skipped automatically otherwise).
@MainActor final class Lul179AboutSnapshotTests: XCTestCase {
    private var harness: LayoutHarness?

    override func tearDown() async throws {
        await closeHarness()
    }

    private func closeHarness() async {
        if let h = harness { await h.close() }
        harness = nil
    }

    private struct Scenario {
        let slug: String
        let device: LayoutHarness.Device
        let mode: LayoutMode
        let contentWidth: Double
        let typeSize: DynamicTypeSize
    }

    private static let iPadMiniPortrait = LayoutHarness.Device(
        name: "iPad mini portrait",
        size: CGSize(width: 744, height: 1133),
        safeArea: UIEdgeInsets(top: 24, left: 0, bottom: 20, right: 0)
    )

    private func allScrollViews(in root: UIView) -> [UIScrollView] {
        var result: [UIScrollView] = []
        var stack: [UIView] = [root]
        while let v = stack.popLast() {
            if let sv = v as? UIScrollView { result.append(sv) }
            stack.append(contentsOf: v.subviews)
        }
        return result
    }

    private func findSettingsScrollView(in harness: LayoutHarness) -> UIScrollView? {
        guard let root = harness.rootView else { return nil }
        let candidates = allScrollViews(in: root).filter { !$0.isHidden && $0.bounds.width > 100 && $0.bounds.height > 100 }
        if let identified = candidates.first(where: { $0.accessibilityIdentifier == "settingsForm" }) {
            return identified
        }
        return candidates.max(by: { $0.bounds.width * $0.bounds.height < $1.bounds.width * $1.bounds.height })
    }

    private func scrollToBottom(_ scrollView: UIScrollView, in window: UIWindow) async {
        var previousMax: CGFloat = -.greatestFiniteMagnitude
        for _ in 0..<8 {
            window.layoutIfNeeded()
            let maxOffsetY = max(
                -scrollView.adjustedContentInset.top,
                scrollView.contentSize.height + scrollView.adjustedContentInset.bottom - scrollView.bounds.height
            )
            scrollView.setContentOffset(CGPoint(x: scrollView.contentOffset.x, y: maxOffsetY), animated: false)
            window.layoutIfNeeded()
            try? await Task.sleep(for: .milliseconds(150))
            if abs(maxOffsetY - previousMax) < 1.0 && maxOffsetY > 0 {
                break
            }
            previousMax = maxOffsetY
        }
        window.layoutIfNeeded()
        try? await Task.sleep(for: .milliseconds(150))
    }

    private func renderWindow(_ harness: LayoutHarness, scale: CGFloat) throws -> UIImage {
        let root = try XCTUnwrap(harness.rootView, "rendered rootView")
        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        return UIGraphicsImageRenderer(size: harness.device.size, format: format).image { _ in
            _ = root.drawHierarchy(in: root.bounds, afterScreenUpdates: true)
        }
    }

    func testRenderLul179AboutSnapshots() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let dirPath = env["LULL_LUL179_SHOT_DIR"], !dirPath.isEmpty else {
            throw XCTSkip("LULL_LUL179_SHOT_DIR not set")
        }
        let rawTag = env["LULL_LUL179_SHOT_TAG"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let tag = rawTag.isEmpty ? "after" : rawTag

        let dirURL = URL(fileURLWithPath: dirPath, isDirectory: true)
        try FileManager.default.createDirectory(at: dirURL, withIntermediateDirectories: true)

        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd'T'HH:mm"
        f.locale = Locale(identifier: "en_US_POSIX")
        let fixedNow = try XCTUnwrap(f.date(from: "2026-12-08T14:10"))

        let scenarios: [Scenario] = [
            Scenario(
                slug: "iphone17pro",
                device: .iPhone17Pro,
                mode: .compact,
                contentWidth: Double(LayoutHarness.Device.iPhone17Pro.size.width),
                typeSize: .large
            ),
            Scenario(
                slug: "iphonese",
                device: .iPhoneSE,
                mode: .compact,
                contentWidth: Double(LayoutHarness.Device.iPhoneSE.size.width),
                typeSize: .large
            ),
            Scenario(
                slug: "ipad",
                device: Self.iPadMiniPortrait,
                mode: .rail,
                contentWidth: Double(Self.iPadMiniPortrait.size.width) - LayoutMode.railWidth,
                typeSize: .large
            ),
            Scenario(
                slug: "iphone17pro-ax5",
                device: .iPhone17Pro,
                mode: .compact,
                contentWidth: Double(LayoutHarness.Device.iPhone17Pro.size.width),
                typeSize: .accessibility5
            ),
        ]

        var stripImages: [UIImage] = []

        for sc in scenarios {
            let mock = MockAPIClient(clock: { fixedNow }, seed: true)
            let baseView = SettingsView(api: mock) { _, _ in .done }
                .environment(\.layoutMode, sc.mode)
                .environment(\.headerTop, EdgeMargins.top(safeTop: sc.device.safeArea.top, mode: sc.mode))
                .environment(\.contentWidth, sc.contentWidth)
                .environment(\.inTab, true)
                .environment(\.tabActive, true)
                .preferredColorScheme(.dark)

            let view: AnyView
            if sc.mode.usesRail {
                view = AnyView(baseView.safeAreaInset(edge: .leading, spacing: 0) {
                    Color.clear.frame(width: LayoutMode.railWidth)
                })
            } else {
                view = AnyView(baseView)
            }

            let h = try LayoutHarness(view, device: sc.device, typeSize: sc.typeSize)
            harness = h
            h.window.overrideUserInterfaceStyle = .dark
            _ = await h.settle([], quiet: 0.4, timeout: 6)

            if let scrollView = findSettingsScrollView(in: h) {
                await scrollToBottom(scrollView, in: h.window)
            }

            let image = try renderWindow(h, scale: 2)
            let png = try XCTUnwrap(image.pngData(), "PNG encoding for \(sc.slug)")
            let outURL = dirURL.appendingPathComponent("\(tag)-\(sc.slug).png")
            try png.write(to: outURL)
            XCTAssertGreaterThan(png.count, 1_000, "\(sc.slug) rendered non-empty PNG")

            stripImages.append(image)
            await closeHarness()
        }

        // Write a compact 1x horizontal strip for quick visual review.
        let spacing: CGFloat = 16
        let totalWidth = stripImages.reduce(CGFloat(0)) { $0 + $1.size.width } + spacing * CGFloat(max(0, stripImages.count - 1))
        let maxHeight = stripImages.map(\.size.height).max() ?? 1
        let stripFormat = UIGraphicsImageRendererFormat()
        stripFormat.scale = 1
        let strip = UIGraphicsImageRenderer(size: CGSize(width: totalWidth, height: maxHeight), format: stripFormat).image { ctx in
            UIColor(red: 0.04, green: 0.04, blue: 0.11, alpha: 1).setFill()
            ctx.fill(CGRect(origin: .zero, size: CGSize(width: totalWidth, height: maxHeight)))
            var x: CGFloat = 0
            for img in stripImages {
                img.draw(in: CGRect(origin: CGPoint(x: x, y: 0), size: img.size))
                x += img.size.width + spacing
            }
        }
        let stripPNG = try XCTUnwrap(strip.pngData())
        try stripPNG.write(to: dirURL.appendingPathComponent("\(tag)-strip.png"))
    }
}
