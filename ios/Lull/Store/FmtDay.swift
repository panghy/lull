import Foundation

extension Fmt {
    /// How far back `d` is, in the calendar's days: today 0, yesterday 1.
    static func daysBack(_ d: Date, now: Date, calendar: Calendar) -> Int {
        calendar.dateComponents([.day], from: calendar.startOfDay(for: d), to: calendar.startOfDay(for: now)).day ?? 0
    }
    /// The day part of a past moment, or nil for today (LUL-110's ladder, the one source for Home's line, the open-sleep sheet and the time
    /// picker): "yesterday", the weekday ("Sun") for 2-6 days, the short month and day ("Dec 14", "14 Dec") for 7 or more, in the
    /// calendar's time zone and `locale` (default: the calendar's).
    static func dayWord(_ d: Date, now: Date, calendar: Calendar, locale: Locale? = nil) -> String? {
        let back = daysBack(d, now: now, calendar: calendar)
        if back <= 0 { return nil }
        if back == 1 { return "yesterday" }
        let f = DateFormatter()
        f.locale = locale ?? calendar.locale ?? .autoupdatingCurrent; f.calendar = calendar; f.timeZone = calendar.timeZone
        f.setLocalizedDateFormatFromTemplate(back <= 6 ? "EEE" : "MMMd")
        return f.string(from: d)
    }
    /// "6:10 PM" today; "yesterday at 6:10 PM", "Sun at 6:10 PM", "Dec 14 at 6:10 PM" before.
    static func dayAndTime(_ d: Date, now: Date, calendar: Calendar) -> String {
        let t = time(d, calendar: calendar)
        return dayWord(d, now: now, calendar: calendar).map { "\($0) at \(t)" } ?? t
    }
}
