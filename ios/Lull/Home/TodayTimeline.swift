import SwiftUI

/// The day as a list, for the iPad's right column: on top, what is coming up (predicted feeds, the next nap, bedtime), soonest first under
/// "Coming up · predicted"; then now; then the day so far, newest first (the feeds, close ones as one, the sleeps, the decisions as question
/// and answer, the wake-up). Plain words only.
enum TodayTimeline {
    struct Entry: Identifiable, Equatable {
        enum Kind: Equatable { case wake, feed, sleep, decision, now, planned, predicted, heading }
        var id: String
        var kind: Kind
        var time: Date
        var title: String
        var detail: String
        var icon: String
        var isFuture: Bool
        /// The logged events behind the entry (to open them).
        var eventIDs: [String] = []
        /// What VoiceOver reads, when it is not the title and the detail ("Predicted bottle, ~2:40 pm, …").
        var spoken: String? = nil
    }

    /// Feeds closer together than this are one entry.
    static let clusterGap: TimeInterval = 40 * 60

    static func entries(events: [EventDTO], plan: PlanDTO?, now: Date, calendar: Calendar, baby: BabyRef, feeds: [FeedPrediction] = []) -> [Entry] {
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
        // predicted feeds: quieter rows, "~2:40 pm · predicted · 2:25 – 2:55 · offer about 120 ml"
        for f in feeds {
            let name = f.method == .breast ? "Breast feed" : (f.method == .bottle ? "Bottle" : "Feed")
            let window = "\(Fmt.clock(f.earliest, calendar: calendar)) – \(Fmt.clock(f.latest, calendar: calendar))"
            let offer = f.method != .breast ? f.amountMl.map { "offer about \($0) ml" } : nil
            let when = f.isDueNow ? "now" : "~" + clock(f.likely)
            let parts = [when, "predicted", window] + [offer].compactMap { $0 }
            out.append(Entry(id: "predicted-\(f.id)", kind: .predicted, time: f.at, title: f.isDueNow ? "\(name) · feed now" : name, detail: parts.joined(separator: " · "),
                             icon: f.method == .breast ? "drop" : "waterbottle", isFuture: true,
                             spoken: "Predicted \(name.lowercased()), " + ([when, window] + [offer].compactMap { $0 }).joined(separator: ", ")))
        }
        // coming up first (soonest first) under its heading, then now, then the day so far, newest first
        let future = out.filter { $0.isFuture }.sorted { $0.time < $1.time }
        let nowRows = out.filter { $0.kind == .now }
        let past = out.filter { !$0.isFuture && $0.kind != .now }.sorted { $0.time > $1.time }
        let heading = future.isEmpty ? [] : [Entry(id: "heading-coming", kind: .heading, time: now, title: feeds.isEmpty ? "Coming up" : "Coming up · predicted",
                                                   detail: "", icon: "", isFuture: true)]
        return heading + future + nowRows + past
    }
}

struct TodayTimelineView: View {
    @Bindable var store: AppStore
    var open: (TodayTimeline.Entry) -> Void = { _ in }

    var body: some View {
        let rows = TodayTimeline.entries(events: store.events, plan: store.plan, now: store.now, calendar: store.calendar, baby: store.ref,
                                         feeds: store.feedPredictions)
        VStack(alignment: .leading, spacing: 0) {
            Text("Today").font(Theme.ui(15, weight: .semibold)).foregroundStyle(Theme.textDim).padding(.bottom, 8)
            ForEach(rows) { r in
                if r.kind == .heading {
                    Text(r.title).font(Theme.ui(12, weight: .semibold)).foregroundStyle(Theme.textDim).padding(.top, 2).padding(.bottom, 4)
                        .accessibilityAddTraits(.isHeader).accessibilityIdentifier("timeline.heading")
                } else {
                Button { open(r) } label: {
                    HStack(alignment: .top, spacing: 12) {
                        Image(systemName: r.icon).font(.system(size: 14)).frame(width: 22).foregroundStyle(r.kind == .now ? Theme.accent : Theme.textDim)
                            // a predicted feed: a dashed ring round its icon
                            .overlay { if r.kind == .predicted { Circle().strokeBorder(Theme.textDim, style: StrokeStyle(lineWidth: 1, dash: [2, 2])).frame(width: 24, height: 24) } }
                        VStack(alignment: .leading, spacing: 1) {
                            Text(r.title).font(Theme.ui(15, weight: r.kind == .now ? .semibold : .medium)).foregroundStyle(r.kind == .now ? Theme.accent : Theme.text)
                            if !r.detail.isEmpty { Text(r.detail).font(Theme.ui(13)).foregroundStyle(Theme.textDim) }
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.vertical, 7).opacity(r.kind == .predicted ? 0.8 : (r.isFuture ? 0.65 : 1)).contentShape(Rectangle())
                }
                .buttonStyle(.plain).disabled(r.eventIDs.isEmpty)
                .accessibilityElement(children: .combine)
                .accessibilityLabel(r.spoken.map { Text($0) } ?? Text("\(r.title), \(r.detail)"))
                .accessibilityIdentifier("timeline.\(r.id)")
                }
            }
        }
        .padding(14).frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Theme.card))
        .accessibilityIdentifier("todayTimeline")
    }
}
