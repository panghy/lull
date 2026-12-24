import XCTest

private struct LayoutShotKey: Hashable, Sendable {
    let id: ObjectIdentifier
    let name: String
}

/// LUL-80: per-test tracking of whether an explicit layout shot was captured during the test body,
/// so `tearDown()`'s `keepLayoutShotUnlessSkipped()` acts as a fallback when no explicit shot was taken
/// (or captures the screen a test failed on) without duplicating shots on passing tests.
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

    /// For a layout class's tearDown: fallback shot if no explicit shot was taken (`"end"`),
    /// or the screen the test failed on (`"failure"`), even after an earlier explicit shot.
    /// Skipped tests capture nothing, and per-test tracking state is always cleared on exit.
    @MainActor func keepLayoutShotUnlessSkipped() {
        defer { LayoutShotTracker.clear(self) }
        let failed = (testRun?.failureCount ?? 0) > 0 || (testRun?.unexpectedExceptionCount ?? 0) > 0
        guard !(testRun?.hasBeenSkipped ?? false), failed || !LayoutShotTracker.hasCaptured(self) else { return }
        keepLayoutShot(failed ? "failure" : "end")
    }
}
