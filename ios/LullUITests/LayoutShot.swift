import XCTest

/// LUL-80: the layout tests keep a screenshot of what they checked in the result bundle (an XCTAttachment kept always, passed or failed),
/// and the gate exports every suite's attachments next to its results (test-gate.sh, <suite>-<os>-attachments/), so a design review
/// reads them from the gate's run instead of a one-off LULL_SHOT_DIR run.
extension XCTestCase {
    /// The screen now, upright (a landscape screenshot is drawn through its UIImage), as "<test> <label>" on this device and iOS.
    @MainActor func keepLayoutShot(_ label: String = "end") {
        let image = XCUIScreen.main.screenshot().image
        let upright = UIGraphicsImageRenderer(size: image.size, format: { let f = UIGraphicsImageRendererFormat(); f.scale = image.scale; return f }())
            .image { _ in image.draw(at: .zero) }
        let a = XCTAttachment(image: upright)
        let test = name.split(separator: " ").last.map { String($0.dropLast()) } ?? name   // "-[HomeUITests testX]" -> "testX]" -> "testX"
        a.name = "\(test) \(label) \(UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone") iOS \(UIDevice.current.systemVersion)"
        a.lifetime = .keepAlways
        add(a)
    }

    /// For a layout class's tearDown: the screen the test ended on, unless the test was skipped (an iPad-only test on the phone).
    @MainActor func keepLayoutShotUnlessSkipped() {
        guard !(testRun?.hasBeenSkipped ?? false) else { return }
        keepLayoutShot()
    }
}
