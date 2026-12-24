import XCTest

private struct LayoutShotKey: Hashable, Sendable {
    let id: ObjectIdentifier
    let name: String
}

/// LUL-80: per-test tracking of whether an explicit layout shot was captured during the test body,
/// so `tearDown()`'s `keepLayoutShotUnlessSkipped()` acts strictly as a fallback (e.g., on early failure)
/// and never duplicates or overwrites an asserted screen with an unrelated end-of-test screen.
@MainActor
private enum LayoutShotTracker {
    private static var captured: Set<LayoutShotKey> = []

    private static func key(for test: XCTestCase) -> LayoutShotKey {
        LayoutShotKey(id: ObjectIdentifier(test), name: test.name)
    }

    static func markCaptured(_ test: XCTestCase) {
        captured.insert(key(for: test))
    }

    static func hasCaptured(_ test: XCTestCase) -> Bool {
        captured.contains(key(for: test))
    }

    static func clear(_ test: XCTestCase) {
        captured.remove(key(for: test))
    }
}

/// LUL-80: the layout tests keep a screenshot of what they checked in the result bundle (an XCTAttachment kept always, passed or failed),
/// and the gate exports every suite's attachments next to its results (test-gate.sh, <suite>-<os>-attachments/), so a design review
/// reads them from the gate's run instead of a one-off LULL_SHOT_DIR run.
extension XCTestCase {
    /// The screen now, upright (a landscape screenshot is drawn through its UIImage), as "<test> <label>" on this device and iOS.
    @MainActor func keepLayoutShot(_ label: String = "end") {
        LayoutShotTracker.markCaptured(self)
        let image = XCUIScreen.main.screenshot().image
        let upright = UIGraphicsImageRenderer(size: image.size, format: { let f = UIGraphicsImageRendererFormat(); f.scale = image.scale; return f }())
            .image { _ in image.draw(at: .zero) }
        let a = XCTAttachment(image: upright)
        // XCTestCase.name is "-[HomeUITests testX]" on Apple platforms: the last word, without its "]", is the test's own name
        // ("testX"). A name in another form keeps a stray last character at worst; the attachment's test id in the result is exact.
        let test = name.split(separator: " ").last.map { String($0.dropLast()) } ?? name
        a.name = "\(test) \(label) \(UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone") iOS \(UIDevice.current.systemVersion)"
        a.lifetime = .keepAlways
        add(a)
    }

    /// For a layout class's tearDown: fallback shot if the test was neither skipped nor already captured via `keepLayoutShot(_:)`.
    /// Always clears this test's tracking state on exit so state never leaks across tests.
    @MainActor func keepLayoutShotUnlessSkipped() {
        defer { LayoutShotTracker.clear(self) }
        guard !(testRun?.hasBeenSkipped ?? false), !LayoutShotTracker.hasCaptured(self) else { return }
        keepLayoutShot()
    }
}
