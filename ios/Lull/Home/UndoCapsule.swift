import SwiftUI

/// Where the undo capsule goes in Home's header row ("Diaper saved · Undo", "Now showing Mia · Undo"): one hugging glass capsule, 44 pt tall
/// and at most 360 pt wide, beside the baby chip (trailing on the iPhone, centred over the ring column on the iPad and the unfolded Duo), or
/// just below the chip row, centred, when it does not fit there (a long name, a large text size).
nonisolated enum UndoCapsuleFit {
    static let height: CGFloat = 44
    static let maxWidth: CGFloat = 360
    /// Between the chip and the capsule, and between the chip row and the capsule when it drops below.
    static let gap: CGFloat = 8

    enum Alignment: Equatable { case trailing, centred }
    enum Placement: Equatable { case beside(x: CGFloat), below(x: CGFloat) }
    enum Message: Equatable { case saved, toast }

    static func alignment(_ mode: LayoutMode) -> Alignment { if case .compact = mode { return .trailing } else { return .centred } }

    /// The capsule's width: its content's, at most 360 and never wider than the row.
    static func width(ideal: CGFloat, row: CGFloat) -> CGFloat { min(ideal, maxWidth, row) }

    /// `row`: the header row's width; `chip`: the chip's width (at the row's leading edge); `capsule`: the capsule's width.
    static func place(row: CGFloat, chip: CGFloat, capsule: CGFloat, alignment: Alignment) -> Placement {
        let centred = (row - capsule) / 2
        switch alignment {
        case .trailing: if chip + gap + capsule <= row { return .beside(x: row - capsule) }
        case .centred: if centred >= chip + gap { return .beside(x: centred) }
        }
        return .below(x: max(0, centred))
    }

    /// The header row's height: the chip's, or the capsule's beside it if taller. Below the chip the capsule floats over the page and adds
    /// nothing, so Home never moves for it.
    static func rowHeight(chip: CGFloat, capsule: CGFloat?, placement: Placement?) -> CGFloat {
        guard let capsule, let placement else { return chip }
        if case .below = placement { return chip }
        return max(chip, capsule)
    }
    /// Below the chip: the capsule's top, from the row's top.
    static func belowY(chip: CGFloat) -> CGFloat { chip + gap }

    /// When the last message (the saved line, the toast) runs out, or nil when there is none.
    static func deadline(savedAt: Date?, savedSeconds: TimeInterval, toastAt: Date?, toastSeconds: TimeInterval) -> Date? {
        [savedAt.map { $0.addingTimeInterval(savedSeconds) }, toastAt.map { $0.addingTimeInterval(toastSeconds) }].compactMap { $0 }.max()
    }
    /// The header ticks (once a second, to retire the capsule on time) only until then.
    static func ticks(deadline: Date?, now: Date) -> Bool { deadline.map { now < $0 } ?? false }

    /// Both showing (a switch right after a log, or the other way): the newer one.
    static func pick(savedAt: Date?, toastAt: Date?) -> Message? {
        switch (savedAt, toastAt) {
        case (nil, nil): return nil
        case (.some, nil): return .saved
        case (nil, .some): return .toast
        case let (s?, t?): return t > s ? .toast : .saved
        }
    }
}

/// The header row: the chip at the leading edge, the capsule (if any) beside it or below it, by `UndoCapsuleFit`.
struct HeaderCapsuleLayout: Layout {
    var alignment: UndoCapsuleFit.Alignment

    private func measure(_ proposal: ProposedViewSize, _ subviews: Subviews) -> (row: CGFloat, chip: CGSize, capsule: CGSize?, placement: UndoCapsuleFit.Placement?) {
        let row = proposal.width ?? subviews.first.map { $0.sizeThatFits(.unspecified).width } ?? 0
        let chip = subviews.first?.sizeThatFits(ProposedViewSize(width: row, height: nil)) ?? .zero
        guard subviews.count > 1 else { return (row, chip, nil, nil) }
        let ideal = subviews[1].sizeThatFits(.unspecified)
        let w = UndoCapsuleFit.width(ideal: ideal.width, row: row)
        let size = subviews[1].sizeThatFits(ProposedViewSize(width: w, height: nil))
        return (row, chip, size, UndoCapsuleFit.place(row: row, chip: chip.width, capsule: size.width, alignment: alignment))
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let m = measure(proposal, subviews)
        return CGSize(width: m.row, height: UndoCapsuleFit.rowHeight(chip: m.chip.height, capsule: m.capsule?.height, placement: m.placement))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let m = measure(ProposedViewSize(width: bounds.width, height: nil), subviews)
        let rowHeight = UndoCapsuleFit.rowHeight(chip: m.chip.height, capsule: m.capsule?.height, placement: m.placement)
        subviews.first?.place(at: CGPoint(x: bounds.minX, y: bounds.minY + rowHeight / 2), anchor: .leading,
                              proposal: ProposedViewSize(m.chip))
        guard subviews.count > 1, let size = m.capsule, let p = m.placement else { return }
        switch p {
        case .beside(let x):
            subviews[1].place(at: CGPoint(x: bounds.minX + x, y: bounds.minY + rowHeight / 2), anchor: .leading, proposal: ProposedViewSize(size))
        case .below(let x):
            // under the row, outside its bounds: it floats over the page (the header is drawn above it, so it takes the taps)
            subviews[1].place(at: CGPoint(x: bounds.minX + x, y: bounds.minY + UndoCapsuleFit.belowY(chip: m.chip.height)), anchor: .topLeading,
                              proposal: ProposedViewSize(size))
        }
    }
}

/// The capsule: a leading mark (a check for "saved", the baby's avatar for a switch), the text, a hairline, then Undo (a 44 pt tap area).
/// The text and Undo keep their own identifiers and VoiceOver; the capsule is `undoCapsule`.
struct UndoCapsule<Mark: View>: View {
    let text: String
    let textID: String
    var canUndo = true
    let undoID: String
    @ViewBuilder let mark: () -> Mark
    let onUndo: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            mark()
            Text(text).font(Theme.ui(15, weight: .medium)).foregroundStyle(Theme.text)
                .fixedSize(horizontal: false, vertical: true).accessibilityIdentifier(textID)
            if canUndo {
                Rectangle().fill(Theme.line).frame(width: 1, height: 20).accessibilityHidden(true)
                Button("Undo", action: onUndo).font(Theme.ui(15, weight: .semibold)).foregroundStyle(Theme.lavender)
                    .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle()).accessibilityIdentifier(undoID).layoutProbe(undoID)
            }
        }
        .padding(.leading, 14).padding(.trailing, canUndo ? 8 : 16)
        .frame(minHeight: UndoCapsuleFit.height)
        .frame(maxWidth: UndoCapsuleFit.maxWidth)
        // `undoCapsule` is this padded, sized box, whose own frame is the capsule: set outside the glass, iOS 26.5 reported the glass's
        // inner content instead, without the 14 pt and 8 pt of padding, in a full UI test run (LUL-63)
        .contentShape(.accessibility, Capsule())
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("undoCapsule")
        .layoutProbe("undoCapsule")   // LUL-84: LullTests' layout harness (debug only)
        .glassEffect(GlassRole.plain.glass, in: .capsule)   // the shared light glass of the buttons (#182)
        .shadow(color: .black.opacity(0.18), radius: 8, y: 3)
        // VoiceOver hears it as it comes (the capsule is new for each message: it has its own id)
        .onAppear { AccessibilityNotification.Announcement(text).post() }
    }
}

/// The capsule's arrival: it fades and drops 8 pt into place; under Reduce Motion it only fades.
extension AnyTransition {
    static func undoCapsule(reduceMotion: Bool) -> AnyTransition {
        reduceMotion ? .opacity : .opacity.combined(with: .offset(y: -8))
    }
}

extension UndoCapsule {
    /// The mint check of "saved".
    static var savedCheck: Color { Color(red: 0.52, green: 0.86, blue: 0.70) }
}
