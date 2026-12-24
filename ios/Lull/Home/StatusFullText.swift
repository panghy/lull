import SwiftUI
import UIKit

/// Whether a status text is cut at the card's line limit, measured with lightweight TextKit layout using the bundled Inter font metrics.
enum StatusTruncation {
    /// Default line limit for non-AX headlines and the planner's detail line on Home.
    static let lineLimit = 2
    /// LUL-106: at accessibility sizes the Home status headline may wrap up to 3 lines and shrink down to 0.65x so full headlines stay readable.
    static let axHeadlineLineLimit = 3
    static let axHeadlineMinScale: CGFloat = 0.65

    enum Style {
        case headline, detail
        var designSize: CGFloat { self == .headline ? 17 : 14 }
        var uiWeight: UIFont.Weight { self == .headline ? .semibold : .regular }
        var font: Font { self == .headline ? Theme.ui(17, weight: .semibold) : Theme.ui(14) }
        func uiFont(for dynamicTypeSize: DynamicTypeSize) -> UIFont {
            let descriptor = UIFontDescriptor(fontAttributes: [.family: "Inter", .traits: [UIFontDescriptor.TraitKey.weight: uiWeight]])
            let candidate = UIFont(descriptor: descriptor, size: designSize)
            let base = candidate.familyName == "Inter" ? candidate : UIFont.systemFont(ofSize: designSize, weight: uiWeight)
            let category = DayRingLayout.uiCategory(dynamicTypeSize)
            return UIFontMetrics(forTextStyle: Theme.textStyle(forSize: designSize))
                .scaledFont(for: base, compatibleWith: UITraitCollection(preferredContentSizeCategory: category))
        }
    }

    static func lineLimit(for style: Style, dynamicTypeSize: DynamicTypeSize) -> Int {
        style == .headline && dynamicTypeSize.isAccessibilitySize ? axHeadlineLineLimit : lineLimit
    }

    static func minimumScaleFactor(for style: Style, dynamicTypeSize: DynamicTypeSize) -> CGFloat {
        style == .headline && dynamicTypeSize.isAccessibilitySize ? axHeadlineMinScale : 1.0
    }

    /// The view's rule: the text with no limit is taller than the text as drawn (half a point of slack for rounding). False before
    /// either is measured.
    static func cut(shown: CGFloat, full: CGFloat) -> Bool { shown > 0 && full > shown + 0.5 }

    /// Lightweight TextKit line count for `text` laid out with `font` at `width` (no offscreen `UIHostingController`).
    static func lineCount(_ text: String, font: UIFont, width: CGFloat) -> Int {
        guard width > 1, !text.isEmpty else { return 0 }
        let storage = NSTextStorage(string: text, attributes: [.font: font])
        let layoutManager = NSLayoutManager()
        let container = NSTextContainer(size: CGSize(width: width, height: .greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        container.lineBreakMode = .byWordWrapping
        container.maximumNumberOfLines = 0
        layoutManager.addTextContainer(container)
        storage.addLayoutManager(layoutManager)
        layoutManager.ensureLayout(for: container)
        let glyphRange = layoutManager.glyphRange(for: container)
        var count = 0
        layoutManager.enumerateLineFragments(forGlyphRange: glyphRange) { _, _, _, _, _ in
            count += 1
        }
        return count
    }

    /// Whether `text` exceeds its effective line limit at `width` and `dynamicTypeSize` using lightweight TextKit measurement.
    static func isTruncatedByTextKit(_ text: String, style: Style, width: CGFloat, dynamicTypeSize: DynamicTypeSize = .large) -> Bool {
        guard width > 1, !text.isEmpty else { return false }
        let limit = lineLimit(for: style, dynamicTypeSize: dynamicTypeSize)
        let minScale = minimumScaleFactor(for: style, dynamicTypeSize: dynamicTypeSize)
        let baseFont = style.uiFont(for: dynamicTypeSize)
        let effectiveFont = minScale < 0.999 ? baseFont.withSize(baseFont.pointSize * minScale) : baseFont
        return lineCount(text, font: effectiveFont, width: width) > limit
    }

    /// Measurement outside a view (for tests): whether `text` truncates at `width` and `dynamicTypeSize`.
    static func isTruncated(_ text: String, style: Style, width: CGFloat, dynamicTypeSize: DynamicTypeSize = .large) -> Bool {
        isTruncatedByTextKit(Fmt.keepingTimesTogether(text), style: style, width: width, dynamicTypeSize: dynamicTypeSize)
    }
}

/// A Text capped at the status's line limit that reports whether it is cut via lightweight TextKit measurement (no offscreen
/// `UIHostingController` during layout) and re-evaluates on width, text, and `dynamicTypeSize` changes.
private struct CappedText: View {
    let text: String
    let style: StatusTruncation.Style
    @Binding var cut: Bool
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var measuredWidth: CGFloat = 0

    var body: some View {
        let display = Fmt.keepingTimesTogether(text)
        let limit = StatusTruncation.lineLimit(for: style, dynamicTypeSize: dynamicTypeSize)
        let minScale = StatusTruncation.minimumScaleFactor(for: style, dynamicTypeSize: dynamicTypeSize)
        Text(display)
            .font(style.font)
            .lineLimit(limit)
            .minimumScaleFactor(minScale)
            .frame(maxWidth: .infinity, alignment: .leading)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
                measuredWidth = width
                cut = StatusTruncation.isTruncatedByTextKit(display, style: style, width: width, dynamicTypeSize: dynamicTypeSize)
            }
            .onChange(of: display) { _, next in
                cut = StatusTruncation.isTruncatedByTextKit(next, style: style, width: measuredWidth, dynamicTypeSize: dynamicTypeSize)
            }
            .onChange(of: dynamicTypeSize) { _, nextSize in
                cut = StatusTruncation.isTruncatedByTextKit(display, style: style, width: measuredWidth, dynamicTypeSize: nextSize)
            }
    }
}

/// The status card's words: the headline (up to 3 lines at AX sizes, 2 lines otherwise) and the planner's line (2 lines). When either is
/// cut, the words are one button with a small chevron that opens them in full; VoiceOver reads them in full either way and offers
/// "Show full status" when they are cut.
struct StatusText: View {
    let headline: String
    let spokenHeadline: String
    let detail: String?
    var compactHeadline: String? = nil
    let open: () -> Void
    @State private var headlineCut = false
    @State private var detailCut = false

    private var cut: Bool { headlineCut || (detail != nil && detailCut) }

    private var words: some View {
        VStack(alignment: .leading, spacing: 4) {
            // LUL-79 / LUL-106: "~1 h 45 min" and "3:35 PM" never wrap inside themselves; VoiceOver reads the plain text
            // LUL-136/137: when `compactHeadline` is set, drop volume/side rather than wrapping or truncating the time on tight widths.
            if let compactHeadline {
                ViewThatFits(in: .horizontal) {
                    Text(Fmt.keepingTimesTogether(Fmt.keepingAmountsTogether(headline))).font(StatusTruncation.Style.headline.font).lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .onAppear { headlineCut = false }
                    CappedText(text: Fmt.keepingAmountsTogether(compactHeadline), style: .headline, cut: $headlineCut)
                }
                .foregroundStyle(Theme.text)
                .layoutPriority(1)
                .accessibilityLabel(spokenHeadline).accessibilityIdentifier("headline").layoutProbe("headline")
            } else {
                CappedText(text: Fmt.keepingAmountsTogether(headline), style: .headline, cut: $headlineCut).foregroundStyle(Theme.text)
                    .layoutPriority(1)
                    .accessibilityLabel(spokenHeadline).accessibilityIdentifier("headline").layoutProbe("headline")
            }
            if let detail {
                CappedText(text: Fmt.keepingAmountsTogether(detail), style: .detail, cut: $detailCut).foregroundStyle(Theme.textDim)
                    .layoutPriority(0)
                    .accessibilityLabel(detail).accessibilityIdentifier("statusCard")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onChange(of: headline) { headlineCut = false }
        .onChange(of: compactHeadline) { headlineCut = false }
    }

    var body: some View {
        // one view either way (only values change), so the measurers keep their state; the chevron only narrows the words, which can
        // only keep them cut
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            words
            if cut {
                Image(systemName: "chevron.right").font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.textDim)
                    .accessibilityHidden(true)
            }
        }
        .contentShape(Rectangle())
        .gesture(TapGesture().onEnded { Haptics.tap(); open() }, including: cut ? .all : .subviews)
        // cut: one button VoiceOver reads in full, with "Show full status"; not cut: the two texts as they were
        .accessibilityElement(children: cut ? .ignore : .contain)
        .accessibilityLabel(cut ? [spokenHeadline, detail].compactMap { $0 }.joined(separator: " ") : "")
        .accessibilityAddTraits(cut ? .isButton : [])
        .accessibilityActions { if cut { Button("Show full status", action: open) } }
        // one identifier either way, so tests and automation always find the status: a button when cut, a group of its texts when not
        .accessibilityIdentifier("statusText")
    }
}

/// The status in full, in the shared card: the headline as its title, the planner's line under it (scrolling at large text sizes),
/// one Got it.
struct StatusFull: Identifiable, Equatable {
    var headline: String
    var detail: String?
    var id: String { headline + (detail ?? "") }
}

struct StatusFullCard: View {
    let full: StatusFull
    let now: Date
    let calendar: Calendar
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ActionCard(kind: "status", eyebrow: ActionCard<EmptyView>.eyebrow("Status", now, calendar: calendar), title: full.headline,
                   actionTitle: "Got it", actionID: "status.gotIt", onAction: { dismiss() }) {
            if let d = full.detail {
                Text(d).font(Theme.ui(16)).foregroundStyle(Theme.text).fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("status.full")
            }
        }
    }
}
