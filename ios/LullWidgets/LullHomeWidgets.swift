import SwiftUI
import WidgetKit

struct LullHomeEntry: TimelineEntry {
    let date: Date
    let display: WidgetDisplay
}

/// Builds the timeline from the snapshot alone: the words flip at the cue zone, the ideal time, overdue and when the snapshot goes stale,
/// with no network and no reload (`WidgetDisplay.timeline`). The app reloads it whenever it writes a changed snapshot.
struct LullHomeProvider: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> LullHomeEntry { LullHomeEntry(date: .now, display: Self.sample) }

    func snapshot(for configuration: SelectBabyWidgetIntent, in context: Context) async -> LullHomeEntry {
        context.isPreview ? placeholder(in: context) : Self.entries(for: configuration, now: .now).entries[0]
    }

    func timeline(for configuration: SelectBabyWidgetIntent, in context: Context) async -> Timeline<LullHomeEntry> {
        let made = Self.entries(for: configuration, now: .now, gaugeStep: context.family == .accessoryCircular ? 10 * 60 : nil)
        switch made.policy {
        case .never: return Timeline(entries: made.entries, policy: .never)
        case .after(let d): return Timeline(entries: made.entries, policy: .after(d))
        }
    }

    /// Only the configured baby's id is used, and only to look it up in the live snapshot; with no snapshot the choice is ignored.
    static func entries(for configuration: SelectBabyWidgetIntent, now: Date, gaugeStep: TimeInterval? = nil, store: WidgetSnapshotStore = .appGroup())
        -> (entries: [LullHomeEntry], policy: WidgetDisplay.ReloadPolicy) {
        let snapshot = store.load()
        guard let snapshot, let baby = WidgetBabyResolver.resolve(snapshot: snapshot, configuredId: configuration.baby?.id) else {
            return ([LullHomeEntry(date: now, display: .openLull)], .never)
        }
        var timeline = WidgetDisplay.timeline(baby: baby, updatedAt: snapshot.updated, now: now)
        // the Lock Screen's gauge arc cannot tick by itself: it gets an entry every few minutes (free: no reload, no network)
        if let step = gaugeStep { timeline.entries = WidgetDisplay.ticked(timeline.entries, baby: baby, updatedAt: snapshot.updated, every: step) }
        return (timeline.entries.map { LullHomeEntry(date: $0.date, display: $0.display) }, timeline.policy)
    }

    static var sample: WidgetDisplay {
        let now = Date()
        let b = WidgetBabySnapshot(id: "00000000-0000-4000-8000-000000000001", name: "Baby", colorIndex: 0, phase: "awake",
                                   startedAt: now.addingTimeInterval(-3600).timeIntervalSince1970, cueFromAt: now.addingTimeInterval(1500).timeIntervalSince1970,
                                   idealAt: now.addingTimeInterval(2400).timeIntervalSince1970)
        return WidgetDisplay(baby: b, updatedAt: now, now: now)
    }
}

/// The Home Screen widget: the baby's phase and the time to the next nap, small or with the feed line and two shortcuts into Lull.
struct LullHomeStatusWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: LullWidgetKind.home, intent: SelectBabyWidgetIntent.self, provider: LullHomeProvider()) { entry in
            LullHomeEntryView(entry: entry)
                .containerBackground(for: .widget) { LullWidgetBackdrop(display: entry.display) }
        }
        .configurationDisplayName("Lull")
        .description("Your baby's next nap or bedtime, at a glance.")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

struct LullHomeEntryView: View {
    @Environment(\.widgetFamily) private var family
    let entry: LullHomeEntry

    var body: some View {
        let links = WidgetLinks(babyId: entry.display.babyId ?? "")
        Group {
            switch family {
            case .systemMedium: LullHomeMediumView(display: entry.display)
            default: LullHomeSmallView(display: entry.display)
            }
        }
        // a tap anywhere else opens the baby (or Lull itself when there is none, or the id is not a baby's)
        .widgetURL(links.baby)
    }
}
