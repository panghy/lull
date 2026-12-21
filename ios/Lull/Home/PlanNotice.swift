import Foundation

/// LUL-110: what Home says in the plan-note spot. Never the server's raw guard text.
enum PlanNotice: Equatable {
    /// The server thinks a sleep was not logged since this wake.
    case unloggedSleep(since: Date)
    /// Any other flagged plan.
    case flagged

    static let flaggedText = "Some of today's times may be off. Check that recent sleeps and feeds are logged."

    func text(calendar: Calendar) -> String {
        switch self {
        case .unloggedSleep(let t): "No sleep logged since \(Fmt.time(t, calendar: calendar)). Log a nap to keep the plan on track."
        case .flagged: Self.flaggedText
        }
    }
    var showsFlag: Bool { self == .flagged }
    var accessibilityHint: String? { if case .unloggedSleep = self { "Opens the sleep log" } else { nil } }

    /// Tapping the unlogged-sleep line opens the log sheet on Sleep (the route a Live Activity's Log Actual uses).
    static func openSleepLog() { NotificationCenter.default.post(name: NotificationRouting.openLogSleep, object: nil) }
}
