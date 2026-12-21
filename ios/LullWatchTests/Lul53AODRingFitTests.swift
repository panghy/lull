import SwiftUI
import XCTest
@testable import LullWatch

/// TF45 (the TF44 shot at the largest text size: "Feeding · L…", "Started / 3:03p"): the ring's text fits inside the ring at the largest
/// Dynamic Type size on the smallest watch, measured. It renders text with `ImageRenderer`, so it runs on the Mac (not the Linux harness).
///
/// The agreed wrap: the label and the subline may take two lines (at the largest sizes "Feeding · Left" reads "Feeding ·" / "Left"), they
/// shrink to `minimumTextScale` before anything truncates, and the label keeps its lines before the subline gives way.
final class Lul53AODRingFitTests: XCTestCase {
    /// 42 mm (187 × 223 pt, compact): `WatchAODScreen` pads the ring 4 pt each side, 16.5% of the height on top and 2 pt below, so the ring is
    /// min(187 − 8, 223 − 36.8 − 2) = 179 pt across.
    static let ring42: CGFloat = 179

    @MainActor private func size(_ s: String, _ font: Font) -> CGSize {
        let r = ImageRenderer(content: Text(s).font(font).fixedSize().environment(\.dynamicTypeSize, .accessibility5))
        r.scale = 1
        guard let image = r.cgImage else { return CGSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude) }
        return CGSize(width: image.width, height: image.height)
    }

    /// The narrowest two-line split of `text` at a space: the wider of its two lines (one word: the word).
    @MainActor private func twoLineWidth(_ text: String, _ font: Font) -> CGFloat {
        let words = text.split(separator: " ").map(String.init)
        guard words.count > 1 else { return size(text, font).width }
        return (1..<words.count).map { i in
            max(size(words[..<i].joined(separator: " "), font).width, size(words[i...].joined(separator: " "), font).width)
        }.min()!
    }

    @MainActor func testEveryLabelAndTheLongestSublineFitTheRingAtTheLargestTextSize() {
        let side = WatchAODRingView.textBlockSide(diameter: Self.ring42, compact: true)
        let scale = WatchAODRingView.minimumTextScale
        let labelFont = LullActivityFont.ui(14, .semibold), subFont = LullActivityFont.ui(12, .medium)
        for label in WatchAODRing.allowedLabels {
            XCTAssertLessThanOrEqual(twoLineWidth(label, labelFont) * scale, side, "\"\(label)\" fits in two lines at the largest size")
        }
        let longestSubline = "Started 12:59p"
        XCTAssertLessThanOrEqual(twoLineWidth(longestSubline, subFont) * scale, side)
        // and the three blocks stack inside it: two label lines, the timer, two subline lines, all at the floor scale
        let timer = size("12:—", .system(size: 30, weight: .bold, design: .rounded)).height
        let stack = (2 * size("Feeding", labelFont).height + timer + 2 * size("Started", subFont).height) * scale + 2
        XCTAssertLessThanOrEqual(stack, side, "label, timer and subline stack inside the ring: \(stack) of \(side)")
    }
}
