import SwiftUI

/// Every card that opens from the ring (a predicted feed, a planned nap or bedtime, the sleep now, a stir) in the one look of the action cards
/// (ActionCard): a caps eyebrow, a serif title, simple lines, the reason, then one full-width main action; sized to its content, with the drag
/// handle and no Done, Cancel or Not now (dragging it down or tapping outside closes it). A popover on the iPad where it fits (`inPopover`: its
/// own width and height), else a bottom card.
struct RingCardView: View {
    enum Content {
        case predicted(PredictedFeedCard, onLog: () -> Void)
        case planned(PlannedSleepCard, onAsk: (String) -> Void)
        case current(CurrentSleepCard, locked: Bool, onWake: () -> Void, onEditStart: () -> Void, onAsk: (String) -> Void)
        case stir(StirCard, onEdit: () -> Void, onBackAsleep: () -> Void)
    }
    let content: Content
    var inPopover = false
    /// A popover's width on the iPad.
    static let popoverWidth: CGFloat = 420

    var body: some View {
        let width = inPopover ? Self.popoverWidth : nil
        switch content {
        case .predicted(let c, let onLog):
            ActionCard(kind: "predicted", eyebrow: c.kicker.uppercased(), title: c.title, titleID: "predictedFeed.title",
                       actionTitle: "Log it", actionTint: Theme.accent, actionID: "predictedFeed.log", actionLabel: c.logLabel,
                       scrolls: !inPopover, width: width, onAction: onLog) {
                VStack(alignment: .leading, spacing: 8) {
                    Text(Fmt.keepingAmountsTogether(c.summary)).font(Theme.ui(17, weight: .semibold)).foregroundStyle(Theme.text).monospacedDigit()
                        .accessibilityLabel(c.summary)
                        .accessibilityIdentifier("predictedFeed.summary")
                    if let why = c.why { Self.reason(why, id: "predictedFeed.why") }
                }
            }
        case .planned(let c, let onAsk):
            ActionCard(kind: "planned", eyebrow: "PLAN", title: c.title, titleID: "ringCard.title",
                       actionTitle: c.actionTitle, actionID: "ringCard.action", scrolls: !inPopover, width: width, onAction: {}) {
                VStack(alignment: .leading, spacing: 8) {
                    Text(Fmt.keepingAmountsTogether(c.summary)).font(Theme.ui(17, weight: .semibold)).foregroundStyle(Theme.text).monospacedDigit()
                        .accessibilityLabel(c.summary)
                        .accessibilityIdentifier("ringCard.summary")
                    if let why = c.why { Self.reason(why, id: "ringCard.why") }
                    Self.link(c.isBedtime ? "Ask about bedtime" : "Ask about this nap", systemImage: "bubble.left", id: "ringCard.ask") { onAsk(c.askText) }
                }
            }
        case .current(let c, let locked, let onWake, let onEditStart, let onAsk):
            ActionCard(kind: "sleepNow", eyebrow: "SLEEP", title: c.title, titleID: "ringCard.title",
                       actionTitle: c.actionTitle, actionTint: Theme.sun, actionID: "ringCard.wakeUp", actionEnabled: !locked,
                       scrolls: !inPopover, width: width, onAction: onWake) {
                VStack(alignment: .leading, spacing: 8) {
                    Self.lines(c.lines).accessibilityIdentifier("ringCard.lines")
                    HStack(spacing: 18) {
                        Self.link("Edit start", systemImage: "pencil", id: "ringCard.editStart", action: onEditStart)
                        Self.link(c.title == "Asleep now" ? "Ask about this sleep" : "Ask about this nap", systemImage: "bubble.left", id: "ringCard.ask") { onAsk(c.askText) }
                    }
                }
            }
        case .stir(let c, let onEdit, let onBackAsleep):
            ActionCard(kind: "stirRecord", eyebrow: "STIR", title: c.title, titleID: "stirCard.title",
                       actionTitle: c.actionTitle, actionID: "stirCard.backAsleep", scrolls: !inPopover, width: width, onAction: onBackAsleep) {
                VStack(alignment: .leading, spacing: 10) {
                    Text(c.subtitle).font(Theme.ui(15)).foregroundStyle(Theme.textDim).fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("stirCard.subtitle")
                    if !c.signs.isEmpty {
                        FlowRow(spacing: 6) {
                            ForEach(c.signs, id: \.self) { s in
                                Text(s).font(Theme.ui(14, weight: .medium)).foregroundStyle(Theme.text)
                                    .padding(.horizontal, 12).frame(minHeight: 32).background(Capsule().fill(Theme.card))
                            }
                        }
                    }
                    Label(c.note, systemImage: c.offersBackAsleep ? "moon.zzz" : "checkmark").font(Theme.ui(15)).foregroundStyle(Theme.textDim)
                        .accessibilityIdentifier("stirCard.note")
                    Self.link("Edit", systemImage: "pencil", id: "stirCard.edit", action: onEdit)
                }
            }
        }
    }

    /// The planner's reason, in the text's dim colour.
    static func reason(_ text: String, id: String) -> some View {
        Text(text).font(Theme.ui(15)).foregroundStyle(Theme.textDim).fixedSize(horizontal: false, vertical: true).accessibilityIdentifier(id)
    }

    /// Simple label and value lines: "Fell asleep  11:04 AM".
    static func lines(_ lines: [RingCardLine]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(lines.enumerated()), id: \.offset) { _, l in
                HStack {
                    Text(l.label).font(Theme.ui(15)).foregroundStyle(Theme.textDim)
                    Spacer()
                    Text(l.value).font(Theme.ui(15, weight: .semibold)).foregroundStyle(Theme.text).monospacedDigit()
                }
                .accessibilityElement(children: .combine)
            }
        }
    }

    /// A quiet text link (Ask about this nap, Edit start, Edit): the secondary actions, never a second big button.
    static func link(_ title: String, systemImage: String, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { Label(title, systemImage: systemImage) }
            .font(Theme.ui(15, weight: .semibold)).foregroundStyle(Theme.lavender).frame(minHeight: 44)
            .buttonStyle(.plain).accessibilityIdentifier(id)
    }
}
