import Foundation

/// The writes a Lock Screen button makes, for any baby: the one on screen goes through the same paths as Home (its plan shift, its pause
/// state, its saved line), another baby's straight to its cached rows and queued writes. `currentBabyID` never changes.
extension AppStore {
    func isCurrentBaby(_ id: String) -> Bool { id.lowercased() == currentBabyID }

    /// Baby `id`'s open sleep (the latest with no end).
    func openSleep(ofBaby id: String) -> EventDTO? {
        events(ofBaby: id).filter { $0.type == EventKind.sleep && !$0.deleted && $0.end == nil && $0.start <= now }.max { $0.start < $1.start }
    }

    /// Baby `id`'s running breast feed.
    func runningFeed(ofBaby id: String) -> EventDTO? {
        events(ofBaby: id).filter { $0.type == EventKind.breast && !$0.deleted && $0.end == nil && $0.start <= now }.max { $0.start < $1.start }
    }

    /// Ends baby `baby`'s open sleep `eventId` now (at least a minute after it began), as Awake does. Nil when it is not open here.
    @discardableResult
    func endSleep(eventId: String, forBaby baby: String, source: String = "widget", widgetAction: String? = nil) -> EventDTO? {
        guard var s = cachedEvent(eventId, ofBaby: baby), s.type == EventKind.sleep, s.end == nil else { return nil }
        let at = max(now, s.start.addingTimeInterval(60))
        if isCurrentBaby(baby) {
            withWidgetAction(widgetAction) { endOpen(s, at: at) }
        } else {
            s.end = at
            update(s, forBaby: baby, widgetAction: widgetAction)
        }
        return cachedEvent(eventId, ofBaby: baby)
    }

    /// Opens the sleep again (Undo of Awake).
    func reopenSleep(eventId: String, forBaby baby: String, widgetAction: String? = nil) {
        guard var s = cachedEvent(eventId, ofBaby: baby), s.type == EventKind.sleep, s.end != nil else { return }
        s.end = nil
        update(s, forBaby: baby, widgetAction: widgetAction)
        if isCurrentBaby(baby) { sleepStateChanged() }
    }

    /// Up for the day (`WakeKind.upForTheDay`): ends the open sleep `sleepId`, if it is open, and starts the day (`day_start`) then.
    @discardableResult
    func upForTheDay(sleepId: String?, forBaby baby: String, source: String = "widget",
                     widgetAction: String? = nil) -> (dayStart: EventDTO, endedSleep: EventDTO?) {
        let ended = sleepId.flatMap { endSleep(eventId: $0, forBaby: baby, source: source, widgetAction: widgetAction) }
        let at = min(ended?.end ?? now, now)
        let day = log(EventKind.dayStart, start: at, end: at, payload: [:], source: source, forBaby: baby, widgetAction: widgetAction)
        if isCurrentBaby(baby) { sleepStateChanged() }
        return (day, ended)
    }

    /// Undo of Up for the day: the day start goes and the sleep is open again.
    func undoUpForTheDay(sleepId: String?, dayStartId: String, forBaby baby: String, widgetAction: String? = nil) {
        deleteEvent(id: dayStartId, forBaby: baby, widgetAction: widgetAction)
        if let sleepId { reopenSleep(eventId: sleepId, forBaby: baby, widgetAction: widgetAction) }
    }

    /// Ends baby `baby`'s running breast feed (Done), with its feeding time and sides, and returns what Undo needs to put it back.
    @discardableResult
    func endFeed(eventId: String, forBaby baby: String, source: String = "widget", widgetAction: String? = nil) -> ReopenFeed? {
        guard let e = cachedEvent(eventId, ofBaby: baby), e.type == EventKind.breast, e.end == nil else { return nil }
        if isCurrentBaby(baby), feed?.eventID == e.id {
            withWidgetAction(widgetAction) { _ = finishFeed() }
            return lastSaved?.reopen
        }
        var pauses = feedPauses(ofBaby: baby)
        let (ended, reopen) = Self.finished(e, pause: pauses[e.id] ?? FeedPause(), end: nil, now: now)
        update(ended, forBaby: baby, widgetAction: widgetAction)
        pauses[e.id] = nil
        setFeedPauses(pauses, ofBaby: baby)
        return reopen
    }

    /// Undo of Done: the feed runs again, with its pause state as it was (a feed stopped while paused comes back paused).
    func reopenFeed(_ r: ReopenFeed, forBaby baby: String, widgetAction: String? = nil) {
        guard var e = cachedEvent(r.eventID, ofBaby: baby), e.type == EventKind.breast else { return }
        e.end = nil
        e.payload["activeSeconds"] = nil; e.payload["sideSeconds"] = nil
        update(e, forBaby: baby, widgetAction: widgetAction)
        var p = r.pause
        if p.pausedAt == nil { p.sideSince = now }
        var pauses = feedPauses(ofBaby: baby)
        pauses[r.eventID] = p
        setFeedPauses(pauses, ofBaby: baby)
        if isCurrentBaby(baby), lastSaved?.reopen?.eventID == r.eventID { lastSaved = nil }
    }

    /// Deletes baby `baby`'s event (Undo of a Lock Screen entry).
    @discardableResult
    func deleteEvent(id: String, forBaby baby: String, widgetAction: String? = nil) -> Bool {
        delete(id: id, forBaby: baby, widgetAction: widgetAction)
    }

    /// Pauses or resumes baby `baby`'s running breast feed on this phone (the server has no pause). Returns the new pause state.
    @discardableResult
    func toggleFeedPause(eventId: String, forBaby baby: String) -> FeedPause? {
        guard let e = cachedEvent(eventId, ofBaby: baby), e.type == EventKind.breast, e.end == nil else { return nil }
        var pauses = feedPauses(ofBaby: baby)
        var p = pauses[e.id] ?? FeedPause()
        Self.togglePause(&p, session: Self.session(e, pause: p), at: now)
        pauses[e.id] = p
        setFeedPauses(pauses, ofBaby: baby)
        return p
    }

    /// The side a new breast feed of baby `baby` starts on: the one not used last (left for the first).
    func suggestedSide(ofBaby baby: String) -> String {
        if isCurrentBaby(baby) { return suggestedSide ?? "left" }
        let last = events(ofBaby: baby).filter { $0.type == EventKind.breast && $0.end != nil }.max { ($0.end ?? $0.start) < ($1.end ?? $1.start) }
            .flatMap { ($0.payload["sides"]?.arrayValue ?? []).compactMap(\.stringValue).last }
        return last == "left" ? "right" : "left"
    }

    /// Starts a breast feed for baby `baby` (Start feed). Nil when one already runs.
    @discardableResult
    func startFeed(forBaby baby: String, source: String = "widget", widgetAction: String? = nil) -> EventDTO? {
        guard runningFeed(ofBaby: baby) == nil else { return nil }
        let side = suggestedSide(ofBaby: baby)
        if isCurrentBaby(baby) { return withWidgetAction(widgetAction) { startFeed(side: side, at: now, source: source) } }
        let e = log(EventKind.breast, start: now, payload: ["sides": [.string(side)]], source: source, forBaby: baby, widgetAction: widgetAction)
        var pauses = feedPauses(ofBaby: baby)
        pauses[e.id] = FeedPause(currentSide: side, sideSince: now)
        setFeedPauses(pauses, ofBaby: baby)
        return e
    }

    /// Log on a predicted bottle, as `logPredicted` does: at its predicted time (or now, when that is still ahead), offered and taken both
    /// the amount, in the baby's default or last-used milk; the prediction is remembered as logged (`loggedPredictions`), so its ghost goes.
    @discardableResult
    func logPredictedBottle(rowId: String, amountMl: Int?, forBaby baby: String, source: String = "widget", widgetAction: String? = nil) -> EventDTO? {
        if isCurrentBaby(baby), let p = feedPredictions.first(where: { $0.id == rowId }), p.amountMl != nil || amountMl == nil {
            return withWidgetAction(widgetAction) { logPredicted(p, source: source) }
        }
        let row = plan(ofBaby: baby)?.rows.first { $0.id == rowId }
        guard let ml = amountMl ?? row?.volumeMl.flatMap({ volumeUnit.plannedAmountMl(min: Double($0.min), max: Double($0.max)) }) else { return nil }
        let at = row.map { $0.likely <= now ? $0.likely : now } ?? now
        let targetBaby = isCurrentBaby(baby) ? self.baby : babies.first { $0.id.lowercased() == baby.lowercased() }
        let milk = LogPrefs.openingMilk(last: prefs.savedLastMilk, feedingTypes: targetBaby?.feedingTypes ?? [])
        prefs.feedKind = .bottle; prefs.lastMl = ml
        let e = log(EventKind.bottle, start: at, end: at, payload: Self.bottlePayload(ml: ml, milk: milk, offered: ml), source: source,
                    forBaby: baby, widgetAction: widgetAction)
        if isCurrentBaby(baby), let row { loggedPredictions[FeedPrediction.loggedKey(row)] = e.id }
        return e
    }

    /// The prediction keys a deleted Log points at go, so the ghost comes back (Undo).
    func forgetLoggedPredictions(of eventIDs: [String]) {
        let ids = Set(eventIDs.map { $0.lowercased() })
        loggedPredictions = loggedPredictions.filter { !ids.contains($0.value.lowercased()) }
    }

    /// Shows baby `id` (a tap on its Live Activity): a baby this phone does not know yet is looked up first. False when it cannot be shown.
    @discardableResult
    func openBaby(id raw: String) async -> Bool {
        let id = raw.lowercased()
        if !babies.contains(where: { $0.id == id }) { await refreshBabies() }
        guard babies.contains(where: { $0.id == id }) else { return false }
        switchBaby(to: id)
        return true
    }

    /// A Lock Screen button on an activity started by a partner's phone: the event it is about may not be here yet. A short pull of that
    /// baby brings it.
    func pullBaby(_ id: String) async {
        let id = id.lowercased()
        if !babies.contains(where: { $0.id == id }) { await refreshBabies() }
        if isCurrentBaby(id) { await refresh(timeout: 5) } else { await pullOther(id) }
    }
}
