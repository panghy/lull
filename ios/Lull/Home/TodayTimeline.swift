import SwiftUI

/// The day as a feed: the iPhone's second Home page and the iPad's right column. Two headed sections:
/// - "Coming up": predicted feeds, the next nap and bedtime, soonest first ("~2:40 pm for ~120 ml").
/// - "Earlier today" ("Earlier tonight" at night), newest first (an ended sleep where it ended): each feed and diaper with who logged it and its note, the sleeps with
///   their times and length, the decisions as question → answer, and the wake-up last. A quiet summary on its heading
///   ("3 feeds · 2 naps · 2 diapers").
/// No Now row; an empty section is left out. Plain words only.
enum TodayTimeline {
    struct Entry: Identifiable, Equatable {
        enum Kind: Equatable { case wake, feed, diaper, sleep, decision, planned, predicted }
        /// The icon: a ring glyph (a feed or a diaper), or a symbol for the rest.
        enum Symbol: Equatable { case glyph(DayRingModel.Entry.Kind), sleep, bedtime, decision, wake }
        var id: String
        var kind: Kind
        var time: Date
        var title: String
        var detail: String
        /// The third line: "Logged by Sam · “He pushed the last bit away.”", "Answered by you".
        var footnote: String? = nil
        /// Right-aligned: a sleep's length ("1 h 34", "2 h 9 so far").
        var trailing: String? = nil
        var symbol: Symbol
        var isFuture: Bool
        /// The logged events behind the entry (to open them).
        var eventIDs: [String] = []
        /// What VoiceOver reads, when it is not the title and the detail ("Bottle, around 2:40 pm, about 120 ml").
        var spoken: String? = nil
        /// Where it sits in "Earlier": an ended sleep where it ended (the 7:10 to 11:40 pm night above a 10:30 pm feed), the rest at
        /// their time.
        var sortTime: Date? = nil
    }

    struct Section: Identifiable, Equatable {
        enum ID: String { case comingUp, earlier }
        var id: ID
        var title: String
        /// "3 feeds · 2 naps · 2 diapers" (Earlier only), nil when there is nothing to count.
        var summary: String?
        var entries: [Entry]
    }

    static func sections(events: [EventDTO], plan: PlanDTO?, now: Date, calendar: Calendar, baby: BabyRef, feeds: [FeedPrediction] = [],
                         account: AccountDTO? = nil) -> [Section] {
        let g = DayRingGeometry.make(events: events, plan: plan, now: now, calendar: calendar)
        let clock: (Date) -> String = { Fmt.clockAmPm($0, calendar: calendar) }
        // tonight: from when the night began (the ring's start); by day: from midnight
        let from = g.isNight ? g.start : calendar.startOfDay(for: now)
        let live = events.filter { !$0.deleted && $0.start >= from && $0.start <= now }

        // MARK: Coming up
        var up: [Entry] = []
        for row in (plan?.rows ?? []) where row.isSleep && row.likely > now {
            let at = row.gradient?.idealDown ?? row.likely
            if row.kind == PlanKind.nap {
                var detail = "~\(clock(at))"
                if let gr = row.gradient, let down = gr.idealDown, let wake = gr.shouldWakeBy, wake > down {
                    let minutes = Int((wake.timeIntervalSince(down) / 60 / 5).rounded()) * 5
                    if minutes > 0 { detail += " for ~\(HomeModel.durationText(TimeInterval(minutes * 60)))" }
                }
                up.append(Entry(id: "plan-\(row.id)", kind: .planned, time: at, title: "Next nap", detail: detail, symbol: .sleep, isFuture: true))
            } else {
                up.append(Entry(id: "plan-\(row.id)", kind: .planned, time: at, title: "Bedtime", detail: "~\(clock(at))", symbol: .bedtime, isFuture: true))
            }
        }
        // predicted feeds: "~2:40 pm for ~120 ml" (the window and the reason are on the ring's card)
        for f in feeds {
            let name = f.method == .breast ? "Breast feed" : (f.method == .bottle ? "Bottle" : "Feed")
            let amount = f.method != .breast ? f.amountMl : nil
            let when = f.isDueNow ? "now" : "~" + clock(f.likely)
            let spokenWhen = f.isDueNow ? "now" : "around " + clock(f.likely)
            up.append(Entry(id: "predicted-\(f.id)", kind: .predicted, time: f.at, title: f.isDueNow ? "\(name) · feed now" : name,
                            detail: when + (amount.map { " for ~\($0) ml" } ?? ""),
                            symbol: .glyph(f.method == .breast ? .breast(sides: [], minutes: nil) : .bottle(ml: nil, milk: nil)), isFuture: true,
                            spoken: "\(name), \(spokenWhen)" + (amount.map { ", about \($0) ml" } ?? "")))
        }
        // at night only what comes before the morning (a night feed); tomorrow's naps and bedtime wait for the day
        if g.isNight { up.removeAll { $0.time > g.end } }
        up.sort { $0.time < $1.time }

        // MARK: Earlier
        var past: [Entry] = []
        var counts = (feeds: 0, naps: 0, diapers: 0)
        func footnote(_ e: EventDTO, answered: Bool = false) -> String? {
            var by = LoggedBy.text(memberId: e.memberId, account: account)
            if answered, let b = by { by = b.replacingOccurrences(of: "Logged by", with: "Answered by") }
            let note = EventText.note(e).map { "“\($0)”" }
            let parts = [by, note].compactMap { $0 }
            return parts.isEmpty ? nil : parts.joined(separator: " · ")
        }
        for e in live {
            switch e.type {
            case EventKind.bottle, EventKind.breast, EventKind.diaper:
                guard let entry = DayRingModel.Entry(event: e, events: events, now: now) else { continue }
                let row = RingEntryText.row(entry, calendar: calendar)
                let isDiaper = e.type == EventKind.diaper
                if isDiaper { counts.diapers += 1 } else { counts.feeds += 1 }
                past.append(Entry(id: (isDiaper ? "diaper-" : "feed-") + e.id, kind: isDiaper ? .diaper : .feed, time: e.start, title: isDiaper ? "Diaper" : row.title,
                                  detail: [clock(e.start), row.detail].filter { !$0.isEmpty }.joined(separator: " · "), footnote: footnote(e),
                                  symbol: .glyph(entry.kind), isFuture: false, eventIDs: [e.id]))
            case EventKind.sleep:
                let location = e.text("location").map { " · " + $0.replacingOccurrences(of: "_", with: " ").lowercased() } ?? ""
                let night = g.isNight || HomeModel.isNightSleep(e, plan: plan, calendar: calendar)
                let title: String, detail: String, trailing: String
                if let end = e.end {
                    title = night ? "Night sleep" : PadNapDetail.napNumber(of: e, events: events, plan: plan, calendar: calendar).map { "Nap \($0)" } ?? "Nap"
                    detail = "\(clock(e.start)) – \(clock(end))" + location
                    trailing = shortDuration(end.timeIntervalSince(e.start))
                } else {
                    title = "Asleep"
                    detail = "since \(clock(e.start))" + location
                    trailing = shortDuration(now.timeIntervalSince(e.start)) + " so far"
                }
                if !night { counts.naps += 1 }
                past.append(Entry(id: "sleep-\(e.id)", kind: .sleep, time: e.start, title: title, detail: detail, footnote: footnote(e), trailing: trailing,
                                  symbol: .sleep, isFuture: false, eventIDs: [e.id], sortTime: e.end ?? now))
            case EventKind.decision:
                past.append(Entry(id: "decision-\(e.id)", kind: .decision, time: e.start, title: DecisionText.question(e, baby: baby),
                                  detail: "\(clock(e.start)) → " + DecisionText.answer(e, baby: baby), footnote: footnote(e, answered: true),
                                  symbol: .decision, isFuture: false, eventIDs: [e.id]))
            default: break
            }
        }
        // the wake-up, by day: the plan's day start, else when the night's sleep ended this morning
        if !g.isNight {
            let firstWake = events.filter { $0.type == EventKind.sleep && !$0.deleted }.compactMap(\.end)
                .filter { calendar.isDate($0, inSameDayAs: now) && $0 <= now }.min()
            if let wake = plan?.dayStart ?? firstWake, wake <= now, wake >= from {
                past.append(Entry(id: "wake", kind: .wake, time: wake, title: "Woke up", detail: clock(wake), symbol: .wake, isFuture: false))
            }
        }
        past.sort { a, b in
            let ta = a.sortTime ?? a.time, tb = b.sortTime ?? b.time
            if ta != tb { return ta > tb }
            if (a.kind == .wake) != (b.kind == .wake) { return b.kind == .wake }   // the wake-up last among equals
            return a.id < b.id   // a strict, stable order for same-time rows
        }

        var out: [Section] = []
        if !up.isEmpty { out.append(Section(id: .comingUp, title: "Coming up", summary: nil, entries: up)) }
        if !past.isEmpty {
            out.append(Section(id: .earlier, title: g.isNight ? "Earlier tonight" : "Earlier today",
                               summary: summary(feeds: counts.feeds, naps: counts.naps, diapers: counts.diapers), entries: past))
        }
        return out
    }

    /// "3 feeds · 2 naps · 2 diapers"; a kind with none is left out; nil with nothing to count.
    static func summary(feeds: Int, naps: Int, diapers: Int) -> String? {
        func n(_ c: Int, _ word: String) -> String? { c == 0 ? nil : "\(c) \(word)\(c == 1 ? "" : "s")" }
        let parts = [n(feeds, "feed"), n(naps, "nap"), n(diapers, "diaper")].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// "54 min", "1 h 34", "2 h": a sleep's length at the end of its row.
    static func shortDuration(_ s: TimeInterval) -> String {
        let m = max(0, Int(s / 60))
        if m < 60 { return "\(m) min" }
        return m % 60 == 0 ? "\(m / 60) h" : "\(m / 60) h \(m % 60)"
    }
}

/// The feed's two sections: a heading in the Settings section style (the summary quiet on its right), then a frosted card with hairline
/// dividers. A row: its icon in a circle (dashed for what is coming up), the title, the detail, a third line for who logged it and the
/// note, and a sleep's length on the right.
struct TodayTimelineView: View {
    @Bindable var store: AppStore
    var open: (TodayTimeline.Entry) -> Void = { _ in }

    var body: some View {
        let sections = TodayTimeline.sections(events: store.events, plan: store.plan, now: store.now, calendar: store.calendar, baby: store.ref,
                                              feeds: store.feedPredictions, account: store.familyAccount())
        let palette: RingPalette = store.home.isNight ? .night : .day
        VStack(alignment: .leading, spacing: 18) {
            ForEach(sections) { section in
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(section.title).textCase(.uppercase).font(Theme.ui(13, weight: .semibold)).foregroundStyle(Theme.textDim)
                            .accessibilityAddTraits(.isHeader).accessibilityIdentifier("timeline.heading.\(section.id.rawValue)")
                        Spacer(minLength: 8)
                        if let summary = section.summary {
                            Text(summary).font(Theme.ui(13)).foregroundStyle(Theme.textDim).lineLimit(1).minimumScaleFactor(0.8)
                                .accessibilityIdentifier("timeline.summary")
                        }
                    }
                    .padding(.horizontal, 6)
                    VStack(spacing: 0) {
                        ForEach(Array(section.entries.enumerated()), id: \.element.id) { i, r in
                            if i > 0 { Rectangle().fill(Theme.line).frame(height: 0.5) }
                            row(r, palette: palette)
                        }
                    }
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(Theme.line, lineWidth: 0.5))
                    .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                }
                .accessibilityElement(children: .contain).accessibilityIdentifier("timeline.section.\(section.id.rawValue)")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain).accessibilityIdentifier("todayTimeline")   // keeps each row's own id
    }

    /// A logged row opens its editor; one coming up is plain (not a dimmed, disabled button).
    @ViewBuilder private func row(_ r: TodayTimeline.Entry, palette: RingPalette) -> some View {
        if r.eventIDs.isEmpty {
            rowContent(r, palette: palette)
                .accessibilityElement(children: .combine)
                .accessibilityLabel(label(r))
                .accessibilityIdentifier("timeline.\(r.id)")
        } else {
            Button { open(r) } label: { rowContent(r, palette: palette) }
                .buttonStyle(.plain)
                .accessibilityElement(children: .combine)
                .accessibilityLabel(label(r))
                .accessibilityIdentifier("timeline.\(r.id)")
        }
    }

    private func label(_ r: TodayTimeline.Entry) -> Text {
        r.spoken.map { Text($0) } ?? Text([r.title, r.detail, r.trailing, r.footnote].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ", "))
    }

    private func rowContent(_ r: TodayTimeline.Entry, palette: RingPalette) -> some View {
            HStack(alignment: .center, spacing: 12) {
                TimelineIcon(symbol: r.symbol, future: r.isFuture, palette: palette)
                VStack(alignment: .leading, spacing: 1) {
                    Text(r.title).font(Theme.ui(16, weight: .semibold)).foregroundStyle(Theme.text)
                    if !r.detail.isEmpty { Text(r.detail).font(Theme.ui(14)).foregroundStyle(Theme.textDim) }
                    if let f = r.footnote { Text(f).font(Theme.ui(13)).foregroundStyle(Theme.textDim.opacity(0.8)).lineLimit(2) }
                }
                Spacer(minLength: 8)
                if let t = r.trailing { Text(t).font(Theme.ui(14).monospacedDigit()).foregroundStyle(Theme.textDim) }
            }
            .padding(.horizontal, 14).padding(.vertical, 10).frame(minHeight: 56).contentShape(Rectangle())
    }
}

/// A row's icon: the ring's glyph for a feed or a diaper, a symbol for the rest, in a 36 pt circle; dashed and tinted for what is
/// coming up, on a dark disc for what happened.
private struct TimelineIcon: View {
    let symbol: TodayTimeline.Entry.Symbol
    let future: Bool
    let palette: RingPalette

    private var tint: Color {
        switch symbol {
        case .glyph(let k): k.isFeed ? palette.mint : palette.diaper
        case .sleep: palette.lavender
        case .bedtime: palette.sunset
        case .decision: Theme.text
        case .wake: palette.sunInk
        }
    }

    var body: some View {
        ZStack {
            if future {
                Circle().strokeBorder(tint.opacity(0.8), style: StrokeStyle(lineWidth: 1.2, dash: [2.5, 2.5]))
            } else {
                Circle().fill(Color.black.opacity(0.22))
            }
            switch symbol {
            case .glyph(let k): RingEntryGlyph(kind: k, palette: palette, size: 30, outline: false).opacity(future ? 0.9 : 1)
            case .sleep: Image(systemName: "moon").font(.system(size: 15, weight: .medium)).foregroundStyle(tint)
            case .bedtime: Image(systemName: "sunset").font(.system(size: 14, weight: .medium)).foregroundStyle(tint)
            case .decision: Image(systemName: "questionmark.circle").font(.system(size: 16)).foregroundStyle(tint)
            case .wake: Image(systemName: "sun.max").font(.system(size: 15, weight: .medium)).foregroundStyle(tint)
            }
        }
        .frame(width: 36, height: 36)
        .accessibilityHidden(true)
    }
}
