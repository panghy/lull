import SwiftUI
import WidgetKit

/// The Watch face complication: a phase icon and one running time, nothing that names the baby. It reads only the four-field
/// `ComplicationSnapshot` from the Watch-local App Group.
struct LullComplicationEntry: TimelineEntry {
    let date: Date
    let snapshot: ComplicationSnapshot?
}

struct LullComplicationProvider: TimelineProvider {
    func placeholder(in context: Context) -> LullComplicationEntry {
        LullComplicationEntry(date: .now, snapshot: ComplicationSnapshot(phaseIcon: "moon.zzz.fill", targetDate: Date().addingTimeInterval(-1500), phaseLabel: "Asleep", updatedAt: .now))
    }

    func getSnapshot(in context: Context, completion: @escaping (LullComplicationEntry) -> Void) {
        completion(context.isPreview ? placeholder(in: context) : LullComplicationEntry(date: .now, snapshot: ComplicationStore().load()))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<LullComplicationEntry>) -> Void) {
        let entry = LullComplicationEntry(date: .now, snapshot: ComplicationStore().load())
        // The Watch app reloads the timeline on every change; the system's own refresh is a backstop.
        completion(Timeline(entries: [entry], policy: .after(Date().addingTimeInterval(30 * 60))))
    }
}

struct LullComplicationView: View {
    @Environment(\.widgetFamily) private var family
    let entry: LullComplicationEntry

    var body: some View {
        switch family {
        case .accessoryCorner:
            icon.widgetLabel { timer }
        default:
            ZStack {
                AccessoryWidgetBackground()
                VStack(spacing: 0) {
                    icon.font(.system(size: 13, weight: .semibold))
                    timer.font(.system(size: 13, weight: .semibold, design: .rounded)).minimumScaleFactor(0.6).lineLimit(1)
                }
                .padding(2)
            }
        }
    }

    private var icon: some View {
        Image(systemName: entry.snapshot?.phaseIcon ?? "moon.stars.fill").widgetAccentable()
    }

    @ViewBuilder private var timer: some View {
        if let target = entry.snapshot?.targetDate {
            Text(target, style: .timer).monospacedDigit()
        } else {
            Text(entry.snapshot?.phaseLabel ?? "Lull")
        }
    }
}

struct LullComplication: Widget {
    static let kind = "baby.lull.app.watch.phase"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: Self.kind, provider: LullComplicationProvider()) { entry in
            LullComplicationView(entry: entry)
                .containerBackground(.black, for: .widget)
                .widgetURL(URL(string: "lull://watch/now"))
        }
        .configurationDisplayName("Lull")
        .description("Asleep or awake, and for how long. No names on the watch face.")
        .supportedFamilies([.accessoryCircular, .accessoryCorner])
    }
}

@main
struct LullWatchWidgetsBundle: WidgetBundle {
    var body: some Widget { LullComplication() }
}
