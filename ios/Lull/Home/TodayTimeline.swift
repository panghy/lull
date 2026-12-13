import SwiftUI

/// The day as a list, for the iPad's right column: the wake-up, the feeds (close ones as one), the sleeps, the decisions as question and
/// answer, now, and what is planned (the next nap, bedtime). Plain words only.
enum TodayTimeline {
    struct Entry: Identifiable, Equatable {
        enum Kind: Equatable { case wake, feed, sleep, decision, now, planned }
        var id: String
        var kind: Kind
        var time: Date
        var title: String
        var detail: String
        var icon: String
        var isFuture: Bool
        /// The logged events behind the entry (to open them).
        var eventIDs: [String] = []
    }

    /// Feeds closer together than this are one entry.
    static let clusterGap: TimeInterval = 40 * 60

    static func entries(events: [EventDTO], plan: PlanDTO?, now: Date, calendar: Calendar, baby: BabyRef) -> [Entry] {
        let dayStart = plan?.dayStart ?? calendar.startOfDay(for: now)
        let today = events.filter { !$0.deleted && $0.start >= calendar.startOfDay(for: now) && $0.start <= now }.sorted { $0.start < $1.start }
        var out: [Entry] = []
        let clock: (Date) -> String = { Fmt.clockAmPm($0, calendar: calendar) }

        if dayStart <= now { out.append(Entry(id: "wake", kind: .wake, time: dayStart, title: "Woke up", detail: clock(dayStart), icon: "sun.max", isFuture: false)) }

        // feeds: close ones together
        var cluster: [EventDTO] = []
        func flush() {
            guard let first = cluster.first, let last = cluster.last else { return }
            if cluster.count == 1 {
                out.append(Entry(id: "feed-\(first.id)", kind: .feed, time: first.start, title: EventText.title(first, baby: baby), detail: [clock(first.start), EventText.detail(first, baby: baby)].filter { !$0.isEmpty }.joined(separator: " · "),
                                 icon: "drop.fill", isFuture: false, eventIDs: [first.id]))
            } else {
                out.append(Entry(id: "feeds-\(first.id)", kind: .feed, time: first.start, title: "\(cluster.count) feeds", detail: "\(clock(first.start)) – \(clock(last.start))",
                                 icon: "drop.fill", isFuture: false, eventIDs: cluster.map(\.id)))
            }
            cluster = []
        }
        for e in today where e.type == EventKind.bottle || e.type == EventKind.breast {
            if let last = cluster.last, e.start.timeIntervalSince(last.start) > clusterGap { flush() }
            cluster.append(e)
        }
        flush()

        for e in today {
            switch e.type {
            case EventKind.sleep:
                let detail: String
                if let end = e.end {
                    detail = "\(clock(e.start)) – \(clock(end)) · \(HomeModel.durationText(end.timeIntervalSince(e.start)))"
                } else {
                    detail = "since \(clock(e.start)) · \(HomeModel.durationText(now.timeIntervalSince(e.start))) so far"
                }
                out.append(Entry(id: "sleep-\(e.id)", kind: .sleep, time: e.start, title: EventText.title(e, baby: baby), detail: detail, icon: "moon.zzz.fill", isFuture: false, eventIDs: [e.id]))
            case EventKind.decision:
                out.append(Entry(id: "decision-\(e.id)", kind: .decision, time: e.start, title: DecisionText.question(e, baby: baby),
                                 detail: "→ " + DecisionText.answer(e, baby: baby), icon: "arrow.turn.down.right", isFuture: false, eventIDs: [e.id]))
            default: break
            }
        }

        out.append(Entry(id: "now", kind: .now, time: now, title: "Now", detail: clock(now), icon: "circle.fill", isFuture: false))

        for row in (plan?.rows ?? []).sorted(by: { $0.likely < $1.likely }) where row.isSleep && row.likely > now {
            let at = row.gradient?.idealDown ?? row.likely
            if row.kind == PlanKind.nap {
                var detail = "~\(clock(at))"
                if let g = row.gradient, let down = g.idealDown, let wake = g.shouldWakeBy, wake > down {
                    let minutes = Int((wake.timeIntervalSince(down) / 60 / 5).rounded()) * 5
                    if minutes > 0 { detail += " for ~\(HomeModel.durationText(TimeInterval(minutes * 60)))" }
                }
                out.append(Entry(id: "plan-\(row.id)", kind: .planned, time: at, title: "Next nap", detail: detail, icon: "moon.zzz", isFuture: true))
            } else {
                out.append(Entry(id: "plan-\(row.id)", kind: .planned, time: at, title: "Bedtime", detail: "~\(clock(at))", icon: "moon.stars", isFuture: true))
            }
        }
        return out.sorted { $0.time < $1.time }
    }
}

struct TodayTimelineView: View {
    @Bindable var store: AppStore
    var open: (TodayTimeline.Entry) -> Void = { _ in }

    var body: some View {
        let rows = TodayTimeline.entries(events: store.events, plan: store.plan, now: store.now, calendar: store.calendar, baby: store.ref)
        VStack(alignment: .leading, spacing: 0) {
            Text("Today").font(Theme.ui(15, weight: .semibold)).foregroundStyle(Theme.textDim).padding(.bottom, 8)
            ForEach(rows) { r in
                Button { open(r) } label: {
                    HStack(alignment: .top, spacing: 12) {
                        Image(systemName: r.icon).font(.system(size: 14)).frame(width: 22).foregroundStyle(r.kind == .now ? Theme.accent : Theme.textDim)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(r.title).font(Theme.ui(15, weight: r.kind == .now ? .semibold : .medium)).foregroundStyle(r.kind == .now ? Theme.accent : Theme.text)
                            if !r.detail.isEmpty { Text(r.detail).font(Theme.ui(13)).foregroundStyle(Theme.textDim) }
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.vertical, 7).opacity(r.isFuture ? 0.65 : 1).contentShape(Rectangle())
                }
                .buttonStyle(.plain).disabled(r.eventIDs.isEmpty)
                .accessibilityElement(children: .combine).accessibilityIdentifier("timeline.\(r.id)")
            }
        }
        .padding(14).frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Theme.card))
        .accessibilityIdentifier("todayTimeline")
    }
}
