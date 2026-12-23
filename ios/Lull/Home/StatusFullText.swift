import SwiftUI
import UIKit

/// Whether a status text is cut at the card's line limit, measured by SwiftUI itself: the same Text at the limit and with no limit.
enum StatusTruncation {
    /// The headline and the planner's line each show at most this many lines on Home.
    static let lineLimit = 2

    enum Style {
        case headline, detail
        var font: Font { self == .headline ? Theme.ui(17, weight: .semibold) : Theme.ui(14) }
    }

    /// The view's rule: the text with no limit is taller than the text as drawn (half a point of slack for rounding). False before
    /// either is measured.
    static func cut(shown: CGFloat, full: CGFloat) -> Bool { shown > 0 && full > shown + 0.5 }

    /// The same measurement outside a view (for tests): SwiftUI's own size for the Text at the limit and with no limit, at `width`.
    static func isTruncated(_ text: String, style: Style, width: CGFloat, dynamicTypeSize: DynamicTypeSize = .large) -> Bool {
        guard width > 1, !text.isEmpty else { return false }
        func height(_ limit: Int?) -> CGFloat {
            let v = Text(text).font(style.font).lineLimit(limit).fixedSize(horizontal: false, vertical: true)
                .environment(\.dynamicTypeSize, dynamicTypeSize)
            return UIHostingController(rootView: v).sizeThatFits(in: CGSize(width: width, height: .greatestFiniteMagnitude)).height
        }
        return cut(shown: height(lineLimit), full: height(nil))
    }
}

/// A Text capped at the status's line limit that reports whether it is cut: a hidden copy with no limit, at the same width, is measured
/// against it, so an ellipsis always comes with its button.
private struct CappedText: View {
    let text: String
    let style: StatusTruncation.Style
    @Binding var cut: Bool
    @State private var shown: CGFloat = 0
    @State private var full: CGFloat = 0

    var body: some View {
        Text(text).font(style.font).lineLimit(StatusTruncation.lineLimit)
            .frame(maxWidth: .infinity, alignment: .leading)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { shown = $0; cut = StatusTruncation.cut(shown: $0, full: full) }
            .background(alignment: .topLeading) {
                Text(text).font(style.font).lineLimit(nil).fixedSize(horizontal: false, vertical: true)
                    .hidden().accessibilityHidden(true)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { full = $0; cut = StatusTruncation.cut(shown: shown, full: $0) }
            }
    }
}

/// The status card's words: the headline and the planner's line, two lines each. When either is cut, the words are one button with a
/// small chevron that opens them in full; VoiceOver reads them in full either way and offers "Show full status" when they are cut.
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
            // LUL-79: "~1 h 45 min" never wraps inside itself; VoiceOver reads the plain text
            // LUL-136/137: when `compactHeadline` is set, drop volume/side rather than wrapping or truncating the time on tight widths.
            if let compactHeadline {
                ViewThatFits(in: .horizontal) {
                    Text(Fmt.keepingAmountsTogether(headline)).font(StatusTruncation.Style.headline.font).lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .onAppear { headlineCut = false }
                    CappedText(text: Fmt.keepingAmountsTogether(compactHeadline), style: .headline, cut: $headlineCut)
                }
                .foregroundStyle(Theme.text)
                .accessibilityLabel(spokenHeadline).accessibilityIdentifier("headline").layoutProbe("headline")
            } else {
                CappedText(text: Fmt.keepingAmountsTogether(headline), style: .headline, cut: $headlineCut).foregroundStyle(Theme.text)
                    .accessibilityLabel(spokenHeadline).accessibilityIdentifier("headline").layoutProbe("headline")
            }
            if let detail {
                CappedText(text: Fmt.keepingAmountsTogether(detail), style: .detail, cut: $detailCut).foregroundStyle(Theme.textDim)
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
