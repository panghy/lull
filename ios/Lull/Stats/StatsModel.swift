import Foundation

/// When a Stats day starts. Kept on this phone (`StatsPrefs`).
enum DayBoundary: String, CaseIterable, Identifiable {
    /// A calendar day: a night is split at midnight.
    case midnight
    /// From the morning wake-up to the next one: the night belongs to the day before it.
    case wake
    var id: String { rawValue }
    var title: String { self == .midnight ? "Midnight to midnight" : "Wake to wake" }
}

/// Day, Week (the last 7 complete days) or Month (the last 30 complete days).
enum StatsRange: String, CaseIterable, Identifiable {
    case day, week, month
    var id: String { rawValue }
    var title: String { rawValue.capitalized }
    /// Complete days in a Week or a Month (a Day is one day).
    var days: Int { switch self { case .day: 1; case .week: 7; case .month: 30 } }
}

/// One day's sums. A day still going (today) is not `complete` and never counts towards averages.
struct StatsDay: Equatable, Identifiable {
    var start: Date
    var end: Date
    var complete: Bool
    var id: Date { start }

    var night: TimeInterval = 0
    var naps: TimeInterval = 0
    var total: TimeInterval { night + naps }
    var napCount = 0
    /// The longest sleep, as much of it as falls in the day.
    var longest: TimeInterval = 0
    var longestSpan: DateInterval?
    /// The night's sleep in this day, from its first start to its last end (the Day view's "7:10 pm – 7:05 am").
    var nightSpan: DateInterval?
    var sleepLogged: Bool { night + naps > 0 }

    var formulaMl: Double = 0
    var breastMilkMl: Double = 0
    /// Bottles logged without a milk type.
    var unspecifiedMl: Double = 0
    var milkMl: Double { formulaMl + breastMilkMl + unspecifiedMl }
    /// The milk as ounces, added bottle by bottle (each to 0.1 oz) as the day is built, so 6 × 118 ml reads 24 oz, not 23.9. Nil on a day built
    /// by hand: the ounces are then converted from the millilitres.
    struct MilkOz: Equatable { var formula = 0.0, breast = 0.0, unspecified = 0.0, taken = 0.0, offered = 0.0 }
    var milkOz: MilkOz?
    private func round1(_ v: Double) -> Double { (v * 10).rounded() / 10 }
    /// The day's milk, in `unit`'s own terms (ml, or ounces summed per bottle).
    func milk(_ unit: VolumeUnit) -> Double { unit == .ml ? milkMl : round1(formula(.oz) + breastMilk(.oz) + unspecified(.oz)) }
    /// The bottles taken / offered in `unit`'s own terms (ounces added bottle by bottle), so the Day view's tiles agree with its milk total.
    func bottleTaken(_ unit: VolumeUnit) -> Double { unit == .ml ? bottleTakenMl : round1(milkOz?.taken ?? VolumeUnit.fromMl(bottleTakenMl)) }
    func bottleOffered(_ unit: VolumeUnit) -> Double { unit == .ml ? bottleOfferedMl : round1(milkOz?.offered ?? VolumeUnit.fromMl(bottleOfferedMl)) }
    func formula(_ unit: VolumeUnit) -> Double { unit == .ml ? formulaMl : round1(milkOz?.formula ?? VolumeUnit.fromMl(formulaMl)) }
    func breastMilk(_ unit: VolumeUnit) -> Double { unit == .ml ? breastMilkMl : round1(milkOz?.breast ?? VolumeUnit.fromMl(breastMilkMl)) }
    func unspecified(_ unit: VolumeUnit) -> Double { unit == .ml ? unspecifiedMl : round1(milkOz?.unspecified ?? VolumeUnit.fromMl(unspecifiedMl)) }
    var bottles = 0
    var bottleTakenMl: Double = 0
    var bottleOfferedMl: Double = 0
    var breastFeeds = 0
    /// Breastfeeding minutes; by side only for feeds on one side (a feed on both keeps one duration: `bothMinutes`).
    var breastMinutes: Double = 0
    var leftMinutes: Double = 0
    var rightMinutes: Double = 0
    var bothMinutes: Double = 0
    var feeds: Int { bottles + breastFeeds }
    var lastFeed: Date?
    var feedLogged: Bool { feeds > 0 }

    var diapers = 0
    /// A diaper that was both counts as wet and as dirty.
    var wet = 0
    var dirty = 0
    /// Each diaper once, by kind: wet only, dirty only, both, and (`otherDiapers`) a diaper logged without a kind.
    var wetOnly = 0
    var dirtyOnly = 0
    var bothDiapers = 0
    var otherDiapers: Int { max(0, diapers - wetOnly - dirtyOnly - bothDiapers) }
    var lastDiaper: Date?
    var diaperLogged: Bool { diapers > 0 }
    /// Statuses logged in the day or in the 12 hours before it (teething, sick, travel, regression), in order.
    var statuses: [String] = []

    var duration: TimeInterval { end.timeIntervalSince(start) }
}

/// A Week or a Month: its complete days (oldest first), today so far when the period is the current one, and the same number of days
/// before it, for the changes.
struct StatsPeriod: Equatable {
    var range: StatsRange
    var days: [StatsDay]
    var today: StatsDay?
    var previous: [StatsDay]

    /// Averages show after this many complete days with something logged.
    static let minimumDays = 3

    var loggedSleepDays: Int { days.filter(\.sleepLogged).count }
    var loggedFeedDays: Int { days.filter(\.feedLogged).count }
    var loggedDiaperDays: Int { diaperDays.count }
    var totalDiapers: Int { days.map(\.diapers).reduce(0, +) }
    /// A both counts in each.
    var totalWet: Int { days.map(\.wet).reduce(0, +) }
    var totalDirty: Int { days.map(\.dirty).reduce(0, +) }
    var fillingIn: Bool { loggedSleepDays < Self.minimumDays }

    private func average(_ ds: [StatsDay], _ f: (StatsDay) -> Double) -> Double? {
        ds.count >= Self.minimumDays ? ds.map(f).reduce(0, +) / Double(ds.count) : nil
    }
    private var sleepDays: [StatsDay] { days.filter(\.sleepLogged) }
    private var feedDays: [StatsDay] { days.filter(\.feedLogged) }
    /// Diaper averages are over the days with a diaper logged, whatever was fed.
    private var diaperDays: [StatsDay] { days.filter(\.diaperLogged) }

    var averageTotal: Double? { average(sleepDays) { $0.total } }
    var averageNight: Double? { average(sleepDays) { $0.night } }
    var averageNaps: Double? { average(sleepDays) { $0.naps } }
    var averageNapCount: Double? { average(sleepDays) { Double($0.napCount) } }
    var averageMilk: Double? { average(feedDays) { $0.milkMl } }
    /// The average day's milk in `unit`'s own terms: ounces are the per-bottle daily totals averaged.
    func averageMilk(_ unit: VolumeUnit) -> Double? { average(feedDays) { $0.milk(unit) } }
    var averageFeeds: Double? { average(feedDays) { Double($0.feeds) } }
    var averageBreastMinutes: Double? { average(feedDays) { $0.breastMinutes } }
    var averageBottles: Double? { average(feedDays) { Double($0.bottles) } }
    var averageDiapers: Double? { average(diaperDays) { Double($0.diapers) } }
    var averageWet: Double? { average(diaperDays) { Double($0.wet) } }
    var averageDirty: Double? { average(diaperDays) { Double($0.dirty) } }
    /// The average bottle (taken, and offered) over the period's bottles.
    var averageBottle: (taken: Double, offered: Double)? {
        let n = days.map(\.bottles).reduce(0, +)
        guard n > 0, loggedFeedDays >= Self.minimumDays else { return nil }
        return (days.map(\.bottleTakenMl).reduce(0, +) / Double(n), days.map(\.bottleOfferedMl).reduce(0, +) / Double(n))
    }
    var longest: StatsDay? { days.filter { $0.longest > 0 }.max { $0.longest < $1.longest } }
    /// The share of each day asleep, on average.
    var asleepShare: Double? {
        let ds = sleepDays
        guard ds.count >= Self.minimumDays else { return nil }
        return ds.map(\.total).reduce(0, +) / ds.map(\.duration).reduce(0, +)
    }
    var sides: (left: Double, right: Double, both: Double) {
        (days.map(\.leftMinutes).reduce(0, +), days.map(\.rightMinutes).reduce(0, +), days.map(\.bothMinutes).reduce(0, +))
    }

    /// The previous period's averages, for "night +26 min vs previous 30 days".
    var previousPeriod: StatsPeriod { StatsPeriod(range: range, days: previous, today: nil, previous: []) }

    func inTarget(_ band: TargetBand) -> Int { sleepDays.filter { band.contains($0.total) }.count }
    func underTarget(_ band: TargetBand) -> [StatsDay] { sleepDays.filter { $0.total < band.low * 3600 } }

    /// The 7-day average of total sleep at each day (over the logged days among the 7 up to it).
    func rollingTotal(window: Int = 7) -> [(day: StatsDay, average: Double)] {
        days.indices.compactMap { i in
            let slice = days[max(0, i - window + 1)...i].filter(\.sleepLogged)
            guard slice.count >= Self.minimumDays else { return nil }
            return (days[i], slice.map(\.total).reduce(0, +) / Double(slice.count))
        }
    }

    static func == (a: StatsPeriod, b: StatsPeriod) -> Bool { a.range == b.range && a.days == b.days && a.today == b.today && a.previous == b.previous }
}

/// Stats from the logged events, on the phone.
enum StatsEngine {
    // MARK: The night rule

    /// The core of the night: a sleep that overlaps it is night sleep.
    static let coreStartHour = 22, coreEndHour = 5
    /// An evening sleep from this hour on that lasts at least `eveningMinimum` is the night (its first stretch, before a waking).
    static let eveningHour = 18
    static let eveningMinimum: TimeInterval = 90 * 60

    /// Past sleeps carry no night flag, so Stats decides: a sleep is night sleep when it overlaps the core of the night (10 pm to 5 am,
    /// so every stretch between night wakings counts), or starts at 6 pm or later and lasts at least 90 minutes (bedtime's first stretch).
    /// Everything else is a nap: an evening catnap, a morning nap from 5 am on, a long afternoon nap.
    static func isNight(start: Date, end: Date, calendar: Calendar) -> Bool {
        let hour = calendar.component(.hour, from: start)
        if hour >= eveningHour && end.timeIntervalSince(start) >= eveningMinimum { return true }
        // the core hours from the evening before the start to the morning after it
        let day = calendar.startOfDay(for: start)
        for offset in [-1, 0] {
            guard let d = calendar.date(byAdding: .day, value: offset, to: day),
                  let a = calendar.date(bySettingHour: coreStartHour, minute: 0, second: 0, of: d),
                  let next = calendar.date(byAdding: .day, value: 1, to: d),
                  let b = calendar.date(bySettingHour: coreEndHour, minute: 0, second: 0, of: next) else { continue }
            if start < b && end > a { return true }
        }
        return false
    }

    // MARK: Day windows

    /// The morning window in which a wake-up starts a day (wake to wake), and the turn when none was logged.
    static let wakeFromHour = 3, wakeUntilHour = 12, fallbackWakeHour = 6
    /// A status logged up to this long before a day counts for it (teething at 6 pm explains the night after midnight).
    static let statusLead: TimeInterval = 12 * 3600

    /// When day `date` (a calendar day) starts, wake to wake: Up for the day that morning, else the end of the night's last stretch that
    /// morning (not a night waking, not a morning nap), else 6 am.
    static func wake(on date: Date, events: [EventDTO], calendar: Calendar) -> Date {
        let day = calendar.startOfDay(for: date)
        let hour = { (h: Int) in calendar.date(bySettingHour: h, minute: 0, second: 0, of: day) ?? day.addingTimeInterval(Double(h) * 3600) }
        let from = hour(wakeFromHour), until = hour(wakeUntilHour), fallback = hour(fallbackWakeHour)
        let inMorning = { (d: Date) in d >= from && d < until }
        if let up = events.filter({ $0.type == EventKind.dayStart && !$0.deleted && inMorning($0.start) }).map(\.start).min() { return up }
        let ends = events.compactMap { e -> Date? in
            guard e.type == EventKind.sleep, !e.deleted, let end = e.end, inMorning(end), isNight(start: e.start, end: end, calendar: calendar)
            else { return nil }
            return end
        }
        return ends.max() ?? fallback
    }

    /// The Stats day around `date`.
    static func window(containing date: Date, boundary: DayBoundary, events: [EventDTO], calendar: Calendar) -> DateInterval {
        let day = calendar.startOfDay(for: date)
        let next = calendar.date(byAdding: .day, value: 1, to: day) ?? day.addingTimeInterval(86_400)
        switch boundary {
        case .midnight:
            return DateInterval(start: day, end: next)
        case .wake:
            let today = wake(on: day, events: events, calendar: calendar)
            if date < today {
                let before = calendar.date(byAdding: .day, value: -1, to: day) ?? day.addingTimeInterval(-86_400)
                return safe(wake(on: before, events: events, calendar: calendar), today)
            }
            return safe(today, wake(on: next, events: events, calendar: calendar))
        }
    }

    private static func safe(_ a: Date, _ b: Date) -> DateInterval { DateInterval(start: min(a, b), end: max(a, b)) }

    /// The window `n` days before (negative) or after `w`.
    static func window(_ n: Int, from w: DateInterval, boundary: DayBoundary, events: [EventDTO], calendar: Calendar) -> DateInterval {
        // a moment safely inside the target day: noon of the calendar day the window starts on, moved n days
        let start = calendar.startOfDay(for: w.start)
        let noon = calendar.date(bySettingHour: 12, minute: 0, second: 0, of: start) ?? start.addingTimeInterval(12 * 3600)
        let target = calendar.date(byAdding: .day, value: n, to: noon) ?? noon.addingTimeInterval(Double(n) * 86_400)
        return window(containing: target, boundary: boundary, events: events, calendar: calendar)
    }

    // MARK: A day's sums

    /// An open sleep (no end logged) counts for at most this long from its start, as Home and History treat a forgotten end.
    static let openSleepCap: TimeInterval = 18 * 3600

    /// When a sleep ends for Stats: its end, or for an open one now, at most `openSleepCap` after it began.
    static func sleepEnd(_ e: EventDTO, now: Date) -> Date { e.end ?? min(now, e.start.addingTimeInterval(openSleepCap)) }

    static func day(_ w: DateInterval, events: [EventDTO], now: Date, calendar: Calendar) -> StatsDay {
        var d = StatsDay(start: w.start, end: w.end, complete: w.end <= now)
        let limit = min(w.end, now)
        // the day's part of each sleep, with its kind and its whole length (overlaps are merged below)
        var parts: [(a: Date, b: Date, night: Bool, whole: TimeInterval, startsHere: Bool)] = []
        for e in events where !e.deleted {
            switch e.type {
            case EventKind.sleep:
                let end = sleepEnd(e, now: now)
                guard end > e.start else { continue }
                let a = max(e.start, w.start), b = min(end, limit)
                guard b > a else { continue }
                parts.append((a, b, isNight(start: e.start, end: end, calendar: calendar), end.timeIntervalSince(e.start), e.start >= w.start))
            case EventKind.bottle where e.start >= w.start && e.start < w.end:
                let taken = e.number("takenMl") ?? 0
                d.bottles += 1; d.bottleTakenMl += taken; d.bottleOfferedMl += max(e.number("offeredMl") ?? taken, taken)
                let oz = VolumeUnit.fromMl(taken)
                var parts = d.milkOz ?? .init()
                switch e.text("milk") {
                case "formula": d.formulaMl += taken; parts.formula += oz
                case "breast_milk": d.breastMilkMl += taken; parts.breast += oz
                default: d.unspecifiedMl += taken; parts.unspecified += oz
                }
                parts.taken += oz; parts.offered += VolumeUnit.fromMl(max(e.number("offeredMl") ?? taken, taken))
                d.milkOz = parts
                d.lastFeed = max(d.lastFeed ?? e.start, e.start)
            case EventKind.breast where e.start >= w.start && e.start < w.end:
                d.breastFeeds += 1
                let minutes = max(0, min(e.end ?? now, now).timeIntervalSince(e.start) / 60).rounded()
                d.breastMinutes += minutes
                let sides = Set(e.strings("sides"))
                if sides == ["left"] { d.leftMinutes += minutes } else if sides == ["right"] { d.rightMinutes += minutes } else { d.bothMinutes += minutes }
                d.lastFeed = max(d.lastFeed ?? e.start, e.start)
            case EventKind.diaper where e.start >= w.start && e.start < w.end:
                d.diapers += 1
                let kind = e.text("kind")
                if kind == "wet" || kind == "both" { d.wet += 1 }
                if kind == "dirty" || kind == "both" { d.dirty += 1 }
                switch kind {
                case "wet": d.wetOnly += 1
                case "dirty": d.dirtyOnly += 1
                case "both": d.bothDiapers += 1
                default: break
                }
                d.lastDiaper = max(d.lastDiaper ?? e.start, e.start)
            case EventKind.status where e.start >= w.start.addingTimeInterval(-Self.statusLead) && e.start < w.end:
                if let k = e.text("kind"), !d.statuses.contains(k) { d.statuses.append(k) }
            default: break
            }
        }
        // overlapping sleeps count once (a sleep logged twice, a nap logged inside the night): merged, of the longer sleep's kind
        var merged: [(a: Date, b: Date, night: Bool, whole: TimeInterval, startsHere: Bool)] = []
        for p in parts.sorted(by: { $0.a < $1.a }) {
            if var last = merged.last, p.a < last.b {
                last.b = max(last.b, p.b)
                if p.whole > last.whole { last.night = p.night; last.whole = p.whole }
                merged[merged.count - 1] = last
            } else {
                merged.append(p)
            }
        }
        var nightStart: Date?, nightEnd: Date?
        for m in merged {
            let length = m.b.timeIntervalSince(m.a)
            if m.night {
                d.night += length
                nightStart = min(nightStart ?? m.a, m.a); nightEnd = max(nightEnd ?? m.b, m.b)
            } else {
                d.naps += length
                if m.startsHere { d.napCount += 1 }
            }
            if length > d.longest { d.longest = length; d.longestSpan = DateInterval(start: m.a, end: m.b) }
        }
        if let a = nightStart, let b = nightEnd { d.nightSpan = DateInterval(start: a, end: b) }
        return d
    }

    /// The share of the last 24 hours asleep (the Day view's today).
    static func asleepShare(last24hTo now: Date, events: [EventDTO], calendar: Calendar) -> Double {
        let w = DateInterval(start: now.addingTimeInterval(-24 * 3600), end: now)
        let d = day(w, events: events, now: now, calendar: calendar)
        return d.total / w.duration
    }

    // MARK: Periods

    /// The live events that can touch [from, to]: a sleep may have begun up to `openSleepCap` (or its logged length) before `from`.
    static func span(of events: [EventDTO], from: Date, to: Date) -> [EventDTO] {
        events.filter { e in
            guard !e.deleted, e.start <= to else { return false }
            let end = e.type == EventKind.sleep ? (e.end ?? e.start.addingTimeInterval(openSleepCap)) : e.start
            return end >= from
        }
    }

    /// The Day view: today so far at `offset` 0, then each day before it (complete).
    static func dayView(offset: Int, events: [EventDTO], now: Date, boundary: DayBoundary, calendar: Calendar) -> StatsDay {
        // the events from two days before the day to now: enough for its window (the wake-ups) and its sleeps
        let base = calendar.startOfDay(for: now)
        let from = calendar.date(byAdding: .day, value: -(offset + 2), to: base) ?? base.addingTimeInterval(-Double(offset + 2) * 86_400)
        let near = span(of: events, from: from, to: now)
        let today = window(containing: now, boundary: boundary, events: near, calendar: calendar)
        let w = offset == 0 ? today : window(-offset, from: today, boundary: boundary, events: near, calendar: calendar)
        return day(w, events: near, now: now, calendar: calendar)
    }

    /// A Week or a Month: at `offset` 0 the last 7 (or 30) complete days before today, with today apart; each offset steps one period back.
    static func period(_ range: StatsRange, offset: Int, events: [EventDTO], now: Date, boundary: DayBoundary, calendar: Calendar) -> StatsPeriod {
        let n = range.days
        // the events from just before the earliest day (the previous period's first) to now, read once
        let base = calendar.startOfDay(for: now)
        let back = (offset + 2) * n + 2
        let from = calendar.date(byAdding: .day, value: -back, to: base) ?? base.addingTimeInterval(-Double(back) * 86_400)
        let live = span(of: events, from: from, to: now)
        let today = window(containing: now, boundary: boundary, events: live, calendar: calendar)
        let end = offset * n   // days skipped before today
        let these = (1...n).reversed().map { i in
            day(window(-(end + i), from: today, boundary: boundary, events: live, calendar: calendar), events: live, now: now, calendar: calendar)
        }
        let before = (1...n).reversed().map { i in
            day(window(-(end + n + i), from: today, boundary: boundary, events: live, calendar: calendar), events: live, now: now, calendar: calendar)
        }
        let todayStats = offset == 0 ? day(today, events: live, now: now, calendar: calendar) : nil
        return StatsPeriod(range: range, days: these, today: todayStats, previous: before)
    }
}

/// The sleep a day should have by age, from total sleep only (naps included).
struct TargetBand: Equatable {
    enum Source: Equatable { case aasm, nsf }
    var low: Double
    var high: Double
    var source: Source

    func contains(_ total: TimeInterval) -> Bool { total >= low * 3600 && total <= high * 3600 }
    var label: String {
        let range = "\(Int(low))–\(Int(high)) h"
        return source == .nsf ? range + " · NSF" : range
    }

    /// By age, from the due date for a baby born early (up to 2 years): AASM (Paruthi et al. 2016, endorsed by the AAP) from 4 months:
    /// 12–16 h to 12 months, 11–14 h to 2 years, 10–13 h to 5 years; the AASM gives none under 4 months, so the National Sleep
    /// Foundation's 14–17 h (Hirshkowitz et al. 2015).
    static func band(birthDate: String?, dueDate: String?, now: Date, calendar: Calendar) -> TargetBand? {
        guard let birthDate, let born = OnboardingModel.date(birthDate, calendar: calendar) else { return nil }
        let g = BabyDraft.gregorian(like: calendar)
        let today = g.startOfDay(for: now)
        func months(from d: Date) -> Int { g.dateComponents([.month], from: g.startOfDay(for: d), to: today).month ?? 0 }
        var age = months(from: born)
        if age < 24, let dueDate, let due = OnboardingModel.date(dueDate, calendar: calendar), due > born { age = max(0, months(from: due)) }
        switch age {
        case ..<4: return TargetBand(low: 14, high: 17, source: .nsf)
        case ..<12: return TargetBand(low: 12, high: 16, source: .aasm)
        case ..<24: return TargetBand(low: 11, high: 14, source: .aasm)
        case ..<60: return TargetBand(low: 10, high: 13, source: .aasm)
        default: return nil
        }
    }
}

/// Words and numbers for Stats.
enum StatsText {
    /// "13 h 58", "11 h", "45 min".
    static func hm(_ t: TimeInterval) -> String {
        let m = Int((t / 60).rounded())
        if m < 60 { return "\(m) min" }
        return m % 60 == 0 ? "\(m / 60) h" : "\(m / 60) h \(m % 60)"
    }
    /// Minutes by side where a feed had one side: "left 14 · right 12", "left 14 · both 20"; nil when there were none.
    static func sides(left: Double, right: Double, both: Double) -> String? {
        let parts = [("left", left), ("right", right), ("both", both)].filter { $0.1 > 0 }.map { "\($0.0) \(Int($0.1.rounded()))" }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
    /// "L 52% · R 48%", only when every feed had one side (a feed on both is not split by guess).
    static func sideShare(left: Double, right: Double, both: Double) -> String? {
        guard both == 0, left + right > 0 else { return nil }
        let l = Int((left / (left + right) * 100).rounded())
        return "L \(l)% · R \(100 - l)%"
    }
}

private extension EventDTO {
    func number(_ k: String) -> Double? { if case .number(let n)? = payload[k] { return n }; return nil }
    func strings(_ k: String) -> [String] {
        if case .array(let a)? = payload[k] { return a.compactMap { if case .string(let s) = $0 { return s }; return nil } }
        return []
    }
}

/// A part of a Stats chart, for its legend key's colour.
enum StatsPart: Equatable { case night, naps, planned, target, formula, breastMilk, unspecified }

/// The legend under a chart while one of its bars (or the Day view's meter) is touched: that bar's total and its parts.
struct StatsSelectionLegend: Equatable {
    struct Key: Equatable { var part: StatsPart; var label: String }
    var title: String
    var keys: [Key]
    /// What VoiceOver reads: the title, then each key.
    var spoken: String { ([title] + keys.map(\.label)).joined(separator: ", ") }

    static let nothing = "Nothing logged"

    /// A Week or Month sleep bar: "Tue 10 Dec · 13 h 45" with Night and Naps.
    static func sleepDay(_ d: StatsDay, date: String) -> Self {
        guard d.sleepLogged else { return .init(title: "\(date) · \(nothing)", keys: []) }
        return .init(title: "\(date) · \(StatsText.hm(d.total))", keys: sleepKeys(d))
    }

    /// A Week or Month milk bar: "Tue 10 Dec · 780 ml", the breast minutes alongside, and the non-zero milk types.
    static func milkDay(_ d: StatsDay, date: String, unit: VolumeUnit = .ml) -> Self {
        guard let total = milkTotal(d, unit: unit) else { return .init(title: "\(date) · \(nothing)", keys: []) }
        return .init(title: "\(date) · \(total)", keys: milkKeys(d, unit: unit))
    }

    /// The Day view's sleep meter: "Total 13 h 58" with Night, Naps, and Planned and Target when there are some.
    static func dayMeter(_ d: StatsDay, planned: TimeInterval, band: TargetBand?) -> Self {
        var keys = sleepKeys(d, always: true)
        if planned > 0 { keys.append(.init(part: .planned, label: "Planned \(StatsText.hm(planned))")) }
        if let band { keys.append(.init(part: .target, label: "Target \(band.label)")) }
        return .init(title: "Total \(StatsText.hm(d.total))", keys: keys)
    }

    /// The Day view's milk bar: "Total 780 ml" with the non-zero milk types.
    static func dayMilk(_ d: StatsDay, unit: VolumeUnit = .ml) -> Self {
        guard let total = milkTotal(d, unit: unit) else { return .init(title: nothing, keys: []) }
        return .init(title: "Total \(total)", keys: milkKeys(d, unit: unit))
    }

    /// The day's index from a Week or Month chart's x value, "index|letter" (see `StatsBaby.axisLabel`).
    static func dayIndex(_ label: String) -> Int? {
        guard let bar = label.firstIndex(of: "|") else { return nil }
        return Int(label[..<bar])
    }

    /// A tap on the selected bar clears it, a tap on another bar moves to it, and a tap off the bars keeps it.
    static func toggle<ID: Equatable>(_ current: ID?, tapped: ID?) -> ID? {
        guard let tapped else { return current }
        return tapped == current ? nil : tapped
    }

    private static func sleepKeys(_ d: StatsDay, always: Bool = false) -> [Key] {
        [Key(part: .night, label: "Night \(StatsText.hm(d.night))"), Key(part: .naps, label: "Naps \(StatsText.hm(d.naps))")]
            .enumerated().filter { always || [d.night, d.naps][$0.offset] > 0 }.map(\.element)
    }

    private static func milkKeys(_ d: StatsDay, unit: VolumeUnit) -> [Key] {
        [(StatsPart.formula, "Formula", d.formula(unit)), (.breastMilk, "Breast milk", d.breastMilk(unit)), (.unspecified, "Not specified", d.unspecified(unit))]
            .filter { $0.2 > 0 }.map { Key(part: $0.0, label: "\($0.1) \(unit.formatShown($0.2))") }
    }

    /// "780 ml", "390 ml · 45 min breast", "45 min breast", "2 breastfeeds"; nil when nothing was logged.
    private static func milkTotal(_ d: StatsDay, unit: VolumeUnit) -> String? {
        let minutes = Int(d.breastMinutes.rounded())
        let breast = minutes > 0 ? "\(minutes) min breast" : nil
        if d.milk(unit) > 0 { return [unit.formatShown(d.milk(unit)), breast].compactMap { $0 }.joined(separator: " · ") }
        if let breast { return breast }
        if d.breastFeeds > 0 { return d.breastFeeds == 1 ? "1 breastfeed" : "\(d.breastFeeds) breastfeeds" }
        return nil
    }
}
