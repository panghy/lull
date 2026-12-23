import SwiftUI

// MARK: The iPad's larger ring popovers (revised Option A, iPad): sizes

enum PadPopover {
    enum Kind { case group, nap, editor, card }
    /// The popovers' backing: the page's dark colour, a little translucent, over the system glass.
    static var background: some ShapeStyle { Theme.bg.opacity(0.9) }
    /// 440 to 500 points wide; the height follows the content, up to the screen, so nothing is cut short.
    static func width(_ k: Kind) -> CGFloat {
        switch k {
        case .group: 480
        case .nap: 500
        case .editor: 440
        case .card: 480
        }
    }
}

extension RingText {
    /// "10:45 – 11:10 AM", "11:00 AM – 12:30 PM": a span with spaces round the dash, the day part said once when both ends share it.
    static func spacedRange(_ a: Date, _ b: Date, calendar: Calendar) -> String {
        let za = Fmt.zoneClock(a, calendar: calendar), zb = Fmt.zoneClock(b, calendar: calendar)
        return "\(za.suffix == zb.suffix ? za.main : za.text) – \(zb.text)"
    }
}

// MARK: A past nap

/// A sleep that has ended, in full: its planned and actual times, when it began and ended against the plan, its stirs, and the planner's
/// reason. Nil for the sleep in progress (it has its own card).
struct PadNapDetail: Equatable {
    var sleepID: String
    var title: String
    var subtitle: String
    var lines: [RingCardLine]
    var why: String?
    var askText: String

    init?(sleep s: EventDTO, events: [EventDTO], plan: PlanDTO?, isNight: Bool, calendar: Calendar) {
        guard let end = s.end else { return nil }
        func time(_ d: Date) -> String { RingText.time(d, calendar: calendar) }
        func span(_ a: Date, _ b: Date) -> String { "\(RingText.spacedRange(a, b, calendar: calendar)) · \(HomeModel.durationText(b.timeIntervalSince(a)))" }
        let number = PadNapDetail.napNumber(of: s, events: events, plan: plan, calendar: calendar)
        sleepID = s.id
        title = isNight ? "Night sleep" : (number.map { "Nap \($0)" } ?? "Nap")
        subtitle = ([span(s.start, end)] + [s.text("location")].compactMap { $0 }).joined(separator: " · ")

        var lines: [RingCardLine] = []
        // the row it was planned with (kept on the sleep by the server), else today's plan's row for it
        let row = s.plannedRow ?? plan.flatMap { HomeModel.row(for: s, rows: $0.rows) }
        let g = row?.gradient
        let plannedStart = row.map { g?.idealDown ?? $0.likely }
        if let ps = plannedStart, let pe = g?.shouldWakeBy { lines.append(RingCardLine(label: "Planned", value: span(ps, pe))) }
        // Actual is worth a line only beside Planned: alone it repeats the subtitle
        if !lines.isEmpty { lines.append(RingCardLine(label: "Actual", value: span(s.start, end))) }
        func minutes(_ a: Date, _ b: Date) -> Int { Int((b.timeIntervalSince(a) / 60).rounded()) }
        if let ps = plannedStart {
            let d = minutes(ps, s.start)
            var v = d == 0 ? "on the plan" : (d > 0 ? "\(d) min after the plan" : "\(-d) min before the plan")
            if let o = g?.cueFrom, let c = g?.mustDownBy {
                let window = RingText.spacedRange(o, c, calendar: calendar)
                v += s.start < o ? ", before the window (\(window))" : (s.start > c ? ", after the window (\(window))" : ", in the window (\(window))")
            }
            lines.append(RingCardLine(label: "Fell asleep", value: v))
        }
        if let pe = g?.shouldWakeBy {
            let d = minutes(pe, end)
            var v = d == 0 ? "as planned" : (d > 0 ? "\(d) min later than planned" : "\(-d) min earlier than planned")
            if let must = g?.mustWakeBy { v += end <= must ? ", before the must-wake time of \(time(must))" : ", after the must-wake time of \(time(must))" }
            lines.append(RingCardLine(label: "Woke up", value: v))
        }
        // the stirs during it
        for st in events.filter({ $0.type == EventKind.stir && !$0.deleted && $0.start >= s.start && $0.start <= end }).sorted(by: { $0.start < $1.start }) {
            let level = st.text("level")
            let words = StirDetail.plainWords(st.payload["details"], level: level)
            // "Crying · eyes open": the level, then the details it does not already say
            let said = [(level ?? "stirring").capitalized, words.isEmpty ? nil : words].compactMap { $0 }.joined(separator: " · ")
            lines.append(RingCardLine(label: "Stirred", value: "\(time(st.start)), \(said)"))
        }
        self.lines = lines
        let w = row?.why?.trimmingCharacters(in: .whitespacesAndNewlines)
        why = w?.isEmpty == false ? w : nil
        askText = "About \(title.prefix(1).lowercased() + title.dropFirst()) (\(RingText.spacedRange(s.start, end, calendar: calendar)), \(HomeModel.durationText(end.timeIntervalSince(s.start)))): "
    }

    /// Which nap of its day this is: day sleeps (not the night's) that began on the same day, by start.
    static func napNumber(of s: EventDTO, events: [EventDTO], plan: PlanDTO?, calendar: Calendar) -> Int? {
        let naps = events.filter { $0.type == EventKind.sleep && !$0.deleted && calendar.isDate($0.start, inSameDayAs: s.start)
            && !HomeModel.isNightSleep($0, plan: plan, events: events, calendar: calendar) }.sorted { $0.start < $1.start }
        return naps.firstIndex { $0.id == s.id }.map { $0 + 1 }
    }
}

// MARK: A group

/// The entries behind a "…" marker, in full: a title, the span with its context ("after nap 2", "night waking"), and each entry's detail.
struct PadEntryGroup: Equatable {
    struct Row: Equatable {
        var id: String; var heading: String; var time: String; var detail: String; var kind: DayRingModel.Entry.Kind
        var note: String? = nil
        var loggedBy: String? = nil
    }
    var title: String
    var subtitle: String
    var rows: [Row]

    init(entries: [EventDTO], events: [EventDTO], isNight: Bool, calendar: Calendar, plan: PlanDTO? = nil, account: AccountDTO? = nil, unit: VolumeUnit = .ml) {
        let es = entries.sorted { $0.start < $1.start }
        title = es.count == 1 ? "1 entry" : "\(es.count) entries"
        let first = es.first?.start ?? Date(), last = es.last?.start ?? first
        let context: String
        if isNight { context = "night waking" }
        else if let nap = events.filter({ $0.type == EventKind.sleep && !$0.deleted && ($0.end ?? .distantFuture) <= first
                    && calendar.isDate($0.start, inSameDayAs: first) && !HomeModel.isNightSleep($0, plan: plan, events: events, calendar: calendar) })
                    .max(by: { $0.start < $1.start }),
                let n = PadNapDetail.napNumber(of: nap, events: events, plan: plan, calendar: calendar) { context = "after nap \(n)" }
        else { context = "before the first nap" }
        subtitle = "\(RingText.spacedRange(first, last, calendar: calendar)) · \(context)"
        rows = es.compactMap { e in
            guard let entry = DayRingModel.Entry(event: e, events: events) else { return nil }
            return Row(id: e.id, heading: PadEntryGroup.heading(entry), time: RingText.time(e.start, calendar: calendar),
                       detail: PadEntryGroup.detail(entry, event: e, unit: unit), kind: entry.kind,
                       note: EventText.note(e), loggedBy: LoggedBy.text(memberId: e.memberId, account: account))
        }
    }

    static func heading(_ e: DayRingModel.Entry) -> String {
        if case .diaper(let k) = e.kind { return "Diaper · \(RingEntryText.diaperWords(k))" }
        return RingEntryText.title(e)
    }

    /// "60 ml formula. Offered 90 ml, took 60 ml.", "Left, 14 min.": whole sentences, nothing made up (a diaper's kind is in its heading).
    static func detail(_ e: DayRingModel.Entry, event: EventDTO, unit: VolumeUnit = .ml) -> String {
        var sentences: [String] = []
        switch e.kind {
        case .bottle(let ml, let milk):
            let first = [ml.map { unit.format($0) }, milk.map { $0.replacingOccurrences(of: "_", with: " ") }].compactMap { $0 }.joined(separator: " ")
            if !first.isEmpty { sentences.append(first) }
            if let o = event.payload["offeredMl"]?.doubleValue, let t = event.payload["takenMl"]?.doubleValue, o > t {
                sentences.append("Offered \(unit.format(o)), took \(unit.format(t))")
            }
        case .breast(let sides, let minutes):
            let s = [sides.isEmpty ? nil : sides.joined(separator: " and ").capitalized, minutes.map { "\($0) min" }].compactMap { $0 }.joined(separator: ", ")
            if !s.isEmpty { sentences.append(s) }
        case .diaper:
            break   // the heading says it ("Diaper · wet and dirty"); the line is for notes
        case .stir(let details, _):
            let words = StirDetail.plainWords(.array(details.map { .string($0) }))
            if !words.isEmpty { sentences.append(words.prefix(1).uppercased() + words.dropFirst()) }
        }
        return sentences.map { $0 + "." }.joined(separator: " ")
    }
}

// MARK: Views

/// The popover's head: a title in the display face, a line under it, and a close button.
private struct PadPopoverHeader: View {
    let title: String
    let subtitle: String
    var onClose: () -> Void
    var body: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(Theme.display(22, weight: .semibold)).foregroundStyle(Theme.text).accessibilityAddTraits(.isHeader)
                Text(subtitle).font(Theme.ui(13)).foregroundStyle(Theme.textDim)
            }
            Spacer()
            Button { onClose() } label: {
                Image(systemName: "xmark").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.textDim)
                    .frame(width: 30, height: 30).background(Circle().fill(Theme.card))
            }
            .buttonStyle(.plain).frame(minWidth: 44, minHeight: 44).accessibilityLabel("Close").accessibilityIdentifier("padPopover.close")
        }
    }
}

/// A "…" group on the iPad: each entry with its full detail and an Edit button (the row opens it too).
struct PadEntryGroupPopover: View {
    let group: PadEntryGroup
    var palette: RingPalette = .day
    /// Back asleep at the bottom, when one of the entries is a stir he can still settle from.
    var onBackAsleep: (() -> Void)? = nil
    var onEdit: (String) -> Void
    var onClose: () -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                PadPopoverHeader(title: group.title, subtitle: group.subtitle, onClose: onClose)
                ForEach(group.rows, id: \.id) { r in
                    HStack(alignment: .top, spacing: 12) {
                        RingEntryGlyph(kind: r.kind, palette: palette, size: 26)
                        VStack(alignment: .leading, spacing: 4) {
                            (Text(r.heading).font(Theme.ui(15, weight: .semibold)) + Text("  " + r.time).font(Theme.ui(14)))
                                .foregroundStyle(Theme.text)
                            if !r.detail.isEmpty {
                                Text(r.detail).font(Theme.ui(14)).foregroundStyle(Theme.textDim).fixedSize(horizontal: false, vertical: true)
                            }
                            if let n = r.note {
                                Text(n).font(Theme.ui(14).italic()).foregroundStyle(Theme.text.opacity(0.85)).fixedSize(horizontal: false, vertical: true)
                                    .accessibilityLabel("Note: \(n)")
                            }
                            if let by = r.loggedBy { Text(by).font(Theme.ui(12)).foregroundStyle(Theme.textDim).accessibilityLabel(LoggedBy.spoken(by)) }
                        }
                        Spacer(minLength: 8)
                        Button("Edit") { onEdit(r.id) }
                            .font(Theme.ui(14, weight: .semibold)).foregroundStyle(Theme.sand)
                            .padding(.horizontal, 14).frame(minHeight: 36).background(Capsule().fill(Theme.card))
                            .frame(minHeight: 44).accessibilityIdentifier("padGroup.edit")
                    }
                    .contentShape(Rectangle())
                    .onTapGesture { onEdit(r.id) }
                    .accessibilityElement(children: .combine)
                    .accessibilityAction(named: "Edit") { onEdit(r.id) }
                    .accessibilityIdentifier("padGroup.row")
                }
                if let onBackAsleep {
                    Button("Back asleep", action: onBackAsleep).buttonStyle(BigButtonStyle(height: 48)).accessibilityIdentifier("padGroup.backAsleep")
                }
            }
            .padding(20)
        }
        .frame(width: PadPopover.width(.group))
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityIdentifier("padGroup")
    }
}

/// A past nap on the iPad: planned against actual, its stirs, the planner's reason, and Edit nap / Ask about this nap.
struct PadNapPopover: View {
    let nap: PadNapDetail
    var onEdit: () -> Void
    var onAsk: (String) -> Void
    var onClose: () -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                PadPopoverHeader(title: nap.title, subtitle: nap.subtitle, onClose: onClose)
                if !nap.lines.isEmpty {
                Grid(alignment: .topLeading, horizontalSpacing: 14, verticalSpacing: 10) {
                    ForEach(Array(nap.lines.enumerated()), id: \.offset) { _, line in
                        GridRow {
                            Text(line.label).font(Theme.ui(14)).foregroundStyle(Theme.textDim)
                            Text(line.value).font(Theme.ui(14, weight: .medium)).foregroundStyle(Theme.text).fixedSize(horizontal: false, vertical: true)
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
                .accessibilityIdentifier("padNap.lines")
                }
                if let why = nap.why {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("WHY THIS NAP").font(Theme.ui(11, weight: .semibold)).tracking(0.6).foregroundStyle(Theme.lavender)
                            .accessibilityLabel("Why this nap")
                        Text(why).font(Theme.ui(14)).foregroundStyle(Theme.text).fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(14).frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Theme.lavender.opacity(0.14)))
                    .accessibilityElement(children: .combine).accessibilityIdentifier("padNap.why")
                }
                HStack(spacing: 12) {
                    Button("Edit nap") { onEdit() }.buttonStyle(BigButtonStyle(filled: false)).accessibilityIdentifier("padNap.edit")
                    Button { onAsk(nap.askText) } label: { Label("Ask about this nap", systemImage: "bubble.left") }
                        .buttonStyle(BigButtonStyle(tint: Theme.sand)).accessibilityIdentifier("padNap.ask")
                }
            }
            .padding(20)
        }
        .frame(width: PadPopover.width(.nap))
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityIdentifier("padNap")
    }
}

/// A feed group opened from the Today timeline (a form sheet): the iPad's full-detail list (or the iPhone's), each row opening its editor
/// here, over the list.
struct TimelineEntriesSheet: View {
    @Bindable var store: AppStore
    let ids: [String]
    var padDetail: Bool
    @Environment(\.dismiss) private var dismiss
    @State private var editing: EventDTO?

    var body: some View {
        Group {
            if padDetail {
                PadEntryGroupPopover(group: PadEntryGroup(entries: store.events.filter { ids.contains($0.id) && !$0.deleted }, events: store.events,
                                                          isNight: store.home.isNight, calendar: store.calendar, plan: store.plan, account: store.familyAccount(), unit: store.volumeUnit),
                                     palette: store.home.isNight ? .night : .day,
                                     onEdit: { id in editing = store.events.first { $0.id == id } }, onClose: { dismiss() })
            } else {
                RingEntriesPopover(store: store, ids: ids, width: 360, palette: store.home.isNight ? .night : .day) { editing = $0 }
            }
        }
        .sheet(item: $editing) { e in EventEditor(store: store, event: e).formSheet() }
    }
}
