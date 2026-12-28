import SwiftUI

// MARK: Predicted feeds (plan rows of kind "feed")

/// What the plan in force saw of the logged feeds: decided by the write, not the feed's start (a bottle logged late, backdated, is new to a
/// plan made before it was written).
struct FeedKnowledge: Equatable {
    /// Feeds this phone has not had answered yet (queued or being sent): no plan has seen them.
    var unsynced: Set<String> = []
    /// The revision each of this phone's answered writes produced: the plan saw it once its `logRev` reaches it.
    var writeRevs: [String: Int] = [:]

    /// Whether `plan` was made knowing `e`: its own write's revision against the plan's `logRev` when both are known, else (another phone's
    /// write, or after a relaunch) the write's clock against the plan's.
    func planSaw(_ e: EventDTO, plan: PlanDTO) -> Bool {
        if unsynced.contains(e.id) { return false }
        if let rev = writeRevs[e.id], let seen = plan.logRev { return rev <= seen }
        // the writer's clock against the server's: when that clock is behind, a late write can look known, but only until the re-plan
        return e.updatedAt <= plan.createdAt
    }
}

/// A feed the planner predicts: where its ghost goes on the ring, whether it is due now, and what Log it logs.
struct FeedPrediction: Equatable, Identifiable {
    enum Method: Equatable { case bottle, breast, unknown }
    var id: String
    var method: Method
    var earliest: Date
    var likely: Date
    var latest: Date
    var volume: VolumeRange?
    var why: String?
    /// Its time passed with nothing logged (the server's `dueNow`, or the app's own check between plans): "Feed now", shown at now.
    var isDueNow: Bool
    /// Where the ghost sits: the likely time, or now when it is due.
    var at: Date
    /// The plan's dream feed (a "dream_feed" row): a feed like the others, with a moon on its ghost and its own name.
    var isDreamFeed = false
    /// Due, still not logged 1 hour after it was due (`LiveActivityProjection.feedEnd`): kept in Coming up ("was due 10:30 PM"),
    /// but the ring, its centre, the headline and the nudge let go of it.
    var isPastWindow = false
    /// Due and 15 minutes after it was due, never before its likely time (`LiveActivityProjection.feedOverdueAt`): the warm amber overdue
    /// accent, "Feed overdue".
    var isOverdue = false
    /// LUL-34: the family's unit: the amount to offer is rounded to its grid and the card words it in it.
    var unit: VolumeUnit = .ml
    /// LUL-64: the row's first due time when the server promoted it to "Feed now" (`PlanRow.dueAt`).
    var dueAt: Date? = nil
    /// LUL-136: the side to start a predicted nursing feed on ("left" / "right") when a finished breast feed occurred within 24 h.
    /// Always nil for bottles and for formula-only / pumped-only babies.
    var suggestedSide: String? = nil

    /// When it was due: `dueAt`, else its likely time (`PlanRow.feedDue`).
    var feedDue: Date { dueAt ?? likely }
    /// When its reminder ends: an hour after it was due (`LiveActivityProjection.feedEnd`).
    var feedEnd: Date { feedDue.addingTimeInterval(LiveActivityProjection.feedReminderWindow) }

    /// The due state's one wording, on the ring's centre, the card, the headline and Coming up: "Dream feed now" or "Feed now"; 15
    /// minutes late, "Dream feed overdue" or "Feed overdue".
    var dueLabel: String { (isDreamFeed ? "Dream feed" : "Feed") + (isOverdue ? " overdue" : " now") }

    func isInWindow(now: Date) -> Bool { now >= earliest && now <= latest }
    /// Log it logs at the predicted time, or now when that is still ahead.
    func logTime(now: Date) -> Date { likely <= now ? likely : now }
    /// How long before its window an early feed still counts as that feed.
    static let earlyLead: TimeInterval = 60 * 60

    /// What it is called on its card and in Coming up: "Dream feed", "Bottle", "Breast feed", "Feed".
    var name: String {
        if isDreamFeed { return "Dream feed" }
        return switch method { case .bottle: "Bottle"; case .breast: "Breast feed"; case .unknown: "Feed" }
    }

    /// The amount to offer: the middle of the range, to 5 ml (or the nearest half ounce).
    /// Nursing feeds never carry a bottle volume.
    var amountMl: Int? {
        guard method != .breast else { return nil }
        return volume.flatMap { unit.plannedAmountMl(min: Double($0.min), max: Double($0.max)) }
    }

    /// The predictions to show: feed and dream feed rows no logged feed accounts for.
    /// - Each logged feed the plan did not see (`knowledge`) goes to one row: of the rows it can be (from an hour before their window), the one whose
    ///   likely time is nearest. A row takes one feed; a second feed for it (a top-up) covers nothing more. A coming row is hidden once it
    ///   has its feed.
    /// - A row whose likely time has passed (or the server marked `dueNow`) is due now ("Feed now", at now), awake or asleep (a night feed),
    ///   unless a feed the plan did not see started from an hour before its window: it was fed, early, late or as the next one.
    /// - A due feed is overdue 15 minutes after it was due (the server's `dueAt`, else its likely time; never before its likely time); 1
    ///   hour after it was due it is past its window (`isPastWindow`, listed only), as on the Live Activity.
    /// - A dream feed is due from its likely time. A Skip on its nudge clears it at once; past its latest time it stays until a feed is
    ///   logged, unless the switch is off or the night is over (awake again after it).
    /// - `dreamFeedOn`: the baby's Dream feed switch is on. Off, the plan's dream feed rows show nowhere (the plan made before the switch
    ///   changed keeps its row until the next re-plan).
    /// - `logged`: predictions this phone pressed Log it on (`loggedKey`), with the event logged: that row is covered while the event exists.
    /// At most one is due at a time.
    static func list(plan: PlanDTO?, events: [EventDTO], home: HomeModel, now: Date, logged: [String: String] = [:],
                     knowledge: FeedKnowledge = FeedKnowledge(), dreamFeedOn: Bool = true,
                     unit: VolumeUnit = .ml, feedingTypes: [String] = []) -> [FeedPrediction] {
        guard let plan else { return [] }
        var feeds = events.filter { ($0.type == EventKind.bottle || $0.type == EventKind.breast) && !$0.deleted && $0.start <= now }
            .sorted { $0.start < $1.start }
        let rows = plan.rows.filter { $0.kind == PlanKind.feed || ($0.kind == PlanKind.dreamFeed && dreamFeedOn) }.sorted { $0.likely < $1.likely }
        var taken = Set<String>()
        for r in rows {
            if let e = logged[loggedKey(r)], let i = feeds.firstIndex(where: { $0.id == e }) { feeds.remove(at: i); taken.insert(r.id) }
        }
        // only what the plan did not see: a feed it knew is already in its rows
        feeds = feeds.filter { !knowledge.planSaw($0, plan: plan) }
        let allFeeds = feeds
        for f in feeds {
            let rowsItCanBe = rows.filter { f.start >= $0.earliest.addingTimeInterval(-earlyLead) }
            if let nearest = rowsItCanBe.min(by: { abs($0.likely.timeIntervalSince(f.start)) < abs($1.likely.timeIntervalSince(f.start)) }) {
                taken.insert(nearest.id)
            }
        }
        let bottleHistoryOK = WatchNowState.hasBottleVolumeHistory(events: events, now: now)
        let startSide = WatchNowState.suggestedStartSide(events: events, now: now)
        var out: [FeedPrediction] = []
        for r in rows where !taken.contains(r.id) {
            let dream = r.kind == PlanKind.dreamFeed
            let pastWindow = now >= LiveActivityProjection.feedEnd(r)
            // a Skip on its nudge clears it at once (as on the Live Activity); past its latest time it is kept until a feed is logged,
            // unless the night is over (he woke for the day after it)
            if dream, skipped(r, events: events) { continue }
            if dream, now > r.latest, home.phase == .awake, !home.isNight, home.since > r.likely { continue }
            let overdue = dream ? r.likely <= now : (r.dueNow == true || r.likely <= now)
            // fed since an hour before its window (a feed the plan did not see): superseded, never "Feed now" right after a feed
            if overdue, allFeeds.contains(where: { $0.start >= r.earliest.addingTimeInterval(-earlyLead) }) { continue }
            let method: Method = r.method == "bottle" ? .bottle : (r.method == "breast" ? .breast : .unknown)
            let effectiveVolume: VolumeRange? = (method != .breast && bottleHistoryOK) ? r.volumeMl : nil
            let side: String? = WatchNowState.allowsStartSide(method: r.method, hasVolume: effectiveVolume != nil, feedingTypes: feedingTypes) ? startSide : nil
            out.append(FeedPrediction(id: r.id, method: method, earliest: r.earliest, likely: r.likely, latest: r.latest, volume: effectiveVolume,
                                      why: r.why?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty, isDueNow: overdue, at: overdue ? now : r.likely,
                                      isDreamFeed: r.kind == PlanKind.dreamFeed, isPastWindow: pastWindow,
                                      isOverdue: overdue && now >= LiveActivityProjection.feedOverdueAt(r), unit: unit, dueAt: r.dueAt,
                                      suggestedSide: side))
        }
        // several overdue rows: only the latest is "now"
        let due = out.filter(\.isDueNow)
        if due.count > 1 { out.removeAll { $0.isDueNow && $0.id != due.last!.id } }
        return out
    }

    /// The decision a Skip on a dream feed writes, as its push does: the prompt `<row id>:dream_feed`, category DREAM_FEED.
    static func skipDecision(rowID: String) -> [String: JSONValue] {
        ["choice": "skip", "promptId": .string("\(rowID):dream_feed"), "category": "DREAM_FEED"]
    }

    /// A Skip on this dream feed's nudge (its prompt `<row id>:dream_feed`, or a DREAM_FEED nudge) since an hour before its window.
    static func skipped(_ r: PlanRow, events: [EventDTO]) -> Bool {
        events.contains { e in
            guard e.type == EventKind.decision, !e.deleted, !PrepareReminders.isFeedPrepDecision(e), e.text("choice") == "skip", e.start >= r.earliest.addingTimeInterval(-earlyLead) else { return false }
            return e.text("promptId")?.hasPrefix("\(r.id):") == true || e.text("category") == "DREAM_FEED"
        }
    }

    /// Log it is remembered for that feed: the row's id with its window, as the server reuses ids ("feed-1" is the next feed of each plan).
    static func loggedKey(_ r: PlanRow) -> String { "\(r.id)@\(Int(r.earliest.timeIntervalSince1970))" }
    static func loggedKey(_ p: FeedPrediction) -> String { "\(p.id)@\(Int(p.earliest.timeIntervalSince1970))" }
}

private extension String { var nilIfEmpty: String? { isEmpty ? nil : self } }

/// The card a ghost opens, in the ring cards' one look: "Predicted feed", "Bottle, in about 25 min", the time and the amount ("~2:40 PM for
/// ~120 ml"; for a breast feed the side to start on), the planner's reason, and one action, Log it. A dream feed: "Dream feed", "Dream feed,
/// in about 25 min".
struct PredictedFeedCard: Equatable {
    var kicker: String
    var title: String
    /// "~2:40 PM for ~120 ml", "~4:15 PM, start on the right side", "Now for ~120 ml · was due 2:40 PM".
    var summary: String
    var why: String?
    var logLabel: String
    var voiceOver: String
    var isBottle: Bool
    /// The card's one action: no Not now (dragging it down or tapping outside closes it).
    var actions: [String] { ["Log it"] }

    init(prediction p: FeedPrediction, now: Date, suggestedSide: String?, calendar: Calendar) {
        let name = p.name
        kicker = p.isDueNow ? p.dueLabel : (p.isDreamFeed ? "Dream feed" : "Predicted feed")
        title = p.isOverdue ? "\(name), overdue" : p.isDueNow ? "\(name), now"
            : "\(name), in about \(HomeModel.durationText(max(60, ceil(p.likely.timeIntervalSince(now) / 60) * 60)))"
        isBottle = p.method == .bottle || (p.method == .unknown && p.amountMl != nil)
        let at = Fmt.clockAmPm(p.likely, calendar: calendar)
        let amount = isBottle ? p.amountMl.map { " for ~\(p.unit.format($0))" } ?? "" : ""
        let side = (p.method == .breast || (p.method == .unknown && !isBottle)) ? suggestedSide.map { ", start on the \($0) side" } ?? "" : ""
        let shortAmount = isBottle ? p.amountMl.map { " · ~\(p.unit.format($0))" } ?? "" : ""
        summary = p.isOverdue ? "Was due \(at)\(shortAmount)\(side)" : p.isDueNow ? "Now\(amount)\(side) · was due \(at)" : "~\(at)\(amount)\(side)"
        why = p.why
        // Log it opens the Feeding card, prefilled: nothing is logged until it is saved
        logLabel = p.isDreamFeed ? "Log this dream feed" : (p.method == .bottle ? "Log this bottle" : (p.method == .breast ? "Log this breast feed" : "Log this feed"))
        let spokenAmount = isBottle ? p.amountMl.map { ", about \(p.unit.spoken($0))" } ?? "" : ""
        let spokenSide = (p.method == .breast || (p.method == .unknown && !isBottle)) ? suggestedSide.map { ". " + WatchNowState.spokenStartSide($0) } ?? "" : ""
        voiceOver = (p.isOverdue
            ? (p.isDreamFeed ? p.dueLabel : "\(p.dueLabel): \(name.lowercased())") + "\(spokenAmount), was due \(RingText.time(p.likely, calendar: calendar))"
            : p.isDueNow
            ? (p.isDreamFeed ? "Dream feed now" : "Feed now: \(name.lowercased())") + "\(spokenAmount), predicted for \(RingText.time(p.likely, calendar: calendar))"
            : "Predicted \(name.lowercased())\(spokenAmount), most likely \(RingText.time(p.likely, calendar: calendar))") + spokenSide
    }
}

/// What Log it on a predicted feed opens the Feeding card with: a bottle on Bottle with the amount to offer (taken and offered) and the milk
/// used last, at the prediction's log time; a breast feed on Breast with the side to start on, now; a feed of unknown method on the card's
/// own default, with the amount if there is one. Nothing is logged until the card's Log feed (or a side) is tapped.
struct FeedPrefill: Equatable, Identifiable {
    var id: String { predictionKey }
    /// The prediction (`FeedPrediction.loggedKey`): the feed the card logs is recorded as it, so its ghost goes.
    var predictionKey: String
    /// nil: the card's default tab.
    var kind: LogPrefs.FeedKind?
    var ml: Int?
    var milk: String?
    var start: Date
    /// A breast feed's side to start on.
    var side: String?

    init(prediction p: FeedPrediction, now: Date, lastMilk: String, suggestedSide: String?) {
        predictionKey = FeedPrediction.loggedKey(p)
        switch p.method {
        case .bottle: kind = .bottle; ml = p.amountMl; milk = lastMilk; start = p.logTime(now: now); side = nil
        case .breast: kind = .breast; ml = nil; milk = nil; start = now; side = suggestedSide
        case .unknown: kind = nil; ml = p.amountMl; milk = p.amountMl == nil ? nil : lastMilk; start = now; side = nil   // the default tab may be Breast: its timer starts now
        }
    }
}

extension AppStore {
    /// The Feeding card opened from a prediction's Log it saved `e`: the prediction is that feed (its ghost goes, and comes back on Undo).
    /// Returns the key recorded; nil for a card opened without a prediction.
    @discardableResult
    func notePredictionLogged(_ prefill: FeedPrefill?, event e: EventDTO) -> String? {
        guard let key = prefill?.predictionKey else { return nil }
        loggedPredictions[key] = e.id
        return key
    }

    /// The predicted feeds for now, as the ring, the centre and the headline show them.
    var feedPredictions: [FeedPrediction] {
        FeedPrediction.list(plan: plan, events: events, home: home, now: now, logged: loggedPredictions, knowledge: feedKnowledge,
                            dreamFeedOn: dreamFeedOn, unit: volumeUnit, feedingTypes: baby?.feedingTypes ?? [])
    }

    /// Skip on a late dream feed's Coming up row: the same decision as the push's Skip, so the row (and the server's nudge) go.
    func skipDreamFeed(rowID: String) {
        _ = log(EventKind.decision, payload: FeedPrediction.skipDecision(rowID: rowID))
    }

    /// The baby's Dream feed switch: on only when set to open (not set is off, as on the server).
    var dreamFeedOn: Bool { baby?.dreamFeed == .open }

    /// The plan's dream feeds still predicted (switch on, not fed, not past): the Dream feed window nudge is kept only for these.
    var dreamFeedIDs: Set<String> { Set(feedPredictions.filter { $0.isDreamFeed && !$0.isPastWindow }.map(\.id)) }

    /// Log it: a predicted bottle is logged at its predicted time (or now, when that is still ahead), offered and taken both the amount
    /// to offer, in the baby's default or last-used milk, with Undo. Nil for a breast feed (the feed sheet opens instead: its sides and length are not known).
    @discardableResult
    func logPredicted(_ p: FeedPrediction, source: String = "tap") -> EventDTO? {
        let bottle = p.method == .bottle || (p.method == .unknown && p.amountMl != nil)
        guard bottle else { return nil }
        let ml = p.amountMl ?? prefs.lastMl
        let milk = LogPrefs.openingMilk(last: prefs.savedLastMilk, feedingTypes: baby?.feedingTypes ?? [])
        let e = logBottle(ml: ml, milk: milk, offered: ml, at: p.logTime(now: now), source: source)
        loggedPredictions[FeedPrediction.loggedKey(p)] = e.id   // its ghost goes, whatever time the bottle was logged at (and comes back on Undo)
        return e
    }
}

