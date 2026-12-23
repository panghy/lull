import Foundation

/// The widget snapshot of the babies on this phone, worked out from the cache with the rules of Home: no network, nothing new asked of
/// the server. Everything written is a structured value (an id, a first name, a phase, times) or a few words made from them: the
/// feed and day lines are formatted here from event kinds, amounts and timestamps, and never from an event's note or the member who logged it.
enum WidgetSnapshotBuilder {
    /// One baby's widget state at `now`. A family on the free plan gets no plan-derived dates or words (`isFree`).
    static func baby(info: BabyDTO, colorIndex: Int, events: [EventDTO], plan: PlanDTO?, now: Date, calendar: Calendar, isFree: Bool = false, unit: VolumeUnit = .ml,
                     knowledge: FeedKnowledge = FeedKnowledge(), logged: [String: String] = [:]) -> WidgetBabySnapshot {
        let plan = isFree ? nil : plan
        let live = events.filter { !$0.deleted && $0.start <= now }
        let home = HomeModel.make(events: events, plan: plan, now: now, calendar: calendar)
        var b = WidgetBabySnapshot(id: info.id.lowercased(), name: BabyLook.label(info.name), colorIndex: max(0, min(7, colorIndex)), phase: "awake")
        b.isNight = home.isNight

        if let feed = home.openFeed {
            b.phase = WidgetBabySnapshot.Phase.feeding.rawValue
            b.startedAt = sec(feed.start)
        } else if let sleep = home.openSleep {
            b.phase = WidgetBabySnapshot.Phase.asleep.rawValue
            b.startedAt = sec(sleep.start)
            if let g = RingCentre.wakeGradient(home: home, plan: plan) {
                b.idealAt = LiveActivityProjection.idealWake(g).map(sec)
                b.wakeByAt = (g.shouldWakeBy ?? g.mustWakeBy).map(sec)
                if let end = b.idealAt, end > sec(sleep.start) { b.windowStartAt = sec(sleep.start); b.windowEndAt = b.wakeByAt ?? end }
            }
        } else {
            b.startedAt = home.sinceKnown ? sec(home.since) : nil
            // an overdue put-down stays until it is over, as on Home, rather than jumping to the next nap
            let next = OverdueSleep.find(home: home, plan: plan, now: now)?.row ?? home.sleepRow
            if !home.isNight, let row = next, row.isSleep, !LiveActivityProjection.putDownSatisfied(row, rows: plan?.rows ?? [], sleeps: live.filter { $0.type == EventKind.sleep }, now: now) {
                let ideal = LiveActivityProjection.idealDown(row)
                let cue = min(row.gradient?.cueFrom ?? row.earliest, ideal)
                b.isBedtime = row.kind == PlanKind.bedtime
                b.cueFromAt = sec(cue)
                b.idealAt = sec(ideal)
                b.downByAt = row.gradient?.mustDownBy.map(sec)
                b.windowStartAt = sec(ideal.addingTimeInterval(-LiveActivityWindow.putDownLead))
                b.windowEndAt = sec(ideal)
                b.inCueZone = now >= cue
            }
        }

        if let f = live.filter({ $0.type == EventKind.bottle || $0.type == EventKind.breast }).max(by: { ($0.end ?? $0.start) < ($1.end ?? $1.start) }) {
            b.lastFeedLabel = feedLabel(f, unit: unit)
            b.lastFeedTime = WidgetClock.short(f.type == EventKind.breast ? (f.end ?? f.start) : f.start, calendar: calendar)
        }
        let feeds = FeedPrediction.list(plan: plan, events: events, home: home, now: now, logged: logged, knowledge: knowledge,
                                        dreamFeedOn: info.dreamFeed == .open, unit: unit)
            // LUL-49: a dream feed belongs to the night: a 9 AM nap (or a day awake) never shows tonight's "Dream feed ~10:30p"
            .filter { !$0.isPastWindow && (home.isNight || !$0.isDreamFeed) }
        if let next = feeds.last(where: \.isDueNow) ?? feeds.min(by: { $0.likely < $1.likely }) {
            b.nextFeedAt = sec(next.likely)
            b.nextFeedWindowEndAt = sec(next.feedEnd)
            b.nextFeedDueAt = next.dueAt.map(sec)
            b.nextFeedIsDream = next.isDreamFeed ? true : nil
            b.nextFeedLabel = (next.isDreamFeed ? "Dream feed ~" : "Next ~") + WidgetClock.short(next.likely, calendar: calendar)
        }
        b.daySummary = daySummary(events: live, plan: plan, now: now, calendar: calendar)
        return b
    }

    /// "Bottle 120 ml" (or "Bottle 4 oz"), "Breast feed": the kind and the amount only.
    static func feedLabel(_ e: EventDTO, unit: VolumeUnit = .ml) -> String {
        guard e.type == EventKind.bottle else { return "Breast feed" }
        let ml = (e.payload["takenMl"]?.doubleValue ?? e.payload["offeredMl"]?.doubleValue).flatMap { $0 > 0 && $0.isFinite ? Int($0.rounded()) : nil }
        return ml.map { "Bottle \(unit.format($0))" } ?? "Bottle"
    }

    /// "2 naps today · 2h 15m": the day's naps (not the night's) and the time asleep in them. Nil before the first nap.
    static func daySummary(events: [EventDTO], plan: PlanDTO?, now: Date, calendar: Calendar) -> String? {
        let naps = events.filter {
            $0.type == EventKind.sleep && !$0.deleted && calendar.isDate($0.start, inSameDayAs: now)
                && !HomeModel.isNightSleep($0, plan: plan, events: events, now: now, calendar: calendar)
        }
        guard !naps.isEmpty else { return nil }
        let total = naps.reduce(0.0) { $0 + max(0, ($1.end ?? now).timeIntervalSince($1.start)) }
        return "\(naps.count) nap\(naps.count == 1 ? "" : "s") today · \(duration(total))"
    }

    /// "1h 20m", "45m", "2h".
    static func duration(_ s: TimeInterval) -> String {
        let m = max(0, Int(s / 60))
        if m < 60 { return "\(m)m" }
        return m % 60 == 0 ? "\(m / 60)h" : "\(m / 60)h \(m % 60)m"
    }

    static func sec(_ d: Date) -> Double { floor(d.timeIntervalSince1970) }

    /// The whole snapshot of the babies in `store`, or nil when no one is signed in or there is no baby (then there is no file).
    @MainActor static func make(store: AppStore, isFree: Bool) -> WidgetSnapshot? {
        guard store.signedIn else { return nil }
        var infos = store.babies
        // a family's first pull may not have the list yet: the baby on screen stands in, but never a baby that was removed (no current id)
        if infos.isEmpty, let one = store.baby, let current = store.currentBabyID, one.id.lowercased() == current.lowercased() { infos = [one] }
        guard !infos.isEmpty else { return nil }
        let now = store.now
        let babies = infos.map { info -> WidgetBabySnapshot in
            let id = info.id.lowercased()
            return baby(info: info, colorIndex: BabyLook.colourIndex(of: id, in: store.babies.isEmpty ? infos : store.babies),
                        events: store.events(ofBaby: id), plan: store.plan(ofBaby: id), now: now, calendar: store.calendar, isFree: isFree, unit: store.volumeUnit,
                        knowledge: store.feedKnowledge, logged: store.loggedPredictions)
        }
        return WidgetSnapshot(updatedAt: sec(now), activeBabyId: store.currentBabyID?.lowercased() ?? babies.first?.id, babies: babies, volumeUnit: store.volumeUnit.rawValue)
    }
}
