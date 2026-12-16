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

    /// "2 naps · 1 night · 6 feeds · 3 diapers": what the day holds, the kinds without any left out. A night is what Home calls one
    /// (from the plan's bedtime, or 6:30 PM without one).
    static func counts(_ events: [EventDTO], plan: PlanDTO?, calendar: Calendar) -> String {
        let sleeps = events.filter { $0.type == EventKind.sleep }
        let nights = sleeps.filter { HomeModel.isNightSleep($0, plan: plan, calendar: calendar) }.count
        let parts: [(Int, String, String)] = [
            (sleeps.count - nights, "nap", "naps"), (nights, "night", "nights"),
            (events.filter { $0.type == EventKind.breast || $0.type == EventKind.bottle }.count, "feed", "feeds"),
            (events.filter { $0.type == EventKind.diaper }.count, "diaper", "diapers"),
        ]
        return parts.filter { $0.0 > 0 }.map { "\($0.0) \($0.0 == 1 ? $0.1 : $0.2)" }.joined(separator: " · ")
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
    static func time(_ e: EventDTO, calendar: Calendar) -> String { Fmt.clockAmPm(e.start, calendar: calendar) }

    /// A sleep's span and place ("11:04 am – 12:38 pm · Crib"); the others as everywhere in the app.
    static func detail(_ e: EventDTO, baby: BabyRef, calendar: Calendar) -> String {
        let base = EventText.detail(e, baby: baby)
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
