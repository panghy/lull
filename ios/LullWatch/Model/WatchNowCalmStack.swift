import Foundation

/// LUL-134 (Option A Calm Stack): unified 2-line Watch `Now` hero model.
/// Line 1 = state title in state accent colour (no icon).
/// Line 2 = white emphasis number + quiet grey context words (minutes-only, except the 2 actively-timed `m:ss` states: `Feeding` and `Wake now`).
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
    /// LUL-194: overdue feed subline showing time since last feed (`"fed 3h 40m ago · ~4 oz"` or `"fed 3h 40m ago"`), nil when no last feed today.
    var subline: String? = nil
    /// LUL-194: fallback subline dropping bottle volume before `"fed …"` when width is tight on 41 mm.
    var sublineFallback: String? = nil

    static let barPhases: Set<String> = ["Time to wake", "Wake in", "Nap in", "Bedtime in"]
    /// Non-breaking space keeping time phrases (`due 12:10`, `wake by 1:12`, `nap ~3:35`, `about 9:40`) together when AX wraps after `·`.
    static let nbsp = "\u{00A0}"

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

    /// Whole minutes remaining, rounding up so a partial minute never reads `"0 min"` early (matches `WatchFmt.countdown`).
    static func countdownMinutes(to target: Date, now: Date) -> Int {
        let secs = max(0, target.timeIntervalSince(now))
        return Int(ceil(secs / 60))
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

        // 1. Live m:ss exception (a): Feeding (active nursing)
        if s.mode == .nursing {
            let side = s.nursingSide
            let sideMuted = side.map { " · \($0) side" } ?? ""
            let sideSpoken = side.map { ", \($0) side" } ?? ""
            switch s.clock {
            case .countUp(let from):
                let mins = Int(max(0, now.timeIntervalSince(from)) / 60)
                return WatchNowCalmStack(title: "Feeding", tint: s.tint,
                                         line2: .liveTimer(from: from, mutedSuffix: sideMuted),
                                         spoken: "Feeding, \(spokenDuration(mins))\(sideSpoken).", showsBar: bar)
            case .paused(let seconds):
                let secs = max(0, seconds)
                return WatchNowCalmStack(title: "Feeding", tint: s.tint,
                                         line2: .emphasisThenMuted(emphasis: Fmt.timer(TimeInterval(secs)), muted: sideMuted + " · paused"),
                                         spoken: "Feeding, paused at \(spokenDuration(secs / 60))\(sideSpoken).", showsBar: bar)
            case .countDown, .none:
                return WatchNowCalmStack(title: "Feeding", tint: s.tint,
                                         line2: side.map { .mutedOnly("\($0) side") } ?? .none,
                                         spoken: "Feeding\(sideSpoken).", showsBar: bar)
            }
        }

        // 2. Live m:ss exception (b): Wake now (past must-wake)
        if s.phaseLabel == "Wake now" {
            let dueMuted = s.nextTargetAt.map { " · due\(nbsp)\(Fmt.clock($0, calendar: calendar))" } ?? ""
            let dueSpoken = s.nextTargetAt.map { ", due at \(Fmt.time($0, calendar: calendar))" } ?? ""
            if case .countUp(let from) = s.clock {
                let mins = Int(max(0, now.timeIntervalSince(from)) / 60)
                let latePhrase = mins < 1 ? "due now" : "\(spokenDuration(mins)) late"
                return WatchNowCalmStack(title: "Wake now", tint: s.tint,
                                         line2: .liveLate(from: from, emphasisSuffix: " late", mutedSuffix: dueMuted),
                                         spoken: "Wake now, \(latePhrase)\(dueSpoken).", showsBar: bar)
            }
            return WatchNowCalmStack(title: "Wake now", tint: s.tint,
                                     line2: s.nextTargetAt.map { .mutedOnly("due\(nbsp)\(Fmt.clock($0, calendar: calendar))") } ?? .none,
                                     spoken: "Wake now\(dueSpoken).", showsBar: bar)
        }

        // 3. Feed now / Dream feed now (count-up since feed, or awake/asleep fallback)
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
                                         line2: .mutedOnly("due\(nbsp)\(Fmt.clock(dueAt, calendar: calendar))"),
                                         spoken: "\(title), due at \(Fmt.time(dueAt, calendar: calendar)).", showsBar: bar)
            }
            return WatchNowCalmStack(title: title, tint: s.tint, line2: .none, spoken: "\(title).", showsBar: bar)
        }

        // 4. Feed overdue / Dream feed overdue (never "0 min late" in the first 59 s)
        if s.isFeedPhase && s.isOverdue {
            let title = s.phaseLabel
            var subline: String? = nil
            var sublineFallback: String? = nil
            if let fed = s.lastFeedAt {
                let ago = max(0, now.timeIntervalSince(fed))
                let fedBase = "fed \(WatchNowState.durationCompact(ago)) ago"
                if let ml = s.predictedFeedMl {
                    subline = "\(fedBase) · ~\(s.volumeUnit.format(ml))"
                    sublineFallback = fedBase
                } else {
                    subline = fedBase
                }
            }
            if case .countUp(let from) = s.clock {
                let mins = Int(max(0, now.timeIntervalSince(from)) / 60)
                let line2: Line2 = mins < 1 ? .mutedOnly("due now") : .emphasisThenMuted(emphasis: minutesText(mins), muted: " late")
                let latePhrase = mins < 1 ? "due now" : "\(spokenDuration(mins)) late"
                let spoken = s.lastFeedAt != nil ? s.heroAccessibilityLabel(at: now) : "\(title), \(latePhrase)."
                return WatchNowCalmStack(title: title, tint: s.tint, line2: line2, spoken: spoken, showsBar: bar,
                                         subline: subline, sublineFallback: sublineFallback)
            }
            let spoken = s.lastFeedAt != nil ? s.heroAccessibilityLabel(at: now) : "\(title)."
            return WatchNowCalmStack(title: title, tint: s.tint, line2: .none, spoken: spoken, showsBar: bar,
                                     subline: subline, sublineFallback: sublineFallback)
        }

        // 5. Feed in / Dream feed in (bottle volume when qualified; never start side — start side lives on Breast tile)
        if s.isFeedPhase {
            let title = s.phaseLabel
            if case .countDown(let to) = s.clock {
                let mins = countdownMinutes(to: to, now: now)
                let volMuted = s.predictedFeedMl.map { " · ~\(s.volumeUnit.format($0))" } ?? ""
                let volSpoken = s.predictedFeedMl.map { ", about \(s.volumeUnit.spoken($0))" } ?? ""
                return WatchNowCalmStack(title: title, tint: s.tint,
                                         line2: .emphasisThenMuted(emphasis: minutesText(mins), muted: volMuted),
                                         spoken: "\(title) \(spokenDuration(mins))\(volSpoken).", showsBar: bar)
            }
            return WatchNowCalmStack(title: title, tint: s.tint, line2: .none, spoken: "\(title).", showsBar: bar)
        }

        // 6. Nap overdue / Bedtime overdue (never "0 min late" in the first 59 s)
        if s.mode == .awake && s.isOverdue {
            let title = s.phaseLabel
            if case .countUp(let from) = s.clock {
                let mins = Int(max(0, now.timeIntervalSince(from)) / 60)
                let line2: Line2 = mins < 1 ? .mutedOnly("due now") : .emphasisThenMuted(emphasis: minutesText(mins), muted: " late")
                let latePhrase = mins < 1 ? "due now" : "\(spokenDuration(mins)) late"
                return WatchNowCalmStack(title: title, tint: s.tint, line2: line2, spoken: "\(title), \(latePhrase).", showsBar: bar)
            }
            return WatchNowCalmStack(title: title, tint: s.tint, line2: .none, spoken: "\(title).", showsBar: bar)
        }

        // 7. Nap now / Bedtime now ("awake 2h 05m"; fallback "down by 3:35" if no wake logged)
        // Line 1 uses warm golden `.sun` (matching `Nap in` / `Awake` and the primary pill, avoiding pale near-white `.sand` on OLED),
        // while `WatchNowState.tint` stays `.sand` for AOD/complication parity.
        if s.phaseLabel == "Nap now" || s.phaseLabel == "Bedtime now" {
            let title = s.phaseLabel
            if let since = s.elapsedSince {
                let elapsed = max(0, now.timeIntervalSince(since))
                let mins = Int(elapsed / 60)
                return WatchNowCalmStack(title: title, tint: .sun,
                                         line2: .mutedThenEmphasis(muted: "awake ", emphasis: elapsedText(elapsed)),
                                         spoken: "\(title), awake \(spokenDuration(mins)).", showsBar: bar)
            }
            if let downBy = s.nextTargetAt {
                return WatchNowCalmStack(title: title, tint: .sun,
                                         line2: .mutedOnly("down\(nbsp)by\(nbsp)\(Fmt.clock(downBy, calendar: calendar))"),
                                         spoken: "\(title), down by \(Fmt.time(downBy, calendar: calendar)).", showsBar: bar)
            }
            return WatchNowCalmStack(title: title, tint: .sun, line2: .none, spoken: "\(title).", showsBar: bar)
        }

        // 8. Nap in / Bedtime in ("25 min · about 3:35")
        if s.phaseLabel == "Nap in" || s.phaseLabel == "Bedtime in" {
            let title = s.phaseLabel
            if case .countDown(let to) = s.clock {
                let mins = countdownMinutes(to: to, now: now)
                let at = s.nextTargetAt ?? to
                return WatchNowCalmStack(title: title, tint: s.tint,
                                         line2: .emphasisThenMuted(emphasis: minutesText(mins), muted: " · about\(nbsp)\(Fmt.clock(at, calendar: calendar))"),
                                         spoken: "\(title) \(spokenDuration(mins)), about \(Fmt.time(at, calendar: calendar)).", showsBar: bar)
            }
            return WatchNowCalmStack(title: title, tint: s.tint, line2: .none, spoken: "\(title).", showsBar: bar)
        }

        // 9. Wake in ("25 min · wake by 10:56")
        if s.phaseLabel == "Wake in" {
            if case .countDown(let to) = s.clock {
                let mins = countdownMinutes(to: to, now: now)
                let wakeAt = s.nextTargetAt ?? to
                return WatchNowCalmStack(title: "Wake in", tint: s.tint,
                                         line2: .emphasisThenMuted(emphasis: minutesText(mins), muted: " · wake\(nbsp)by\(nbsp)\(Fmt.clock(wakeAt, calendar: calendar))"),
                                         spoken: "Wake in \(spokenDuration(mins)), wake by \(Fmt.time(wakeAt, calendar: calendar)).", showsBar: bar)
            }
            return WatchNowCalmStack(title: "Wake in", tint: s.tint, line2: .none, spoken: "Wake in.", showsBar: bar)
        }

        // 10. Time to wake ("11 min left", or "1h 25m asleep" when no must-wake)
        if s.phaseLabel == "Time to wake" {
            switch s.clock {
            case .countDown(let to):
                let mins = countdownMinutes(to: to, now: now)
                return WatchNowCalmStack(title: "Time to wake", tint: s.tint,
                                         line2: .emphasisThenMuted(emphasis: minutesText(mins), muted: " left"),
                                         spoken: "Time to wake, \(spokenDuration(mins)) left.", showsBar: bar)
            case .countUp(let from):
                let elapsed = max(0, now.timeIntervalSince(from))
                let mins = Int(elapsed / 60)
                return WatchNowCalmStack(title: "Time to wake", tint: s.tint,
                                         line2: .emphasisThenMuted(emphasis: elapsedText(elapsed), muted: " asleep"),
                                         spoken: "Time to wake, asleep \(spokenDuration(mins)).", showsBar: bar)
            case .paused, .none:
                return WatchNowCalmStack(title: "Time to wake", tint: s.tint, line2: .none, spoken: "Time to wake.", showsBar: bar)
            }
        }

        // 11. Asleep ("1h 25m · wake by 10:56" / "3h 10m")
        if s.mode == .asleep {
            let target = asleepTargetPhrase(kind: s.nextTargetKind, at: s.nextTargetAt, calendar: calendar)
            if case .countUp(let from) = s.clock {
                let elapsed = max(0, now.timeIntervalSince(from))
                let mins = Int(elapsed / 60)
                return WatchNowCalmStack(title: "Asleep", tint: s.tint,
                                         line2: .emphasisThenMuted(emphasis: elapsedText(elapsed), muted: target.map { " · \($0.compact)" } ?? ""),
                                         spoken: "Asleep, \(spokenDuration(mins))\(target.map { ", \($0.spoken)" } ?? "").", showsBar: bar)
            }
            return WatchNowCalmStack(title: "Asleep", tint: s.tint,
                                     line2: target.map { .mutedOnly($0.compact) } ?? .none,
                                     spoken: "Asleep\(target.map { ", \($0.spoken)" } ?? "").", showsBar: bar)
        }

        // 12. Awake ("1h 15m · nap ~3:35" / "1h 15m" / "nap ~3:35")
        let title = s.phaseLabel
        let target = awakeTargetPhrase(kind: s.nextTargetKind, at: s.nextTargetAt, calendar: calendar)
        if case .countUp(let from) = s.clock {
            let elapsed = max(0, now.timeIntervalSince(from))
            let mins = Int(elapsed / 60)
            return WatchNowCalmStack(title: title, tint: s.tint,
                                     line2: .emphasisThenMuted(emphasis: elapsedText(elapsed), muted: target.map { " · \($0.compact)" } ?? ""),
                                     spoken: "\(title), \(spokenDuration(mins))\(target.map { ", \($0.spoken)" } ?? "").", showsBar: bar)
        }
        if let target {
            return WatchNowCalmStack(title: title, tint: s.tint,
                                     line2: .mutedOnly(target.compact),
                                     spoken: "\(title), \(target.spoken).", showsBar: bar)
        }
        return WatchNowCalmStack(title: title, tint: s.tint, line2: .none, spoken: "\(title).", showsBar: bar)
    }

    private static func asleepTargetPhrase(kind: WatchNowState.NextTargetKind?, at date: Date?, calendar: Calendar) -> (compact: String, spoken: String)? {
        guard let kind, let date else { return nil }
        let c = Fmt.clock(date, calendar: calendar), sp = Fmt.time(date, calendar: calendar)
        switch kind {
        case .wake: return ("wake\(nbsp)by\(nbsp)\(c)", "wake by \(sp)")
        case .nextNightFeed: return ("next\(nbsp)feed\(nbsp)~\(c)", "next feed around \(sp)")
        case .dreamFeed: return ("dream\(nbsp)feed\(nbsp)~\(c)", "dream feed around \(sp)")
        case .nap, .bedtime, .feed: return nil
        }
    }

    private static func awakeTargetPhrase(kind: WatchNowState.NextTargetKind?, at date: Date?, calendar: Calendar) -> (compact: String, spoken: String)? {
        guard let kind, let date else { return nil }
        let c = Fmt.clock(date, calendar: calendar), sp = Fmt.time(date, calendar: calendar)
        switch kind {
        case .nap: return ("nap\(nbsp)~\(c)", "nap around \(sp)")
        case .bedtime: return ("bed\(nbsp)~\(c)", "bedtime around \(sp)")
        case .feed: return ("feed\(nbsp)~\(c)", "feed around \(sp)")
        case .dreamFeed: return ("dream\(nbsp)feed\(nbsp)~\(c)", "dream feed around \(sp)")
        case .nextNightFeed: return ("next\(nbsp)feed\(nbsp)~\(c)", "next feed around \(sp)")
        case .wake: return nil
        }
    }
}
