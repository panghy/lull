import Foundation
import SwiftUI

/// LUL-110: what Home says in the plan-note spot. Never the server's raw guard text.
enum PlanNotice: Equatable {
    /// The server thinks a sleep was not logged since this wake.
    case unloggedSleep(since: Date)
    /// Any other flagged plan.
    case flagged

    static let flaggedText = "Some of today's times may be off. Check that recent sleeps and feeds are logged."

    func text(calendar: Calendar, now: Date) -> String {
        switch self {
        case .unloggedSleep: leadText(calendar: calendar, now: now) + actionPhrase(calendar: calendar, now: now) + " ›"
        case .flagged: Self.flaggedText
        }
    }
    /// The server's UNLOGGED_SLEEP_MAX_AGE_MS: a wake this old or older says nothing any more (a cached plan offline would show a stale time).
    static let unloggedSleepMaxAge: TimeInterval = 24 * 3600
    /// The tappable tail of the unlogged-sleep line, which ends on it, then a chevron (joined by a word joiner so the chevron never wraps alone).
    /// "Log a nap" for a wake today; before today what is missing is probably a night, so "Log a sleep". Both open the Sleep log.
    func actionPhrase(calendar: Calendar, now: Date) -> String {
        guard case .unloggedSleep(let t) = self else { return "" }
        return Self.daysBack(t, calendar: calendar, now: now) >= 1 ? "Log a sleep" : "Log a nap"
    }
    func leadText(calendar: Calendar, now: Date) -> String {
        guard let label = accessibilityLabel(calendar: calendar, now: now) else { return "" }
        return label + ". "
    }
    var showsFlag: Bool { self == .flagged }
    var accessibilityHint: String? { if case .unloggedSleep = self { "Opens the log on Sleep" } else { nil } }
    /// What VoiceOver reads for the unlogged-sleep line (nil for the flagged line, which is plain text).
    func accessibilityLabel(calendar: Calendar, now: Date) -> String? {
        guard case .unloggedSleep(let t) = self else { return nil }
        return "No sleep logged since \(Self.since(t, calendar: calendar, now: now))"
    }
    /// The wake's words, by calendar days back in the store's time zone: "8:40 AM" (today), "yesterday at 8:40 PM", "Sat at 8:40 PM"
    /// (2-6 days back, the short weekday), "Dec 14 at 8:40 PM" (7 or more, the short month and day). The one place to change that wording.
    private static func since(_ t: Date, calendar: Calendar, now: Date) -> String {
        let time = Fmt.time(t, calendar: calendar)
        switch daysBack(t, calendar: calendar, now: now) {
        case ..<1: return time
        case 1: return "yesterday at \(time)"
        case 2..<7: return "\(dayWord(t, template: "EEE", calendar: calendar)) at \(time)"
        default: return "\(dayWord(t, template: "MMMd", calendar: calendar)) at \(time)"
        }
    }
    /// Calendar days from the wake's day to today's, in the store's time zone (0 for today, or a wake in the future).
    private static func daysBack(_ t: Date, calendar: Calendar, now: Date) -> Int {
        calendar.dateComponents([.day], from: calendar.startOfDay(for: t), to: calendar.startOfDay(for: now)).day ?? 0
    }
    private static func dayWord(_ t: Date, template: String, calendar: Calendar) -> String {
        let f = DateFormatter()
        f.calendar = calendar; f.timeZone = calendar.timeZone; f.locale = calendar.locale ?? .current
        f.setLocalizedDateFormatFromTemplate(template)
        return f.string(from: t)
    }

    /// Tapping the unlogged-sleep line opens the log sheet on Sleep (the route a Live Activity's Log Actual uses).
    static func openSleepLog() { NotificationCenter.default.post(name: NotificationRouting.openLogSleep, object: nil) }
}

/// LUL-110: the dim, tappable unlogged-sleep line on Home: "Log a nap" (or "Log a sleep") in the accent (as the stale line's "Try again") and a small
/// chevron after it, joined by a word joiner so the chevron never wraps alone. The whole line is the hit target, 44 pt tall at least.
struct UnloggedSleepLine: View {
    let notice: PlanNotice
    let calendar: Calendar
    let now: Date
    var body: some View {
        Button { Haptics.tap(); PlanNotice.openSleepLog() } label: {
            (Text(notice.leadText(calendar: calendar, now: now)).foregroundStyle(Theme.textDim)
                + Text(notice.actionPhrase(calendar: calendar, now: now).replacingOccurrences(of: " ", with: "\u{00A0}") + "\u{2060}").foregroundStyle(Theme.accent)
                + Text(Image(systemName: "chevron.right")).font(Theme.ui(12, weight: .semibold)).foregroundStyle(Theme.accent))
                .font(Theme.ui(13)).multilineTextAlignment(.leading).layoutProbe("unloggedSleepText")
                .fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
        }.buttonStyle(.plain)
            .accessibilityLabel(notice.accessibilityLabel(calendar: calendar, now: now) ?? "")
            .accessibilityHint(notice.accessibilityHint ?? "").accessibilityIdentifier("unloggedSleepLine")
            .layoutProbe("unloggedSleepLine")
    }
}
