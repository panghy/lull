import SwiftUI

/// What History shows: one day, picked on the week row (or the calendar). It opens on today.
@Observable final class HistorySelection {
    var day: Date
    var weekStart: Date
    init(today: Date, calendar: Calendar) {
        day = calendar.startOfDay(for: today)
        weekStart = HistoryWeek.start(of: today, calendar: calendar)
    }
    /// Picks `d` and shows its week.
    func select(_ d: Date, calendar: Calendar) {
        day = calendar.startOfDay(for: d)
        weekStart = HistoryWeek.start(of: d, calendar: calendar)
    }
    /// The arrows and the swipe: the week before or after, on the same weekday (today at the latest).
    func move(weeks: Int, today: Date, calendar: Calendar) {
        if weeks > 0 && !HistoryWeek.canGoForward(weekStart, today: today, calendar: calendar) { return }
        let moved = calendar.date(byAdding: .weekOfYear, value: weeks, to: day) ?? day
        select(min(moved, calendar.startOfDay(for: today)), calendar: calendar)
    }
    /// The swipe on the list: the day before or after (today at the latest). False when the day did not change.
    @discardableResult func move(days: Int, today: Date = Date(), calendar: Calendar = .current) -> Bool {
        let last = calendar.startOfDay(for: today)
        let moved = calendar.date(byAdding: .day, value: days, to: day) ?? day
        let target = calendar.startOfDay(for: min(moved, last))
        guard target != day else { return false }
        select(target, calendar: calendar)
        return true
    }
}

/// A swipe on the day list: right is the day before, left the day after. Short, vertical and diagonal drags are not swipes.
enum HistoryDaySwipe {
    static func delta(translation t: CGSize) -> Int? {
        guard abs(t.width) > 48, abs(t.width) > abs(t.height) * 1.5 else { return nil }
        return t.width > 0 ? -1 : 1
    }
}

enum HistoryID {
    static func day(_ d: Date, calendar: Calendar) -> String { HistoryWeek.format("yyyy-MM-dd", d, calendar) }
}

/// The week label, ‹ › and the calendar button, over the frosted row of seven day chips. The row swipes to other weeks.
struct HistoryWeekRow<CalendarContent: View>: View {
    @Bindable var selection: HistorySelection
    let today: Date
    let calendar: Calendar
    let marked: Set<Date>
    @Binding var showCalendar: Bool
    /// On the iPad the calendar is a 380 pt popover on its button; on the iPhone the page shows it as a sheet.
    let calendarIsPopover: Bool
    @ViewBuilder let calendarContent: () -> CalendarContent
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    /// LUL-141: allow the week range ("29 Nov – 5 Dec") to wrap up to 2 lines at AX sizes instead of truncating ("29 No…");
    /// keep the 1-line layout at non-AX sizes.
    static func weekLabelLineLimit(for size: DynamicTypeSize) -> Int {
        size.isAccessibilitySize ? 2 : 1
    }

    var body: some View {
        let lineLimit = Self.weekLabelLineLimit(for: dynamicTypeSize)
        VStack(spacing: 10) {
            HStack(spacing: 8) {
                Text(HistoryWeek.label(selection.weekStart, calendar: calendar))
                    .font(Theme.ui(15, weight: .semibold)).foregroundStyle(Theme.text)
                    .lineLimit(lineLimit)
                    .minimumScaleFactor(dynamicTypeSize.isAccessibilitySize ? 0.45 : 0.6)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .layoutProbe("weekLabel")
                    .accessibilityIdentifier("weekLabel")
                Spacer(minLength: 4)
                roundButton("chevron.left", label: "Previous week", id: "weekPrev") { move(-1) }
                let forward = HistoryWeek.canGoForward(selection.weekStart, today: today, calendar: calendar)
                roundButton("chevron.right", label: "Next week", id: "weekNext") { move(1) }
                    .disabled(!forward).opacity(forward ? 1 : 0.35)
                roundButton("calendar", label: "Go to a day", id: "weekCalendar") { showCalendar = true }
                    .popover(isPresented: Binding(get: { showCalendar && calendarIsPopover }, set: { showCalendar = $0 }), arrowEdge: .top) {
                        calendarContent().frame(width: 380).presentationCompactAdaptation(.popover)
                    }
            }
            HStack(spacing: 4) {
                ForEach(Array(zip(HistoryWeek.days(from: selection.weekStart, calendar: calendar),
                                  HistoryWeek.letters(from: selection.weekStart, calendar: calendar))), id: \.0) { d, letter in
                    chip(d, letter: letter)
                }
            }
            .padding(6)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).stroke(Theme.line.opacity(0.6), lineWidth: 0.5))
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 24).onEnded { g in
                guard abs(g.translation.width) > abs(g.translation.height), abs(g.translation.width) > 40 else { return }
                move(g.translation.width > 0 ? -1 : 1)
            })
            .accessibilityElement(children: .contain).accessibilityIdentifier("weekRow")
        }
    }

    private func move(_ weeks: Int) {
        Haptics.tap()
        withAnimation(.snappy) { selection.move(weeks: weeks, today: today, calendar: calendar) }
    }

    /// The week strip is as wide as the screen: its letters and numbers grow with the text up to the ring's limit.
    private func chip(_ d: Date, letter: String) -> some View {
        let picked = calendar.isDate(d, inSameDayAs: selection.day)
        let isToday = calendar.isDate(d, inSameDayAs: today)
        let future = d > calendar.startOfDay(for: today)
        let has = marked.contains(d)
        return Button {
            Haptics.tap(); withAnimation(.snappy) { selection.select(d, calendar: calendar) }
        } label: {
            VStack(spacing: 3) {
                Text(letter).font(Theme.ui(11, weight: .semibold))
                    .foregroundStyle(picked ? Theme.onAccent.opacity(0.8) : Theme.textDim)
                Text("\(calendar.component(.day, from: d))").font(Theme.ui(19, weight: .semibold).monospacedDigit())
                    .foregroundStyle(picked ? Theme.onAccent : (isToday ? Theme.sun : Theme.text))
                Circle().fill(picked ? Theme.onAccent : Theme.textDim).frame(width: 4, height: 4).opacity(has ? 1 : 0)
            }
            .dynamicTypeSize(...Theme.ringTypeLimit)
            .frame(maxWidth: .infinity, minHeight: 58)
            .background {
                if picked {
                    RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Theme.sun.opacity(0.85))
                        .glassEffect(.regular.tint(Theme.sun.opacity(0.5)), in: .rect(cornerRadius: 16))
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(future).opacity(future ? 0.35 : 1)
        .accessibilityLabel(HistoryDay.title(d, calendar: calendar) + (isToday ? ", today" : "") + (has ? ", has entries" : ""))
        .accessibilityAddTraits(picked ? .isSelected : [])
        .accessibilityIdentifier("dayChip.\(HistoryID.day(d, calendar: calendar))")
    }

    private func roundButton(_ icon: String, label: String, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: 15, weight: .semibold)).frame(width: 36, height: 36)
        }
        .buttonStyle(.glass).buttonBorderShape(.circle).foregroundStyle(Theme.text)
        .accessibilityLabel(label).accessibilityIdentifier(id)
    }
}

/// "Saturday 12 December" and what the day holds.
struct HistoryDayHeading: View {
    let day: Date
    let events: [EventDTO]
    /// Every event, so a night that began the evening before is seen.
    let allEvents: [EventDTO]
    let plan: PlanDTO?
    let calendar: Calendar
    /// LUL-34: the family's unit, for the day's bottle total.
    var unit: VolumeUnit = .ml
    /// Current clock time so open free-tier sleeps follow Rule B in the day summary.
    var now: Date? = nil
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline) { title; Spacer(minLength: 8); counts(wraps: false) }
            VStack(alignment: .leading, spacing: 2) { title; counts(wraps: true) }
        }
    }
    private var title: some View {
        Text(HistoryDay.title(day, calendar: calendar)).font(Theme.ui(17, weight: .semibold)).foregroundStyle(Theme.text)
            .accessibilityIdentifier("dayTitle")
    }
    /// One line beside the title when it fits; otherwise under it, wrapping to at most two lines.
    @ViewBuilder private func counts(wraps: Bool) -> some View {
        let text = Text(HistoryDay.counts(events, day: day, allEvents: allEvents, plan: plan, calendar: calendar, unit: unit, now: now)).font(Theme.ui(13)).foregroundStyle(Theme.textDim)
        if wraps {
            text.lineLimit(Theme.stacksRows(dynamicTypeSize) ? nil : 2).fixedSize(horizontal: false, vertical: true).accessibilityIdentifier("dayCounts")
        } else {
            text.oneLine().accessibilityIdentifier("dayCounts")
        }
    }
}

/// A day without entries: say so, and offer to add one on that day.
struct HistoryEmptyDay: View {
    let day: Date
    let calendar: Calendar
    let add: () -> Void
    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "calendar.badge.exclamationmark").font(.system(size: 24)).foregroundStyle(Theme.textDim)
                .frame(width: 56, height: 56).background(Circle().fill(Theme.cardHi))
            Text("Nothing logged this day").font(Theme.ui(17, weight: .semibold)).foregroundStyle(Theme.text)
                .accessibilityIdentifier("emptyDay")
            Text("If you forgot something, you can still add it. It goes in at the time you pick.")
                .font(Theme.ui(14)).foregroundStyle(Theme.textDim).multilineTextAlignment(.center)
            Button(action: add) {
                Label(HistoryDay.addTitle(day, calendar: calendar), systemImage: "plus").font(Theme.ui(15, weight: .semibold))
                    .padding(.horizontal, 6).frame(minHeight: 36)
            }
            .buttonStyle(.glass).foregroundStyle(Theme.text).accessibilityIdentifier("addForDay")
        }
        .padding(.vertical, 24).padding(.horizontal, 16).frame(maxWidth: .infinity)
    }
}

/// "Go to a day": a month grid. A dot marks a day with entries, a ring today, the picked day is filled; days to come are dimmed.
struct HistoryCalendar: View {
    let selected: Date
    let today: Date
    let calendar: Calendar
    let marked: Set<Date>
    /// The first day with an entry: nothing is marked before it.
    let firstEntry: Date?
    let pick: (Date) -> Void
    @State private var month: Date

    init(selected: Date, today: Date, calendar: Calendar, marked: Set<Date>, firstEntry: Date?, pick: @escaping (Date) -> Void) {
        self.selected = selected; self.today = today; self.calendar = calendar; self.marked = marked; self.firstEntry = firstEntry; self.pick = pick
        _month = State(initialValue: selected)
    }

    private var canGoForward: Bool {
        HistoryMonth.shifted(month, months: 1, calendar: calendar) <= calendar.startOfDay(for: today)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Go to a day").font(Theme.display(26, weight: .medium)).foregroundStyle(Theme.text)
            HStack {
                arrow("chevron.left", "Previous month", "calPrev") { month = HistoryMonth.shifted(month, months: -1, calendar: calendar) }
                Spacer()
                Text(HistoryMonth.title(month, calendar: calendar)).font(Theme.ui(17, weight: .semibold)).foregroundStyle(Theme.text)
                    .lineLimit(1).minimumScaleFactor(0.5)   // shrunk, not cut ("December 20…"), between the arrows at the large sizes
                    .accessibilityIdentifier("calTitle")
                Spacer()
                arrow("chevron.right", "Next month", "calNext") { month = HistoryMonth.shifted(month, months: 1, calendar: calendar) }
                    .disabled(!canGoForward).opacity(canGoForward ? 1 : 0.35)
            }
            let cols = Array(repeating: GridItem(.flexible(), spacing: 2), count: 7)
            LazyVGrid(columns: cols, spacing: 6) {
                ForEach(Array(HistoryWeek.letters(from: HistoryWeek.start(of: month, calendar: calendar), calendar: calendar).enumerated()), id: \.offset) { _, l in
                    Text(l).font(Theme.ui(12, weight: .semibold)).foregroundStyle(Theme.textDim)
                }
                ForEach(HistoryMonth.grid(for: month, calendar: calendar), id: \.date) { cell(for: $0) }
            }
            HStack(spacing: 6) {
                Circle().fill(Theme.sun).frame(width: 5, height: 5)
                Text(footnote).font(Theme.ui(13)).foregroundStyle(Theme.textDim)
            }
        }
        .padding(20)
    }

    private var footnote: String {
        guard let f = firstEntry else { return "days with entries" }
        return "days with entries · Lull started on \(HistoryWeek.format("d MMMM", f, calendar))"
    }

    private func cell(for c: HistoryMonth.Cell) -> some View {
        let d = c.date
        let future = d > calendar.startOfDay(for: today)
        let picked = calendar.isDate(d, inSameDayAs: selected)
        let isToday = calendar.isDate(d, inSameDayAs: today)
        let has = marked.contains(d)
        return Button { Haptics.tap(); pick(d) } label: {
            VStack(spacing: 2) {
                Text("\(calendar.component(.day, from: d))").font(Theme.ui(17, weight: picked || isToday ? .semibold : .regular).monospacedDigit())
                    .foregroundStyle(picked ? Theme.onAccent : (c.inMonth && !future ? Theme.text : Theme.textDim.opacity(0.6)))
                Circle().fill(picked ? Theme.onAccent : Theme.sun).frame(width: 4, height: 4).opacity(has ? 1 : 0)
            }
            .frame(maxWidth: .infinity, minHeight: 42)
            .background {
                if picked { Capsule().fill(Theme.sun) }
                else if isToday { Capsule().stroke(Theme.sun, lineWidth: 1.5) }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).disabled(future)
        .accessibilityLabel(HistoryDay.title(d, calendar: calendar) + (isToday ? ", today" : "") + (has ? ", has entries" : ""))
        .accessibilityAddTraits(picked ? .isSelected : [])
        .accessibilityIdentifier("calDay.\(HistoryID.day(d, calendar: calendar))")
    }

    private func arrow(_ icon: String, _ label: String, _ id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: icon).font(.system(size: 15, weight: .semibold)).frame(width: 36, height: 36) }
            .buttonStyle(.glass).buttonBorderShape(.circle).foregroundStyle(Theme.text).accessibilityLabel(label).accessibilityIdentifier(id)
    }
}

/// A History row, as in the mock: the time, the ring's glyph (bottle, drop, diaper with its marks; a moon for a sleep), the title over
/// the detail, and a sleep's duration on the right. `title` replaces the event's own (the sleep still going since last evening).
struct HistoryRow: View {
    let event: EventDTO
    let baby: BabyRef
    let now: Date
    let calendar: Calendar
    let palette: RingPalette
    var title: String?
    var detail: String?
    /// LUL-34: the family's unit, for a bottle's amount.
    var unit: VolumeUnit = .ml
    /// Who logged it when it was someone else ("Sam"), small on the right; nil for your own entries or when not known.
    var loggedBy: String? = nil

    @Environment(\.dynamicTypeSize) private var type
    /// The time column grows with the text, so "12:05 PM" is not cut.
    @ScaledMetric(relativeTo: .footnote) private var timeWidth = 60.0

    private var timeText: some View {
        let raw = HistoryRowText.time(event, calendar: calendar)
        return Text(Fmt.keepingTimesTogether(raw)).font(Theme.ui(13).monospacedDigit()).foregroundStyle(Theme.textDim).oneLine().minimumScaleFactor(0.8)
            .accessibilityLabel(raw)
    }

    private var textBlock: some View {
        VStack(alignment: .leading, spacing: 2) {
            let t = title ?? EventText.title(event, baby: baby)
            Text(Fmt.keepingTimesTogether(Fmt.keepingAmountsTogether(t))).font(Theme.ui(16, weight: .medium)).foregroundStyle(Theme.text)
                .accessibilityLabel(t)
            let d = detail ?? HistoryRowText.detail(event, baby: baby, calendar: calendar, unit: unit)
            if !d.isEmpty {
                Text(Fmt.keepingTimesTogether(Fmt.keepingAmountsTogether(d))).font(Theme.ui(13)).foregroundStyle(Theme.textDim).oneLine().minimumScaleFactor(0.85)
                    .accessibilityLabel(d)
            }
            if let a = HistoryRowText.autoEndedNote(event) {
                Text(Fmt.keepingTimesTogether(a)).font(Theme.ui(12)).foregroundStyle(Theme.sand).fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel(a).accessibilityIdentifier("history.autoEnded")
            }
            // the note, on one line
            if let n = EventText.note(event) {
                Text(n).font(Theme.ui(13).italic()).foregroundStyle(Theme.text.opacity(0.8)).oneLine().truncationMode(.tail)
                    .accessibilityLabel("Note: \(n)")
            }
        }
    }

    private func trailing(_ alignment: HorizontalAlignment) -> some View {
        VStack(alignment: alignment, spacing: 2) {
            if let dur = HistoryRowText.duration(event, now: now) {
                Text(Fmt.keepingAmountsTogether(dur)).font(Theme.ui(14).monospacedDigit()).foregroundStyle(Theme.textDim)
                    .accessibilityLabel(dur)
            }
            if let loggedBy { Text(loggedBy).font(Theme.ui(12)).foregroundStyle(Theme.textDim).oneLine().accessibilityLabel(LoggedBy.spoken(loggedBy)) }
        }
    }

    var body: some View {
        Group {
            if Theme.stacksRows(type) {
                // from the accessibility sizes up the row is a column: the time and glyph, the text, then the length
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 10) { glyph.frame(width: 24, height: 24); timeText }
                    textBlock
                    trailing(.leading)
                }.frame(maxWidth: .infinity, alignment: .leading)
            } else {
                HStack(spacing: 10) {
                    timeText.frame(width: timeWidth, alignment: .leading)
                    glyph.frame(width: 24, height: 24)
                    textBlock
                    Spacer(minLength: 4)
                    trailing(.trailing)
                }
            }
        }
        .contentShape(Rectangle())
    }

    @ViewBuilder private var glyph: some View {
        if let entry = DayRingModel.Entry(event: event) {
            RingEntryGlyph(kind: entry.kind, palette: palette, size: 24)
        } else {
            Image(systemName: EventText.icon(event)).font(.system(size: 17)).foregroundStyle(Theme.lavender).accessibilityHidden(true)
        }
    }
}
