import Foundation

/// LUL-134 (Option A Calm Stack): unified 2-line Watch `Now` hero model.
/// Line 1 = state title in state accent colour (no icon).
/// Line 2 = white emphasis number + quiet grey context words (minutes-only, except the 2 actively-timed `m:ss` states).
nonisolated struct WatchNowCalmStack: Equatable, Sendable {
    enum Line2: Equatable, Sendable {
        /// White bold number followed by quiet grey context (`"2h 55m"` + `" since feed"`).
        case emphasisThenMuted(emphasis: String, muted: String)
        /// Quiet grey prefix followed by white bold number (`"awake "` + `"2h 05m"`).
        case mutedThenEmphasis(muted: String, emphasis: String)
        /// Quiet grey context only (no running number).
        case mutedOnly(String)
        /// Live ticking `m:ss` exception (a): `Feeding` (`"12:34"` + `" · left side"`).
        case liveTimer(from: Date, mutedSuffix: String)
        /// Live ticking `m:ss` exception (b): `Wake now` (`"6:00 late"` + `" · due 10:56"`).
        case liveLate(from: Date, emphasisSuffix: String, mutedSuffix: String)
        /// No Line 2 text (e.g. `Awake` with no wake logged and no plan).
        case none
    }

    var title: String
    var tint: LullActivityPresentation.Tint
    var line2: Line2
    /// Unified single-sentence VoiceOver label (`Line 1 + Line 2`).
    var spoken: String
    /// LUL-134 (Option A): progress bar shows only on bounded sleep/wake countdowns, never on Awake, Asleep, Nap/Bedtime now, or Feed states.
    var showsBar: Bool

    static let barPhases: Set<String> = ["Time to wake", "Wake in", "Nap in", "Bedtime in"]

    static func showsBar(for state: WatchNowState) -> Bool {
        state.track.showsBar && barPhases.contains(state.phaseLabel)
    }

    /// Rendered plain text of Line 2 at `now` (for unit tests and snapshots).
    func line2Text(at now: Date) -> String {
        switch line2 {
        case .emphasisThenMuted(let e, let m): return e + m
        case .mutedThenEmphasis(let m, let e): return m + e
        case .mutedOnly(let m): return m
        case .liveTimer(let from, let m): return Fmt.timer(max(0, now.timeIntervalSince(from))) + m
        case .liveLate(let from, let eSuffix, let m): return Fmt.timer(max(0, now.timeIntervalSince(from))) + eSuffix + m
        case .none: return ""
        }
    }

    /// Elapsed whole minutes formatted as `"0m"`, `"42m"`, `"1h 15m"`, `"2h 55m"`.
    static func elapsedText(_ seconds: TimeInterval) -> String {
        WatchFmt.duration(max(0, seconds))
    }

    /// Minute-focused duration (`"25 min"`, `"11 min"`, `"15 min"`, `"1h 05m"`).
    static func minutesText(_ totalMinutes: Int) -> String {
        let m = max(0, totalMinutes)
        return m < 60 ? "\(m) min" : WatchFmt.duration(TimeInterval(m * 60))
    }

    static func spokenDuration(_ totalMinutes: Int) -> String {
        let m = max(0, totalMinutes)
        if m < 1 { return "under a minute" }
        return ComplicationFormatter.spokenDuration(hours: m / 60, minutes: m % 60)
    }

    static func from(state s: WatchNowState, now: Date, calendar: Calendar = .current) -> WatchNowCalmStack {
        let bar = showsBar(for: s)
        // Feed now / Dream feed now (Commit 1)
        if s.isFeedPhase && !s.isOverdue && (s.phaseLabel == "Feed now" || s.phaseLabel == "Dream feed now") {
            let title = s.phaseLabel
            if let label = s.clockLabel, case .countUp(let from) = s.clock {
                let elapsed = max(0, now.timeIntervalSince(from))
                let mins = Int(elapsed / 60)
                let num = elapsedText(elapsed)
                let spokenPhrase: String = switch label {
                case "since feed": "\(spokenDuration(mins)) since last feed"
                case "awake": "\(spokenDuration(mins)) awake"
                case "asleep": "\(spokenDuration(mins)) asleep"
                default: "\(spokenDuration(mins)) \(label)"
                }
                return WatchNowCalmStack(title: title, tint: s.tint,
                                         line2: .emphasisThenMuted(emphasis: num, muted: " \(label)"),
                                         spoken: "\(title), \(spokenPhrase).", showsBar: bar)
            }
            if let dueAt = s.nextTargetAt {
                return WatchNowCalmStack(title: title, tint: s.tint,
                                         line2: .mutedOnly("due \(Fmt.clock(dueAt, calendar: calendar))"),
                                         spoken: "\(title), due at \(Fmt.time(dueAt, calendar: calendar)).", showsBar: bar)
            }
            return WatchNowCalmStack(title: title, tint: s.tint, line2: .none, spoken: "\(title).", showsBar: bar)
        }

        // Default fallback for non-Feed-now states (expanded to full state matrix in Commit 2)
        let title = s.phaseLabel == "Asleep for" ? "Asleep" : (s.mode == .nursing ? "Feeding" : s.phaseLabel)
        let line2: Line2 = switch s.clock {
        case .countUp(let from):
            .emphasisThenMuted(emphasis: elapsedText(now.timeIntervalSince(from)), muted: "")
        case .countDown(let to):
            .emphasisThenMuted(emphasis: minutesText(Int(ceil(max(0, to.timeIntervalSince(now)) / 60))), muted: "")
        case .paused(let seconds):
            .emphasisThenMuted(emphasis: Fmt.timer(TimeInterval(max(0, seconds))), muted: " · paused")
        case .none:
            .none
        }
        return WatchNowCalmStack(title: title, tint: s.tint, line2: line2, spoken: s.heroAccessibilityLabel(at: now), showsBar: bar)
    }
}
