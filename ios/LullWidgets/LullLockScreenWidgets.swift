import SwiftUI
import WidgetKit

/// The Lock Screen's widget: a gauge, a card or one line above the clock. The circular and inline faces never carry the baby's name.
struct LullLockScreenWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: LullWidgetKind.lockScreen, intent: SelectBabyWidgetIntent.self, provider: LullHomeProvider()) { entry in
            LullLockScreenEntryView(entry: entry)
                .containerBackground(for: .widget) { Color.clear }
        }
        .configurationDisplayName("Lull")
        .description("The next nap, bedtime or wake-up, on the Lock Screen.")
        .supportedFamilies([.accessoryCircular, .accessoryRectangular, .accessoryInline])
    }
}

struct LullLockScreenEntryView: View {
    @Environment(\.widgetFamily) private var family
    let entry: LullHomeEntry

    var body: some View {
        let links = WidgetLinks(babyId: entry.display.babyId ?? "")
        Group {
            switch family {
            case .accessoryCircular: LullLockCircularView(display: entry.display, date: entry.date)
            case .accessoryInline: LullLockInlineView(display: entry.display)
            default: LullLockRectangularView(display: entry.display)
            }
        }
        .widgetURL(links.baby)
    }
}
