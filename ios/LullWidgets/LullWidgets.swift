import ActivityKit
import SwiftUI
import WidgetKit

@main
struct LullWidgetsBundle: WidgetBundle {
    var body: some Widget { LullLiveActivityWidget() }
}

/// One Live Activity per baby: the Lock Screen (and StandBy) card, the Dynamic Island and the Apple Watch Smart Stack.
struct LullLiveActivityWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: LullActivityAttributes.self) { context in
            LullActivityContent(context: context)
                .activityBackgroundTint(LullPalette.bg)
                .activitySystemActionForegroundColor(LullPalette.text)
                .widgetURL(LullDeepLink.baby(context.attributes.babyId).url)
        } dynamicIsland: { context in
            let p = LullActivityPresentation(babyId: context.attributes.babyId, state: context.state)
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    HStack(spacing: 6) {
                        Image(systemName: p.symbol).foregroundStyle(p.tint.color)
                        if let name = p.babyName {
                            LullBabyDot(index: p.babyColorIndex)
                            Text(name).font(LullActivityFont.ui(13, .medium)).foregroundStyle(LullPalette.dim).lineLimit(1)
                        }
                    }
                    .padding(.leading, 4)
                    .accessibilityHidden(true)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    LullActivityClockText(clock: p.undo == nil ? p.clock : .none, countdownFrom: p.track.lowerBound)
                        .font(LullActivityFont.display(20, .semibold))
                        .foregroundStyle(p.tint.color)
                        .multilineTextAlignment(.trailing)
                        .frame(maxWidth: 96, alignment: .trailing)
                        .padding(.trailing, 4)
                        .accessibilityHidden(true)
                }
                DynamicIslandExpandedRegion(.center) {
                    Text(p.undo?.label ?? p.phaseLabel)
                        .font(LullActivityFont.ui(15, .semibold))
                        .foregroundStyle(LullPalette.text)
                        .lineLimit(1)
                        .accessibilityLabel(p.accessibilityLabel)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(alignment: .leading, spacing: 8) {
                        if p.undo == nil {
                            HStack(spacing: 8) {
                                Text(context.isStale ? p.staleLine : (p.targetLabel ?? ""))
                                    .font(LullActivityFont.ui(13, .medium)).foregroundStyle(LullPalette.dim).lineLimit(1)
                                LullZoneBar(track: p.track, tint: p.tint.color, height: 4)
                            }
                        }
                        HStack(spacing: 8) { ForEach(Array(p.pills.enumerated()), id: \.offset) { LullActivityPillButton(pill: $0.element) } }
                    }
                }
            } compactLeading: {
                HStack(spacing: 4) {
                    Image(systemName: p.symbol).foregroundStyle(p.tint.color)
                    if p.babyName != nil { LullBabyDot(index: p.babyColorIndex, size: 6) }
                }
                .accessibilityLabel(p.accessibilityLabel)
            } compactTrailing: {
                LullActivityClockText(clock: p.clock, countdownFrom: p.track.lowerBound)
                    .font(LullActivityFont.ui(14, .semibold))
                    .foregroundStyle(p.tint.color)
                    .multilineTextAlignment(.trailing)
                    .frame(maxWidth: 56)
                    .accessibilityHidden(true)
            } minimal: {
                LullMinimalView(p: p)
            }
            .widgetURL(LullDeepLink.baby(context.attributes.babyId).url)
            .keylineTint(p.tint.color)
        }
        .supplementalActivityFamilies([.small])
    }
}

/// The Lock Screen card, or the Watch's own small layout in the Smart Stack.
struct LullActivityContent: View {
    let context: ActivityViewContext<LullActivityAttributes>
    @Environment(\.activityFamily) private var family

    var body: some View {
        let p = LullActivityPresentation(babyId: context.attributes.babyId, state: context.state)
        switch family {
        case .small: LullWatchCard(p: p)
        default: LullLockScreenCard(p: p, isStale: context.isStale)
        }
    }
}

/// The minimal Island: the baby's initial on its colour when there are several babies (two activities side by side), else the phase icon.
struct LullMinimalView: View {
    let p: LullActivityPresentation
    var body: some View {
        Group {
            if p.babyName != nil {
                ZStack {
                    Circle().fill(LullBabyColours.colour(p.babyColorIndex))
                    Text(p.babyInitial).font(.system(size: 11, weight: .bold)).foregroundStyle(LullPalette.onAccent)
                }
                .overlay(alignment: .bottomTrailing) {
                    Image(systemName: p.symbol).font(.system(size: 7, weight: .bold)).foregroundStyle(p.tint.color)
                }
            } else {
                Image(systemName: p.symbol).foregroundStyle(p.tint.color)
            }
        }
        .accessibilityLabel(p.accessibilityLabel)
    }
}

#if DEBUG
extension LullActivityAttributes {
    fileprivate static let preview = LullActivityAttributes(babyId: "00000000-0000-4000-8000-000000000001")
}

extension LullActivityAttributes.ContentState {
    fileprivate static let napSoon = Self(babyName: "Theo", babyColorIndex: 2, showBabyName: true, phase: .putDownSoon, planRowId: "nap-3",
                                          windowStartAt: Date().timeIntervalSince1970 - 900, windowEndAt: Date().timeIntervalSince1970 + 2700,
                                          targetKind: .idealDown, targetTimeAt: Date().timeIntervalSince1970 + 2700)
    fileprivate static let nap = Self(babyName: "Theo", babyColorIndex: 2, showBabyName: false, phase: .nap, openEventId: "e1", planRowId: "nap-2",
                                      startedAt: Date().timeIntervalSince1970 - 2400, windowStartAt: Date().timeIntervalSince1970 - 2400,
                                      windowEndAt: Date().timeIntervalSince1970 + 3000, targetKind: .wakeBy, targetTimeAt: Date().timeIntervalSince1970 + 3000)
    fileprivate static let feeding = Self(babyName: "Theo", babyColorIndex: 2, showBabyName: false, phase: .feedBreast, openEventId: "e2", feedSide: "left",
                                          startedAt: Date().timeIntervalSince1970 - 640)
}

#Preview("Lock Screen", as: .content, using: LullActivityAttributes.preview) {
    LullLiveActivityWidget()
} contentStates: {
    LullActivityAttributes.ContentState.napSoon
    LullActivityAttributes.ContentState.nap
    LullActivityAttributes.ContentState.feeding
}

#Preview("Island", as: .dynamicIsland(.expanded), using: LullActivityAttributes.preview) {
    LullLiveActivityWidget()
} contentStates: {
    LullActivityAttributes.ContentState.napSoon
}
#endif
