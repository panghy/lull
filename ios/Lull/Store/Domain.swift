import Foundation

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
    /// LUL-111: under 8w corrected age (or >= 8w without a >=4h night stretch in the prior 3 nights), night shows as a faint segmented band.
    var segmentedNight = false
    /// LUL-111: tonight's ring end (morning), used to scope upcoming planned night feeds to tonight.
    var nightEndAt: Date? = nil
    /// Finished sleeps of the last day and a half: whether a planned nap was had (`OverdueSleep`).
    var pastSleeps: [EventDTO] = []
    /// When the last feed logged today began (a bottle or a breast feed, running or not): "Feed now" counts from it, "Since last feed"
    /// (LUL-70). At night before noon, today is the day the night belongs to (from yesterday's midnight). Nil: none today.
    var lastFeedAt: Date? = nil

    var title: String {
        switch phase {
        case .awake: "Awake"
        case .asleep: "Asleep"
        }
    }

    static func make(events: [EventDTO], plan: PlanDTO?, now: Date, calendar: Calendar = .current, baby: BabyDTO? = nil) -> HomeModel {
        let live = events.filter { !$0.deleted }
        let sleeps = live.filter { $0.type == EventKind.sleep }.sorted { $0.start < $1.start }
        let openSleep = sleeps.last(where: { $0.end == nil && $0.start <= now })
        // only a breast feed runs: a bottle is instant, and the server stores one logged in chat with no end (`endAt: null`)
        let openFeed = live.filter { $0.type == EventKind.breast && $0.end == nil && $0.start <= now }
            .max(by: { $0.start < $1.start })
        let rows = (plan?.rows ?? []).sorted { $0.likely < $1.likely }
        let past = sleeps.filter { e in
            guard let end = e.end else { return false }
            return end <= now && end > e.start && now.timeIntervalSince(end) < 36 * 3600
        }

        var nightInfo = nightStatus(sleeps: sleeps, openSleep: openSleep, plan: plan, events: live, now: now, calendar: calendar)
        // Up for the day ends the night at once, without waiting for the re-plan
        if nightInfo.night, upForTheDay(live: live, sleeps: sleeps, openSleep: openSleep, plan: plan, now: now, calendar: calendar) {
            nightInfo = (false, nightInfo.closeAt)
        }
        let night = nightInfo.night
        let nightStart = night ? SegmentedNight.nightStart(events: live, plan: plan, now: now, calendar: calendar) : nil
        let nightEnd = nightStart.map { SegmentedNight.nightEnd(nightStart: $0, plan: plan, calendar: calendar) }
        let segmentedNight = night && nightStart.map {
            SegmentedNight.isSegmented(birthDate: baby?.birthDate, dueDate: baby?.dueDate, events: live, nightStart: $0, now: now, calendar: calendar)
        } ?? false
        let today = calendar.startOfDay(for: now)
        let feedsFrom = night && calendar.component(.hour, from: now) < 12 ? calendar.date(byAdding: .day, value: -1, to: today) ?? today : today
        let lastFeedAt = live.filter { ($0.type == EventKind.bottle || $0.type == EventKind.breast) && $0.start <= now && $0.start >= feedsFrom }
            .map(\.start).max()
        if let s = openSleep {
            let stirEvent = live.filter { $0.type == EventKind.stir && $0.start >= s.start && $0.start <= now }.max(by: { $0.start < $1.start })
            let row = row(for: s, rows: rows)
            let after = rows.filter { $0.likely > (row?.likely ?? s.start) && $0.id != row?.id && $0.isSleep }
            // a stir is a moment: Home stays asleep (the status card says "Stirred at …" with Back asleep)
            return HomeModel(phase: .asleep, since: s.start, openSleep: s, openFeed: openFeed,
                             zone: wakeZone(sleep: s, row: row, now: now), nextLine: nextLine(after, calendar: calendar),
                             upcoming: rows.filter { $0.likely > (row?.likely ?? s.start) && $0.id != row?.id }, sleepRow: row,
                             stirAt: stirEvent?.start, isNight: night, nightCloseAt: night ? nightInfo.closeAt : nil,
                             segmentedNight: segmentedNight, nightEndAt: nightEnd, pastSleeps: past,
                             lastFeedAt: lastFeedAt)
        }
        // A running feed adds its own bar: Home stays Awake, with its window.
        let lastWakeEvent = Self.lastWake(events: live, now: now)
        let known = lastWakeEvent != nil || plan?.dayStart != nil
        let lastWake = lastWakeEvent ?? plan?.dayStart ?? calendar.startOfDay(for: now)
        let up = rows.filter { ($0.gradient?.mustDownBy ?? $0.latest) > now || $0.likely > now }
        let nextSleep = up.first(where: { $0.isSleep })
        return HomeModel(phase: .awake, since: lastWake, openSleep: nil, openFeed: openFeed,
                         zone: nextSleep.flatMap { putDownZone(row: $0, from: lastWake, now: now) },
                         nextLine: nextLine(up.filter { $0.isSleep }, calendar: calendar), upcoming: up, sleepRow: nextSleep,
                         sinceKnown: known, isNight: night, nightCloseAt: night ? nightInfo.closeAt : nil,
                         segmentedNight: segmentedNight, nightEndAt: nightEnd, pastSleeps: past,
                         lastFeedAt: lastFeedAt)
    }

    /// LUL-126: the later of the last non-deleted ended sleep's `end` (`<= now`) and any non-deleted `day_start` (`<= now`).
    static func lastWake(events: [EventDTO], now: Date) -> Date? {
        EventDTO.lastWake(in: events, now: now)
    }

    /// A `day_start` logged since the night began (and no sleep since it): the parent ended the night.
    static func upForTheDay(live: [EventDTO], sleeps: [EventDTO], openSleep: EventDTO?, plan: PlanDTO?, now: Date, calendar: Calendar) -> Bool {
        guard let d = live.filter({ $0.type == EventKind.dayStart && $0.start <= now }).max(by: { $0.start < $1.start }) else { return false }
        let nightSleeps = sleeps.filter { $0.start <= now && ($0.id == plan?.night?.sleepEventId || isNightSleep($0, plan: plan, events: live, now: now, calendar: calendar)) }
        guard let nightStart = nightSleeps.map(\.start).max() ?? plan?.night?.startedAt else { return now.timeIntervalSince(d.start) < 12 * 3600 }
        // a sleep that began after it (the next evening's) is a new night
        if let o = openSleep, o.start > d.start { return false }
        return d.start > nightStart
    }

    /// Whether a sleep is night sleep.
    /// - Paid tier (`plan != nil`): began before 5:00 AM, within 30 minutes of a pre-5:00 AM night waking (LUL-124),
    ///   or from 75 minutes before the plan's bedtime row for this evening (else 6:30 PM).
    /// - Free tier (`plan == nil`): unified `NightSleepRule` (Rule A for finished sleeps, Rule B for open sleeps).
    static func isNightSleep(_ s: EventDTO, plan: PlanDTO?, events: [EventDTO] = [], now: Date? = nil, calendar: Calendar) -> Bool {
        guard let plan else {
            return NightSleepRule.isNight(s, in: events, now: now, calendar: calendar)
        }
        let minutes = calendar.component(.hour, from: s.start) * 60 + calendar.component(.minute, from: s.start)
        if minutes < 5 * 60 { return true }
        if !events.isEmpty,
           NightSleepRule.postPreFiveWakingPredecessor(startingAt: s.start, excluding: s.id, in: events, calendar: calendar) != nil {
            return true
        }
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

    /// Paid-tier (`plan != nil`) rule: a sleep that began in the afternoon or evening and is still going when the bedtime has come has
    /// become the night. Free tier (`plan == nil`) does not use `runsIntoTheNight` — `NightSleepRule` handles open and finished sleeps.
    static func runsIntoTheNight(_ s: EventDTO, plan: PlanDTO?, now: Date, calendar: Calendar) -> Bool {
        guard plan != nil else { return false }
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

    /// The morning close time for a night sleep `s`. For a sleep starting at or after 5:00 AM within 30 minutes of a
    /// pre-5:00 AM night waking (LUL-124), anchors to the predecessor's start so the close stays on the same morning
    /// instead of advancing to tomorrow's 5:00 AM.
    static func morningClose(forSleep s: EventDTO, plan: PlanDTO?, events: [EventDTO] = [], calendar: Calendar) -> Date {
        if calendar.component(.hour, from: s.start) >= NightSleepRule.coreEndHour,
           let pred = NightSleepRule.postPreFiveWakingPredecessor(startingAt: s.start, excluding: s.id, in: events, calendar: calendar) {
            return morningStarts(forStart: pred.sleep.start, plan: plan, calendar: calendar)
        }
        return morningStarts(forStart: s.start, plan: plan, calendar: calendar)
    }

    /// Night. With a plan that carries `night` (the model's decision, the server's clock rule behind it) the night view shows exactly
    /// while the night is open; a sleep newer than the plan follows the clock rule until the plan catches up; and an open night with
    /// the baby up when the close time comes is over (the server only says so with its next plan). Without the field (an older server,
    /// or no plan yet) the clock rule alone decides, the same as the server's.
    static func nightState(sleeps: [EventDTO], openSleep: EventDTO?, plan: PlanDTO?, events: [EventDTO]? = nil, now: Date, calendar: Calendar) -> Bool {
        nightStatus(sleeps: sleeps, openSleep: openSleep, plan: plan, events: events, now: now, calendar: calendar).night
    }

    /// The same, with the time the night closes (for the status line).
    static func nightStatus(sleeps: [EventDTO], openSleep: EventDTO?, plan: PlanDTO?, events: [EventDTO]? = nil, now: Date, calendar: Calendar) -> (night: Bool, closeAt: Date?) {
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
                return clockNightStatus(sleeps: fresh, plan: plan, events: events ?? sleeps, now: now, calendar: calendar)
            }
        }
        return clockNightStatus(sleeps: sleeps, plan: plan, events: events, now: now, calendar: calendar)
    }

    /// The clock rule: for paid tier (`plan != nil`), a night sleep counts for 14 hours from when it BEGAN; for free tier (`plan == nil`),
    /// `NightSleepRule` Rules A, B and C apply so Home, History and Stats always agree.
    static func clockNight(sleeps: [EventDTO], plan: PlanDTO?, events: [EventDTO]? = nil, now: Date, calendar: Calendar) -> Bool {
        clockNightStatus(sleeps: sleeps, plan: plan, events: events, now: now, calendar: calendar).night
    }
    static func clockNightStatus(sleeps: [EventDTO], plan: PlanDTO?, events: [EventDTO]? = nil, now: Date, calendar: Calendar) -> (night: Bool, closeAt: Date?) {
        let open = sleeps.last(where: { $0.end == nil && $0.start <= now })
        if plan == nil {
            return freeNightStatus(events: events ?? sleeps, sleeps: sleeps, openSleep: open, now: now, calendar: calendar)
        }
        let context = events ?? sleeps
        let openers = sleeps.filter { s in
            // display rule: how long a night stays on screen (an ended sleep for 14 h from its start); not the server's 24 h night rule
            guard s.start <= now, now.timeIntervalSince(s.start) < (s.end == nil ? 24 : 14) * 3600 else { return false }
            if let e = s.end, e.timeIntervalSince(s.start) < 20 * 60 { return false }   // a false start
            if isNightSleep(s, plan: plan, events: context, now: now, calendar: calendar) { return true }
            // a sleep that was going when the bedtime came
            return runsIntoTheNight(s, plan: plan, now: s.end ?? now, calendar: calendar)
        }
        guard let first = openers.min(by: { $0.start < $1.start }) else {
            let m = calendar.component(.hour, from: now) * 60 + calendar.component(.minute, from: now)
            return m < 5 * 60 ? (true, calendar.date(bySettingHour: 5, minute: 0, second: 0, of: now)) : (false, nil)
        }
        let morning = morningClose(forSleep: first, plan: plan, events: context, calendar: calendar)
        if open == nil && now >= morning { return (false, morning) }
        let woke = sleeps.compactMap { $0.end }.contains { $0 > first.start && $0 <= now && $0 >= morning && calendar.component(.hour, from: $0) < 12 }
        return (!woke, morning)
    }

    private static func freeNightStatus(events: [EventDTO], sleeps: [EventDTO], openSleep: EventDTO?, now: Date, calendar: Calendar) -> (night: Bool, closeAt: Date?) {
        let past = events.filter { !$0.deleted && $0.start <= now }
        let dayStarts = past.filter { $0.type == EventKind.dayStart }.map(\.start)

        // Rule B: open (in-progress) sleep within the 24 h display cap.
        if let open = openSleep, now.timeIntervalSince(open.start) < NightSleepRule.openDisplayCap {
            if NightSleepRule.isOpenNight(open, in: past, now: now, calendar: calendar) {
                let close = NightSleepRule.continuationClose(startingAt: open.start, excluding: open.id, in: past, calendar: calendar)
                    ?? NightSleepRule.morningClose(after: open.start, calendar: calendar)
                return (true, close)
            }
            return (false, nil)
        }

        // Rule C: after waking, stay in night mode only if a finished sleep within 14 h counted as night under Rule A,
        // until 05:00 or "Up for the day" (`day_start`).
        let nightClosures = NightSleepRule.finishedNightClosures(in: past, calendar: calendar)
        let recentNights = sleeps.filter { s in
            guard let end = s.end, s.start <= now, end <= now, now.timeIntervalSince(s.start) < 14 * 3600 else { return false }
            return nightClosures[s.id] != nil
        }
        if let latest = recentNights.max(by: { $0.start < $1.start }) {
            let morning = nightClosures[latest.id] ?? NightSleepRule.morningClose(after: latest.start, calendar: calendar)
            let endedByDayStart = dayStarts.contains { $0 > latest.start && $0 <= now }
            if endedByDayStart || now >= morning { return (false, morning) }
            let wokeAtMorning = sleeps.compactMap(\.end).contains { $0 > latest.start && $0 <= now && $0 >= morning && calendar.component(.hour, from: $0) < 12 }
            return (!wokeAtMorning, morning)
        }

        // Fallback when no night sleep was logged yet: 00:00-05:00 is still night unless ended by Up for the day.
        let m = calendar.component(.hour, from: now) * 60 + calendar.component(.minute, from: now)
        if m < NightSleepRule.coreEndHour * 60 {
            let morning = calendar.date(bySettingHour: NightSleepRule.coreEndHour, minute: 0, second: 0, of: now)
            let endedByDayStart = dayStarts.contains { now.timeIntervalSince($0) < 12 * 3600 }
            return (!endedByDayStart, morning)
        }
        return (false, nil)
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
    /// that window moves nothing, and a wake outside it moves the later rows by the distance to the window
    /// (except a night waking: a bedtime sleep ending before the window moves nothing).
    static func sleepEnded(plan: PlanDTO, sleepStart: Date, at t: Date, eventID: String? = nil) -> PlanDTO {
        let rows = plan.rows.sorted { $0.likely < $1.likely }
        guard let row = rows.first(where: { $0.isSleep && eventID != nil && $0.sleepEventId == eventID })
                ?? HomeModel.nearestSleepRow(to: sleepStart, rows: rows.filter { $0.sleepEventId == nil || eventID == nil }),
              isNap(start: sleepStart, end: t, row: row),
              let from = row.gradient?.canWakeFrom ?? row.gradient?.shouldWakeBy,
              let to = row.gradient?.shouldWakeBy ?? row.gradient?.canWakeFrom else { return plan }
        // A bedtime sleep that ends before its morning window is a night waking, not the morning: the night goes on
        // (as the planner keeps it), so nothing moves. Without this a 10:20 pm waking pulled the dream feed an hour back.
        if row.kind == PlanKind.bedtime && t < from { return plan }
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

    static func detail(_ e: EventDTO, baby: BabyRef = .they, unit: VolumeUnit = .ml) -> String {
        let p = e.payload
        switch e.type {
        case EventKind.bottle:
            let ml = (p["takenMl"] ?? p["offeredMl"])?.doubleValue.map { unit.format($0) }
            return [ml, e.text("milk")?.replacingOccurrences(of: "_", with: " ")].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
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

/// Single source of truth for free-tier (`plan == nil`) night-sleep classification and Stats night/nap classification (LUL-156).
/// Night vs nap is always computed from `EventDTO` (`start`, `end`, `EventKind.sleep`, `EventKind.dayStart`) — never stored.
enum NightSleepRule {
    /// Core night window: any finished sleep overlapping `[22:00, next 05:00)` is night sleep.
    static let coreStartHour = 22
    static let coreEndHour = 5
    /// Evening start hour for Rule A.2 (`>= 18:00` and `>= 90 min`) and Rule B's delayed evening flip.
    static let eveningStartHour = 18
    /// Open sleeps starting at or after this hour are provisional night straight away; open sleeps starting in
    /// `[18:00, 20:00)` flip to provisional night at the earlier of `20:00` or 90 minutes elapsed.
    static let provisionalNightStartHour = 20
    static let eveningMinimum: TimeInterval = 90 * 60
    /// Maximum awake gap after a pre-05:00 night waking for the next sleep to still count as night sleep (LUL-124).
    static let postWakingNightWindow: TimeInterval = 30 * 60
    static let openDisplayCap: TimeInterval = 24 * 3600

    /// The 05:00 AM morning close for a night sleep that started at `start`.
    static func morningClose(after start: Date, calendar: Calendar) -> Date {
        let day = calendar.startOfDay(for: start)
        let target = calendar.component(.hour, from: start) < coreEndHour
            ? day
            : (calendar.date(byAdding: .day, value: 1, to: day) ?? day.addingTimeInterval(86_400))
        return calendar.date(bySettingHour: coreEndHour, minute: 0, second: 0, of: target)
            ?? target.addingTimeInterval(Double(coreEndHour) * 3600)
    }

    /// Rule A.1: whether `[start, end)` overlaps `[22:00, next 05:00)` (evening before or same day).
    static func overlapsCoreNight(start: Date, end: Date, calendar: Calendar) -> Bool {
        guard end > start else { return false }
        let day = calendar.startOfDay(for: start)
        for offset in [-1, 0] {
            guard let d = calendar.date(byAdding: .day, value: offset, to: day),
                  let coreStart = calendar.date(bySettingHour: coreStartHour, minute: 0, second: 0, of: d),
                  let next = calendar.date(byAdding: .day, value: 1, to: d),
                  let coreEnd = calendar.date(bySettingHour: coreEndHour, minute: 0, second: 0, of: next)
            else { continue }
            if start < coreEnd && end > coreStart { return true }
        }
        return false
    }

    /// Rule A.1 + A.2 (without continuation context): overlaps `22:00-05:00`, OR starts `>= 18:00` and lasts `>= 90 min`.
    static func isStandaloneFinishedNight(start: Date, end: Date, calendar: Calendar) -> Bool {
        if overlapsCoreNight(start: start, end: end, calendar: calendar) { return true }
        return calendar.component(.hour, from: start) >= eveningStartHour && end.timeIntervalSince(start) >= eveningMinimum
    }

    private static func hadSameMorningDayStart(before start: Date, endingAt end: Date, dayStarts: [Date], calendar: Calendar) -> Bool {
        guard calendar.component(.hour, from: start) < coreEndHour else { return false }
        let morningStart = calendar.startOfDay(for: end)
        return dayStarts.contains { $0 >= morningStart && $0 <= start }
    }

    /// Returns the immediately preceding finished night sleep ending strictly before 05:00 local time when a sleep
    /// starting at `start` begins within 30 minutes (`0 <= start - prevEnd <= 30 min`, inclusive) with no intervening
    /// `day_start` (LUL-124). Matches server `postWakingNightPredecessor`.
    static func postPreFiveWakingPredecessor(
        startingAt start: Date,
        excluding excludeID: String? = nil,
        in events: [EventDTO],
        calendar: Calendar
    ) -> (sleep: EventDTO, close: Date)? {
        let live = events.filter { !$0.deleted && $0.start <= start }
        let dayStarts = live.filter { $0.type == EventKind.dayStart }.map(\.start)
        var prev: EventDTO?
        var prevEnd: Date?
        for ev in live {
            guard ev.type == EventKind.sleep, let end = ev.end, end > ev.start, end <= start else { continue }
            if let excludeID, ev.id == excludeID { continue }
            if prevEnd == nil || end > prevEnd! {
                prev = ev
                prevEnd = end
            }
        }
        guard let prev, let end = prevEnd else { return nil }
        let gap = start.timeIntervalSince(end)
        guard gap >= 0, gap <= postWakingNightWindow else { return nil }
        guard calendar.component(.hour, from: end) < coreEndHour else { return nil }
        if dayStarts.contains(where: { $0 > prev.start && $0 <= start }) { return nil }
        if hadSameMorningDayStart(before: prev.start, endingAt: end, dayStarts: dayStarts, calendar: calendar) { return nil }
        let day = calendar.startOfDay(for: end)
        let close = calendar.date(bySettingHour: coreEndHour, minute: 0, second: 0, of: day)
            ?? day.addingTimeInterval(Double(coreEndHour) * 3600)
        return (prev, close)
    }

    /// Rule A (finished sleeps): evaluates all non-deleted finished sleeps in `events` chronologically and maps each ID
    /// that counts as night sleep under A.1 (core overlap), A.2 (`>= 18:00` and `>= 90 min`), A.3 (continuation before
    /// 05:00 or `day_start`), or LUL-124 (within 30 min of a pre-05:00 night waking) to its night's 05:00 close time.
    static func finishedNightClosures(in events: [EventDTO], calendar: Calendar) -> [String: Date] {
        let live = events.filter { !$0.deleted }
        let dayStarts = live.filter { $0.type == EventKind.dayStart }.map(\.start).sorted()
        let finished = live.filter { $0.type == EventKind.sleep && $0.end != nil }
            .sorted { $0.start == $1.start ? $0.id < $1.id : $0.start < $1.start }

        var closures: [String: Date] = [:]
        var activeNightStart: Date?
        var activeNightEnd: Date?
        var activeNightClose: Date?

        for s in finished {
            guard let end = s.end, end > s.start else { continue }
            var night = isStandaloneFinishedNight(start: s.start, end: end, calendar: calendar)
            var matchedClose: Date?
            if !night, let priorStart = activeNightStart, let priorEnd = activeNightEnd, let close = activeNightClose,
               s.start >= priorEnd {
                let endedByDayStart = dayStarts.contains { $0 > priorStart && $0 <= s.start }
                if !endedByDayStart {
                    if s.start < close {
                        night = true
                        matchedClose = close
                    } else if priorEnd < close,
                              s.start.timeIntervalSince(priorEnd) <= postWakingNightWindow,
                              !hadSameMorningDayStart(before: priorStart, endingAt: priorEnd, dayStarts: dayStarts, calendar: calendar) {
                        night = true
                        matchedClose = close
                    }
                }
            }
            if night {
                let close = matchedClose ?? morningClose(after: s.start, calendar: calendar)
                closures[s.id] = close
                if let currentClose = activeNightClose, close == currentClose {
                    activeNightStart = s.start
                    activeNightEnd = max(activeNightEnd ?? end, end)
                } else {
                    activeNightStart = s.start
                    activeNightEnd = end
                    activeNightClose = close
                }
            }
        }
        return closures
    }

    /// Rule A (finished sleeps): evaluates all non-deleted finished sleeps in `events` chronologically and returns the IDs
    /// that count as night sleep under A.1, A.2, A.3, or LUL-124 (within 30 min of a pre-05:00 night waking).
    static func finishedNightIDs(in events: [EventDTO], calendar: Calendar) -> Set<String> {
        Set(finishedNightClosures(in: events, calendar: calendar).keys)
    }

    /// Whether a finished sleep `sleep` counts as night under Rule A in the context of `events`.
    static func isFinishedNight(_ sleep: EventDTO, in events: [EventDTO] = [], calendar: Calendar) -> Bool {
        guard let end = sleep.end else { return false }
        if events.isEmpty { return isStandaloneFinishedNight(start: sleep.start, end: end, calendar: calendar) }
        let context = events.contains(where: { $0.id == sleep.id }) ? events : events + [sleep]
        return finishedNightIDs(in: context, calendar: calendar).contains(sleep.id)
    }

    /// Returns the morning close time if a sleep starting at `start` continues a prior finished night sleep — either
    /// under Rule A.3 (before the prior night's 05:00 close) or LUL-124 (within 30 minutes of a pre-05:00 night waking).
    static func continuationClose(
        startingAt start: Date,
        excluding excludeID: String? = nil,
        in events: [EventDTO],
        calendar: Calendar
    ) -> Date? {
        let live = events.filter { !$0.deleted && $0.start <= start }
        let closures = finishedNightClosures(in: live, calendar: calendar)
        let dayStarts = live.filter { $0.type == EventKind.dayStart }.map(\.start)
        let priorNights = live.filter {
            guard $0.type == EventKind.sleep, let end = $0.end else { return false }
            if let excludeID, $0.id == excludeID { return false }
            return end <= start && closures[$0.id] != nil
        }
        if let latest = priorNights.max(by: { $0.start < $1.start }),
           let close = closures[latest.id],
           start < close,
           !dayStarts.contains(where: { $0 > latest.start && $0 <= start }) {
            return close
        }
        return postPreFiveWakingPredecessor(startingAt: start, excluding: excludeID, in: live, calendar: calendar)?.close
    }

    /// Whether a sleep starting at `start` is a Rule A.3 continuation or LUL-124 post-waking continuation of a prior
    /// finished night sleep in `events`.
    static func isContinuation(startingAt start: Date, excluding excludeID: String? = nil, in events: [EventDTO], calendar: Calendar) -> Bool {
        continuationClose(startingAt: start, excluding: excludeID, in: events, calendar: calendar) != nil
    }

    /// Rule B (open sleep, free tier `plan == nil`):
    /// - `start >= 20:00` or `start < 05:00` or continuation after a Rule A night sleep -> provisional night straight away.
    /// - `18:00 <= start < 20:00` (not continuation) -> day until `now >= 20:00` (same day) OR `now - start >= 90 min` (within 24 h).
    /// - `05:00 <= start < 18:00` (not continuation) -> day until `now >= 22:00` (same day, within 24 h).
    static func isOpenNight(_ open: EventDTO, in events: [EventDTO] = [], now: Date? = nil, calendar: Calendar) -> Bool {
        let hour = calendar.component(.hour, from: open.start)
        if hour >= provisionalNightStartHour || hour < coreEndHour { return true }
        if isContinuation(startingAt: open.start, excluding: open.id, in: events, calendar: calendar) { return true }
        guard let now, now >= open.start, now.timeIntervalSince(open.start) < openDisplayCap else { return false }
        let day = calendar.startOfDay(for: open.start)
        if hour >= eveningStartHour {
            let eight = calendar.date(bySettingHour: provisionalNightStartHour, minute: 0, second: 0, of: day)
                ?? day.addingTimeInterval(Double(provisionalNightStartHour) * 3600)
            let ninety = open.start.addingTimeInterval(eveningMinimum)
            return now >= min(eight, ninety)
        }
        let ten = calendar.date(bySettingHour: coreStartHour, minute: 0, second: 0, of: day)
            ?? day.addingTimeInterval(Double(coreStartHour) * 3600)
        return now >= ten
    }

    /// Unified free-tier classification for any sleep event (finished -> Rule A; open -> Rule B).
    static func isNight(_ sleep: EventDTO, in events: [EventDTO] = [], now: Date? = nil, calendar: Calendar) -> Bool {
        sleep.end != nil
            ? isFinishedNight(sleep, in: events, calendar: calendar)
            : isOpenNight(sleep, in: events, now: now, calendar: calendar)
    }
}
