import Foundation

enum Fmt {
    /// Tests set this; nil means the phone's own setting.
    nonisolated(unsafe) static var use24hOverride: Bool?
    static var phoneUses24h: Bool { use24hOverride ?? uses24Hour() }

    /// "1:10" (no suffix: the reader knows the day part), or "13:10" when the phone is set to 24-hour time.
    static func clock(_ d: Date, calendar: Calendar = .current) -> String {
        let c = calendar.dateComponents([.hour, .minute], from: d)
        let h = c.hour ?? 0, m = c.minute ?? 0
        if phoneUses24h { return String(format: "%02d:%02d", h, m) }
        let h12 = h % 12 == 0 ? 12 : h % 12
        return m == 0 ? "\(h12):00" : String(format: "%d:%02d", h12, m)
    }
    /// A time in a sentence (the Home headline): "5:25pm" on a 12-hour phone, "17:25" on a 24-hour one.
    static func headlineClock(_ d: Date, calendar: Calendar = .current) -> String {
        if phoneUses24h { return clock(d, calendar: calendar) }
        let h = calendar.component(.hour, from: d)
        return clock(d, calendar: calendar) + (h < 12 ? "am" : "pm")
    }
    /// A time as the zone bar shows it: "1:10" with a small "PM", or "13:10" in the phone's 24-hour style.
    struct ZoneClock: Equatable {
        var main: String
        var suffix: String?
        var text: String { suffix.map { main + " " + $0 } ?? main }
    }
    static func zoneClock(_ d: Date, calendar: Calendar = .current, use24h: Bool = phoneUses24h) -> ZoneClock {
        let h = calendar.component(.hour, from: d), m = calendar.component(.minute, from: d)
        if use24h { return ZoneClock(main: String(format: "%02d:%02d", h, m), suffix: nil) }
        return ZoneClock(main: String(format: "%d:%02d", h % 12 == 0 ? 12 : h % 12, m), suffix: h < 12 ? "AM" : "PM")
    }
    /// Whether the phone shows 24-hour time (Settings, General, Date & Time, or the region's style).
    static func uses24Hour(locale: Locale = .autoupdatingCurrent) -> Bool {
        !(DateFormatter.dateFormat(fromTemplate: "j", options: 0, locale: locale) ?? "h a").contains("a")
    }
    static func clockAmPm(_ d: Date, calendar: Calendar = .current) -> String {
        let h = calendar.component(.hour, from: d)
        if phoneUses24h { return clock(d, calendar: calendar) }
        return clock(d, calendar: calendar) + (h < 12 ? " am" : " pm")
    }
    static func duration(_ s: TimeInterval) -> String {
        let m = max(0, Int(s / 60))
        if m < 60 { return "\(m) min" }
        return String(format: "%d h %02d", m / 60, m % 60)
    }
    static func timer(_ s: TimeInterval) -> String {
        let t = max(0, Int(s))
        let h = t / 3600, m = (t % 3600) / 60, sec = t % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, sec) : String(format: "%d:%02d", m, sec)
    }
    static func dayTitle(_ d: Date, now: Date, calendar: Calendar = .current) -> String {
        if calendar.isDate(d, inSameDayAs: now) { return "Today" }
        if let y = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(d, inSameDayAs: y) { return "Yesterday" }
        let f = DateFormatter(); f.dateFormat = "EEEE, MMM d"; f.calendar = calendar
        return f.string(from: d)
    }
}

/// What Home shows, derived from the cached events and plan. No network involved.
struct HomeModel: Equatable {
    /// A stir is a moment, not a phase: he stays asleep (`stirAt` says when).
    enum Phase: String { case awake, asleep }
    enum ZoneKind { case putDown, wake }
    struct Zone: Equatable {
        var kind: ZoneKind
        var progress: Double
        /// Past the ideal / can-wake point, color deepens.
        var intensity: Double
        var label: String?
        var mustPoint: Date?
    }

    var phase: Phase
    var since: Date
    var openSleep: EventDTO?
    var openFeed: EventDTO?
    var zone: Zone?
    var nextLine: String?
    var upcoming: [PlanRow]
    var sleepRow: PlanRow?
    /// False when nothing says when the day began (no plan and nothing logged): then no "Awake for 14 h" is shown.
    var sinceKnown = true
    /// When the baby stirred in the open sleep, if he did.
    var stirAt: Date?
    /// Between bedtime and the morning: the ring shows the night and the bar the morning window.
    var isNight = false
    /// When the night closes (the bedtime row's can-wake-from, else 5:00 AM), while it is night.
    var nightCloseAt: Date?
    /// Finished sleeps of the last day and a half: whether a planned nap was had (`OverdueSleep`).
    var pastSleeps: [DateInterval] = []

    var title: String {
        switch phase {
        case .awake: "Awake"
        case .asleep: "Asleep"
        }
    }

    static func make(events: [EventDTO], plan: PlanDTO?, now: Date, calendar: Calendar = .current) -> HomeModel {
        let live = events.filter { !$0.deleted }
        let sleeps = live.filter { $0.type == EventKind.sleep }.sorted { $0.start < $1.start }
        let openSleep = sleeps.last(where: { $0.end == nil && $0.start <= now })
        // only a breast feed runs: a bottle is instant, and the server stores one logged in chat with no end (`endAt: null`)
        let openFeed = live.filter { $0.type == EventKind.breast && $0.end == nil && $0.start <= now }
            .max(by: { $0.start < $1.start })
        let rows = (plan?.rows ?? []).sorted { $0.likely < $1.likely }
        let past = sleeps.compactMap { e -> DateInterval? in
            guard let end = e.end, end <= now, end > e.start, now.timeIntervalSince(end) < 36 * 3600 else { return nil }
            return DateInterval(start: e.start, end: end)
        }

        var nightInfo = nightStatus(sleeps: sleeps, openSleep: openSleep, plan: plan, now: now, calendar: calendar)
        // Up for the day ends the night at once, without waiting for the re-plan
        if nightInfo.night, upForTheDay(live: live, sleeps: sleeps, openSleep: openSleep, plan: plan, now: now, calendar: calendar) {
            nightInfo = (false, nightInfo.closeAt)
        }
        let night = nightInfo.night
        if let s = openSleep {
            let stirEvent = live.filter { $0.type == EventKind.stir && $0.start >= s.start && $0.start <= now }.max(by: { $0.start < $1.start })
            let row = row(for: s, rows: rows)
            let after = rows.filter { $0.likely > (row?.likely ?? s.start) && $0.id != row?.id && $0.isSleep }
            // a stir is a moment: Home stays asleep (the status card says "Stirred at …" with Back asleep)
            return HomeModel(phase: .asleep, since: s.start, openSleep: s, openFeed: openFeed,
                             zone: wakeZone(sleep: s, row: row, now: now), nextLine: nextLine(after, calendar: calendar),
                             upcoming: rows.filter { $0.likely > (row?.likely ?? s.start) && $0.id != row?.id }, sleepRow: row,
                             stirAt: stirEvent?.start, isNight: night, nightCloseAt: night ? nightInfo.closeAt : nil, pastSleeps: past)
        }
        // A running feed adds its own bar: Home stays Awake, with its window.
        let lastWakeEvent = sleeps.compactMap { $0.end }.filter { $0 <= now }.max()
        let known = lastWakeEvent != nil || plan?.dayStart != nil
        let lastWake = lastWakeEvent ?? plan?.dayStart ?? calendar.startOfDay(for: now)
        let up = rows.filter { ($0.gradient?.mustDownBy ?? $0.latest) > now || $0.likely > now }
        let nextSleep = up.first(where: { $0.isSleep })
        return HomeModel(phase: .awake, since: lastWake, openSleep: nil, openFeed: openFeed,
                         zone: nextSleep.flatMap { putDownZone(row: $0, from: lastWake, now: now) },
                         nextLine: nextLine(up.filter { $0.isSleep }, calendar: calendar), upcoming: up, sleepRow: nextSleep,
                         sinceKnown: known, isNight: night, nightCloseAt: night ? nightInfo.closeAt : nil, pastSleeps: past)
    }

    /// Whether a sleep is the night's: it began before 5:00 in the morning, or from 75 minutes before the plan's bedtime row for
    /// this evening (or from 6:30 PM when the plan has none). A nap at 6:05 PM with the bedtime at 8:30 is a nap.
    /// A `day_start` logged since the night began (and no sleep since it): the parent ended the night.
    static func upForTheDay(live: [EventDTO], sleeps: [EventDTO], openSleep: EventDTO?, plan: PlanDTO?, now: Date, calendar: Calendar) -> Bool {
        guard let d = live.filter({ $0.type == EventKind.dayStart && $0.start <= now }).max(by: { $0.start < $1.start }) else { return false }
        let nightSleeps = sleeps.filter { $0.start <= now && ($0.id == plan?.night?.sleepEventId || isNightSleep($0, plan: plan, calendar: calendar)) }
        guard let nightStart = nightSleeps.map(\.start).max() ?? plan?.night?.startedAt else { return now.timeIntervalSince(d.start) < 12 * 3600 }
        // a sleep that began after it (the next evening's) is a new night
        if let o = openSleep, o.start > d.start { return false }
        return d.start > nightStart
    }

    static func isNightSleep(_ s: EventDTO, plan: PlanDTO?, calendar: Calendar) -> Bool {
        let minutes = calendar.component(.hour, from: s.start) * 60 + calendar.component(.minute, from: s.start)
        if minutes < 5 * 60 { return true }
        if let bed = eveningBedtime(for: s.start, plan: plan, calendar: calendar) { return s.start >= bed.addingTimeInterval(-75 * 60) }
        return minutes >= 18 * 60 + 30
    }

    /// The plan's bedtime row for the evening of a sleep that starts at `t`: its `likely` lies between noon of that day and 5:00 the next
    /// morning. A plan of the day before, or one that holds tomorrow's bedtime only, has none, and the 18:30 rule decides.
    static func eveningBedtime(for t: Date, plan: PlanDTO?, calendar: Calendar) -> Date? {
        let noon = calendar.startOfDay(for: t).addingTimeInterval(12 * 3600)
        let end = noon.addingTimeInterval(17 * 3600)
        return (plan?.rows ?? []).filter { $0.kind == PlanKind.bedtime && $0.likely >= noon && $0.likely <= end }.map(\.likely).max()
    }

    /// A sleep that began in the afternoon or evening and is still going when the bedtime has come has become the night: an open sleep
    /// at 10:20 PM is not a nap. "Has come" is the first bedtime row after the sleep began (the bedtime itself, so a late nap at
    /// 5:56 PM is not turned into a night), else 8 PM. A bedtime before the sleep began (yesterday's plan) counts for nothing.
    static func runsIntoTheNight(_ s: EventDTO, plan: PlanDTO?, now: Date, calendar: Calendar) -> Bool {
        guard calendar.component(.hour, from: s.start) >= 12, let begins = nightBegins(forSleepStarting: s.start, plan: plan, calendar: calendar) else { return false }
        // A sleep still going counts until he wakes: the clock is not asked again (so no flip to the day at 5:30 while he sleeps).
        // One that has ended counts when it was going at that time, and for 24 hours from its start (as the server judges it).
        return now >= begins && now.timeIntervalSince(s.start) < 24 * 3600
    }

    /// When a sleep that began in the afternoon or evening becomes the night: at its start when that is 8 PM or later; else the first bedtime
    /// row after it began; else 8 PM. A catnap from before 8 PM waits for the bedtime row (bedtime 9 PM: a catnap from 7:20 is not the night
    /// at 8:05).
    static func nightBegins(forSleepStarting start: Date, plan: PlanDTO?, calendar: Calendar) -> Date? {
        let eight = calendar.startOfDay(for: start).addingTimeInterval(20 * 3600)
        // a sleep that STARTS at 8 PM or later is the night, whatever bedtime row is ahead
        if start >= eight { return start }
        let beds = (plan?.rows ?? []).filter { $0.kind == PlanKind.bedtime && $0.likely >= start && $0.likely.timeIntervalSince(start) < 14 * 3600 }.map(\.likely)
        return beds.min() ?? eight
    }

    /// When a wake-up ends the night: the can-wake-from time of the bedtime row the night began at, when it lies within 18 hours of the
    /// start, else 5:00 AM after it began. A wake before it is a stir in the night.
    static func morningStarts(forStart start: Date, plan: PlanDTO?, calendar: Calendar) -> Date {
        // the server takes it from any bedtime row: it must lie after the start of the night and within 18 hours of it
        let can = (plan?.rows ?? []).filter { $0.kind == PlanKind.bedtime }.compactMap { $0.gradient?.canWakeFrom }
            .filter { $0 > start && $0.timeIntervalSince(start) <= 18 * 3600 }.min()
        if let can { return can }
        let day = calendar.startOfDay(for: start)
        let fivePlus = calendar.date(byAdding: .day, value: calendar.component(.hour, from: start) < 5 ? 0 : 1, to: day) ?? day
        return calendar.date(bySettingHour: 5, minute: 0, second: 0, of: fivePlus) ?? fivePlus
    }

    /// Night. With a plan that carries `night` (the model's decision, the server's clock rule behind it) the night view shows exactly
    /// while the night is open; a sleep newer than the plan follows the clock rule until the plan catches up; and an open night with
    /// the baby up when the close time comes is over (the server only says so with its next plan). Without the field (an older server,
    /// or no plan yet) the clock rule alone decides, the same as the server's.
    static func nightState(sleeps: [EventDTO], openSleep: EventDTO?, plan: PlanDTO?, now: Date, calendar: Calendar) -> Bool {
        nightStatus(sleeps: sleeps, openSleep: openSleep, plan: plan, now: now, calendar: calendar).night
    }

    /// The same, with the time the night closes (for the status line).
    static func nightStatus(sleeps: [EventDTO], openSleep: EventDTO?, plan: PlanDTO?, now: Date, calendar: Calendar) -> (night: Bool, closeAt: Date?) {
        if let p = plan, p.nightKnown {
            if let n = p.night, n.endedAt == nil, now.timeIntervalSince(n.startedAt) < 18 * 3600 {
                let close = morningStarts(forStart: n.startedAt, plan: p, calendar: calendar)
                // a wake-up at or after the close time ends that night for good (a morning nap does not bring it back); so does being up
                // when the close time comes
                let woke = sleeps.compactMap(\.end).contains { $0 > n.startedAt && $0 >= close && $0 <= now }
                if woke || (openSleep == nil && now >= close) { return (false, close) }
                return (true, close)
            }
            if p.night == nil || p.night?.endedAt != nil {
                // closed, or no night: the day, unless a sleep the plan has not heard of says otherwise. A sleep a row of the plan
                // names, or the night's own, is known to the plan even when it changes.
                // Only a sleep the plan names as a NAP row whose end is still ahead is the model's call (the server also links the open sleep
                // to the nearest row itself, which can be the bedtime row, so a name on another row says nothing). A sleep that began
                // before the plan and is still going is judged by time: the night when the bedtime came after the plan was saved.
                var napDecided = Set(p.rows.filter { $0.kind == PlanKind.nap && ($0.gradient?.shouldWakeBy ?? $0.gradient?.mustWakeBy ?? $0.likely.addingTimeInterval(65 * 60)) > now }
                                        .compactMap(\.sleepEventId))
                if let id = p.night?.sleepEventId { napDecided.insert(id) }
                // A sleep the model tied to a nap row that has run its course is still the model's: it becomes the night when the bedtime
                // comes, not when the nap row's wake time passes (the whole clock rule would call a sleep from 75 minutes before bedtime
                // the night).
                let napTied = Set(p.rows.filter { $0.kind == PlanKind.nap }.compactMap(\.sleepEventId))
                if let s = sleeps.last(where: { napTied.contains($0.id) && !napDecided.contains($0.id) && $0.end == nil && $0.start <= now }),
                   let begins = nightBegins(forSleepStarting: s.start, plan: plan, calendar: calendar), p.createdAt < begins, now >= begins,
                   runsIntoTheNight(s, plan: plan, now: now, calendar: calendar) {
                    return (true, morningStarts(forStart: s.start, plan: plan, calendar: calendar))
                }
                let fresh = sleeps.filter { s in
                    if napDecided.contains(s.id) || napTied.contains(s.id) { return false }
                    if max(s.start, s.updatedAt) > p.createdAt { return true }
                    guard s.end == nil, let begins = nightBegins(forSleepStarting: s.start, plan: plan, calendar: calendar) else { return false }
                    return p.createdAt < begins
                }
                if fresh.isEmpty { return (false, nil) }
                return clockNightStatus(sleeps: fresh, plan: plan, now: now, calendar: calendar)
            }
        }
        return clockNightStatus(sleeps: sleeps, plan: plan, now: now, calendar: calendar)
    }

    /// The clock rule: a night sleep counts for 14 hours from when it BEGAN (last night's does not show in the afternoon); the morning
    /// has begun once he woke at or after the close time, or is up when it comes.
    static func clockNight(sleeps: [EventDTO], plan: PlanDTO?, now: Date, calendar: Calendar) -> Bool {
        clockNightStatus(sleeps: sleeps, plan: plan, now: now, calendar: calendar).night
    }
    static func clockNightStatus(sleeps: [EventDTO], plan: PlanDTO?, now: Date, calendar: Calendar) -> (night: Bool, closeAt: Date?) {
        let open = sleeps.last(where: { $0.end == nil && $0.start <= now })
        let openers = sleeps.filter { s in
            // display rule: how long a night stays on screen (an ended sleep for 14 h from its start); not the server's 24 h night rule
            guard s.start <= now, now.timeIntervalSince(s.start) < (s.end == nil ? 24 : 14) * 3600 else { return false }
            if let e = s.end, e.timeIntervalSince(s.start) < 20 * 60 { return false }   // a false start
            if isNightSleep(s, plan: plan, calendar: calendar) { return true }
            // a sleep that was going when the bedtime came
            return runsIntoTheNight(s, plan: plan, now: s.end ?? now, calendar: calendar)
        }
        guard let first = openers.min(by: { $0.start < $1.start }) else {
            let m = calendar.component(.hour, from: now) * 60 + calendar.component(.minute, from: now)
            return m < 5 * 60 ? (true, calendar.date(bySettingHour: 5, minute: 0, second: 0, of: now)) : (false, nil)
        }
        let morning = morningStarts(forStart: first.start, plan: plan, calendar: calendar)
        if open == nil && now >= morning { return (false, morning) }
        let woke = sleeps.compactMap { $0.end }.contains { $0 > first.start && $0 <= now && $0 >= morning && calendar.component(.hour, from: $0) < 12 }
        return (!woke, morning)
    }

    /// The plan row a sleep that started at `t` belongs to: a sleep row whose window, widened by
    /// 2 h before the first cue and 1 h after the must-be-down point, contains `t`. Nearest wins.
    /// The plan row a sleep belongs to: the row the planner marked with this sleep's id, else the nearest by the clock.
    static func row(for sleep: EventDTO, rows: [PlanRow]) -> PlanRow? {
        rows.first { $0.isSleep && $0.sleepEventId == sleep.id }
            ?? nearestSleepRow(to: sleep.start, rows: rows.filter { $0.sleepEventId == nil })
    }

    static func nearestSleepRow(to t: Date, rows: [PlanRow]) -> PlanRow? {
        rows.filter { r in
            guard r.isSleep else { return false }
            let lo = (r.gradient?.cueFrom ?? r.earliest).addingTimeInterval(-2 * 3600)
            let hi = (r.gradient?.mustDownBy ?? r.hardLimit ?? r.latest).addingTimeInterval(3600)
            return t >= lo && t <= hi
        }
        .min(by: { abs($0.likely.timeIntervalSince(t)) < abs($1.likely.timeIntervalSince(t)) })
    }

    static func wakeZone(sleep: EventDTO, row: PlanRow?, now: Date) -> Zone? {
        guard let g = row?.gradient else { return nil }
        let must = g.mustWakeBy ?? g.shouldWakeBy
        guard let end = must ?? g.shouldWakeBy else { return nil }
        let total = max(1, end.timeIntervalSince(sleep.start))
        let progress = min(1, max(0, now.timeIntervalSince(sleep.start) / total))
        let canWake = g.canWakeFrom ?? g.shouldWakeBy
        let inZone = canWake.map { now >= $0 } ?? false
        var label: String?
        if inZone, let by = g.shouldWakeBy ?? g.mustWakeBy { label = "Wake by \(Fmt.clock(by))" }
        var intensity = 0.0
        if let cw = canWake, now >= cw { intensity = min(1, max(0.15, now.timeIntervalSince(cw) / max(1, end.timeIntervalSince(cw)))) }
        return Zone(kind: .wake, progress: progress, intensity: intensity, label: label, mustPoint: end)
    }

    static func putDownZone(row: PlanRow, from: Date, now: Date) -> Zone? {
        let g = row.gradient
        let must = g?.mustDownBy ?? row.hardLimit ?? row.latest
        let total = max(1, must.timeIntervalSince(from))
        let progress = min(1, max(0, now.timeIntervalSince(from) / total))
        let ideal = g?.idealDown ?? row.likely
        var label: String?
        if now >= (g?.cueFrom ?? ideal) { label = "Down by \(Fmt.clock(must))" }
        var intensity = 0.0
        if now >= ideal { intensity = min(1, max(0.15, now.timeIntervalSince(ideal) / max(1, must.timeIntervalSince(ideal)))) }
        return Zone(kind: .putDown, progress: progress, intensity: intensity, label: label, mustPoint: must)
    }

    static func nextLine(_ rows: [PlanRow], calendar: Calendar) -> String? {
        let nap = rows.first(where: { $0.kind == PlanKind.nap })
        let bed = rows.first(where: { $0.kind == PlanKind.bedtime })
        var parts: [String] = []
        if let nap { parts.append("nap ~\(Fmt.clock(nap.likely, calendar: calendar))") }
        if let bed { parts.append("bed ~\(Fmt.clock(bed.likely, calendar: calendar))") }
        return parts.isEmpty ? nil : "Next: " + parts.joined(separator: " · ")
    }
}

/// Local time-shift: applied at once when an event is logged, until the model plan arrives.
enum PlanShift {
    /// A sleep starts at `t`: move the matching row, and everything after it, by the difference.
    static func sleepStarted(plan: PlanDTO, at t: Date, eventID: String? = nil) -> PlanDTO {
        let rows = plan.rows.sorted { $0.likely < $1.likely }
        guard let row = rows.first(where: { $0.isSleep && eventID != nil && $0.sleepEventId == eventID })
                ?? HomeModel.nearestSleepRow(to: t, rows: rows.filter { $0.sleepEventId == nil || eventID == nil }) else { return plan }
        let delta = t.timeIntervalSince(row.gradient?.idealDown ?? row.likely)
        return shift(plan, from: row.likely.addingTimeInterval(-1), by: delta)
    }

    /// A sleep ends at `t`. The plan expected a wake between `canWakeFrom` and `shouldWakeBy`: a wake inside
    /// that window moves nothing, and a wake outside it moves the later rows by the distance to the window.
    static func sleepEnded(plan: PlanDTO, sleepStart: Date, at t: Date, eventID: String? = nil) -> PlanDTO {
        let rows = plan.rows.sorted { $0.likely < $1.likely }
        guard let row = rows.first(where: { $0.isSleep && eventID != nil && $0.sleepEventId == eventID })
                ?? HomeModel.nearestSleepRow(to: sleepStart, rows: rows.filter { $0.sleepEventId == nil || eventID == nil }),
              isNap(start: sleepStart, end: t, row: row),
              let from = row.gradient?.canWakeFrom ?? row.gradient?.shouldWakeBy,
              let to = row.gradient?.shouldWakeBy ?? row.gradient?.canWakeFrom else { return plan }
        let raw = t < from ? t.timeIntervalSince(from) : (t > to ? t.timeIntervalSince(to) : 0)
        // A stopgap until the model's plan arrives: never more than an hour.
        let delta = min(maxShift, max(-maxShift, raw))
        return shift(plan, from: row.likely.addingTimeInterval(1), by: delta, exclude: row.id)
    }

    /// A finished sleep shorter than this is a failed attempt or a resettle, not the row's nap.
    static let minNap: TimeInterval = 20 * 60
    static let maxShift: TimeInterval = 3600
    /// A sleep that started further than this from the row's ideal put-down time is not that row's nap.
    static let startSlack: TimeInterval = 90 * 60

    /// Whether a finished sleep counts as the nap of `row`, for the plan shift and for the backup nudges.
    static func isNap(start: Date, end: Date, row: PlanRow) -> Bool {
        guard end.timeIntervalSince(start) >= minNap else { return false }
        return abs(start.timeIntervalSince(row.gradient?.idealDown ?? row.likely)) <= startSlack
    }

    static func shift(_ plan: PlanDTO, from: Date, by delta: TimeInterval, exclude: String? = nil) -> PlanDTO {
        guard abs(delta) >= 30 else { return plan }
        var p = plan
        p.rows = plan.rows.map { $0.likely > from && $0.id != exclude ? $0.shifted(by: delta) : $0 }
        p.status = "shifted"
        return p
    }
}

enum EventText {
    static func title(_ e: EventDTO, baby: BabyRef = .they) -> String {
        switch e.type {
        case EventKind.sleep: "Sleep"
        case EventKind.breast: "Breast feed"
        case EventKind.bottle: "Bottle"
        case EventKind.diaper: "Diaper"
        case EventKind.cue: "Cue"
        case EventKind.stir: "Stir"
        case EventKind.decision: DecisionText.question(e, baby: baby)
        case EventKind.note: "Note"
        case EventKind.status: "Status"
        case EventKind.settled: "Back asleep"
        case EventKind.dayStart: "Up for the day"
        default: e.type.capitalized
        }
    }

    static func icon(_ e: EventDTO) -> String {
        switch e.type {
        case EventKind.sleep: "moon.zzz.fill"
        case EventKind.breast: "heart.fill"
        case EventKind.bottle: "drop.fill"
        case EventKind.diaper: "checkmark.circle"
        case EventKind.cue: "eye"
        case EventKind.stir: "waveform"
        case EventKind.decision: "arrow.turn.down.right"
        case EventKind.note: "note.text"
        case EventKind.settled: "moon.zzz"
        case EventKind.dayStart: "sun.max.fill"
        default: "circle"
        }
    }

    static func detail(_ e: EventDTO, baby: BabyRef = .they) -> String {
        let p = e.payload
        switch e.type {
        case EventKind.bottle:
            let ml = (p["takenMl"] ?? p["offeredMl"])?.doubleValue.map { "\(Int($0.rounded())) ml" }
            return [ml, e.text("milk")?.replacingOccurrences(of: "_", with: " ")].compactMap { $0 }.joined(separator: " · ")
        case EventKind.diaper: return (e.text("kind") ?? "").capitalized
        case EventKind.breast: return (p["sides"]?.arrayValue ?? []).compactMap(\.stringValue).map(\.capitalized).joined(separator: " + ")
        case EventKind.cue: return (e.text("kind") ?? "").replacingOccurrences(of: "_", with: " ").capitalized
        case EventKind.stir:
            let level = (e.text("level") ?? "").capitalized
            let details = StirDetail.plainWords(e.payload["details"], level: e.text("level"))
            return details.isEmpty ? level : [level, details].filter { !$0.isEmpty }.joined(separator: " · ")
        case EventKind.decision: return DecisionText.answer(e, baby: baby)
        case EventKind.note: return e.text("text") ?? ""
        case EventKind.status: return (e.text("kind") ?? "").capitalized
        case EventKind.sleep: return (e.text("location") ?? "").capitalized
        default: return ""
        }
    }

    /// The detail lines of an entry that has no editable fields (a cue, a stir, a status): a label and a plain value, never a payload key.
    static func plainLines(_ e: EventDTO) -> [(label: String, value: String)] {
        if e.type == EventKind.stir {
            // the level, then what the parent saw, each on its own line
            let level = (e.text("level") ?? "").capitalized
            let details = StirDetail.plainWords(e.payload["details"], level: e.text("level"))
            var lines: [(label: String, value: String)] = level.isEmpty ? [] : [(title(e), level)]
            if !details.isEmpty { lines.append(("Details", details.prefix(1).uppercased() + details.dropFirst())) }
            return lines
        }
        let value = detail(e)
        return value.isEmpty ? [] : [(title(e), value)]
    }

    static func when(_ e: EventDTO, now: Date) -> String {
        let s = Fmt.clockAmPm(e.start)
        guard let end = e.end, end > e.start.addingTimeInterval(59) else { return s }
        return "\(s) – \(Fmt.clockAmPm(end))"
    }
}


// MARK: Night waking, Up for the day and Back asleep

/// The wake button while he is asleep: Awake by day; at night Night waking (it ends the sleep, never the night), and from 90 minutes
/// before the morning window, Up for the day (it ends the sleep and the night; the day starts then and the model re-plans).
enum WakeKind: Equatable {
    case awake, nightWaking, upForTheDay
    static let lateWindow: TimeInterval = 90 * 60

    static func of(_ h: HomeModel, now: Date) -> WakeKind {
        guard h.isNight else { return .awake }
        if let close = h.nightCloseAt, now >= close.addingTimeInterval(-lateWindow) { return .upForTheDay }
        return .nightWaking
    }
    var title: String {
        switch self { case .awake: "Awake"; case .nightWaking: "Night waking"; case .upForTheDay: "Up for the day" }
    }
}

/// Awake late at night (from 90 minutes before the morning window): "Awake since 4:55 AM. Up for good?", with an Up for the day pill.
enum UpLine {
    static func text(_ h: HomeModel, now: Date, calendar: Calendar) -> String? {
        guard h.isNight, h.phase == .awake, h.sinceKnown, let close = h.nightCloseAt, now >= close.addingTimeInterval(-WakeKind.lateWindow) else { return nil }
        return "Awake since \(Fmt.zoneClock(h.since, calendar: calendar).text). Up for good?"
    }
}

/// After a stir in the open sleep: "Stirred at 1:20 AM" with a Back asleep pill. It goes once he is back asleep (`settled`), once
/// something else is logged after the stir, after about an hour, or when he is awake.
struct StirLine: Equatable {
    var stirs: [Date]
    var lastStir: Date { stirs.last! }
    static let lasts: TimeInterval = 60 * 60

    static func make(events: [EventDTO], now: Date, calendar: Calendar) -> StirLine? {
        let live = events.filter { !$0.deleted && $0.start <= now }
        guard let sleep = live.filter({ $0.type == EventKind.sleep && $0.end == nil }).max(by: { $0.start < $1.start }) else { return nil }
        let after = live.filter { $0.start >= sleep.start && $0.id != sleep.id }.sorted { $0.start < $1.start }
        // the stirs since the last settle
        let lastSettle = after.last(where: { $0.type == EventKind.settled })?.start ?? sleep.start
        let stirs = after.filter { $0.type == EventKind.stir && $0.start >= lastSettle }.map(\.start)
        guard let last = stirs.last, now.timeIntervalSince(last) <= lasts else { return nil }
        // another event since the last stir (a feed, a diaper, a settle): the line has done its job
        if after.contains(where: { $0.start > last && ![EventKind.stir, EventKind.status, EventKind.decision].contains($0.type) }) { return nil }
        return StirLine(stirs: stirs, calendar: calendar)
    }

    private let calendar: Calendar
    init(stirs: [Date], calendar: Calendar) { self.stirs = stirs; self.calendar = calendar }
    static func == (a: StirLine, b: StirLine) -> Bool { a.stirs == b.stirs }

    /// "Stirred at 1:20 AM", "Stirred at 1:20 and 1:34 AM", "Stirred 3 times, last at 1:48 AM".
    var text: String {
        let last = Fmt.zoneClock(lastStir, calendar: calendar)
        switch stirs.count {
        case 1: return "Stirred at \(last.text)"
        case 2:
            let first = Fmt.zoneClock(stirs[0], calendar: calendar)
            return "Stirred at \(first.suffix == last.suffix ? first.main : first.text) and \(last.text)"
        default: return "Stirred \(stirs.count) times, last at \(last.text)"
        }
    }
}
