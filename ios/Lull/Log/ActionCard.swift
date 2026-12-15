import SwiftUI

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
    let onAction: () -> Void
    @ViewBuilder let content: () -> Content

    @Environment(\.fixedSheetSize) private var fixedSheetSize
    @State private var headerHeight: CGFloat = 0
    @State private var contentHeight: CGFloat = 0
    @State private var actionHeight: CGFloat = 0
    /// The home indicator's inset under the card (0 on a phone with a home button), measured.
    @State private var bottomInset: CGFloat = 0
    /// The card's height: its parts, their gaps (8 + 8), the content's 4 pt and the scroll view's 2 pt of padding, the card's padding
    /// (18 above for the handle, 12 below) and the bottom safe area the sheet runs into.
    private var fittedHeight: CGFloat {
        SheetFit.height(content: 18 + headerHeight + 8 + contentHeight + 4 + 2 + (actionTitle == nil ? 0 : 8 + actionHeight) + 12, bottomInset: bottomInset)
    }
    private var measured: Bool { contentHeight > 0 && (actionTitle == nil || actionHeight > 0) }

    /// "ASLEEP · 2:10": the card's name and the time it will log, on the phone's clock.
    static func eyebrow(_ name: String, _ time: Date, calendar: Calendar) -> String {
        "\(name.uppercased()) · \(Fmt.clock(time, calendar: calendar))"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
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
                }
                if let hint { Text(hint).font(Theme.ui(15)).foregroundStyle(Theme.sheetDim).fixedSize(horizontal: false, vertical: true) }
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { headerHeight = $0 }
            if scrolls {
                ScrollView {
                    content().frame(maxWidth: .infinity, alignment: .leading).padding(.bottom, 4)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
                }
                .scrollBounceBehavior(.basedOnSize)
                .scrollDismissesKeyboard(.interactively)
                // the content scrolls under the pinned action through a soft fade
                .mask(VStack(spacing: 0) { Rectangle(); LinearGradient(colors: [.black, .black.opacity(0)], startPoint: .top, endPoint: .bottom).frame(height: 14) })
                .padding(.bottom, 2)
            } else {
                content().frame(maxWidth: .infinity, alignment: .leading).padding(.bottom, 6)
            }
            // one full-width main action; a long label ("Back asleep · 1:26 AM") stays on one line
            if let actionTitle {
                Button { Haptics.ok(); onAction() } label: { Text(actionTitle).oneLine().minimumScaleFactor(0.7) }
                    .buttonStyle(BigButtonStyle(tint: actionTint, height: 56)).disabled(!actionEnabled).opacity(actionEnabled ? 1 : 0.5)
                    .accessibilityLabel(actionLabel ?? actionTitle)
                    .accessibilityIdentifier(actionID)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { actionHeight = $0 }
            }
        }
        .padding(.horizontal, 20).padding(.top, 18).padding(.bottom, 12)
        .frame(width: width)
        .onGeometryChange(for: CGFloat.self) { $0.safeAreaInsets.bottom } action: { bottomInset = $0 }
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
