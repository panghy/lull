import Foundation

/// LUL-110: what Home says in the plan-note spot. Never the server's raw guard text.
enum PlanNotice: Equatable {
    case unloggedSleep(since: Date)
    case flagged

    static let flaggedText = ""
    func text(calendar: Calendar) -> String { "" }
    var showsFlag: Bool { true }
    var accessibilityHint: String? { nil }
    /// Tapping the unlogged-sleep line opens the log sheet on Sleep.
    static func openSleepLog() {}
}
