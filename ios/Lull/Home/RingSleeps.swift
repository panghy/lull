import SwiftUI

// MARK: Sleeps on the ring: tap targets

extension DayRingModel {
    /// A target for every sleep pill (logged, the one in progress with its expected rest, planned) and, by day, the bedtime badge.
    func sleepTargets(layout l: DayRingLayout, calendar: Calendar) -> [RingTarget] {
        func arc(_ a: Date, _ b: Date) -> ClosedRange<Double> {
            let x = degrees(at: max(a, start)), y = degrees(at: min(b, end))
            return x...max(x, y)
        }
        func mid(_ r: ClosedRange<Double>) -> CGPoint { l.point(.degrees((r.lowerBound + r.upperBound) / 2), radius: l.radius) }
        var out: [RingTarget] = []
        let name = isNight ? "Sleep" : "Nap"
        for (i, s) in sleeps.enumerated() {
            if let e = s.end {
                let r = arc(s.start, e)
                out.append(RingTarget(id: "sleep-\(i)", action: .sleep(id: s.id, isOpen: false), center: mid(r), arc: r, degrees: r.lowerBound,
                                      label: "\(name) \(RingText.range(s.start, e, calendar: calendar))", hint: "Edits it", identifier: "ring.sleep"))
            } else {
                // the sleep in progress, and its dotted expected rest
                let r = arc(s.start, max(now, openSleepExpectedEnd ?? now))
                out.append(RingTarget(id: "sleep-\(i)", action: .sleep(id: s.id, isOpen: true), center: mid(r), arc: r, degrees: r.lowerBound,
                                      label: "Asleep since \(RingText.time(s.start, calendar: calendar))", hint: "Shows the wake window", identifier: "ring.sleepNow"))
            }
        }
        for (i, n) in plannedNaps.enumerated() {
            let r = arc(n.start, n.end)
            out.append(RingTarget(id: "planned-\(i)", action: .planned(rowID: n.id), center: mid(r), arc: r, degrees: r.lowerBound,
                                  label: "Planned nap about \(RingText.time(n.at, calendar: calendar))", hint: "Shows the plan for it", identifier: "ring.planned"))
        }
        if let bed = bedtimeRowID {
            // past the planned bedtime the ring's end is now: the target is the tick, and says the planned time
            let bedAngle = bedtime.map { degrees(at: $0) } ?? DayRingGeometry.startDegrees + DayRingGeometry.sweep
            out.append(RingTarget(id: "bedtime", action: .planned(rowID: bed), center: l.point(.degrees(bedAngle), radius: l.radius), degrees: bedAngle,
                                  label: "Bedtime about \(RingText.time(bedtime ?? end, calendar: calendar))", hint: "Shows the plan for it", identifier: "ring.bedtime"))
        }
        return out
    }
}

// MARK: The cards

/// A line of a card: "Ideal put-down", "2:55 PM".
struct RingCardLine: Equatable { var label: String; var value: String }

/// A planned nap or bedtime, read only: the ideal put-down time and the expected length ("~2:55 pm for ~50 min"), and the plan's reason.
/// No main action: "Ask about this nap" is a quiet link.
struct PlannedSleepCard: Equatable {
    var rowID: String
    var isBedtime: Bool
    var title: String
    /// "~2:55 pm for ~50 min", "~7:00 pm for ~11 h 50 min", "~2:55 pm" when the plan gives no length. No put-down window.
    var summary: String
    let actionTitle: String? = nil
    /// The plan row's own explanation, when it has one.
    var why: String?
    /// The message "Ask about this nap" starts Chat with: it names the nap and its times, and the parent writes the rest.
    var askText: String

    init?(row: PlanRow, calendar: Calendar) {
        guard row.isSleep else { return nil }
        let g = row.gradient
        let ideal = g?.idealDown ?? row.likely
        // a nap: the length the ring draws for it (and the list says); bedtime: the night the plan gives, when it gives one
        let length = row.kind == PlanKind.nap ? HomeModel.durationText(TimeInterval(DayRingGeometry.plannedNapMinutes(row) * 60))
            : g?.shouldWakeBy.map { $0.timeIntervalSince(ideal) }.flatMap { $0 > 0 ? HomeModel.durationText($0) : nil }
        rowID = row.id
        isBedtime = row.kind == PlanKind.bedtime
        title = isBedtime ? "Bedtime" : "Next nap"
        summary = "~\(Fmt.clockAmPm(ideal, calendar: calendar))" + (length.map { " for ~\($0)" } ?? "")
        let why = row.why?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.why = why?.isEmpty == false ? why : nil
        let at = RingText.time(ideal, calendar: calendar)
        askText = "About \(isBedtime ? "bedtime" : "the nap") at about \(at)\(length.map { " (about \($0))" } ?? ""): "
    }
}

/// The sleep in progress: when it began, how long so far, the wake window, and the existing actions (wake up, edit the start).
struct CurrentSleepCard: Equatable {
    var sleepID: String
    var title: String
    var lines: [RingCardLine]
    var askText: String
    /// The main action; Edit start is the secondary.
    let actionTitle = "Wake up"

    /// Nil when nothing is asleep. The wake window is the sleep's own row's; by night, for a later sleep of the night, the bedtime row's
    /// morning window (as the ring shows it).
    init?(home h: HomeModel, plan: PlanDTO?, now: Date, calendar: Calendar) {
        guard let s = h.openSleep else { return nil }
        let own = h.sleepRow?.gradient.flatMap { $0.shouldWakeBy != nil || $0.mustWakeBy != nil ? $0 : nil }
        let g = own ?? (h.isNight ? plan?.rows.last(where: { $0.kind == PlanKind.bedtime })?.gradient : nil)
        sleepID = s.id
        title = h.isNight ? "Asleep now" : "Nap now"
        let since = RingText.time(s.start, calendar: calendar)
        let should = g?.shouldWakeBy.map { RingText.time($0, calendar: calendar) }, must = g?.mustWakeBy.map { RingText.time($0, calendar: calendar) }
        lines = [RingCardLine(label: "Fell asleep", value: since), RingCardLine(label: "Asleep for", value: HomeModel.durationText(now.timeIntervalSince(s.start)))]
            + (should.map { [RingCardLine(label: "Should wake by", value: $0)] } ?? [])
            + (must.map { [RingCardLine(label: "Must wake by", value: $0)] } ?? [])
        let parts = ["asleep since \(since)"] + (should.map { ["should wake by \($0)"] } ?? []) + (must.map { ["must wake by \($0)"] } ?? [])
        askText = "About the \(h.isNight ? "night sleep" : "nap") now (\(parts.joined(separator: ", "))): "
    }
}

