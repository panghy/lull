import Foundation

/// The week row on History: seven days from the first day of the week, which the phone's region decides (`Calendar.firstWeekday`).
enum HistoryWeek {
    static func start(of day: Date, calendar: Calendar) -> Date {
        calendar.dateInterval(of: .weekOfYear, for: day)?.start ?? calendar.startOfDay(for: day)
    }
    /// The seven days of the week, each at its midnight (a day with a clock change is still one day).
    static func days(from start: Date, calendar: Calendar) -> [Date] {
        (0..<7).compactMap { calendar.date(byAdding: .day, value: $0, to: start) }.map { calendar.startOfDay(for: $0) }
    }
    static func shifted(_ start: Date, weeks: Int, calendar: Calendar) -> Date {
        Self.start(of: calendar.date(byAdding: .weekOfYear, value: weeks, to: start) ?? start, calendar: calendar)
    }
    /// › is off on the week that holds today: there is nothing after it.
    static func canGoForward(_ start: Date, today: Date, calendar: Calendar) -> Bool { start < Self.start(of: today, calendar: calendar) }

    /// The weekday letters over the chips, in the week's order.
    static func letters(from start: Date, calendar: Calendar) -> [String] {
        let symbols = english(calendar).veryShortStandaloneWeekdaySymbols ?? ["S", "M", "T", "W", "T", "F", "S"]
        return days(from: start, calendar: calendar).map { symbols[calendar.component(.weekday, from: $0) - 1] }
    }

    /// "7 – 13 December", "30 Nov – 6 Dec", "27 Dec 2026 – 2 Jan 2027".
    static func label(_ start: Date, calendar phone: Calendar) -> String {
        let calendar = english(phone).calendar!
        let end = calendar.date(byAdding: .day, value: 6, to: start) ?? start
        let sameYear = calendar.component(.year, from: start) == calendar.component(.year, from: end)
        if !sameYear { return "\(format("d MMM yyyy", start, phone)) – \(format("d MMM yyyy", end, phone))" }
        if calendar.component(.month, from: start) == calendar.component(.month, from: end) {
            return "\(format("d", start, phone)) – \(format("d MMMM", end, phone))"
        }
        return "\(format("d MMM", start, phone)) – \(format("d MMM", end, phone))"
    }

    /// The app is in English, with Gregorian dates whatever calendar the phone uses (a Buddhist year would read 2569); the copy
    /// keeps the phone's region (first weekday) and time zone.
    static func english(_ calendar: Calendar) -> DateFormatter {
        var g = Calendar(identifier: .gregorian)
        g.firstWeekday = calendar.firstWeekday; g.minimumDaysInFirstWeek = calendar.minimumDaysInFirstWeek; g.timeZone = calendar.timeZone
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.calendar = g; f.timeZone = calendar.timeZone; return f
    }
    static func format(_ pattern: String, _ d: Date, _ calendar: Calendar) -> String {
        let f = english(calendar); f.dateFormat = pattern; return f.string(from: d)
    }
}

/// The calendar sheet's month grid: whole weeks from the region's first weekday, the days of the months around it filling the edges.
enum HistoryMonth {
    struct Cell: Hashable { var date: Date; var inMonth: Bool }

    static func grid(for day: Date, calendar: Calendar) -> [Cell] {
        guard let month = calendar.dateInterval(of: .month, for: day) else { return [] }
        let first = HistoryWeek.start(of: month.start, calendar: calendar)
        let lastDay = calendar.date(byAdding: .day, value: -1, to: month.end) ?? month.start
        let last = HistoryWeek.start(of: lastDay, calendar: calendar)
        var cells: [Cell] = []
        var w = first
        while w <= last {
            for d in HistoryWeek.days(from: w, calendar: calendar) {
                cells.append(Cell(date: d, inMonth: calendar.isDate(d, equalTo: month.start, toGranularity: .month)))
            }
            w = HistoryWeek.shifted(w, weeks: 1, calendar: calendar)
        }
        return cells
    }
    static func title(_ day: Date, calendar: Calendar) -> String { HistoryWeek.format("MMMM yyyy", day, calendar) }
    static func shifted(_ day: Date, months: Int, calendar: Calendar) -> Date {
        let start = calendar.dateInterval(of: .month, for: day)?.start ?? day
        return calendar.date(byAdding: .month, value: months, to: start) ?? start
    }
}

/// One day of History: its entries (by the day each one started), newest first, and what they add up to.
enum HistoryDay {
    static func events(on day: Date, in events: [EventDTO], calendar: Calendar) -> [EventDTO] {
        events.filter { calendar.isDate($0.start, inSameDayAs: day) && !DecisionText.hidesInTimeline($0) }.sorted { $0.start > $1.start }
    }
    static func daysWithEntries(_ events: [EventDTO], calendar: Calendar) -> Set<Date> {
        Set(events.filter { !DecisionText.hidesInTimeline($0) }.map { calendar.startOfDay(for: $0.start) })
    }

    /// "2 naps · 1 night waking · 6 feeds (420 ml, 35 min) · 3 diapers": what the day holds, the kinds without any left out.
    /// `events` are the day's own entries (naps and feeds are counted from them); `allEvents` also holds the night before, so a night sleep
    /// that began last evening and ended after midnight on `day` is seen. A night waking is a night sleep that ENDED on `day` before the
    /// morning (as Home judges it: the plan's can-wake-from, else 5:00 AM) and is not the sleep the parent ended with Up for the day:
    /// the morning wake-up is not one, and a stir is not either. A sleep that ran into the night is a night, not a nap.
    static func counts(_ events: [EventDTO], day: Date, allEvents: [EventDTO], plan: PlanDTO?, calendar: Calendar, unit: VolumeUnit = .ml, now: Date? = nil) -> String {
        let live = events.filter { !$0.deleted }
        let context = allEvents.isEmpty ? live : allEvents
        let naps = live.filter { s in
            guard s.type == EventKind.sleep else { return false }
            if plan != nil {
                return !HomeModel.isNightSleep(s, plan: plan, events: context, now: now, calendar: calendar)
                    && !HomeModel.runsIntoTheNight(s, plan: plan, now: s.end ?? s.start, calendar: calendar)
            }
            return !NightSleepRule.isNight(s, in: context, now: now, calendar: calendar)
        }.count
        let wakings = nightWakings(on: day, in: allEvents, plan: plan, calendar: calendar)
        let diapers = live.filter { $0.type == EventKind.diaper }.count
        var parts: [String] = []
        func add(_ n: Int, _ one: String, _ many: String) { if n > 0 { parts.append("\(n) \(n == 1 ? one : many)") } }
        add(naps, "nap", "naps")
        add(wakings, "night waking", "night wakings")
        parts.append(contentsOf: feedSummary(live, day: day, calendar: calendar, unit: unit).map { [$0] } ?? [])
        add(diapers, "diaper", "diapers")
        return parts.joined(separator: " · ")
    }

    /// Full night wakings on `day`: finished night sleeps ending on it before the morning, minus the one each Up for the day ended
    /// (the last sleep that began before it, when it had ended by then: a later sleep between the two means that wake was a waking).
    static func nightWakings(on day: Date, in events: [EventDTO], plan: PlanDTO?, calendar: Calendar) -> Int {
        let sleeps = events.filter { $0.type == EventKind.sleep && !$0.deleted }
        let morningWakes: Set<String> = Set(events.filter { $0.type == EventKind.dayStart && !$0.deleted && calendar.isDate($0.start, inSameDayAs: day) }.compactMap { up in
            guard let last = sleeps.filter({ $0.start < up.start }).max(by: { $0.start < $1.start }), let end = last.end, end <= up.start else { return nil }
            return last.id
        })
        let freeClosures = plan == nil ? NightSleepRule.finishedNightClosures(in: events, calendar: calendar) : [:]
        return sleeps.filter { s in
            guard let end = s.end, end > s.start, calendar.isDate(end, inSameDayAs: day), !morningWakes.contains(s.id) else { return false }
            let isNight = plan != nil
                ? (HomeModel.isNightSleep(s, plan: plan, events: events, calendar: calendar) || HomeModel.runsIntoTheNight(s, plan: plan, now: end, calendar: calendar))
                : freeClosures[s.id] != nil
            guard isNight else { return false }
            let close = plan != nil
                ? HomeModel.morningClose(forSleep: s, plan: plan, events: events, calendar: calendar)
                : (freeClosures[s.id] ?? NightSleepRule.morningClose(after: s.start, calendar: calendar))
            return end < close
        }.count
    }

    /// "6 feeds (420 ml, 35 min)": the bottles' ml (taken, else offered when taken is not logged) and the breast minutes of the feeds that
    /// started on `day`. A negative or non-finite amount counts as nothing.
    static func feedSummary(_ events: [EventDTO], day: Date, calendar: Calendar, unit: VolumeUnit = .ml) -> String? {
        let start = calendar.startOfDay(for: day)
        guard let next = calendar.date(byAdding: .day, value: 1, to: start) else { return nil }
        let feeds = events.filter { ($0.type == EventKind.breast || $0.type == EventKind.bottle) && !$0.deleted && $0.start >= start && $0.start < next }
        guard !feeds.isEmpty else { return nil }
        let bottles = feeds.filter { $0.type == EventKind.bottle }.map { e -> Double in
            let v = e.payload["takenMl"]?.doubleValue ?? e.payload["offeredMl"]?.doubleValue ?? 0
            return v.isFinite && v > 0 ? v : 0
        }
        let total = unit.total(bottles)
        let min = feeds.filter { $0.type == EventKind.breast }.reduce(0) { sum, e in
            guard let end = e.end, end > e.start else { return sum }
            let m = Int((end.timeIntervalSince(e.start) / 60).rounded())
            return m > 0 ? sum + m : sum
        }
        var totals: [String] = []
        if (unit == .ml ? total.rounded() >= 1 : total >= 0.1), total < 1e9 { totals.append(unit.formatShown(total)) }
        if min > 0 { totals.append("\(min) min") }
        let head = "\(feeds.count) \(feeds.count == 1 ? "feed" : "feeds")"
        return totals.isEmpty ? head : "\(head) (\(totals.joined(separator: ", ")))"
    }

    static func title(_ day: Date, calendar: Calendar) -> String { HistoryWeek.format("EEEE d MMMM", day, calendar) }
    static func addTitle(_ day: Date, calendar: Calendar) -> String { "Add an entry for \(HistoryWeek.format("d MMMM", day, calendar))" }

    /// Today, a sleep that began on an earlier evening and is still going: it shows at the top of today's list as well, so a
    /// night at 2 AM does not leave today empty. Nil on other days and for a sleep that began today (it is in the list already).
    static func ongoing(on day: Date, in events: [EventDTO], now: Date, calendar: Calendar) -> EventDTO? {
        guard calendar.isDate(day, inSameDayAs: now) else { return nil }
        let start = calendar.startOfDay(for: day)
        return events.filter { $0.type == EventKind.sleep && $0.end == nil && !$0.deleted && $0.start < start }.max { $0.start < $1.start }
    }

    /// Where an entry added for `day` starts: that day at the time it is now (now, for today).
    static func entryTime(for day: Date, now: Date, calendar: Calendar) -> Date {
        if calendar.isDate(day, inSameDayAs: now) { return now }
        let t = calendar.dateComponents([.hour, .minute], from: now)
        return calendar.date(bySettingHour: t.hour ?? 12, minute: t.minute ?? 0, second: 0, of: day) ?? day
    }
}

/// A History row: the time on the left, the ring's glyph, the title over the detail, and a sleep's duration on the right.
enum HistoryRowText {
    /// LUL-112: under a sleep the server closed by itself.
    static func autoEndedNote(_ e: EventDTO) -> String? { e.type == EventKind.sleep && e.end != nil && e.endedAutomatically ? "Ended automatically when a new sleep started. Tap to fix the time." : nil }

    static func time(_ e: EventDTO, calendar: Calendar) -> String { Fmt.clockAmPm(e.start, calendar: calendar) }

    /// A sleep's span and place ("11:04 AM – 12:38 PM · Crib"); the others as everywhere in the app.
    static func detail(_ e: EventDTO, baby: BabyRef, calendar: Calendar, unit: VolumeUnit = .ml) -> String {
        let base = EventText.detail(e, baby: baby, unit: unit)
        guard e.type == EventKind.sleep else { return base }
        let span = e.end.map { "\(Fmt.clockAmPm(e.start, calendar: calendar)) – \(Fmt.clockAmPm($0, calendar: calendar))" }
            ?? "since \(Fmt.clockAmPm(e.start, calendar: calendar))"
        return base.isEmpty ? span : "\(span) · \(base)"
    }

    /// "1 h 34" for a sleep (until now while it goes on); nil for the others.
    static func duration(_ e: EventDTO, now: Date) -> String? {
        guard e.type == EventKind.sleep else { return nil }
        return Fmt.duration((e.end ?? now).timeIntervalSince(e.start))
    }

    static func ongoingTitle(_ e: EventDTO, calendar: Calendar) -> String { "Asleep since \(Fmt.clockAmPm(e.start, calendar: calendar))" }
    /// Under it: the day it began and the place ("Started yesterday · Crib").
    static func ongoingDetail(_ e: EventDTO, baby: BabyRef, now: Date, calendar: Calendar) -> String {
        let yesterday = calendar.date(byAdding: .day, value: -1, to: calendar.startOfDay(for: now)).map { calendar.isDate(e.start, inSameDayAs: $0) } ?? false
        let began = yesterday ? "Started yesterday" : "Started \(HistoryDay.title(e.start, calendar: calendar))"
        let place = EventText.detail(e, baby: baby)
        return place.isEmpty ? began : "\(began) · \(place)"
    }
}
