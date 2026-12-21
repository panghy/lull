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
        return Fmt.daysBack(t, now: now, calendar: calendar) >= 1 ? "Log a sleep" : "Log a nap"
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
    /// The wake's words ("8:40 AM", "yesterday at 8:40 PM", "Sat at 8:40 PM", "Dec 14 at 8:40 PM"): `Fmt.dayAndTime`, the one ladder.
    private static func since(_ t: Date, calendar: Calendar, now: Date) -> String { Fmt.dayAndTime(t, now: now, calendar: calendar) }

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
