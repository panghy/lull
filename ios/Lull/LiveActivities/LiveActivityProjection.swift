import Foundation

/// The Live Activity a baby should show now, worked out on the phone with the same rules as the server's `projectLiveActivityState`
/// (`server/lib/live-activities/project.ts`): an active breast feed, then an active daytime nap (must wake > should wake > stirring >
/// wake soon > can wake > asleep), then the calm night with its two exceptions (a night or dream feed 30 minutes before, the morning wake
/// 60 minutes before), then awake: the put-down from 60 minutes before its ideal time and predicted feeds from 30 minutes before. A
/// put-down turns overdue (coral) at its down-by, or 15 minutes past its time, and shows for 2 hours more; a feed turns overdue 15 minutes
/// after it was due (never before its likely time) and ends an hour after it was due. A `ten_more` in the last 10 minutes holds its card
/// back. Nil: no card.
///
/// The phone runs it after its own writes, so the card follows a tap at once; the server's pushes follow the same rules for the other
/// phones and for the times nothing is written. Night comes from the app's own night rule (`HomeModel.isNight`).
enum LiveActivityProjection {
    typealias State = LullActivityAttributes.ContentState

    static let putDownLead: TimeInterval = 60 * 60
    static let feedLead: TimeInterval = 30 * 60
    /// LUL-54: an hour, as Home, the Watch and the widgets ("Wake in").
    static let wakeLead: TimeInterval = 60 * 60
    static let snooze: TimeInterval = 10 * 60
    static let stirLasts: TimeInterval = 60 * 60
    static let activeStale: TimeInterval = 7 * 3600 + 45 * 60
    static let morningOverrun: TimeInterval = 2 * 3600
    static let sameNight: TimeInterval = 18 * 3600
    static let minRealSleep: TimeInterval = 20 * 60
    /// A put-down with no down-by, or a due feed, turns overdue this long after its time.
    static let overdueAfter: TimeInterval = 15 * 60
    /// An overdue put-down shows this long past its last time, then the card ends.
    static let overdueWindow: TimeInterval = 2 * 3600
    /// LUL-64: a predicted feed's reminder ends this long after it was due (`feedEnd`), as the server's `FEED_REMINDER_WINDOW_MS`.
    static let feedReminderWindow: TimeInterval = 60 * 60
    /// LUL-194: a feed older than 24 h is not carried on `feed_overdue` (matches server `LAST_FEED_MAX_MS`).
    static let lastFeedMax: TimeInterval = 24 * 3600

    struct Input {
        var babyName: String?
        var colorIndex: Int
        /// Babies in the family: the name shows from two.
        var babyCount: Int
        var dreamFeedOn: Bool
        var plan: PlanDTO?
        var events: [EventDTO]
        var now: Date
        var isNight: Bool
        var nightStartedAt: Date?
        /// What the plan saw of the logged feeds: a feed it did not see covers its row.
        var knowledge = FeedKnowledge()
        /// LUL-34: the family's unit: the card's amount rounds to its grid, and the state carries "oz" (nothing for ml).
        var volumeUnit: VolumeUnit = .ml
        /// LUL-136 / LUL-137: the baby's feeding types, used to gate breast start-side hints on pre-LUL-137 rows and formula/pumped-only babies.
        var feedingTypes: [String] = []
        /// LUL-111: baby's birth/due dates and calendar for under-8w segmented night mode.
        var birthDate: String? = nil
        var dueDate: String? = nil
        var calendar: Calendar = .current
    }

    static func sec(_ d: Date) -> Double { floor(d.timeIntervalSince1970) }

    /// `local` with the window start of the card it would replace (`shown`, possibly a server push) when that card is the same one: the same
    /// phase, open event and its start, plan row and target (kind and time). A phone and a server a few seconds (or, before #306, a wake lead)
    /// apart then send no update and the bar does not jump. Never across a phase change, an edited start (a short nap's bar starts at it), nor a
    /// stirring nap's "wake by" turning "wake in" (its bar starts over at the lead).
    static func keepingShownWindow(_ local: State, shown: State?) -> State {
        guard let shown, let start = shown.windowStartAt, shown.phase == local.phase, shown.openEventId == local.openEventId,
              shown.startedAt == local.startedAt, shown.planRowId == local.planRowId, shown.targetKind == local.targetKind,
              shown.targetTimeAt == local.targetTimeAt
        else { return local }
        var s = local
        s.windowStartAt = start
        return s
    }

    // MARK: Anchors

    static func idealDown(_ r: PlanRow) -> Date { r.gradient?.idealDown ?? r.likely }

    /// When an unhad put-down stops showing: 2 hours after its down-by (or ideal), and for a nap never before its planned end (never
    /// `latest`, a start time).
    static func putDownEnd(_ r: PlanRow) -> Date {
        let ideal = idealDown(r), g = r.gradient
        let anchor = g?.mustDownBy ?? ideal
        guard r.kind == PlanKind.nap else { return anchor.addingTimeInterval(overdueWindow) }
        let planned = g?.shouldWakeBy ?? g?.mustWakeBy ?? ideal.addingTimeInterval(65 * 60)
        return max(planned, anchor.addingTimeInterval(overdueWindow))
    }

    /// When an unfed predicted feed stops showing: an hour after it was due (`dueAt ?? likely`), as the server's `feedEndOf` (LUL-64).
    static func feedEnd(_ r: PlanRow) -> Date { r.feedDue.addingTimeInterval(feedReminderWindow) }

    /// When a due feed turns overdue: 15 minutes after it was due, never before its likely time (the server's `feed_overdue` job).
    static func feedOverdueAt(_ r: PlanRow) -> Date { max(r.likely, r.feedDue.addingTimeInterval(overdueAfter)) }

    /// `shouldWakeBy ?? canWakeFrom ?? mustWakeBy`.
    static func idealWake(_ g: Gradient?) -> Date? { g?.shouldWakeBy ?? g?.canWakeFrom ?? g?.mustWakeBy }

    static func amountMl(_ r: PlanRow, unit: VolumeUnit = .ml) -> Int? {
        guard let v = r.volumeMl else { return nil }
        let mid = (v.min + v.max) / 2
        guard mid.isFinite, mid > 0 else { return nil }
        return unit.plannedAmountMl(min: v.min, max: v.max)
    }

    // MARK: Project

    static func project(_ i: Input) -> State? {
        guard var s = projectBase(i) else { return nil }
        if i.volumeUnit != .ml { s.volumeUnit = i.volumeUnit.rawValue }
        // LUL-57: as the server's `familyBabyCount >= 2`; nothing for one baby
        if i.babyCount >= 2 { s.isMultiBaby = true }
        // LUL-70: as the server's `awakeSinceAt`: an awake prompt (no sleep under it) says how long the baby has been up, within 18 hours
        if let p = s.phaseKind, p.isPutDown || p.isFeedPrompt, s.asleepSinceAt == nil, let wake = lastWake(i.events, now: i.now),
           i.now.timeIntervalSince(wake) <= Fmt.elapsedMax {
            s.awakeSinceAt = sec(wake)
        }
        // LUL-194: as the server's `lastFeedAt`: `feed_overdue` carries the start of the latest live bottle/breast feed within 24 h.
        if s.phaseKind == .feedOverdue, let fed = lastFeed(i.events, now: i.now),
           i.now.timeIntervalSince(fed) <= lastFeedMax {
            s.lastFeedAt = sec(fed)
        }
        return s
    }

    /// When the baby last woke: the later of the last live sleep's end and any live `day_start` by `now`; nil while a sleep runs.
    static func lastWake(_ events: [EventDTO], now: Date) -> Date? {
        EventDTO.lastWake(in: events, now: now, requireAwake: true)
    }

    /// LUL-194: start of the latest live bottle or breast feed at or before `now` (including a running feed).
    static func lastFeed(_ events: [EventDTO], now: Date) -> Date? {
        events
            .filter { !$0.deleted && ($0.type == EventKind.bottle || $0.type == EventKind.breast) && $0.start <= now }
            .map(\.start)
            .max()
    }

    private static func projectBase(_ i: Input) -> State? {
        let now = i.now
        let name = (i.babyName ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let base = State(babyName: name.isEmpty ? "Baby" : name, babyColorIndex: max(0, min(7, i.colorIndex)), showBabyName: true,
                         phase: .nap)
        let rows = i.plan?.rows ?? []
        let live = i.events.filter { !$0.deleted && $0.start <= now }
        func openAt(_ e: EventDTO) -> Bool { e.end.map { $0 > now } ?? true }
        let sleeps = live.filter { $0.type == EventKind.sleep }.sorted { $0.start < $1.start }
        let openSleep = sleeps.last(where: openAt)
        let openFeed = live.filter { $0.type == EventKind.breast && openAt($0) }.max { $0.start < $1.start }

        if let f = openFeed {
            var s = base
            s.phase = LullActivityPhase.feedBreast.rawValue
            s.openEventId = f.id
            if i.isNight { s.isNight = true }
            let sides = (f.payload["sides"]?.arrayValue ?? []).compactMap(\.stringValue)
            if let side = sides.last ?? f.text("side"), side == "left" || side == "right" { s.feedSide = side }
            s.startedAt = sec(f.start)
            if let sl = openSleep { s.asleepSinceAt = sec(sl.start) }
            s.staleAt = sec(f.start.addingTimeInterval(activeStale))
            return s
        }

        if let sleep = openSleep, !i.isNight { return nap(sleep, base: base, rows: rows, live: live, now: now) }

        let feed = bestFeed(eligibleFeeds(i, rows: rows, live: live))
        let nightStart = i.isNight ? (i.nightStartedAt ?? SegmentedNight.nightStart(events: live, plan: i.plan, now: now, calendar: i.calendar)) : nil
        let segmentedNight = i.isNight && nightStart.map {
            SegmentedNight.isSegmented(birthDate: i.birthDate, dueDate: i.dueDate, events: live, nightStart: $0, now: now, calendar: i.calendar)
        } ?? false

        if let sleep = openSleep {
            let matched = HomeModel.row(for: sleep, rows: rows)
            let morning = overnightWake(sleep, base: base, rows: rows, matched: matched, live: live, now: now, nightStartedAt: i.nightStartedAt)
            func nightFeed(_ c: FeedCandidate) -> State {
                var s = feedState(base, c, isNight: true, asleepSince: sleep.start, now: now, unit: i.volumeUnit, events: i.events, feedingTypes: i.feedingTypes)
                if segmentedNight, !c.isDue { s.segmentedNight = true }
                return s
            }
            switch (morning, feed) {
            case (nil, nil):
                if segmentedNight, let nightStart, let next = nextSegmentedNightFeed(i, rows: rows, live: live, nightStart: nightStart) {
                    var s = base
                    s.phase = LullActivityPhase.nap.rawValue
                    s.openEventId = sleep.id
                    s.planRowId = next.id
                    s.isNight = true
                    s.segmentedNight = true
                    s.startedAt = sec(sleep.start)
                    s.targetKind = LullActivityTargetKind.feedAt.rawValue
                    s.targetTimeAt = sec(next.likely)
                    s.staleAt = sec(feedEnd(next))
                    return s
                }
                return nil
            case (let m?, nil): return m.state
            case (nil, let f?): return nightFeed(f)
            case (let m?, let f?):
                // due beats upcoming; both due: the morning wake; both upcoming: the earlier
                if m.isDue != f.isDue { return m.isDue ? m.state : nightFeed(f) }
                if m.isDue { return m.state }
                return m.target <= f.likely ? m.state : nightFeed(f)
            }
        }

        // Awake: the put-down (by day only) and the predicted feeds (day and night).
        let putDown = i.isNight ? nil : putDownCandidate(base: base, rows: rows, sleeps: sleeps, live: live, now: now)
        func awakeFeed(_ c: FeedCandidate) -> State {
            var s = feedState(base, c, isNight: i.isNight, asleepSince: nil, now: now, unit: i.volumeUnit, events: i.events, feedingTypes: i.feedingTypes)
            if segmentedNight, !c.isDue { s.segmentedNight = true }
            return s
        }
        switch (putDown, feed) {
        case (nil, nil): return nil
        case (let p?, nil): return p.state
        case (nil, let f?): return awakeFeed(f)
        case (let p?, let f?):
            if p.isDue != f.isDue { return p.isDue ? p.state : awakeFeed(f) }
            if p.isDue { return p.state }
            return p.target <= f.likely ? p.state : awakeFeed(f)
        }
    }

    // MARK: Daytime nap

    private static func nap(_ sleep: EventDTO, base: State, rows: [PlanRow], live: [EventDTO], now: Date) -> State {
        let row = HomeModel.row(for: sleep, rows: rows)
        let g = row?.gradient
        let canWake = g?.canWakeFrom, should = g?.shouldWakeBy, must = g?.mustWakeBy
        let ideal = idealWake(g)
        let snoozed = wakeSnoozeUntil(sleep, rowId: row?.id, live: live, now: now)
        var s = base
        s.openEventId = sleep.id
        s.planRowId = row?.id
        s.startedAt = sec(sleep.start)
        s.staleAt = sec(sleep.start.addingTimeInterval(activeStale))
        func phase(_ p: LullActivityPhase) { s.phase = p.rawValue }

        if let must, now >= must {
            if let snoozed { phase(.nap); s.targetKind = LullActivityTargetKind.snoozed.rawValue; s.targetTimeAt = sec(snoozed); return s }
            phase(.napMustWake); s.targetKind = LullActivityTargetKind.wakeNow.rawValue; s.targetTimeAt = sec(must); return s
        }
        if let should, now >= should {
            if let snoozed { phase(.nap); s.targetKind = LullActivityTargetKind.snoozed.rawValue; s.targetTimeAt = sec(snoozed); return s }
            phase(.napShouldWake); s.targetKind = LullActivityTargetKind.wakeBy.rawValue; s.targetTimeAt = sec(must ?? should)
            if let must, must > should { s.windowStartAt = sec(should); s.windowEndAt = sec(must) }
            return s
        }
        if stirring(sleep, live: live, now: now) {
            phase(.napStirring)
            if let ideal, now < ideal {
                let soon = now >= ideal.addingTimeInterval(-wakeLead)
                s.targetKind = (soon ? LullActivityTargetKind.wakeIn : .wakeBy).rawValue
                s.targetTimeAt = sec(ideal)
                let start = soon ? max(sleep.start, ideal.addingTimeInterval(-wakeLead)) : sleep.start
                if ideal > start { s.windowStartAt = sec(start); s.windowEndAt = sec(ideal) }
            } else if let canWake, should == nil, now >= canWake {
                openWake(&s, canWake: canWake, must: must)
            }
            return s
        }
        if let ideal, now >= ideal.addingTimeInterval(-wakeLead), now < ideal {
            phase(.napWakeSoon)
            s.windowStartAt = sec(max(sleep.start, ideal.addingTimeInterval(-wakeLead))); s.windowEndAt = sec(ideal)
            s.targetKind = LullActivityTargetKind.wakeIn.rawValue; s.targetTimeAt = sec(ideal)
            return s
        }
        if let canWake, should == nil, now >= canWake {
            phase(.napWakeOpen); openWake(&s, canWake: canWake, must: must)
            return s
        }
        phase(.nap)
        if let ideal, ideal > sleep.start {
            s.windowStartAt = sec(sleep.start); s.windowEndAt = sec(ideal)
            s.targetKind = (should != nil || must != nil ? LullActivityTargetKind.wakeBy : .wakeOpen).rawValue
            s.targetTimeAt = sec(ideal)
        }
        return s
    }

    /// From `canWakeFrom` with no `shouldWakeBy`: a bar to `mustWakeBy` when there is one after it, else an open wake.
    private static func openWake(_ s: inout State, canWake: Date, must: Date?) {
        if let must, must > canWake {
            s.windowStartAt = sec(canWake); s.windowEndAt = sec(must)
            s.targetKind = LullActivityTargetKind.wakeBy.rawValue; s.targetTimeAt = sec(must)
        } else {
            s.targetKind = LullActivityTargetKind.wakeOpen.rawValue; s.targetTimeAt = sec(canWake)
        }
    }

    // MARK: The night

    private struct Candidate { var state: State; var isDue: Bool; var target: Date }

    /// The bedtime row whose morning wake this night's sleep counts down to: its own row when it is a bedtime row with a wake gradient, else the night's
    /// bedtime row (a later sleep of the night).
    static func overnightWakeRow(rows: [PlanRow], matched: PlanRow?, nightStartedAt: Date?) -> PlanRow? {
        if let matched, matched.kind == PlanKind.bedtime, idealWake(matched.gradient) != nil { return matched }
        for r in rows.filter({ $0.kind == PlanKind.bedtime && idealWake($0.gradient) != nil }).reversed() {
            guard let wake = idealWake(r.gradient) else { continue }
            guard let started = nightStartedAt else { return r }
            if wake > started && wake.timeIntervalSince(started) <= sameNight { return r }
        }
        return nil
    }

    private static func overnightWake(_ sleep: EventDTO, base: State, rows: [PlanRow], matched: PlanRow?, live: [EventDTO], now: Date,
                                      nightStartedAt: Date?) -> Candidate? {
        guard let row = overnightWakeRow(rows: rows, matched: matched, nightStartedAt: nightStartedAt), let g = row.gradient,
              let ideal = idealWake(g), let upper = g.mustWakeBy ?? g.shouldWakeBy ?? g.canWakeFrom else { return nil }
        let end = upper.addingTimeInterval(morningOverrun)
        guard now >= ideal.addingTimeInterval(-wakeLead), now < end else { return nil }
        let snoozed = wakeSnoozeUntil(sleep, rowId: row.id, live: live, now: now)
        var s = base
        s.openEventId = sleep.id; s.planRowId = row.id; s.isNight = true
        s.startedAt = sec(sleep.start)
        s.staleAt = sec(min(now.addingTimeInterval(activeStale), end))
        let canWake = g.canWakeFrom, should = g.shouldWakeBy, must = g.mustWakeBy
        func snoozedState() -> Candidate {
            var x = s; x.phase = LullActivityPhase.nightWakeSoon.rawValue
            x.targetKind = LullActivityTargetKind.snoozed.rawValue; x.targetTimeAt = sec(snoozed!)
            return Candidate(state: x, isDue: false, target: snoozed!)
        }
        if let must, now >= must {
            if snoozed != nil { return snoozedState() }
            s.phase = LullActivityPhase.napMustWake.rawValue; s.targetKind = LullActivityTargetKind.wakeNow.rawValue; s.targetTimeAt = sec(must)
            return Candidate(state: s, isDue: true, target: must)
        }
        if let should, now >= should {
            if snoozed != nil { return snoozedState() }
            s.phase = LullActivityPhase.napShouldWake.rawValue; s.targetKind = LullActivityTargetKind.wakeBy.rawValue; s.targetTimeAt = sec(must ?? should)
            if let must, must > should { s.windowStartAt = sec(should); s.windowEndAt = sec(must) }
            return Candidate(state: s, isDue: true, target: should)
        }
        if stirring(sleep, live: live, now: now) {
            s.phase = LullActivityPhase.napStirring.rawValue
            if now < ideal {
                s.windowStartAt = sec(max(sleep.start, ideal.addingTimeInterval(-wakeLead))); s.windowEndAt = sec(ideal)
                s.targetKind = LullActivityTargetKind.wakeIn.rawValue; s.targetTimeAt = sec(ideal)
            } else if let canWake, should == nil {
                openWake(&s, canWake: canWake, must: must)
            }
            return Candidate(state: s, isDue: now >= ideal, target: ideal)
        }
        if now < ideal {
            s.phase = LullActivityPhase.nightWakeSoon.rawValue
            s.windowStartAt = sec(max(sleep.start, ideal.addingTimeInterval(-wakeLead))); s.windowEndAt = sec(ideal)
            s.targetKind = LullActivityTargetKind.wakeIn.rawValue; s.targetTimeAt = sec(ideal)
            return Candidate(state: s, isDue: false, target: ideal)
        }
        if let canWake, should == nil, now >= canWake {
            s.phase = LullActivityPhase.napWakeOpen.rawValue; openWake(&s, canWake: canWake, must: must)
            return Candidate(state: s, isDue: true, target: canWake)
        }
        return nil
    }

    // MARK: Put-down

    private static func putDownCandidate(base: State, rows: [PlanRow], sleeps: [EventDTO], live: [EventDTO], now: Date) -> Candidate? {
        struct Eligible { var row: PlanRow; var ideal: Date; var must: Date?; var end: Date; var isDue: Bool }
        var all: [Eligible] = []
        for r in rows where r.kind == PlanKind.nap || r.kind == PlanKind.bedtime {
            if putDownSatisfied(r, rows: rows, sleeps: sleeps, now: now) { continue }
            let ideal = idealDown(r), end = putDownEnd(r)
            guard now >= ideal.addingTimeInterval(-putDownLead), now < end else { continue }
            if rowSnoozeUntil(r.id, live: live, now: now) != nil { continue }
            all.append(Eligible(row: r, ideal: ideal, must: r.gradient?.mustDownBy, end: end, isDue: now >= ideal))
        }
        let due = all.filter(\.isDue)
        guard let c = due.max(by: { $0.ideal < $1.ideal }) ?? all.min(by: { $0.ideal < $1.ideal }) else { return nil }
        var s = base
        s.planRowId = c.row.id
        if c.row.kind == PlanKind.bedtime { s.isBedtime = true }
        s.staleAt = sec(c.end)
        if now >= c.must ?? c.ideal.addingTimeInterval(overdueAfter) {
            s.phase = LullActivityPhase.putDownOverdue.rawValue; s.targetKind = LullActivityTargetKind.napOverdue.rawValue; s.targetTimeAt = sec(c.ideal)
            return Candidate(state: s, isDue: true, target: c.ideal)
        }
        if now >= c.ideal {
            s.phase = LullActivityPhase.putDownIdeal.rawValue
            s.targetKind = (c.must != nil ? LullActivityTargetKind.downBy : .idealDown).rawValue
            s.targetTimeAt = sec(c.must ?? c.ideal)
            if let must = c.must, must > c.ideal { s.windowStartAt = sec(c.ideal); s.windowEndAt = sec(must) }
            return Candidate(state: s, isDue: true, target: c.ideal)
        }
        s.phase = LullActivityPhase.putDownSoon.rawValue
        s.inCueZone = now >= min(c.row.gradient?.cueFrom ?? c.row.earliest, c.ideal)
        s.windowStartAt = sec(c.ideal.addingTimeInterval(-putDownLead)); s.windowEndAt = sec(c.ideal)
        s.targetKind = LullActivityTargetKind.idealDown.rawValue; s.targetTimeAt = sec(c.ideal)
        return Candidate(state: s, isDue: false, target: c.ideal)
    }

    /// The server's put-down guard: the row has its sleep (tied by the planner, still open, or a real one at the right time).
    static func putDownSatisfied(_ r: PlanRow, rows: [PlanRow], sleeps: [EventDTO], now: Date) -> Bool {
        if r.sleepEventId != nil { return true }
        let cue = r.gradient?.cueFrom ?? r.earliest
        for sl in sleeps where HomeModel.row(for: sl, rows: rows)?.id == r.id {
            guard let end = sl.end, end <= now else { return true }
            if end.timeIntervalSince(sl.start) < minRealSleep { continue }
            if let must = r.gradient?.mustDownBy, end >= must { return true }
            if r.kind == PlanKind.nap, sl.start >= cue { return true }
            if r.gradient?.mustDownBy == nil, end >= r.likely { return true }
        }
        return false
    }

    // MARK: Predicted feeds

    struct FeedCandidate { var row: PlanRow; var likely: Date; var end: Date; var isDue: Bool }

    static func eligibleFeeds(_ i: Input, rows: [PlanRow], live: [EventDTO]) -> [FeedCandidate] {
        let now = i.now
        let unseen = live.filter { ($0.type == EventKind.bottle || $0.type == EventKind.breast) && $0.start >= now.addingTimeInterval(-24 * 3600) }
            .filter { e in i.plan.map { !i.knowledge.planSaw(e, plan: $0) } ?? true }
        let feedRows = rows.filter { $0.kind == PlanKind.feed || ($0.kind == PlanKind.dreamFeed && i.dreamFeedOn) }.sorted { $0.likely < $1.likely }
        var covered = Set<String>()
        for f in unseen {
            if let best = feedRows.filter({ f.start >= $0.earliest.addingTimeInterval(-3600) })
                .min(by: { abs($0.likely.timeIntervalSince(f.start)) < abs($1.likely.timeIntervalSince(f.start)) }) { covered.insert(best.id) }
        }
        var out: [FeedCandidate] = []
        for r in feedRows where !covered.contains(r.id) {
            if r.kind == PlanKind.dreamFeed, FeedPrediction.skipped(r, events: live) { continue }
            let end = feedEnd(r)
            guard now >= r.likely.addingTimeInterval(-feedLead), now < end else { continue }
            let isDue = r.kind == PlanKind.dreamFeed ? r.likely <= now : (r.dueNow == true || r.likely <= now)
            if isDue, unseen.contains(where: { $0.start >= r.earliest.addingTimeInterval(-3600) }) { continue }
            if rowSnoozeUntil(r.id, live: live, now: now) != nil { continue }
            out.append(FeedCandidate(row: r, likely: r.likely, end: end, isDue: isDue))
        }
        let due = out.filter(\.isDue).sorted { $0.likely < $1.likely }
        if due.count > 1, let keep = due.last?.row.id { out.removeAll { $0.isDue && $0.row.id != keep } }
        return out
    }

    static func bestFeed(_ c: [FeedCandidate]) -> FeedCandidate? {
        c.filter(\.isDue).max { $0.likely < $1.likely } ?? c.min { $0.likely < $1.likely }
    }

    /// LUL-111: the soonest upcoming planned night feed within tonight's night span (for segmented night Live Activity state).
    private static func nextSegmentedNightFeed(_ i: Input, rows: [PlanRow], live: [EventDTO], nightStart: Date) -> PlanRow? {
        let now = i.now
        let nightEnd = SegmentedNight.nightEnd(nightStart: nightStart, plan: i.plan, calendar: i.calendar)
        let unseen = live.filter { ($0.type == EventKind.bottle || $0.type == EventKind.breast) && $0.start >= now.addingTimeInterval(-24 * 3600) }
            .filter { e in i.plan.map { !i.knowledge.planSaw(e, plan: $0) } ?? true }
        let feedRows = rows.filter { $0.kind == PlanKind.feed || ($0.kind == PlanKind.dreamFeed && i.dreamFeedOn) }.sorted { $0.likely < $1.likely }
        var covered = Set<String>()
        for f in unseen {
            if let best = feedRows.filter({ f.start >= $0.earliest.addingTimeInterval(-3600) })
                .min(by: { abs($0.likely.timeIntervalSince(f.start)) < abs($1.likely.timeIntervalSince(f.start)) }) { covered.insert(best.id) }
        }
        return feedRows.first { r in
            guard !covered.contains(r.id), r.likely > now, r.likely >= nightStart, r.likely <= nightEnd else { return false }
            if r.kind == PlanKind.dreamFeed, FeedPrediction.skipped(r, events: live) { return false }
            if rowSnoozeUntil(r.id, live: live, now: now) != nil { return false }
            return true
        }
    }

    private static func feedState(_ base: State, _ c: FeedCandidate, isNight: Bool, asleepSince: Date?, now: Date,
                                  unit: VolumeUnit = .ml, events: [EventDTO] = [], feedingTypes: [String] = []) -> State {
        var s = base
        let overdue = c.isDue && now >= feedOverdueAt(c.row)
        s.phase = (overdue ? LullActivityPhase.feedOverdue : c.isDue ? .feedDue : .feedUpcoming).rawValue
        s.planRowId = c.row.id
        if isNight { s.isNight = true }
        if c.row.kind == PlanKind.dreamFeed { s.isDreamFeed = true }
        if c.row.method == "bottle" || c.row.method == "breast" { s.feedMethod = c.row.method }
        if c.row.method != "breast", WatchNowState.hasBottleVolumeHistory(events: events, now: now) {
            s.feedAmountMl = amountMl(c.row, unit: unit)
        }
        if WatchNowState.allowsStartSide(method: c.row.method, hasVolume: s.feedAmountMl != nil, feedingTypes: feedingTypes) {
            s.suggestedSide = WatchNowState.suggestedStartSide(events: events, now: now)
        }
        s.asleepSinceAt = asleepSince.map(sec)
        s.targetKind = (c.isDue ? LullActivityTargetKind.feedNow : .feedAt).rawValue
        s.targetTimeAt = sec(c.likely)
        s.staleAt = sec(c.end)
        if !c.isDue { s.windowStartAt = sec(c.likely.addingTimeInterval(-feedLead)); s.windowEndAt = sec(c.likely) }
        return s
    }

    // MARK: Snoozes and stirs

    /// The end of a `ten_more` for row `rowId` still running.
    static func rowSnoozeUntil(_ rowId: String, live: [EventDTO], now: Date) -> Date? {
        live.filter { e in
            guard e.type == EventKind.decision, e.text("choice") == "ten_more", !PrepareReminders.isFeedPrepDecision(e) else { return false }
            let prompt = e.text("promptId") ?? ""
            return prompt.hasPrefix("\(rowId):") || prompt == rowId || e.text("rowId") == rowId
        }
        .map { $0.start.addingTimeInterval(snooze) }.filter { $0 > now }.max()
    }

    /// The end of a `ten_more` for this sleep (or its row, since it began) still running.
    static func wakeSnoozeUntil(_ sleep: EventDTO, rowId: String?, live: [EventDTO], now: Date) -> Date? {
        live.filter { e in
            guard e.type == EventKind.decision, e.text("choice") == "ten_more", !PrepareReminders.isFeedPrepDecision(e) else { return false }
            if e.text("sleepId")?.lowercased() == sleep.id { return true }
            guard let rowId, e.start >= sleep.start else { return false }
            let prompt = e.text("promptId") ?? ""
            return prompt.hasPrefix("\(rowId):") || prompt == rowId
        }
        .map { $0.start.addingTimeInterval(snooze) }.filter { $0 > now }.max()
    }

    /// `StirLine.make` for this sleep: a stir since the last settle, within the hour, with nothing but stirs, statuses and decisions since.
    static func stirring(_ sleep: EventDTO, live: [EventDTO], now: Date) -> Bool {
        let after = live.filter { $0.id != sleep.id && $0.start >= sleep.start }.sorted { $0.start < $1.start }
        let lastSettle = after.last { $0.type == EventKind.settled }?.start
        let stirs = after.filter { e in e.type == EventKind.stir && (lastSettle.map { e.start > $0 } ?? true) }
        guard let last = stirs.last?.start, now.timeIntervalSince(last) <= stirLasts else { return false }
        return !after.contains { $0.start > last && ![EventKind.stir, EventKind.status, EventKind.decision].contains($0.type) }
    }
}
