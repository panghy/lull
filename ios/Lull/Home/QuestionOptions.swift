import SwiftUI

/// Pure layout rules for Home `QuestionCard` and Chat `ChatQuestion` answer pills (LUL-193).
/// Nonisolated so unit tests can call every rule synchronously without actor hops.
nonisolated enum QuestionOptionsLayout {
    enum Mode: Equatable, Sendable {
        case wrap
        case stack
    }

    static let spacing: CGFloat = 10
    static let pillHorizontalPadding: CGFloat = 16
    static let pillMinHeight: CGFloat = 44
    static let stackCornerRadius: CGFloat = 16
    static let stackVerticalPadding: CGFloat = 10

    /// Chooses `.wrap` vs `.stack` for a set of answer labels.
    ///
    /// Flips to `.stack` when:
    /// - `accessibility` is `true` (`Theme.stacksRows(dynamicTypeSize)`), OR
    /// - `rowWidth <= 0`, OR
    /// - any label width exceeds `(rowWidth - spacing) / 2`, OR
    /// - any single pill (`labelWidth + 2 * horizontalPadding`) exceeds `rowWidth`.
    static func mode(
        labelWidths: [CGFloat],
        rowWidth: CGFloat,
        spacing: CGFloat = Self.spacing,
        accessibility: Bool,
        horizontalPadding: CGFloat = Self.pillHorizontalPadding
    ) -> Mode {
        if accessibility || rowWidth <= 0 { return .stack }
        let halfThreshold = (rowWidth - spacing) / 2
        if labelWidths.contains(where: { $0 > halfThreshold || ($0 + 2 * horizontalPadding) > rowWidth }) {
            return .stack
        }
        return .wrap
    }

    /// Groups pill widths (each including horizontal padding) into left-aligned rows of 0-based indices.
    /// Starts a new row whenever adding the next pill would exceed `rowWidth`.
    static func rows(
        pillWidths: [CGFloat],
        rowWidth: CGFloat,
        spacing: CGFloat = Self.spacing
    ) -> [[Int]] {
        guard !pillWidths.isEmpty else { return [] }
        var result: [[Int]] = []
        var current: [Int] = []
        var x: CGFloat = 0
        for (index, rawWidth) in pillWidths.enumerated() {
            let width = max(0, rawWidth)
            if !current.isEmpty, x + spacing + width > rowWidth {
                result.append(current)
                current = [index]
                x = width
            } else {
                if !current.isEmpty { x += spacing }
                current.append(index)
                x += width
            }
        }
        if !current.isEmpty { result.append(current) }
        return result
    }

    /// Header step counter for multi-item questions (keeps `"of"` lowercase, e.g. `"1 of 2"`).
    static func stepText(index: Int, count: Int) -> String? {
        count > 1 ? "\(index + 1) of \(count)" : nil
    }
}

/// Single-pass deterministic SwiftUI `Layout` for answer pills: renders either left-aligned wrapping
/// capsules (`.wrap`) or full-width stacked rounded rectangles (`.stack`) on the very first pass with
/// zero type erasure and zero `@State` geometry feedback cycles.
///
/// Expects 3 consecutive subviews per option: `[wrapCapsule, stackRoundedRect, button]`.
private struct QuestionOptionsGridLayout: Layout {
    var spacing: CGFloat = QuestionOptionsLayout.spacing
    var accessibility: Bool = false

    private static let stridePerOption = 3

    private struct Metrics {
        var mode: QuestionOptionsLayout.Mode
        var frames: [CGRect]
        var totalSize: CGSize
    }

    private func computeMetrics(subviews: Subviews, proposedWidth: CGFloat?) -> Metrics {
        let count = subviews.count / Self.stridePerOption
        guard count > 0 else {
            return Metrics(mode: .wrap, frames: [], totalSize: .zero)
        }

        let buttons = (0..<count).map { subviews[$0 * Self.stridePerOption + 2] }
        let idealSizes = buttons.map { $0.sizeThatFits(.unspecified) }
        let pillWidths = idealSizes.map { ceil($0.width) }
        let pillHeights = idealSizes.map { max(QuestionOptionsLayout.pillMinHeight, ceil($0.height)) }
        let paddingTotal = 2 * QuestionOptionsLayout.pillHorizontalPadding
        let labelWidths = pillWidths.map { max(0, $0 - paddingTotal) }

        let hasFiniteWidth = proposedWidth.map { $0.isFinite } ?? false
        let resolvedRowWidth: CGFloat = hasFiniteWidth ? max(0, proposedWidth!) : .infinity

        let mode: QuestionOptionsLayout.Mode
        if hasFiniteWidth {
            mode = QuestionOptionsLayout.mode(
                labelWidths: labelWidths,
                rowWidth: resolvedRowWidth,
                spacing: spacing,
                accessibility: accessibility
            )
        } else {
            mode = accessibility ? .stack : .wrap
        }

        switch mode {
        case .wrap:
            let grouped = QuestionOptionsLayout.rows(
                pillWidths: pillWidths,
                rowWidth: hasFiniteWidth ? resolvedRowWidth : .infinity,
                spacing: spacing
            )
            var frames = Array(repeating: CGRect.zero, count: count)
            var y: CGFloat = 0
            var maxRowWidth: CGFloat = 0
            for (rowIndex, row) in grouped.enumerated() {
                if rowIndex > 0 { y += spacing }
                var x: CGFloat = 0
                var rowHeight = QuestionOptionsLayout.pillMinHeight
                for itemIndex in row {
                    rowHeight = max(rowHeight, pillHeights[itemIndex])
                }
                for (colIndex, itemIndex) in row.enumerated() {
                    if colIndex > 0 { x += spacing }
                    let width = pillWidths[itemIndex]
                    frames[itemIndex] = CGRect(x: x, y: y, width: width, height: rowHeight)
                    x += width
                }
                maxRowWidth = max(maxRowWidth, x)
                y += rowHeight
            }
            let totalWidth = hasFiniteWidth ? resolvedRowWidth : maxRowWidth
            return Metrics(mode: .wrap, frames: frames, totalSize: CGSize(width: totalWidth, height: y))

        case .stack:
            let stackWidth = hasFiniteWidth ? resolvedRowWidth : max(pillWidths.max() ?? 0, 280)
            var frames = Array(repeating: CGRect.zero, count: count)
            var y: CGFloat = 0
            for i in 0..<count {
                if i > 0 { y += spacing }
                let fitSize = buttons[i].sizeThatFits(ProposedViewSize(width: stackWidth, height: nil))
                let height = max(QuestionOptionsLayout.pillMinHeight, ceil(fitSize.height))
                frames[i] = CGRect(x: 0, y: y, width: stackWidth, height: height)
                y += height
            }
            return Metrics(mode: .stack, frames: frames, totalSize: CGSize(width: stackWidth, height: y))
        }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        computeMetrics(subviews: subviews, proposedWidth: proposal.width).totalSize
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let metrics = computeMetrics(subviews: subviews, proposedWidth: bounds.width)
        let origin = bounds.origin
        for i in metrics.frames.indices {
            let base = i * Self.stridePerOption
            let f = metrics.frames[i]
            let pt = CGPoint(x: bounds.minX + f.minX, y: bounds.minY + f.minY)
            let size = ProposedViewSize(width: f.width, height: f.height)

            if metrics.mode == .wrap {
                subviews[base].place(at: pt, proposal: size)
                subviews[base + 1].place(at: origin, proposal: .zero)
            } else {
                subviews[base].place(at: origin, proposal: .zero)
                subviews[base + 1].place(at: pt, proposal: size)
            }
            subviews[base + 2].place(at: pt, proposal: size)
        }
    }
}

/// Shared answer pills view for Home `QuestionCard` and Chat `ChatQuestion` (LUL-193).
struct QuestionOptions: View {
    let options: [String]
    let idPrefix: String
    var onSelect: (String) -> Void
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        QuestionOptionsGridLayout(
            spacing: QuestionOptionsLayout.spacing,
            accessibility: Theme.stacksRows(dynamicTypeSize)
        ) {
            ForEach(Array(options.enumerated()), id: \.offset) { _, option in
                Capsule()
                    .fill(.white)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)

                RoundedRectangle(cornerRadius: QuestionOptionsLayout.stackCornerRadius, style: .continuous)
                    .fill(.white)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)

                Button {
                    onSelect(option)
                } label: {
                    Text(option)
                        .font(Theme.ui(15, weight: .medium))
                        .foregroundStyle(Theme.lavenderSolid)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .layoutProbe("\(idPrefix).label.\(option)")
                        .padding(.horizontal, QuestionOptionsLayout.pillHorizontalPadding)
                        .padding(.vertical, QuestionOptionsLayout.stackVerticalPadding)
                        .frame(maxWidth: .infinity, minHeight: QuestionOptionsLayout.pillMinHeight)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("\(idPrefix).\(option)")
                .layoutProbe("\(idPrefix).\(option)")
            }
        }
    }
}

/// Right-aligned footer Skip row shared by Home `QuestionCard` and Chat `ChatQuestion` (LUL-193).
struct QuestionSkipFooter: View {
    let accessibilityID: String
    var onSkip: () -> Void

    var body: some View {
        HStack(spacing: 0) {
            Spacer(minLength: 0)
            Button(action: onSkip) {
                Text("Skip")
                    .font(Theme.ui(15, weight: .medium))
                    .foregroundStyle(.white.opacity(0.9))
                    .padding(.horizontal, 4)
                    .frame(minWidth: QuestionOptionsLayout.pillMinHeight, minHeight: QuestionOptionsLayout.pillMinHeight, alignment: .trailing)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier(accessibilityID)
            .layoutProbe(accessibilityID)
        }
    }
}
