import Foundation
import SwiftUI

/// Times and durations as Lull writes them, in the phone's own 12- or 24-hour style. Shared with the Live Activity, so the Lock Screen
/// says a time the way the app does.
nonisolated enum Fmt {
    /// Tests set this; nil means the phone's own setting.
    nonisolated(unsafe) static var use24hOverride: Bool?
    static var phoneUses24h: Bool { use24hOverride ?? uses24Hour() }

    /// "1:10" (no suffix: the reader knows the day part), or "13:10" when the phone is set to 24-hour time.
    /// LUL-100 rule: the compact style is for a time inside a chip, a ring or an eyebrow, or next to a full time. A time that is its own
    /// line, or the main fact of one, is the full style, `time` ("1:10 PM").
    static func clock(_ d: Date, calendar: Calendar = .current) -> String {
        let c = calendar.dateComponents([.hour, .minute], from: d)
        let h = c.hour ?? 0, m = c.minute ?? 0
        if phoneUses24h { return String(format: "%02d:%02d", h, m) }
        let h12 = h % 12 == 0 ? 12 : h % 12
        return m == 0 ? "\(h12):00" : String(format: "%d:%02d", h12, m)
    }
    /// LUL-100: a time in a sentence (the Home headline): the one style, `time`, with a no-break space (U+00A0) before AM or PM so the
    /// suffix never wraps onto the next line alone: "5:25\u{00A0}PM", or "17:25" on a 24-hour phone. `time` itself keeps a plain space
    /// (receipts and the server's text compare against it).
    static func headlineClock(_ d: Date, calendar: Calendar = .current) -> String {
        let z = zoneClock(d, calendar: calendar)
        return z.suffix.map { z.main + "\u{00A0}" + $0 } ?? z.main
    }
    /// A time as the zone bar shows it: "1:10" with a small "PM", or "13:10" in the phone's 24-hour style.
    struct ZoneClock: Equatable {
        var main: String
        var suffix: String?
        var text: String { suffix.map { main + " " + $0 } ?? main }
    }
    static func zoneClock(_ d: Date, calendar: Calendar = .current, use24h: Bool = phoneUses24h) -> ZoneClock {
        let h = calendar.component(.hour, from: d), m = calendar.component(.minute, from: d)
        if use24h { return ZoneClock(main: String(format: "%02d:%02d", h, m), suffix: nil) }
        return ZoneClock(main: String(format: "%d:%02d", h % 12 == 0 ? 12 : h % 12, m), suffix: h < 12 ? "AM" : "PM")
    }
    /// The full style ("4:55 PM"): use it when the time stands alone or is the main fact of its line; `clock` is for chips, rings and eyebrows.
    /// LUL-75: the one helper for a structured time in full (a card's `pointAt`, an invite's expiry): "4:55 PM", or "16:55" / "07:25"
    /// with no AM/PM when the device is set to 24-hour time.
    static func time(_ d: Date, calendar: Calendar = .current) -> String { zoneClock(d, calendar: calendar).text }
    /// The Watch's compact style (LUL-100 r3): "3:35p", "7:25a", or "15:35" / "07:25" on a 24-hour setting. `WatchFmt.short` is this.
    static func compactTime(_ d: Date, calendar: Calendar = .current) -> String {
        let z = zoneClock(d, calendar: calendar)
        guard let suffix = z.suffix else { return z.main }
        return z.main + (suffix == "AM" ? "a" : "p")
    }
    /// LUL-75: the device's setting as the server reads it (`X-Lull-Hour-Cycle`), so the times the model writes match the app's.
    static var hourCycle: String { phoneUses24h ? "h23" : "h12" }
    static let hourCycleHeader = "X-Lull-Hour-Cycle"
    /// Whether the phone shows 24-hour time (Settings, General, Date & Time, or the region's style).
    /// 24-hour only when the hour is "H" or "k": a 12-hour hour ("h", "K") can come with "a" or another day period ("B", zh_Hant_TW).
    static func uses24Hour(locale: Locale = .autoupdatingCurrent) -> Bool {
        let pattern = DateFormatter.dateFormat(fromTemplate: "j", options: 0, locale: locale) ?? "h a"
        return pattern.contains("H") || pattern.contains("k")
    }
    /// LUL-100: a time with its day part (Coming up, History, Stats): the one style, `time`.
    static func clockAmPm(_ d: Date, calendar: Calendar = .current) -> String { time(d, calendar: calendar) }
    static func duration(_ s: TimeInterval) -> String {
        let m = max(0, Int(s / 60))
        if m < 60 { return "\(m) min" }
        return String(format: "%d h %02d", m / 60, m % 60)
    }
    /// "0m", "59m", "1h 00m", "2h 05m", "26h 00m": how long awake or asleep, as the app writes it (LUL-70). Whole minutes rounded down,
    /// no days, the same on a 24-hour phone.
    static func elapsedHM(_ s: TimeInterval) -> String {
        let m = max(0, Int(s / 60))
        return m < 60 ? "\(m)m" : String(format: "%dh %02dm", m / 60, m % 60)
    }
    /// LUL-79: a duration or an amount never wraps inside itself ("~1 h 45 min", "120 ml", "13 h 58"): the spaces inside it become
    /// non-breaking, the spaces between words stay. For text that may wrap; VoiceOver reads the plain string.
    static func keepingAmountsTogether(_ s: String) -> String {
        let nb = "\u{00A0}"
        let units = s.replacingOccurrences(of: #"(?<=\d) (?=(?:h|hr|min|sec|ml|oz)\b)"#, with: nb, options: .regularExpression)
        return units.replacingOccurrences(of: #"(?<=\d\u00A0h) (?=\d)"#, with: nb, options: .regularExpression)
    }
    /// LUL-106: a 12-hour time ("3:35 PM", "10:20 AM") never splits its AM/PM suffix onto the next line, and an en-dash time range
    /// ("9:10 AM – 10:20 AM") keeps its en-dash joined to the preceding time so "–" never strands on its own line.
    static func keepingTimesTogether(_ s: String) -> String {
        let nb = "\u{00A0}"
        let times = s.replacingOccurrences(of: #"(?<=\d) (?=(?:AM|PM)\b)"#, with: nb, options: .regularExpression)
        return times.replacingOccurrences(of: #"(?<=AM|PM|\d) (?=–)"#, with: nb, options: .regularExpression)
    }
    static func timer(_ s: TimeInterval) -> String {
        let t = max(0, Int(s))
        let h = t / 3600, m = (t % 3600) / 60, sec = t % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, sec) : String(format: "%d:%02d", m, sec)
    }
    static func dayTitle(_ d: Date, now: Date, calendar: Calendar = .current) -> String {
        if calendar.isDate(d, inSameDayAs: now) { return "Today" }
        if let y = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(d, inSameDayAs: y) { return "Yesterday" }
        let f = DateFormatter(); f.dateFormat = "EEEE, MMM d"; f.calendar = calendar
        return f.string(from: d)
    }
    /// LUL-70: how long a phase has run, as the widgets, the Live Activity and the Watch show it: the system's own live relative wording,
    /// abbreviated ("2 hr, 5 min"; "42 min, 13 sec" under an hour), with no sign, redrawn by the system with no push or timeline reload.
    /// (`.offset` spells the units out, "2 hours, 5 minutes", and signs a past date.) One definition for every target.
    static func elapsedText(since: Date) -> Text {
        Text(since, style: .relative)
    }

    /// LUL-116: minutes-only abbreviated format style (`"0 min"`, `"14 min"`, `"1 hr, 5 min"`) for live count-up
    /// elapsed timers on the Lock Screen and expanded Dynamic Island, with no seconds and no sign, identical in 12h and 24h.
    static let elapsedMinutesStyle = Date.ComponentsFormatStyle(style: .abbreviated, fields: [.hour, .minute])

    /// LUL-116: live-updating minutes-only elapsed text for Lock Screen and expanded Dynamic Island count-up timers.
    static func elapsedMinutesText(since: Date) -> Text {
        Text(TimeDataSource<Range<Date>>.dateRange(startingAt: since), format: elapsedMinutesStyle)
    }

    /// LUL-116: still minutes-only elapsed wording (`"0 min"`, `"14 min"`, `"1 hr, 5 min"`) for paused nursing feeds
    /// and deterministic unit tests. Never blank, never includes seconds, identical in 12h and 24h.
    static func elapsedMinutes(_ seconds: TimeInterval, locale: Locale = .autoupdatingCurrent, calendar: Calendar = .current) -> String {
        let wholeMinutes = floor(max(0, seconds) / 60) * 60
        let origin = Date(timeIntervalSinceReferenceDate: 0)
        let end = origin.addingTimeInterval(wholeMinutes)
        let style = Date.ComponentsFormatStyle(style: .abbreviated, locale: locale, calendar: calendar, fields: [.hour, .minute])
        let formatted = style.format(origin..<end)
        return formatted.isEmpty ? "0 min" : formatted
    }

    /// LUL-116: compact minutes-only narrow format style (`"0m"`, `"47m"`, `"1h 5m"`) for live count-up
    /// elapsed timers in narrow surfaces like the Apple Watch Smart Stack (`LullWatchCard`), with no seconds
    /// and no sign, identical in 12h and 24h.
    static let compactElapsedMinutesStyle = Date.ComponentsFormatStyle(style: .narrow, fields: [.hour, .minute])

    /// LUL-116: live-updating compact minutes-only elapsed text for Apple Watch Smart Stack count-up timers.
    static func compactElapsedMinutesText(since: Date) -> Text {
        Text(TimeDataSource<Range<Date>>.dateRange(startingAt: since), format: compactElapsedMinutesStyle)
    }

    /// LUL-168: live positional digital timer style (`"0:00"`, `"6:04"`, `"1:12:04"`) for the Apple Watch Smart Stack
    /// past-must-wake timer, ticking every second without reserving 10-hour `"0:00:00"` width under an hour.
    static let digitalElapsedStyle: Date.ComponentsFormatStyle = .timeDuration

    /// LUL-168: live-updating digital elapsed text for the Apple Watch Smart Stack past-must-wake timer.
    static func digitalElapsedText(since: Date) -> Text {
        Text(TimeDataSource<Range<Date>>.dateRange(startingAt: since), format: digitalElapsedStyle)
    }

    /// LUL-116: still compact minutes-only elapsed wording (`"0m"`, `"47m"`, `"1h 5m"`) for paused nursing feeds
    /// on the Apple Watch Smart Stack and deterministic unit tests. Never blank, never includes seconds, identical in 12h and 24h.
    static func compactElapsedMinutes(_ seconds: TimeInterval, locale: Locale = .autoupdatingCurrent, calendar: Calendar = .current) -> String {
        let wholeMinutes = floor(max(0, seconds) / 60) * 60
        let origin = Date(timeIntervalSinceReferenceDate: 0)
        let end = origin.addingTimeInterval(wholeMinutes)
        let style = Date.ComponentsFormatStyle(style: .narrow, locale: locale, calendar: calendar, fields: [.hour, .minute])
        let formatted = style.format(origin..<end)
        return formatted.isEmpty ? "0m" : formatted
    }

    /// LUL-70: the digital form ("2:05:13") for a line too narrow for `elapsedText` (Watch Now, the Smart Stack); runs up to `elapsedMax`.
    static func elapsedDigital(since: Date) -> Text {
        Text(timerInterval: since...since.addingTimeInterval(elapsedMax), countsDown: false)
    }

    /// LUL-70: a wake older than this is not shown (the server's `AWAKE_SINCE_MAX_MS`).
    static let elapsedMax: TimeInterval = 18 * 3600
    /// LUL-70: a sleep longer than this shows no "Asleep …" line (PR-a's `HomeModel.asleepSinceMax`).
    static let asleepMax: TimeInterval = 24 * 3600
}
