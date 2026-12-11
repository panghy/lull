import Foundation

/// The numbers and words of Home v2, apart from the views so they can be tested.

struct ZoneBarModel: Equatable {
    struct Mark: Equatable { var label: String; var time: Date }
    var title: String
    var start: Date
    var end: Date
    var marks: [Mark]

    func fraction(of t: Date) -> Double { min(1, max(0, t.timeIntervalSince(start) / max(1, end.timeIntervalSince(start)))) }

    func timeLeft(now: Date) -> String {
        let left = end.timeIntervalSince(now)
        if left <= 0 { return "past the limit" }
        return HomeModel.durationText(left) + " left"
    }
}

extension HomeModel {
    /// "46 min", "2 h 12 min", "3 h". No seconds.
    static func durationText(_ s: TimeInterval) -> String {
        let m = max(0, Int(s / 60))
        if m < 60 { return "\(m) min" }
        return m % 60 == 0 ? "\(m / 60) h" : "\(m / 60) h \(m % 60) min"
    }

    var centerLabel: String {
        switch phase {
        case .asleep, .stirring: "Asleep for"
        case .awake: "Awake for"
        case .feeding: "Feeding for"
        }
    }

    func centerValue(now: Date) -> String { Self.durationText(now.timeIntervalSince(since)) }

    /// "wake by 1:10" or "down by 3:10", from the plan.
    func chip(now: Date, calendar: Calendar = .current) -> String? {
        guard let z = zone, let must = z.mustPoint else { return nil }
        return (z.kind == .wake ? "wake by " : "down by ") + Fmt.clock(must, calendar: calendar)
    }

    /// The sleep-zone bar: the labeled marks of the window and the time left.
    func zoneBar(now: Date) -> ZoneBarModel? {
        guard let row = sleepRow, let g = row.gradient else { return nil }
        func marks(_ items: [(String, Date?)]) -> [ZoneBarModel.Mark] {
            items.compactMap { l, d in d.map { ZoneBarModel.Mark(label: l, time: $0) } }
        }
        switch phase {
        case .asleep, .stirring:
            guard let s = openSleep, let end = g.mustWakeBy ?? g.shouldWakeBy ?? g.canWakeFrom else { return nil }
            let m = marks([("asleep", s.start), ("can wake", g.canWakeFrom), ("should wake", g.shouldWakeBy), ("must wake", g.mustWakeBy)])
            return ZoneBarModel(title: "Wake window", start: s.start, end: end, marks: m)
        case .awake:
            guard let end = g.mustDownBy ?? row.hardLimit else { return nil }
            let m = marks([("awake", since), ("sleepy cues", g.cueFrom), ("ideal", g.idealDown), ("down by", g.mustDownBy)])
            return ZoneBarModel(title: row.kind == PlanKind.bedtime ? "Bedtime window" : "Nap window", start: since, end: end, marks: m)
        case .feeding: return nil
        }
    }

    /// A specific status line from the plan, for example "Wake by 1:10 to protect a 7:00 bedtime."
    func headline(now: Date, calendar: Calendar = .current) -> String? {
        func clock(_ d: Date) -> String { Fmt.clock(d, calendar: calendar) }
        let bed = upcoming.first(where: { $0.kind == PlanKind.bedtime })
        switch phase {
        case .asleep, .stirring:
            guard let g = sleepRow?.gradient, let by = g.mustWakeBy ?? g.shouldWakeBy else { return nil }
            if let bed, bed.id != sleepRow?.id { return "Wake by \(clock(by)) to protect a \(clock(bed.likely)) bedtime." }
            return "Wake by \(clock(by))."
        case .awake, .feeding:
            guard let next = sleepRow ?? upcoming.first(where: { $0.isSleep }) else { return nil }
            let g = next.gradient
            let inWindow = g?.cueFrom.map { now >= $0 } ?? false
            if inWindow, let down = g?.mustDownBy {
                if let bed, bed.id != next.id { return "Put him down by \(clock(down)) to keep bedtime at \(clock(bed.likely))." }
                return "Put him down by \(clock(down))."
            }
            let nap = next.kind == PlanKind.nap ? "Next nap around \(clock(next.likely))." : "Bedtime around \(clock(next.likely))."
            if next.kind == PlanKind.nap, let bed { return "\(nap) Bedtime around \(clock(bed.likely))." }
            return nap
        }
    }
}

// MARK: The ring

/// The day ring: the day from wake-up to bedtime on 270 degrees, open at the bottom.
struct DayRingGeometry: Equatable {
    var start: Date
    var end: Date
    static let startDegrees = 135.0, sweep = 270.0

    /// 135 at the wake-up (bottom left), 270 at the top, 405 at bedtime (bottom right). Outside the day: the nearest end.
    func degrees(at t: Date) -> Double {
        let f = min(1, max(0, t.timeIntervalSince(start) / max(1, end.timeIntervalSince(start))))
        return Self.startDegrees + Self.sweep * f
    }

    /// From the plan's day start and bedtime, else the first wake today (or 6:30) and 13 hours later.
    static func make(events: [EventDTO], plan: PlanDTO?, now: Date, calendar: Calendar) -> DayRingGeometry {
        let d0 = plan?.dayStart
            ?? events.filter { $0.type == EventKind.sleep }.compactMap(\.end).filter { calendar.isDate($0, inSameDayAs: now) && $0 <= now }.min()
            ?? calendar.date(bySettingHour: 6, minute: 30, second: 0, of: now)!
        let bed = plan?.rows.last(where: { $0.kind == PlanKind.bedtime })?.likely
        var d1 = bed ?? d0.addingTimeInterval(13 * 3600)
        if d1 <= d0.addingTimeInterval(3600) { d1 = d0.addingTimeInterval(13 * 3600) }
        return DayRingGeometry(start: d0, end: d1)
    }

    struct Capsule: Equatable { var id: String; var start: Date; var end: Date }
    /// Planned naps still to come: a dotted capsule from the expected start to the should-wake point (else 65 min).
    static func plannedNaps(plan: PlanDTO?, now: Date) -> [Capsule] {
        (plan?.rows ?? []).filter { $0.kind == PlanKind.nap && $0.likely > now }.sorted { $0.likely < $1.likely }.map {
            Capsule(id: $0.id, start: $0.likely, end: max($0.likely.addingTimeInterval(20 * 60), $0.gradient?.shouldWakeBy ?? $0.likely.addingTimeInterval(65 * 60)))
        }
    }

    struct FeedMark: Equatable { var id: String; var at: Date; var isBreast: Bool; var tailEnd: Date? }
    /// Feeds as icons; a feed still running has a tail to now. Diapers are not on the ring.
    static func feedMarks(events: [EventDTO], now: Date) -> [FeedMark] {
        events.filter { ($0.type == EventKind.breast || $0.type == EventKind.bottle) && !$0.deleted }.sorted { $0.start < $1.start }.map {
            FeedMark(id: $0.id, at: $0.start, isBreast: $0.type == EventKind.breast, tailEnd: $0.end == nil && $0.type == EventKind.breast ? now : nil)
        }
    }
}
