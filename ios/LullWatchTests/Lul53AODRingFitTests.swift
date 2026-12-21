import SwiftUI
import XCTest
@testable import LullWatch

/// TF45 (the TF44 shot at the largest text size: "Feeding · L…", "Started / 3:03p"): the ring's text fits inside the ring at the largest
/// Dynamic Type size, measured, on the real rings. It renders text with `ImageRenderer`, so it runs on the Mac (not the Linux harness).
///
/// The agreed wrap (P&D): the label and the subline may take two lines; "Feeding · Left" that cannot fit one line reads "Feeding" / "Left",
/// no dot (`WatchAODRing.wrappedLabel`); they shrink to `minimumTextScale` before anything truncates, and the label keeps its lines before
/// the subline gives way.
final class Lul53AODRingFitTests: XCTestCase {
    /// The real rings' diameters, measured on the NoMac watchOS 27.2 simulators (TF45, fee0018): the ring's frame is set by the screen's safe
    /// area at run time, so it cannot be derived off-device. 42 mm (Series 11) is compact, 49 mm (Ultra 3) is not.
    static let rings: [(name: String, diameter: CGFloat, compact: Bool)] = [("42 mm", 153, true), ("49 mm", 172.5, false)]

    @MainActor private func size(_ s: String, _ font: Font) -> CGSize {
        let r = ImageRenderer(content: Text(s).font(font).fixedSize().environment(\.dynamicTypeSize, .accessibility5))
        r.scale = 1
        guard let image = r.cgImage else { return CGSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude) }
        return CGSize(width: image.width, height: image.height)
    }

    /// The width the label needs on two lines: a "Feeding · Left" label wraps as its own lines ("Feeding" / "Left"); any other label at the
    /// narrowest split at a space (one word: the word).
    @MainActor private func twoLineWidth(_ text: String, _ font: Font) -> CGFloat {
        if let lines = WatchAODRing.wrappedLabel(text) { return lines.map { size($0, font).width }.max()! }
        let words = text.split(separator: " ").map(String.init)
        guard words.count > 1 else { return size(text, font).width }
        return (1..<words.count).map { i in
            max(size(words[..<i].joined(separator: " "), font).width, size(words[i...].joined(separator: " "), font).width)
        }.min()!
    }

    @MainActor func testEveryLabelAndTheLongestSublineFitTheRealRingsAtTheLargestTextSize() {
        let scale = WatchAODRingView.minimumTextScale
        for ring in Self.rings {
            let side = WatchAODRingView.textBlockSide(diameter: ring.diameter, compact: ring.compact)
            let labelFont = LullActivityFont.ui(ring.compact ? 14 : 15, .semibold), subFont = LullActivityFont.ui(ring.compact ? 12 : 13, .medium)
            for label in WatchAODRing.allowedLabels {
                XCTAssertLessThanOrEqual(twoLineWidth(label, labelFont) * scale, side, "\(ring.name): \"\(label)\" fits in two lines at the largest size")
            }
            XCTAssertLessThanOrEqual(twoLineWidth("Started 12:59p", subFont) * scale, side, ring.name)
            // and the three blocks stack inside it: two label lines, the timer, two subline lines, all at the floor scale
            let timer = size("12:—", .system(size: ring.compact ? 30 : 34, weight: .bold, design: .rounded)).height
            let stack = (2 * size("Feeding", labelFont).height + timer + 2 * size("Started", subFont).height) * scale + 2
            XCTAssertLessThanOrEqual(stack, side, "\(ring.name): label, timer and subline stack inside the ring: \(stack) of \(side)")
        }
    }
}
