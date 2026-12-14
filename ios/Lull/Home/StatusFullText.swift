import SwiftUI
import UIKit

/// Whether a status text is cut at the card's line limit: measured with the font the text is drawn in (Inter, scaled for the text size)
/// at the text's width.
enum StatusTruncation {
    /// The headline and the planner's line each show at most this many lines on Home.
    static let lineLimit = 2

    static func font(size: CGFloat, weight: UIFont.Weight, category: UIContentSizeCategory) -> UIFont {
        let s = Theme.scaledSize(size, category: category)
        let d = UIFontDescriptor(fontAttributes: [.family: "Inter", .traits: [UIFontDescriptor.TraitKey.weight: weight]])
        let f = UIFont(descriptor: d, size: s)
        return f.familyName == "Inter" ? f : .systemFont(ofSize: s, weight: weight)
    }

    /// True when `text` needs more than `lines` lines at `width`. False with no text, or before the width is known.
    static func isTruncated(_ text: String, size: CGFloat, weight: UIFont.Weight, width: CGFloat, lines: Int = lineLimit,
                            category: UIContentSizeCategory = .large) -> Bool {
        guard width > 1, !text.isEmpty else { return false }
        let f = font(size: size, weight: weight, category: category)
        let h = (text as NSString).boundingRect(with: CGSize(width: width, height: .greatestFiniteMagnitude),
                                                 options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: [.font: f], context: nil).height
        return ceil(h) > ceil(f.lineHeight * CGFloat(lines)) + 1
    }
}

/// The status card's words: the headline and the planner's line, two lines each. When either is cut, the words are one button with a
/// small chevron that opens them in full; VoiceOver reads them in full either way and offers "Show full status" when they are cut.
struct StatusText: View {
    let headline: String
    let spokenHeadline: String
    let detail: String?
    let open: () -> Void
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var width: CGFloat = 0

    private var cut: Bool {
        let c = UIContentSizeCategory(dynamicTypeSize)
        return StatusTruncation.isTruncated(headline, size: 17, weight: .semibold, width: width, category: c)
            || (detail.map { StatusTruncation.isTruncated($0, size: 14, weight: .regular, width: width, category: c) } ?? false)
    }

    private var words: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(headline).font(Theme.ui(17, weight: .semibold)).foregroundStyle(Theme.text).lineLimit(StatusTruncation.lineLimit)
                .accessibilityLabel(spokenHeadline).accessibilityIdentifier("headline")
            if let detail {
                Text(detail).font(Theme.ui(14)).foregroundStyle(Theme.textDim).lineLimit(StatusTruncation.lineLimit).accessibilityIdentifier("statusCard")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
    }

    var body: some View {
        if cut {
            Button(action: { Haptics.tap(); open() }) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    words
                    Image(systemName: "chevron.right").font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.textDim)
                        .accessibilityHidden(true)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel([spokenHeadline, detail].compactMap { $0 }.joined(separator: " "))
            .accessibilityAddTraits(.isButton)
            .accessibilityAction(named: "Show full status", open)
            .accessibilityIdentifier("statusText")
        } else {
            words
        }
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
