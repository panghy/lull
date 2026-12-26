import SwiftUI

/// LUL-186: what the Home timeline's Woke up row moves. The server's day start is the latest of the `day_start`, the night sleep's end
/// and the closed night's end, so the card moves every event behind the wake-up together: (a) the `day_start` and any sleep ending then
/// (Up for the day writes both at the same minute), (b) only the sleep's end, or (c) by day, with nothing logged, it logs one `day_start`.
struct WakeUpTarget: Equatable, Identifiable {
    /// The live `day_start` within 60 s of the row's time (case a).
    var dayStartID: String?
    /// The ended sleeps whose end is within 60 s of the row's time.
    var sleepIDs: [String]
    /// The row's time.
    var at: Date
    var id: String { "wake-\(dayStartID ?? "")-\(sleepIDs.joined(separator: ","))-\(Int(at.timeIntervalSince1970))" }
    /// Case c: only the plan's day start; Save logs a `day_start`.
    var isPlanOnly: Bool { dayStartID == nil && sleepIDs.isEmpty }
}

/// The Woke up card's words.
enum WakeUpText {
    /// "When did Arden wake up?", "When did they wake up?"
    static func title(_ b: BabyRef) -> String { "When did \(b.nameOr(b.subject)) wake up?" }
    static let hint = "Lull re-plans the day from this time."
    static let timeLabel = "Woke up at"
    static let saved = "Wake-up saved"
    /// "Save · 6:40 AM"
    static func action(_ t: Date, calendar: Calendar) -> String { "Save · \(Fmt.clockAmPm(t, calendar: calendar))" }
}

/// When the wake-up can be moved to, pure so it can be tested. The time control clamps to `earliest...latest`, and Save is off, with
/// `refusal`'s reason in the hint line, for a time outside them or one that runs into another sleep.
struct WakeUpLimits: Equatable {
    /// What sets the latest time.
    enum Cap: Equatable { case now, nextSleep, night }
    var earliest: Date
    var latest: Date
    var cap: Cap
    /// The earliest is a minute after a backing sleep began (cases a with a sleep, and b).
    var earliestIsSleepStart: Bool

    /// Earliest: the backing sleep's start + 1 min; else the end of the last sleep before the wake-up (a minute after its start while it
    /// is still open), else the window's start (the day's midnight; at night, the midnight of the day the night belongs to).
    /// Latest: the earliest of now, the next sleep after the wake-up's start - 1 min (the next nap), and at night the night's start - 1 min.
    static func make(_ t: WakeUpTarget, events: [EventDTO], plan: PlanDTO?, now: Date, calendar: Calendar) -> WakeUpLimits {
        let sleeps = events.filter { !$0.deleted && $0.type == EventKind.sleep }
        let backing = sleeps.filter { t.sleepIDs.contains($0.id) }
        let others = sleeps.filter { !t.sleepIDs.contains($0.id) }
        let g = DayRingGeometry.make(events: events, plan: plan, now: now, calendar: calendar)
        let earliest: Date
        var fromSleep = false
        if let start = backing.map(\.start).max() {
            earliest = start.addingTimeInterval(60); fromSleep = true
        } else if let last = others.filter({ $0.start < t.at }).max(by: { $0.start < $1.start }) {
            if let end = last.end, end <= t.at { earliest = end } else { earliest = last.start.addingTimeInterval(60) }
        } else {
            earliest = g.isNight ? TodayTimeline.nightsDay(nightStart: g.start, plan: plan, calendar: calendar) : calendar.startOfDay(for: t.at)
        }
        var latest = now, cap = Cap.now
        if let next = others.filter({ $0.start > t.at }).map(\.start).min(), next.addingTimeInterval(-60) < latest {
            latest = next.addingTimeInterval(-60); cap = .nextSleep
        }
        if g.isNight, g.start.addingTimeInterval(-60) < latest { latest = g.start.addingTimeInterval(-60); cap = .night }
        return WakeUpLimits(earliest: earliest, latest: latest, cap: cap, earliestIsSleepStart: fromSleep)
    }

    /// Why `to` cannot be saved, in plain words; nil when it can. Feeds and diapers between the old and the new time are fine; another
    /// sleep is not: a backing sleep may not run into one (`SleepOverlap`), nor may the wake-up fall inside one (except, in case c, the
    /// open sleep the card ends at the new time).
    func refusal(_ to: Date, target: WakeUpTarget, events: [EventDTO], calendar: Calendar) -> String? {
        let clock: (Date) -> String = { Fmt.clockAmPm($0, calendar: calendar) }
        if to < earliest {
            return earliestIsSleepStart ? "It must be after the sleep began, at \(clock(earliest.addingTimeInterval(-60)))."
                                        : "It can't be before \(clock(earliest))."
        }
        if to > latest {
            switch cap {
            case .now: return "It can't be later than now."
            case .nextSleep: return "It must be before the next sleep, at \(clock(latest.addingTimeInterval(60)))."
            case .night: return "It must be before the night began, at \(clock(latest.addingTimeInterval(60)))."
            }
        }
        let sleeps = events.filter { !$0.deleted && $0.type == EventKind.sleep }
        for s in sleeps where target.sleepIDs.contains(s.id) {
            if SleepOverlap.find(start: s.start, end: to, among: events, ignoring: s.id) != nil { return Self.overlap }
        }
        let inside = sleeps.contains { s in
            guard !target.sleepIDs.contains(s.id), s.start < to else { return false }
            guard let end = s.end else { return !target.isPlanOnly }   // case c ends the open sleep at the new time
            return to < end
        }
        return inside ? Self.overlap : nil
    }
    static let overlap = "That runs into another sleep. Pick another time."
}

/// LUL-186: the Woke up card, from the Home timeline's Woke up row: the shared card (as Up for the day) with one time control, "Woke up
/// at", from the row's time. Save moves every event behind the wake-up (`AppStore.adjustWakeUp`), and Lull re-plans the day. Close is
/// ×; delete stays in History's full editor.
struct WakeUpSheet: View {
    @Bindable var store: AppStore
    let target: WakeUpTarget
    @Environment(\.dismiss) private var dismiss
    @State private var at: Date

    init(store: AppStore, target: WakeUpTarget) {
        self.store = store
        self.target = target
        _at = State(initialValue: target.at)
    }

    private func limits(now: Date) -> WakeUpLimits {
        WakeUpLimits.make(target, events: store.events, plan: store.plan, now: now, calendar: store.calendar)
    }

    var body: some View {
        let l = limits(now: store.now)
        let refusal = l.refusal(at, target: target, events: store.events, calendar: store.calendar)
        ActionCard(kind: "wakeUp", eyebrow: ActionCard<EmptyView>.eyebrow("Woke up", at, calendar: store.calendar),
                   title: WakeUpText.title(store.ref), hint: refusal ?? WakeUpText.hint,
                   actionTitle: WakeUpText.action(at, calendar: store.calendar), actionTint: Theme.sun, actionID: "wakeUp.save",
                   actionEnabled: refusal == nil, onClose: { dismiss() },
                   onAction: { if store.adjustWakeUp(target, to: at) { dismiss() } }) {
            // capped at the latest (now, the next nap, the night's start), counting "ago" from the real now
            TimeSelector(label: WakeUpText.timeLabel, date: $at, now: { limits(now: store.now).latest }, earliest: l.earliest,
                         reference: { store.now }, id: "wakeUp", accent: Theme.sun)
        }
    }
}
