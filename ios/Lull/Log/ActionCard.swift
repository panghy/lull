import SwiftUI

/// The card's spacing rules, pure so they can be tested.
enum ActionCardLayout {
    static let horizontalPadding: CGFloat = 24
    static let headerToContentSpacing: CGFloat = 8
    static let contentToActionSpacing: CGFloat = 20
    static let scrollFadeHeight: CGFloat = 14

    static func topPadding(scrolls: Bool, hasBack: Bool) -> CGFloat {
        guard scrolls else { return 20 }
        return hasBack ? 20 : 28
    }

    static func bottomPadding(scrolls: Bool) -> CGFloat { scrolls ? 12 : 20 }

    static func fittedHeight(headerHeight: CGFloat, contentHeight: CGFloat, actionHeight: CGFloat, hasBack: Bool, hasAction: Bool) -> CGFloat {
        let top = topPadding(scrolls: true, hasBack: hasBack)
        let bottom = bottomPadding(scrolls: true)
        let actionBlock = hasAction ? (contentToActionSpacing + actionHeight) : 0
        return ceil(top + headerHeight + headerToContentSpacing + contentHeight + actionBlock + bottom)
    }

    static func overflows(contentHeight: CGFloat, viewportHeight: CGFloat) -> Bool {
        viewportHeight > 0 && contentHeight > viewportHeight + 1
    }
}

/// The one card Asleep, Awake, Stirring and Feeding open: it rises from the bottom, only as tall as its content (Feeding can grow up
/// to the full height, and scrolls inside), with the drag handle on its top edge. A caps eyebrow with the time it will log, a serif
/// title, an optional hint, the content, then one full-width main action. There is no Cancel: dragging it down or tapping outside
/// closes it and logs nothing (VoiceOver's escape gesture does the same). A form sheet on the iPad.
struct ActionCard<Content: View>: View {
    /// "asleep", "awake", "stir", "feed": the card's accessibility identifier is "card.<kind>".
    let kind: String
    /// "ASLEEP · 2:10"
    let eyebrow: String
    let title: String
    var titleID = "card.title"
    var hint: String? = nil
    /// The one full-width main action; nil for a card with none (a planned nap: its link is in the content).
    let actionTitle: String?
    var actionTint: Color = Theme.lavender
    let actionID: String
    var actionEnabled = true
    /// VoiceOver's name for the action when it says more than its title ("Log this bottle now" for "Log it").
    var actionLabel: String? = nil
    /// False in a popover on the iPad: the content at its own height, no scroll view, so the popover sizes to it.
    var scrolls = true
    /// A popover's width on the iPad; nil fills the sheet.
    var width: CGFloat? = nil
    /// Opened from a menu (Feeding from the + Log menu): a "Log" link back to it, above the eyebrow.
    var back: (() -> Void)? = nil
    /// An SF Symbol in a round tile before the title (an info card); nil for none.
    var icon: String? = nil
    /// A round × at the top right that closes the card (LUL-186: the Woke up card); nil for none (drag it down, as the other cards).
    var onClose: (() -> Void)? = nil
    let onAction: () -> Void
    @ViewBuilder let content: () -> Content

    @Environment(\.fixedSheetSize) private var fixedSheetSize
    @State private var headerHeight: CGFloat = 0
    @State private var contentHeight: CGFloat = 0
    @State private var actionHeight: CGFloat = 0
    @State private var scrollViewportHeight: CGFloat = 0
    private var fittedHeight: CGFloat {
        ActionCardLayout.fittedHeight(headerHeight: headerHeight, contentHeight: contentHeight, actionHeight: actionHeight,
                                      hasBack: back != nil, hasAction: actionTitle != nil)
    }
    private var measured: Bool { contentHeight > 0 && (actionTitle == nil || actionHeight > 0) }

    /// "ASLEEP · 2:10": the card's name and the time it will log, on the phone's clock.
    static func eyebrow(_ name: String, _ time: Date, calendar: Calendar) -> String {
        "\(name.uppercased()) · \(Fmt.clock(time, calendar: calendar))"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: ActionCardLayout.headerToContentSpacing) {
            VStack(alignment: .leading, spacing: 4) {
                if let back {
                    // a round glass Back at the top left, beside the grabber
                    Button(action: back) {
                        Image(systemName: "chevron.left").font(.system(size: 17, weight: .semibold)).foregroundStyle(Theme.text)
                            .frame(width: 44, height: 44).glassButton(.plain, in: Circle())
                    }
                    .buttonStyle(.plain).accessibilityLabel("Back to the Log menu").accessibilityIdentifier("card.back")
                }
                if !eyebrow.isEmpty {
                    Text(eyebrow).font(Theme.ui(13, weight: .semibold)).tracking(0.8).foregroundStyle(Theme.sheetDim)
                        .accessibilityIdentifier("card.eyebrow")
                }
                HStack(spacing: 12) {
                    if let icon {
                        Image(systemName: icon).font(.system(size: 20, weight: .regular)).foregroundStyle(Theme.lavender)
                            .frame(width: 52, height: 52).background(Circle().fill(Theme.cardHi)).accessibilityHidden(true)
                    }
                    Text(title).font(Theme.display(24, weight: .semibold)).foregroundStyle(Theme.text)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityAddTraits(.isHeader).accessibilityIdentifier(titleID)
                    if let onClose {
                        Spacer(minLength: 8)
                        Button(action: onClose) {
                            Image(systemName: "xmark").font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.text)
                                .frame(width: 44, height: 44).glassButton(.plain, in: Circle())
                        }
                        .buttonStyle(.plain).accessibilityLabel("Close").accessibilityIdentifier("card.close")
                    }
                }
                if let hint {
                    Text(hint).font(Theme.ui(15)).foregroundStyle(Theme.sheetDim).fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("card.hint")
                }
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.height.rounded() } action: { if abs($0 - headerHeight) >= 1 { headerHeight = $0 } }
            if scrolls {
                let fade = ActionCardLayout.overflows(contentHeight: contentHeight, viewportHeight: scrollViewportHeight)
                ScrollView {
                    content().frame(maxWidth: .infinity, alignment: .leading)
                        .layoutProbe("card.content.\(kind)")
                        .onGeometryChange(for: CGFloat.self) { $0.size.height.rounded() } action: { if abs($0 - contentHeight) >= 1 { contentHeight = $0 } }
                }
                .frame(maxHeight: (!fixedSheetSize && contentHeight > 0) ? contentHeight : nil)
                .onGeometryChange(for: CGFloat.self) { $0.size.height.rounded() } action: { if abs($0 - scrollViewportHeight) >= 1 { scrollViewportHeight = $0 } }
                .scrollBounceBehavior(.basedOnSize)
                .scrollDismissesKeyboard(.interactively)
                // the content scrolls under the pinned action through a soft fade, only when it overflows
                .mask(VStack(spacing: 0) {
                    Rectangle()
                    if fade { LinearGradient(colors: [.black, .black.opacity(0)], startPoint: .top, endPoint: .bottom).frame(height: ActionCardLayout.scrollFadeHeight) }
                })
            } else {
                content().frame(maxWidth: .infinity, alignment: .leading)
            }
            // one full-width main action; a long label ("Back asleep · 1:26 AM") stays on one line
            if let actionTitle {
                Button { Haptics.ok(); onAction() } label: { Text(actionTitle).oneLine().minimumScaleFactor(0.7) }
                    .buttonStyle(BigButtonStyle(tint: actionTint, height: 56)).disabled(!actionEnabled)
                    .accessibilityLabel(actionLabel ?? actionTitle)
                    .accessibilityIdentifier(actionID)
                    .layoutProbe("card.action.\(kind)")
                    // measured before the gap padding: the button's own height
                    .onGeometryChange(for: CGFloat.self) { $0.size.height.rounded() } action: { if abs($0 - actionHeight) >= 1 { actionHeight = $0 } }
                    .padding(.top, ActionCardLayout.contentToActionSpacing - ActionCardLayout.headerToContentSpacing)
            }
        }
        .padding(.horizontal, ActionCardLayout.horizontalPadding)
        .padding(.top, ActionCardLayout.topPadding(scrolls: scrolls, hasBack: back != nil))
        .padding(.bottom, ActionCardLayout.bottomPadding(scrolls: scrolls))
        .frame(width: width)
        // a sheet: Liquid Glass over Home (the sky blurred, the state's tint); a popover on the iPad keeps the sky (its own backing)
        .background { if !scrolls { Backdrop() } }
        .presentationBackground { TintedGlass() }
        .presentationDragIndicator(.visible)
        // as tall as the content once it is measured (a medium sheet until then); taller content scrolls inside, up to the full height.
        // A sheet of a fixed size (the log sheets on the iPad) keeps its size.
        .presentationDetents(fixedSheetSize ? [.large] : (measured ? [.height(fittedHeight)] : [.medium]))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("card.\(kind)")
    }
}
