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
    static func label(_ start: Date, calendar: Calendar) -> String {
        let end = calendar.date(byAdding: .day, value: 6, to: start) ?? start
        let sameYear = calendar.component(.year, from: start) == calendar.component(.year, from: end)
        if !sameYear { return "\(format("d MMM yyyy", start, calendar)) – \(format("d MMM yyyy", end, calendar))" }
        if calendar.component(.month, from: start) == calendar.component(.month, from: end) {
            return "\(format("d", start, calendar)) – \(format("d MMMM", end, calendar))"
        }
        return "\(format("d MMM", start, calendar)) – \(format("d MMM", end, calendar))"
    }

    /// The app is in English; the calendar keeps the phone's region (first weekday) and time zone.
    static func english(_ calendar: Calendar) -> DateFormatter {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.calendar = calendar; f.timeZone = calendar.timeZone; return f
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
        events.filter { calendar.isDate($0.start, inSameDayAs: day) }.sorted { $0.start > $1.start }
    }
    static func daysWithEntries(_ events: [EventDTO], calendar: Calendar) -> Set<Date> {
        Set(events.map { calendar.startOfDay(for: $0.start) })
    }

    /// A sleep that starts from 18:00 or before 6:00 is the night's; the others are naps.
    static func isNight(_ e: EventDTO, calendar: Calendar) -> Bool {
        let h = calendar.component(.hour, from: e.start)
        return h >= 18 || h < 6
    }

    /// "2 naps · 1 night · 6 feeds · 3 diapers": what the day holds, the kinds without any left out.
    static func counts(_ events: [EventDTO], calendar: Calendar) -> String {
        let sleeps = events.filter { $0.type == EventKind.sleep }
        let nights = sleeps.filter { isNight($0, calendar: calendar) }.count
        let parts: [(Int, String, String)] = [
            (sleeps.count - nights, "nap", "naps"), (nights, "night", "nights"),
            (events.filter { $0.type == EventKind.breast || $0.type == EventKind.bottle }.count, "feed", "feeds"),
            (events.filter { $0.type == EventKind.diaper }.count, "diaper", "diapers"),
        ]
        return parts.filter { $0.0 > 0 }.map { "\($0.0) \($0.0 == 1 ? $0.1 : $0.2)" }.joined(separator: " · ")
    }

    static func title(_ day: Date, calendar: Calendar) -> String { HistoryWeek.format("EEEE d MMMM", day, calendar) }
    static func addTitle(_ day: Date, calendar: Calendar) -> String { "Add an entry for \(HistoryWeek.format("d MMMM", day, calendar))" }

    /// Where an entry added for `day` starts: that day at the time it is now (now, for today).
    static func entryTime(for day: Date, now: Date, calendar: Calendar) -> Date {
        if calendar.isDate(day, inSameDayAs: now) { return now }
        let t = calendar.dateComponents([.hour, .minute], from: now)
        return calendar.date(bySettingHour: t.hour ?? 12, minute: t.minute ?? 0, second: 0, of: day) ?? day
    }
}
