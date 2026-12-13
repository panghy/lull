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
    let actionTitle: String
    var actionTint: Color = Theme.lavender
    let actionID: String
    var actionEnabled = true
    /// Opened from a menu (Feeding from the + Log menu): a "Log" link back to it, above the eyebrow.
    var back: (() -> Void)? = nil
    let onAction: () -> Void
    @ViewBuilder let content: () -> Content

    @State private var headerHeight: CGFloat = 0
    @State private var contentHeight: CGFloat = 0
    @State private var actionHeight: CGFloat = 0
    /// The home indicator's inset under the card (0 on a phone with a home button), measured.
    @State private var bottomInset: CGFloat = 0
    /// The card's height: its parts, their gaps (8 + 8), the content's 4 pt and the scroll view's 2 pt of padding, the card's padding
    /// (18 above for the handle, 12 below) and the bottom safe area the sheet runs into.
    private var fittedHeight: CGFloat { 18 + headerHeight + 8 + contentHeight + 4 + 2 + 8 + actionHeight + 12 + bottomInset }

    /// "ASLEEP · 2:10": the card's name and the time it will log, on the phone's clock.
    static func eyebrow(_ name: String, _ time: Date, calendar: Calendar) -> String {
        "\(name.uppercased()) · \(Fmt.clock(time, calendar: calendar))"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 4) {
                if let back {
                    Button(action: back) {
                        Label("Log", systemImage: "chevron.left").font(Theme.ui(15, weight: .semibold)).frame(minHeight: 44, alignment: .leading)
                    }
                    .foregroundStyle(Theme.lavender).accessibilityLabel("Back to the Log menu").accessibilityIdentifier("card.back")
                }
                Text(eyebrow).font(Theme.ui(13, weight: .semibold)).tracking(0.8).foregroundStyle(Theme.textDim)
                    .accessibilityIdentifier("card.eyebrow")
                Text(title).font(Theme.display(24, weight: .semibold)).foregroundStyle(Theme.text)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader).accessibilityIdentifier(titleID)
                if let hint { Text(hint).font(Theme.ui(15)).foregroundStyle(Theme.textDim).fixedSize(horizontal: false, vertical: true) }
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { headerHeight = $0 }
            ScrollView {
                content().frame(maxWidth: .infinity, alignment: .leading).padding(.bottom, 4)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
            }
            .scrollBounceBehavior(.basedOnSize)
            .scrollDismissesKeyboard(.interactively)
            .padding(.bottom, 2)
            // one full-width main action; a long label ("Back asleep · 1:26 AM") stays on one line
            Button { Haptics.ok(); onAction() } label: { Text(actionTitle).lineLimit(1).minimumScaleFactor(0.7) }
                .buttonStyle(BigButtonStyle(tint: actionTint, height: 56)).disabled(!actionEnabled).opacity(actionEnabled ? 1 : 0.5)
                .accessibilityIdentifier(actionID)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { actionHeight = $0 }
        }
        .padding(.horizontal, 20).padding(.top, 18).padding(.bottom, 12)
        .onGeometryChange(for: CGFloat.self) { $0.safeAreaInsets.bottom } action: { bottomInset = $0 }
        .background(Backdrop())
        .presentationDragIndicator(.visible)
        // as tall as the content once it is measured (a medium sheet until then); taller content scrolls inside, up to the full height
        .presentationDetents(contentHeight > 0 && actionHeight > 0 ? [.height(fittedHeight)] : [.medium])
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("card.\(kind)")
    }
}
