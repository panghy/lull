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
        case .unloggedSleep: leadText(calendar: calendar, now: now) + Self.actionPhrase + " ›"
        case .flagged: Self.flaggedText
        }
    }
    /// The server's UNLOGGED_SLEEP_MAX_AGE_MS: a wake this old or older says nothing any more (a cached plan offline would show a stale time).
    static let unloggedSleepMaxAge: TimeInterval = 24 * 3600
    /// The tappable tail of the unlogged-sleep line, which ends on it: "Log a nap" and a chevron (joined by a word joiner so the chevron never wraps alone).
    static let actionPhrase = "Log a nap"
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
    /// "8:40 AM", or "yesterday at 8:40 PM" when the wake fell on the previous calendar day in the store's time zone.
    private static func since(_ t: Date, calendar: Calendar, now: Date) -> String {
        let time = Fmt.time(t, calendar: calendar)
        if let y = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(t, inSameDayAs: y) { return "yesterday at \(time)" }
        return time
    }

    /// Tapping the unlogged-sleep line opens the log sheet on Sleep (the route a Live Activity's Log Actual uses).
    static func openSleepLog() { NotificationCenter.default.post(name: NotificationRouting.openLogSleep, object: nil) }
}

/// LUL-110: the dim, tappable unlogged-sleep line on Home: "Log a nap" in the accent (as the stale line's "Try again") and a small
/// chevron after it, joined by a word joiner so the chevron never wraps alone. The whole line is the hit target, 44 pt tall at least.
struct UnloggedSleepLine: View {
    let notice: PlanNotice
    let calendar: Calendar
    let now: Date
    var body: some View {
        Button { Haptics.tap(); PlanNotice.openSleepLog() } label: {
            (Text(notice.leadText(calendar: calendar, now: now)).foregroundStyle(Theme.textDim)
                + Text(PlanNotice.actionPhrase.replacingOccurrences(of: " ", with: "\u{00A0}") + "\u{2060}").foregroundStyle(Theme.accent)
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
