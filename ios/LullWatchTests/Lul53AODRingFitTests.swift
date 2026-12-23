import SwiftUI
import XCTest
@testable import LullWatch

/// TF45 (the TF44 shot at the largest text size: "Feeding · L…", "Started / 3:03p"): the ring's text fits inside the ring at the largest
/// Dynamic Type size, measured, on the real rings. It renders text with `ImageRenderer`, so it runs on the Mac (not the Linux harness).
///
/// The agreed wrap (P&D): "Feeding · Left" stays on one line if it fits shrunk by at most 10% (`oneLineMinimumScale`); otherwise it reads
/// "Feeding" / "Left", no dot (`WatchAODRing.wrappedLabel`), at full size: the wrapped form never shrinks. Other labels and the subline may
/// take two lines and shrink to `minimumTextScale` before anything truncates, and the label keeps its lines before the subline gives way.
final class Lul53AODRingFitTests: XCTestCase {
    /// The real rings' diameters, measured on the NoMac watchOS 27.2 simulators (TF45, fee0018): the ring's frame is set by the screen's safe
    /// area at run time, so it cannot be derived off-device. 42 mm (Series 11) is compact, 49 mm (Ultra 3) is not.
    static let rings: [(name: String, diameter: CGFloat, compact: Bool)] = [("42 mm", 153, true), ("49 mm", 172.5, false)]

    /// Every subline form, at its widest: each "<word> <time>" prefix at 12:59p, and the elapsed lines at 10h 59m.
    static let sublines = ["Wake by", "Ideal", "Down by", "Due", "Feed", "Dream feed", "Nap", "Bed", "Started"].map { $0 + " 12:59p" }
        + ["Awake 10h 59m", "Asleep 10h 59m", "Next feed ~12:59 AM"]

    @MainActor private func size(_ s: String, _ font: Font, _ type: DynamicTypeSize = .accessibility5) -> CGSize {
        render(Text(s).font(font).fixedSize(), type)
    }

    @MainActor private func render(_ view: some View, _ type: DynamicTypeSize, scale: CGFloat = 1) -> CGSize {
        let r = ImageRenderer(content: view.environment(\.dynamicTypeSize, type))
        r.scale = scale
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

    /// P&D (B): at default text "Feeding · Left" and "Feeding · Right" stay on one line on both real rings, shrunk by at most 10%; the
    /// real label view (`WatchAODRingLabel`) draws one line there. (Whether they wrap at the largest size depends on the device's type
    /// metrics, so that is pinned as Switch-invariance below, not as a line count.)
    @MainActor func testFeedingWithASideFitsOneLineAtDefaultTextShrinkingAtMostTenPercent() {
        for ring in Self.rings {
            let side = WatchAODRingView.textBlockSide(diameter: ring.diameter, compact: ring.compact)
            let font = LullActivityFont.ui(ring.compact ? 14 : 15, .semibold)
            let line = size("Feeding", font, .large).height
            for label in ["Feeding · Left", "Feeding · Right"] {
                XCTAssertLessThanOrEqual(size(label, font, .large).width * WatchAODRing.oneLineMinimumScale, side, "\(ring.name): \(label)")
                let drawn = render(WatchAODRingLabel(label: label, compact: ring.compact).frame(width: side), .large)
                XCTAssertLessThan(drawn.height, line * 1.5, "\(ring.name): \(label) is one line at default text: \(drawn)")
            }
        }
    }

    /// P&D (B, NoMac run 3: on 49 mm at the largest size Left fit one line and Right wrapped): Switch never changes the text. On every ring
    /// from 41 to 49 mm (and either side of them), compact or not, at default and the largest size, the drawn "Feeding · Left" and
    /// "Feeding · Right" are the same height: the same line count and the same scale. Device-independent: no line count is assumed.
    @MainActor func testLeftAndRightDrawTheSameLinesAtTheSameScaleOnEveryRing() {
        for diameter in stride(from: CGFloat(140), through: 182, by: 1.5) {
            for compact in [true, false] {
                let side = WatchAODRingView.textBlockSide(diameter: diameter, compact: compact)
                for type in [DynamicTypeSize.large, .accessibility5] {
                    let left = render(WatchAODRingLabel(label: "Feeding · Left", compact: compact).frame(width: side), type, scale: 3)
                    let right = render(WatchAODRingLabel(label: "Feeding · Right", compact: compact).frame(width: side), type, scale: 3)
                    XCTAssertEqual(left.height, right.height, accuracy: 1,
                                   "ring \(diameter) compact \(compact) \(type): Left \(left) vs Right \(right) (px at 3x)")
                }
            }
        }
    }

    @MainActor func testEveryLabelAndTheLongestSublineFitTheRealRingsAtTheLargestTextSize() {
        let scale = WatchAODRingView.minimumTextScale
        for ring in Self.rings {
            let side = WatchAODRingView.textBlockSide(diameter: ring.diameter, compact: ring.compact)
            let labelFont = LullActivityFont.ui(ring.compact ? 14 : 15, .semibold), subFont = LullActivityFont.ui(ring.compact ? 12 : 13, .medium)
            for label in WatchAODRing.allowedLabels {
                // the wrapped "Feeding" / "<side>" never shrinks; every other label may, to minimumTextScale
                let floor = WatchAODRing.wrappedLabel(label) == nil ? scale : 1
                XCTAssertLessThanOrEqual(twoLineWidth(label, labelFont) * floor, side, "\(ring.name): \"\(label)\" fits in two lines at the largest size")
            }
            // review nit 2: every subline form the ring shows (WatchAODRing.isAllowedSubline), at its widest time
            for sub in Self.sublines {
                XCTAssertTrue(WatchAODRing.isAllowedSubline(sub), sub)
                XCTAssertLessThanOrEqual(twoLineWidth(sub, subFont) * scale, side, "\(ring.name): \"\(sub)\"")
            }
            // and the three blocks stack inside it: two label lines, the timer, two subline lines, all at the floor scale
            let timer = size("12:—", .system(size: ring.compact ? 30 : 34, weight: .bold, design: .rounded)).height
            let stack = 2 * size("Feeding", labelFont).height + (timer + 2 * size("Started", subFont).height) * scale + 2
            XCTAssertLessThanOrEqual(stack, side, "\(ring.name): label, timer and subline stack inside the ring: \(stack) of \(side)")
        }
    }
}
