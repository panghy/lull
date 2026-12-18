import Foundation

/// Where the baby is right now, as the Now screen and the watch-face complication say it. Pure values: built from the cached events and
/// plan, so Now draws the moment the app opens, before any network call.
nonisolated struct WatchNowState: Equatable, Sendable {
    enum Mode: Equatable, Sendable { case awake, asleep, nursing }

    var mode: Mode
    var phaseLabel: String
    var symbol: String
    var tint: LullActivityPresentation.Tint
    var clock: LullActivityPresentation.Clock
    var track: LullActivityPresentation.Track
    /// "ideal 3:35p", "wake by 4:45p", "down by 8:00p".
    var subline: String?
    var isOverdue: Bool
    var openSleepId: String?
    var openFeedId: String?
    /// The next planned sleep is the night's, so the switcher says "Bedtime" and not "Nap".
    var isBedtime = false

    var isAsleep: Bool { mode == .asleep }

    private var isPutDownPhase: Bool { phaseLabel.contains("soon") || phaseLabel.contains("now") || phaseLabel.hasSuffix(" in") }

    /// The generic, name-free cue the Watch face may show.
    func complication(now: Date) -> ComplicationSnapshot {
        let target: Date? = switch clock {
        case .countUp(let from): from
        case .countDown(let to): to
        case .paused, .none: nil
        }
        let icon: String = switch mode {
        case .asleep: "moon.zzz.fill"
        case .nursing: "drop.fill"
        case .awake: isOverdue || isPutDownPhase ? "moon.stars.fill" : "sun.max.fill"
        }
        let label: String = switch mode {
        case .asleep: "Asleep"
        case .nursing: "Feeding"
        case .awake: isOverdue ? "Overdue" : (isPutDownPhase ? (isBedtime ? "Bedtime soon" : "Nap soon") : "Awake")
        }
        let tint: ComplicationTint = switch mode {
        case .asleep: isOverdue ? .overdue : .asleep
        case .nursing: .feeding
        case .awake: isOverdue ? .overdue : (isPutDownPhase ? .cue : .awake)
        }
        var bounds: ClosedRange<Date>?
        if case .progress(let range) = track, range.upperBound > range.lowerBound { bounds = range }
        return ComplicationSnapshot(phaseIcon: icon, targetDate: target, phaseLabel: label, updatedAt: now,
                                    tint: tint, trackStart: bounds?.lowerBound, trackEnd: bounds?.upperBound)
    }

    /// The state from the cached log and plan.
    static func compute(events: [EventDTO], plan: PlanDTO?, now: Date) -> WatchNowState {
        let live = events.filter { !$0.deleted }
        let openSleep = live.filter { $0.type == EventKind.sleep && $0.endAt == nil && $0.startAt <= now.addingTimeInterval(120) }
            .max { $0.startAt < $1.startAt }
        let openFeed = live.filter { $0.type == EventKind.breast && $0.endAt == nil && $0.startAt <= now.addingTimeInterval(120) }
            .max { $0.startAt < $1.startAt }

        if let s = openSleep {
            let row = plan?.rows.first { $0.sleepEventId == s.id } ?? s.plannedRow
            let wakeBy = row?.gradient?.shouldWakeBy ?? row?.latest
            let mustWake = row?.gradient?.mustWakeBy ?? row?.hardLimit
            var label = "Asleep", symbol = "moon.zzz.fill", tint = LullActivityPresentation.Tint.lavender, overdue = false
            if let mustWake, now >= mustWake { label = "Wake now"; symbol = "sun.horizon.fill"; tint = .overdue; overdue = true }
            else if let wakeBy, now >= wakeBy { label = "Time to wake"; symbol = "sun.horizon.fill"; tint = .sand }
            var track = LullActivityPresentation.Track.solid
            if let wakeBy, wakeBy > s.startAt { track = .progress(s.startAt...wakeBy) }
            return WatchNowState(mode: .asleep, phaseLabel: label, symbol: symbol, tint: tint, clock: .countUp(from: s.startAt), track: track,
                                 subline: wakeBy.map { "wake by " + WatchFmt.short($0) }, isOverdue: overdue, openSleepId: s.id, openFeedId: openFeed?.id)
        }
        if let f = openFeed {
            return WatchNowState(mode: .nursing, phaseLabel: "Nursing", symbol: "drop.fill", tint: .mint, clock: .countUp(from: f.startAt), track: .solid,
                                 subline: nil, isOverdue: false, openSleepId: nil, openFeedId: f.id)
        }

        let lastWake = live.filter { $0.type == EventKind.sleep }.compactMap(\.endAt).filter { $0 <= now.addingTimeInterval(120) }.max()
        if let row = nextSleepRow(plan: plan, live: live, now: now) {
            let ideal = row.gradient?.idealDown ?? row.likely
            let downBy = row.gradient?.mustDownBy ?? row.latest
            let bed = row.kind == PlanKind.bedtime
            if now >= downBy {
                return WatchNowState(mode: .awake, phaseLabel: "Overdue", symbol: "clock.fill", tint: .overdue, clock: .countUp(from: downBy), track: .solid,
                                     subline: "down by " + WatchFmt.short(downBy), isOverdue: true, openSleepId: nil, openFeedId: nil)
            }
            if now >= ideal {
                return WatchNowState(mode: .awake, phaseLabel: bed ? "Bedtime now" : "Nap now", symbol: "moon.stars.fill", tint: .sand,
                                     clock: .countDown(to: downBy), track: lastWake.flatMap { $0 < downBy ? .progress($0...downBy) : nil } ?? .solid,
                                     subline: "down by " + WatchFmt.short(downBy), isOverdue: false, openSleepId: nil, openFeedId: nil, isBedtime: bed)
            }
            // the same boundary as the Live Activity: "Next nap in" until cueFrom, "Nap soon" from it (cueFrom ?? earliest, never after ideal)
            let cueFrom = min(row.gradient?.cueFrom ?? row.earliest, ideal)
            let soon = ideal.timeIntervalSince(now) <= 3600
            let label = !soon ? "Awake" : (now >= cueFrom ? (bed ? "Bedtime soon" : "Nap soon") : (bed ? "Bedtime in" : "Next nap in"))
            return WatchNowState(mode: .awake, phaseLabel: label, symbol: soon ? "moon.stars.fill" : "sun.max.fill",
                                 tint: .sun, clock: .countDown(to: ideal), track: lastWake.flatMap { $0 < ideal ? .progress($0...ideal) : nil } ?? .solid,
                                 subline: "ideal " + WatchFmt.short(ideal), isOverdue: false, openSleepId: nil, openFeedId: nil, isBedtime: bed)
        }
        return WatchNowState(mode: .awake, phaseLabel: "Awake", symbol: "sun.max.fill", tint: .sun, clock: lastWake.map { .countUp(from: $0) } ?? .none,
                             track: .solid, subline: nil, isOverdue: false, openSleepId: nil, openFeedId: nil)
    }

    /// The first planned sleep that nobody has started yet.
    static func nextSleepRow(plan: PlanDTO?, live: [EventDTO], now: Date) -> PlanRow? {
        guard let plan else { return nil }
        let sleeps = live.filter { $0.type == EventKind.sleep }
        return plan.rows.filter(\.isSleep).sorted { $0.likely < $1.likely }.first { row in
            if let id = row.sleepEventId, sleeps.contains(where: { $0.id == id }) { return false }
            return !sleeps.contains { $0.startAt >= row.earliest.addingTimeInterval(-1800) && $0.startAt <= now.addingTimeInterval(120) }
        }
    }
}

/// Times as the Watch writes them: "3:35p", or "15:35" on a 24-hour wrist.
nonisolated enum WatchFmt {
    static func short(_ d: Date, calendar: Calendar = .current) -> String {
        let z = Fmt.zoneClock(d, calendar: calendar)
        guard let suffix = z.suffix else { return z.main }
        return z.main + (suffix == "AM" ? "a" : "p")
    }

    /// "38m", "1h 05m": the short duration of a log row.
    static func duration(_ s: TimeInterval) -> String {
        let m = max(0, Int(s / 60))
        return m < 60 ? "\(m)m" : String(format: "%dh %02dm", m / 60, m % 60)
    }
}
