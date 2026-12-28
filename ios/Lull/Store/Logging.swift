import Foundation

// MARK: What the Log sheet remembers

/// The last kind of feed, the last amount and place, and the order of the + tiles. Kept on this phone.
@Observable final class LogPrefs {
    enum FeedKind: String { case breast, bottle }
    enum Tile: String, CaseIterable { case feed, sleep, diaper }

    /// The kind the Feed entry opens on: a running timer always shows; nursing-only opens on Breast; bottle-only
    /// (`pumped` and/or `formula`, without `breast`) opens on Bottle; mixed, solids-only, or empty uses `last`.
    static func openingKind(feedRunning: Bool, last: FeedKind, feedingTypes: [String] = []) -> FeedKind {
        if feedRunning { return .breast }
        let hasBreast = feedingTypes.contains("breast")
        let hasBottle = feedingTypes.contains("pumped") || feedingTypes.contains("formula")
        if hasBreast && !hasBottle { return .breast }
        if !hasBreast && hasBottle { return .bottle }
        return last
    }

    /// The milk the Bottle tab opens with: pumped-only defaults to `"breast milk"`, formula-only to `"formula"`,
    /// both pumped and formula use the saved `last` if previously logged else `"breast milk"`, and neither uses `last ?? "formula"`.
    static func openingMilk(last: String?, feedingTypes: [String] = []) -> String {
        let hasPumped = feedingTypes.contains("pumped")
        let hasFormula = feedingTypes.contains("formula")
        if hasPumped && !hasFormula { return "breast milk" }
        if hasFormula && !hasPumped { return "formula" }
        if hasPumped && hasFormula { return last ?? "breast milk" }
        return last ?? "formula"
    }

    @ObservationIgnored let defaults: UserDefaults
    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    var feedKind: FeedKind {
        get { defaults.string(forKey: "log.feedKind").flatMap(FeedKind.init) ?? .breast }
        set { defaults.set(newValue.rawValue, forKey: "log.feedKind") }
    }
    var lastMl: Int {
        get { let v = defaults.integer(forKey: "log.lastMl"); return v > 0 ? v : 120 }
        set { defaults.set(newValue, forKey: "log.lastMl") }
    }
    /// The milk previously saved by logging a bottle, or nil when never saved yet.
    var savedLastMilk: String? { defaults.string(forKey: "log.lastMilk") }
    var lastMilk: String {
        get { savedLastMilk ?? "formula" }
        set { defaults.set(newValue, forKey: "log.lastMilk") }
    }
    /// Settings → Notifications → "Remind me to prepare bottles": off until turned on.
    var prepareReminders: Bool {
        get { defaults.bool(forKey: "notify.prepare") }
        set { defaults.set(newValue, forKey: "notify.prepare") }
    }
    /// "How early": one of `PrepareReminders.leadOptions` minutes, 15 by default.
    var prepareLead: Int {
        get { let v = defaults.integer(forKey: "notify.prepareLead"); return PrepareReminders.leadOptions.contains(v) ? v : PrepareReminders.defaultLead }
        set { defaults.set(newValue, forKey: "notify.prepareLead") }
    }
    /// Feeds whose prepare alert was skipped (`"<babyId>|<key>"` for scoped skips, or legacy unscoped `<key>`), the latest 50.
    var skippedPrepares: Set<String> { Set(defaults.stringArray(forKey: "notify.prepareSkipped") ?? []) }
    /// Encodes a baby-scoped local skip entry (`"<babyId>|<key>"`), or returns `key` unchanged when `babyID` is nil.
    static func scopedPrepareKey(_ key: String, babyID: String?) -> String {
        guard let babyID, !babyID.isEmpty else { return key }
        return "\(babyID.lowercased())|\(key)"
    }
    /// Local skipped prediction keys applicable to `babyID`: entries scoped to `babyID` (unwrapped to `<key>`)
    /// plus legacy unscoped entries (no `|` separator). Entries scoped to any other baby are excluded.
    func skippedPrepares(forBaby babyID: String?) -> Set<String> {
        let target = babyID?.lowercased()
        var out: Set<String> = []
        for raw in defaults.stringArray(forKey: "notify.prepareSkipped") ?? [] {
            if let sep = raw.firstIndex(of: "|") {
                let scope = String(raw[..<sep]).lowercased()
                let key = String(raw[raw.index(after: sep)...])
                if let target, scope == target, !key.isEmpty { out.insert(key) }
            } else {
                out.insert(raw)
            }
        }
        return out
    }
    /// Signed out: the next account starts with the reminder off, 15 minutes early, nothing skipped.
    func resetPrepareReminders() {
        for k in ["notify.prepare", "notify.prepareLead", "notify.prepareSkipped"] { defaults.removeObject(forKey: k) }
    }
    func skipPrepare(_ key: String, babyID: String? = nil) {
        let entry = Self.scopedPrepareKey(key, babyID: babyID)
        let list = (defaults.stringArray(forKey: "notify.prepareSkipped") ?? []).filter { $0 != entry } + [entry]
        defaults.set(Array(list.suffix(50)), forKey: "notify.prepareSkipped")
    }
    var lastLocation: String {
        get { defaults.string(forKey: "log.lastLocation") ?? "crib" }
        set { defaults.set(newValue, forKey: "log.lastLocation") }
    }
}

struct SavedLine: Equatable {
    var text: String
    var eventIDs: [String]
    var at: Date
    /// A line that only says what happened (no Undo).
    var canUndo: Bool { !eventIDs.isEmpty || reopen != nil || revert != nil || !reverts.isEmpty || planDayStart != nil }
    /// Undo puts this feed back to running (a feed that was stopped) instead of deleting `eventIDs`, with its pause as it was.
    var reopen: ReopenFeed? = nil
    /// Undo puts this event back as it was (LUL-81: a bottle follow-up answer).
    var revert: EventDTO? = nil
    /// LUL-186: Undo puts these events back as they were, in this order (the Woke up card's sleep ends, then its `day_start`).
    var reverts: [EventDTO] = []
    /// LUL-186: Undo puts the plan's day start back to this (`value` nil: it had none).
    var planDayStart: PlanDayStart? = nil
    /// How long the line and its Undo stay; nil: `AppStore.savedLineSeconds` (8 s).
    var seconds: TimeInterval? = nil
}

/// The plan's day start before the Woke up card moved it (LUL-186).
struct PlanDayStart: Equatable { var value: Date? }

struct ReopenFeed: Equatable {
    var eventID: String
    var pause: FeedPause
}

enum BottleAmount {
    static let step = 5, maxMl = 1000
    static let presets = [60, 90, 120, 150]
    static func stepped(_ ml: Int, by steps: Int) -> Int { min(maxMl, max(0, ml + steps * step)) }
    /// LUL-34: one stepper tap of `delta` display units (±5 ml; ±0.5 / ±1 oz), snapped to the unit's grid and clamped to 0...1000 ml.
    static func stepped(_ ml: Int, by delta: Double, unit: VolumeUnit) -> Int { unit.stepped(ml, by: delta, maxMl: maxMl) }
    /// The quick picks, in ml: 60 / 90 / 120 / 150 ml, or 2 / 3 / 4 / 5 / 6 oz.
    static func presets(_ unit: VolumeUnit) -> [Int] { unit.presetsMl }
}

// MARK: The breast-feed timer

/// Pause state of one running breast feed. The server only has the open event; this is the phone's own.
struct FeedPause: Codable, Equatable {
    var pausedAt: Date?
    var pausedTotal: TimeInterval = 0
    /// The side feeding now, when the parent switched back to a side already used.
    var currentSide: String?
    /// Feeding seconds credited to each side so far, and when the current side's running stretch began (nil while paused).
    var sideCredited: [String: TimeInterval] = [:]
    var sideSince: Date?
}

/// The one running breast feed: the open `feed_breast` event plus the phone's pause state.
struct FeedSession: Equatable {
    var eventID: String
    var startedAt: Date
    var sides: [String]
    var pausedAt: Date?
    var pausedTotal: TimeInterval
    var current: String?
    var sideCredited: [String: TimeInterval] = [:]
    var sideSince: Date?

    var currentSide: String? { current ?? sides.last }
    var isPaused: Bool { pausedAt != nil }

    /// Time spent feeding: not counting the time it was paused.
    func activeElapsed(now: Date) -> TimeInterval { max(0, (pausedAt ?? now).timeIntervalSince(startedAt) - pausedTotal) }
    /// Feeding seconds on each side. Without the phone's own tracking (a feed from another phone) all of it goes to the current side.
    func sideSeconds(now: Date) -> [String: TimeInterval] {
        guard sideSince != nil || !sideCredited.isEmpty else { return currentSide.map { [$0: activeElapsed(now: now)] } ?? [:] }
        var out = sideCredited
        if let since = sideSince, let c = currentSide { out[c, default: 0] += max(0, now.timeIntervalSince(since)) }
        return out
    }
}

// MARK: Sleep: overlap and the confirm sheets

enum SleepOverlap {
    struct Found {
        var event: EventDTO; var fixedStart: Date?; var fixedEnd: Date?
        /// The new sleep lies inside the other one: there is no fix, only "pick other times".
        var isInside = false
    }

    /// A logged sleep that the new one (start, end or still asleep) runs into, with the one-tap fix.
    static func find(start: Date, end: Date?, among events: [EventDTO], ignoring id: String? = nil) -> Found? {
        let far = Date.distantFuture
        for e in events where e.type == EventKind.sleep && !e.deleted && e.id != id {
            let eEnd = e.end ?? far, nEnd = end ?? far
            guard start < eEnd, e.start < nEnd else { continue }
            // the new one starts inside the other: start where it ended; it starts before: end where the other began
            if start >= e.start {
                // inside it (ends before it does): no fix; running past its end: start where it ended
                if let end, let eEnd = e.end, end <= eEnd { return Found(event: e, fixedStart: nil, fixedEnd: nil, isInside: true) }
                return Found(event: e, fixedStart: e.end, fixedEnd: nil)
            }
            return Found(event: e, fixedStart: nil, fixedEnd: e.start)
        }
        return nil
    }
}

/// The Asleep and Awake confirm sheets: prefilled, and nothing is logged until the parent confirms.
struct SleepConfirm: Equatable {
    enum Kind { case asleep, awake }
    var kind: Kind
    var start: Date
    var earliest: Date?
    var location: String
    var sleepID: String?

    static func asleep(now: Date, location: String, lastWake: Date? = nil) -> SleepConfirm {
        SleepConfirm(kind: .asleep, start: now, earliest: lastWake, location: location, sleepID: nil)
    }
    static func awake(sleep: EventDTO, now: Date) -> SleepConfirm? {
        guard sleep.type == EventKind.sleep, sleep.end == nil else { return nil }
        return SleepConfirm(kind: .awake, start: now, earliest: sleep.start.addingTimeInterval(60), location: sleep.text("location") ?? "crib", sleepID: sleep.id)
    }
}

extension AppStore {
    // MARK: Breast feed

    /// The running breast feed, if any: the latest `feed_breast` with no end. Read from the events, not from Home's phase, so it also
    /// shows while a sleep is open (a dream feed).
    var runningFeedEvent: EventDTO? {
        events.filter { $0.type == EventKind.breast && !$0.deleted && $0.end == nil && $0.start <= now }.max(by: { $0.start < $1.start })
    }

    var feed: FeedSession? {
        guard let e = runningFeedEvent else { return nil }
        return Self.session(e, pause: feedPauses[e.id] ?? FeedPause())
    }

    /// A running breast feed with the phone's pause state.
    static func session(_ e: EventDTO, pause p: FeedPause) -> FeedSession {
        let sides = (e.payload["sides"]?.arrayValue ?? []).compactMap(\.stringValue)
        return FeedSession(eventID: e.id, startedAt: e.start, sides: sides, pausedAt: p.pausedAt, pausedTotal: p.pausedTotal, current: p.currentSide,
                           sideCredited: p.sideCredited, sideSince: p.sideSince)
    }

    /// Starts the breast timer. A feed that is already running is returned as it is: a second tap logs nothing.
    @discardableResult
    func startFeed(side: String, at start: Date, note: String? = nil, source: String = "tap") -> EventDTO {
        if let running = runningFeedEvent { return running }
        prefs.feedKind = .breast
        var p: [String: JSONValue] = ["sides": [.string(side)]]
        if let n = NoteText.clean(note) { p["note"] = .string(n) }
        let e = log(EventKind.breast, start: start, payload: p, source: source)
        editPause(e.id) { $0.currentSide = side; $0.sideSince = start }
        return e
    }

    func switchFeedSide(to side: String) {
        guard let f = feed, var e = event(id: f.eventID), f.currentSide != side || f.isPaused else { return }
        if !f.sides.contains(side) {
            e.payload["sides"] = .array((f.sides + [side]).map { .string($0) })
            update(e)
        }
        let at = now
        editPause(f.eventID) { p in
            // credit the side that was feeding, then the new side starts (switching while paused resumes: he is feeding again)
            Self.credit(&p, side: f.currentSide, at: at)
            if let paused = p.pausedAt { p.pausedTotal += at.timeIntervalSince(paused); p.pausedAt = nil }
            p.currentSide = side; p.sideSince = at
        }
    }

    func pauseFeed() {
        guard let f = feed, !f.isPaused else { return }
        let at = now
        editPause(f.eventID) { p in Self.credit(&p, side: f.currentSide, at: at); p.pausedAt = at }
    }

    func resumeFeed() {
        guard let f = feed, let paused = f.pausedAt else { return }
        let at = now
        editPause(f.eventID) { p in p.pausedTotal += at.timeIntervalSince(paused); p.pausedAt = nil; p.sideSince = at }
    }

    /// Adds the stretch since `sideSince` to the side that was feeding and stops the stretch.
    private static func credit(_ p: inout FeedPause, side: String?, at: Date) {
        if let since = p.sideSince, let side { p.sideCredited[side, default: 0] += max(0, at.timeIntervalSince(since)) }
        p.sideSince = nil
    }

    private func editPause(_ id: String, _ change: (inout FeedPause) -> Void) {
        var p = feedPauses[id] ?? FeedPause()
        change(&p)
        feedPauses[id] = p
        saveBlob("feedPauses", feedPauses)
    }

    /// Drops the pause state of feeds that are not running any more (the other phone ended them).
    func prunePauses() {
        let running = Set(events.filter { $0.type == EventKind.breast && !$0.deleted && $0.end == nil }.map(\.id))
        let kept = feedPauses.filter { running.contains($0.key) }
        if kept.count != feedPauses.count { feedPauses = kept; saveBlob("feedPauses", feedPauses) }
    }

    /// Ends the running feed at its real end (now, or `end` for a timer that was left running). The feeding time, without the pauses,
    /// and the minutes on each side go into the payload; the side it ended on goes last in the list.
    @discardableResult
    func finishFeed(at end: Date? = nil) -> EventDTO? {
        guard let f = feed, let e = event(id: f.eventID) else { return nil }
        let (ended, reopen) = Self.finished(e, pause: feedPauses[f.eventID] ?? FeedPause(), end: end, now: now)
        update(ended)
        feedPauses[f.eventID] = nil
        saveBlob("feedPauses", feedPauses)
        lastSaved = SavedLine(text: "Feed saved", eventIDs: [], at: now, reopen: reopen)
        return event(id: f.eventID)
    }

    /// The running feed `e` ended, with its feeding time (without the pauses) and the minutes on each side in the payload, and what Undo
    /// needs to put it back.
    static func finished(_ e: EventDTO, pause: FeedPause, end: Date?, now: Date) -> (event: EventDTO, reopen: ReopenFeed) {
        let f = session(e, pause: pause)
        var e = e
        // Done on a paused feed ends at the pause, not now.
        let finish = min(max(end ?? f.pausedAt ?? now, f.startedAt), now)
        // what Undo needs to put the feed back: its pause total and its sides, with the stretch that was running closed.
        // Taken now: saving the end drops the pause state of a feed that is over.
        var kept = pause
        credit(&kept, side: f.currentSide, at: finish)
        kept.currentSide = f.currentSide
        kept.pausedAt = f.pausedAt   // a feed stopped while paused comes back paused
        if let c = f.currentSide { e.payload["sides"] = .array((f.sides.filter { $0 != c } + [c]).map { .string($0) }) }
        let active = min(f.activeElapsed(now: finish), finish.timeIntervalSince(f.startedAt))
        e.payload["activeSeconds"] = .number(active.rounded())
        let per = f.sideSeconds(now: finish).mapValues { JSONValue.number(min($0, active).rounded()) }
        if !per.isEmpty { e.payload["sideSeconds"] = .object(per) }
        e.end = finish
        return (e, ReopenFeed(eventID: f.eventID, pause: kept))
    }

    /// Pauses (or resumes) the stretch of a running feed in its pause state, as Pause and Resume do.
    static func togglePause(_ p: inout FeedPause, session f: FeedSession, at: Date) {
        if let paused = p.pausedAt {
            p.pausedTotal += at.timeIntervalSince(paused); p.pausedAt = nil; p.sideSince = at
        } else {
            credit(&p, side: f.currentSide, at: at); p.pausedAt = at
        }
    }

    /// The side the last finished feed ended on.
    var lastSide: String? {
        events.filter { $0.type == EventKind.breast && !$0.deleted && $0.end != nil }.max(by: { ($0.end ?? $0.start) < ($1.end ?? $1.start) })
            .flatMap { ($0.payload["sides"]?.arrayValue ?? []).compactMap(\.stringValue).last }
    }
    /// LUL-136: the side the last finished breast feed (within 24 h) did NOT start on. Nil when none in the last 24 h.
    var suggestedSide: String? { WatchNowState.suggestedStartSide(events: events, now: now) }

    // MARK: Quick entries

    @discardableResult
    func logBottle(ml: Int, milk: String, offered: Int?, at start: Date, note: String? = nil, source: String = "tap") -> EventDTO {
        prefs.feedKind = .bottle; prefs.lastMl = ml; prefs.lastMilk = milk
        var payload = Self.bottlePayload(ml: ml, milk: milk, offered: offered)
        if let n = NoteText.clean(note) { payload["note"] = .string(n) }
        let e = log(EventKind.bottle, start: start, end: start, payload: payload, source: source)
        saved("Bottle saved", [e.id])
        return e
    }

    static func bottlePayload(ml: Int, milk: String, offered: Int?) -> [String: JSONValue] {
        ["milk": .string(milk.replacingOccurrences(of: " ", with: "_")), "takenMl": .number(Double(ml)), "offeredMl": .number(Double(max(ml, offered ?? ml)))]
    }

    @discardableResult
    func logDiaper(kind: String, at start: Date, note: String? = nil) -> EventDTO {
        var p: [String: JSONValue] = ["kind": .string(kind)]
        if let n = NoteText.clean(note) { p["note"] = .string(n) }
        let e = log(EventKind.diaper, start: start, end: start, payload: p)
        saved("Diaper saved", [e.id])
        return e
    }

    @discardableResult
    func logSleep(start: Date, end: Date?, location: String) -> EventDTO {
        prefs.lastLocation = location
        // He fell asleep at the breast: the feed was over then (a feed that started after the sleep did is left alone).
        let endedFeed: Bool = end == nil && (feed.map { $0.startedAt <= start } ?? false)
        if endedFeed { finishFeed(at: start) }
        let e = log(EventKind.sleep, start: start, end: end, payload: ["location": .string(location)])
        if endedFeed { lastSaved = SavedLine(text: LogText.feedEnded(at: start, calendar: calendar, ref), eventIDs: [], at: now) }
        if end == nil { sleepStateChanged(); ratingPrompt?.logged(.bedtimePutDown) }
        return e
    }

    @discardableResult
    func logStir(sleepID: String?, details: [StirDetail] = [], at start: Date? = nil) -> EventDTO {
        var p: [String: JSONValue] = ["level": .string(StirDetail.level(for: details))]
        if let sleepID { p["sleepId"] = .string(sleepID) }
        let slugs = StirDetail.slugs(details)
        if !slugs.isEmpty { p["details"] = .array(slugs.map { .string($0) }) }
        let sleep = sleepID.flatMap { event(id: $0) }
        let at = StirTime.clamp(start ?? now, sleepStart: sleep?.start, sleepEnd: sleep?.end, now: now)
        let e = log(EventKind.stir, start: at, payload: p)
        saved("Stirring saved", [e.id])
        sleepStateChanged()
        ratingPrompt?.cancel()   // not a calm moment
        return e
    }

    /// Back asleep after a stir (`settled`, for the open sleep): not before the last stir, not after now.
    @discardableResult
    func logSettled(at t: Date) -> EventDTO {
        let sleep = home.openSleep
        let lastStir = StirLine.make(events: events, now: now, calendar: calendar)?.lastStir
            ?? events.filter { $0.type == EventKind.stir && !$0.deleted && $0.start >= (sleep?.start ?? .distantPast) && $0.start <= now }.map(\.start).max()
        let at = max(min(t, now), lastStir ?? sleep?.start ?? .distantPast)
        var p: [String: JSONValue] = [:]
        if let id = sleep?.id { p["sleepId"] = .string(id) }
        let e = log(EventKind.settled, start: at, end: at, payload: p)
        saved("Back asleep saved", [e.id])
        sleepStateChanged()
        return e
    }

    /// Up for the day: ends the open sleep (if he was asleep) and starts the day (`day_start`) at `t`. The night closes on this phone at
    /// once; the server closes it too and re-plans the day.
    @discardableResult
    func upForTheDay(at t: Date) -> EventDTO {
        var at = min(t, now)
        if let s = home.openSleep, let c = SleepConfirm.awake(sleep: s, now: at) {
            at = max(at, s.start.addingTimeInterval(60))
            _ = confirm(SleepConfirm(kind: .awake, start: at, earliest: c.earliest, location: c.location, sleepID: s.id))
        }
        let e = log(EventKind.dayStart, start: at, end: at, payload: [:])
        // Undo takes the day start back; the sleep stays ended, as after Awake
        saved("Up for the day saved", [e.id])
        sleepStateChanged()
        ratingPrompt?.logged(.calmMorningWake)
        return e
    }

    /// LUL-186: the Woke up card's Undo lasts 10 s.
    static let wakeUpSavedSeconds: TimeInterval = 10

    /// LUL-186, the Woke up card's Save: moves the wake-up to `t`. Refused (false, nothing changes) outside `WakeUpLimits` or into another
    /// sleep, or when an event behind it is gone. Cases a and b: each backing sleep's end first, then the `day_start` (each edit's PATCH
    /// re-plans on the server). Case c (by day, nothing logged): ends a sleep still open since before `t` as Up for the day does, and
    /// logs one `day_start`. The plan's day start moves on the phone at once, so the ring, the Woke up row, Awake since and the next-nap
    /// window move before the new plan comes. "Wake-up saved" with a 10 s Undo. No rating prompt: this is not a new Up for the day.
    @discardableResult
    func adjustWakeUp(_ target: WakeUpTarget, to t: Date) -> Bool {
        let limits = WakeUpLimits.make(target, events: events, plan: plan, now: now, calendar: calendar)
        guard limits.refusal(t, target: target, events: events, calendar: calendar) == nil else { return false }
        let sleeps = target.sleepIDs.compactMap { event(id: $0) }.filter { !$0.deleted && $0.type == EventKind.sleep }
        let up = target.dayStartID.flatMap { event(id: $0) }.flatMap { !$0.deleted && $0.type == EventKind.dayStart ? $0 : nil }
        guard sleeps.count == target.sleepIDs.count, (target.dayStartID == nil) == (up == nil) else { return false }
        // before any write: ending an open sleep shifts the phone's plan
        let before = plan.map { PlanDayStart(value: $0.dayStart) }
        var reverts: [EventDTO] = []
        var logged: [String] = []
        if target.isPlanOnly {
            if let open = home.openSleep, open.start < t {
                reverts.append(open)
                endOpen(open, at: max(t, open.start.addingTimeInterval(60)))
            }
            logged.append(log(EventKind.dayStart, start: t, end: t, payload: [:]).id)
        } else {
            for s in sleeps { reverts.append(s); var e = s; e.end = t; update(e) }
            if let d = up { reverts.append(d); var e = d; e.start = t; e.end = t; update(e) }
        }
        setPlanDayStart(t)
        lastSaved = SavedLine(text: WakeUpText.saved, eventIDs: logged, at: now, reverts: reverts, planDayStart: before,
                              seconds: Self.wakeUpSavedSeconds)
        sleepStateChanged()
        return true
    }

    /// When the last sleep ended: he cannot fall asleep before that.
    var lastWake: Date? {
        events.filter { $0.type == EventKind.sleep && !$0.deleted }.compactMap(\.end).filter { $0 <= now }.max()
    }

    /// Confirms an Asleep or Awake sheet. Nothing was logged before this. Nil when it would be wrong: a sleep is already open (the other
    /// phone logged it), or the time is inside the last sleep.
    @discardableResult
    func confirm(_ c: SleepConfirm) -> EventDTO? {
        switch c.kind {
        case .asleep:
            if home.openSleep != nil { return nil }
            if SleepOverlap.find(start: c.start, end: nil, among: events) != nil { return nil }
            let e = logSleep(start: c.start, end: nil, location: c.location)
            completeDecision("putting_down", at: c.start)
            return e
        case .awake:
            guard let id = c.sleepID, let s = event(id: id), s.end == nil else { return nil }
            let at = max(c.start, s.start.addingTimeInterval(60))
            endOpen(s, at: at)
            completeDecision("waking_now", at: at)
            if RatingPromptGate.isOvernight(start: s.start, end: at, calendar: calendar) { ratingPrompt?.logged(.calmMorningWake) }
            return event(id: id)
        }
    }

    // MARK: Undo

    private func saved(_ text: String, _ ids: [String]) { lastSaved = SavedLine(text: text, eventIDs: ids, at: now) }

    static let savedLineSeconds: TimeInterval = 8
    func visibleSaved(now: Date) -> SavedLine? {
        guard let s = lastSaved, now.timeIntervalSince(s.at) < (s.seconds ?? Self.savedLineSeconds) else { return nil }
        return s
    }
    func undoLastSaved() {
        guard let s = lastSaved else { return }
        lastSaved = nil
        ratingPrompt?.undone()
        if let r = s.reopen, var e = event(id: r.eventID) {
            e.end = nil
            e.payload["activeSeconds"] = nil; e.payload["sideSeconds"] = nil
            update(e)
            var p = r.pause
            // a feed that was running goes on from now; one that was paused comes back paused. The pause total and the minutes are kept.
            if p.pausedAt == nil { p.sideSince = now }
            feedPauses[r.eventID] = p
            saveBlob("feedPauses", feedPauses)
        }
        if let r = s.revert, event(id: r.id) != nil {
            clearBottleAnswer(eventID: r.id)
            update(r)
        }
        for r in s.reverts where event(id: r.id) != nil { update(r) }
        for id in s.eventIDs { delete(id: id) }
        // LUL-186: the plan's day start as it was, on the phone at once
        if let p = s.planDayStart { setPlanDayStart(p.value) }
        if !s.reverts.isEmpty || s.planDayStart != nil { sleepStateChanged() }
    }
}
