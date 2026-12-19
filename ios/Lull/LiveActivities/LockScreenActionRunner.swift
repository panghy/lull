import Foundation

/// What each Live Activity button writes (with `source: "widget"` and `X-Lull-Widget-Action: commit`), and how its Undo takes it back
/// (`X-Lull-Widget-Action: undo`). Every write goes through the store for the card's own baby, whichever baby is on screen.
@MainActor struct LockScreenActionRunner {
    let store: AppStore

    enum Outcome: Equatable {
        /// Written: the card holds "<label> · Undo" for 10 seconds.
        case undoable(label: String, targetEventIds: [String], sleepId: String?, reopen: ReopenFeed?)
        /// Applied on this phone only (Pause, Resume): nothing to undo.
        case applied
    }

    static let source = "widget"
    static let commit = WidgetActionScope.commit
    static let undo = WidgetActionScope.undo

    /// Runs the button. Nil when there is nothing to act on (the sleep was already ended by the other phone, a feed already runs).
    func run(_ r: LullActivityRequest) -> Outcome? {
        let baby = r.babyId.lowercased()
        let s = store
        switch r.action {
        case .stir:
            guard let sleep = openSleep(r) else { return nil }
            let e = s.log(EventKind.stir, payload: ["level": "stirring", "sleepId": .string(sleep.id)], source: Self.source, forBaby: baby,
                          widgetAction: Self.commit)
            if s.isCurrentBaby(baby) { s.sleepStateChanged() }
            return .undoable(label: "Stirring logged", targetEventIds: [e.id], sleepId: nil, reopen: nil)
        case .settle:
            guard let sleep = openSleep(r) else { return nil }
            let lastStir = s.events(ofBaby: baby).filter { $0.type == EventKind.stir && !$0.deleted && $0.start >= sleep.start }.map(\.start).max()
            let at = max(s.now, lastStir ?? sleep.start)
            let e = s.log(EventKind.settled, start: at, end: at, payload: ["sleepId": .string(sleep.id)], source: Self.source, forBaby: baby,
                          widgetAction: Self.commit)
            if s.isCurrentBaby(baby) { s.sleepStateChanged() }
            return .undoable(label: "Back asleep logged", targetEventIds: [e.id], sleepId: nil, reopen: nil)
        case .awake, .wakeNow:
            guard let sleep = openSleep(r) else { return nil }
            var ids = [sleep.id]
            let label: String
            if r.isNight {
                let (day, _) = s.upForTheDay(sleepId: sleep.id, forBaby: baby, source: Self.source, widgetAction: Self.commit)
                ids.append(day.id)
                label = "Up for the day"
            } else {
                guard s.endSleep(eventId: sleep.id, forBaby: baby, source: Self.source, widgetAction: Self.commit) != nil else { return nil }
                label = "Awake logged"
            }
            if r.action == .wakeNow {
                var p: [String: JSONValue] = ["choice": "waking_now", "sleepId": .string(sleep.id)]
                if let row = r.rowId { p["promptId"] = .string("\(row):\(r.point ?? "should_wake_by")") }
                ids.append(s.log(EventKind.decision, payload: p, source: Self.source, forBaby: baby, widgetAction: Self.commit).id)
            }
            return .undoable(label: label, targetEventIds: ids, sleepId: sleep.id, reopen: nil)
        case .tenMore:
            let point = r.point ?? "feed"
            var p: [String: JSONValue] = ["choice": "ten_more"]
            if let row = r.rowId { p["promptId"] = .string("\(row):\(point)") }
            if point.contains("wake"), let sleep = openSleep(r) { p["sleepId"] = .string(sleep.id) }
            guard p["promptId"] != nil || p["sleepId"] != nil else { return nil }
            let e = s.log(EventKind.decision, payload: p, source: Self.source, forBaby: baby, widgetAction: Self.commit)
            return .undoable(label: "Snoozed 10 min", targetEventIds: [e.id], sleepId: nil, reopen: nil)
        case .asleep:
            guard s.openSleep(ofBaby: baby) == nil else { return nil }
            let e = s.log(EventKind.sleep, payload: ["location": "crib"], source: Self.source, forBaby: baby, widgetAction: Self.commit)
            if s.isCurrentBaby(baby) { s.sleepStateChanged() }
            return .undoable(label: "Asleep logged", targetEventIds: [e.id], sleepId: nil, reopen: nil)
        case .startFeed:
            guard let e = s.startFeed(forBaby: baby, source: Self.source, widgetAction: Self.commit) else { return nil }
            return .undoable(label: "Feed started", targetEventIds: [e.id], sleepId: nil, reopen: nil)
        case .logBottle:
            guard let row = r.rowId,
                  let e = s.logPredictedBottle(rowId: row, amountMl: r.amountMl, forBaby: baby, source: Self.source, widgetAction: Self.commit)
            else { return nil }
            let ml = e.payload["takenMl"]?.doubleValue.map { Int($0) }
            return .undoable(label: ml.map { "Bottle logged · \(s.volumeUnit.format($0))" } ?? "Bottle logged", targetEventIds: [e.id], sleepId: nil, reopen: nil)
        case .skip:
            guard let row = r.rowId else { return nil }
            let e = s.log(EventKind.decision, payload: FeedPrediction.skipDecision(rowID: row), source: Self.source, forBaby: baby,
                          widgetAction: Self.commit)
            return .undoable(label: "Dream feed skipped", targetEventIds: [e.id], sleepId: nil, reopen: nil)
        case .pauseFeed, .resumeFeed:
            guard let feed = openFeed(r) else { return nil }
            let paused = s.feedPauses(ofBaby: baby)[feed.id]?.pausedAt != nil
            // a second tap of the same button (an old card) changes nothing
            guard paused == (r.action == .resumeFeed) else { return .applied }
            return s.toggleFeedPause(eventId: feed.id, forBaby: baby) == nil ? nil : .applied
        case .done:
            guard let feed = openFeed(r), let reopen = s.endFeed(eventId: feed.id, forBaby: baby, source: Self.source, widgetAction: Self.commit)
            else { return nil }
            return .undoable(label: "Feed saved", targetEventIds: [feed.id], sleepId: nil, reopen: reopen)
        case .undo:
            return nil
        }
    }

    /// Takes a Lock Screen action back: Awake and Up for the day reopen the sleep and remove what came with it (the day start, the
    /// `waking_now` decision); Done reopens the feed with its pause state; everything else is deleted (and a logged prediction's ghost
    /// comes back).
    func undo(_ banner: UndoBanner, babyId: String, reopen: ReopenFeed?) {
        let baby = babyId.lowercased()
        let s = store
        guard let action = LullActivityAction(rawValue: banner.actionKind) else { return }
        switch action {
        case .awake, .wakeNow:
            for id in banner.targetEventIds where id != banner.sleepId { s.deleteEvent(id: id, forBaby: baby, widgetAction: Self.undo) }
            if let sleep = banner.sleepId { s.reopenSleep(eventId: sleep, forBaby: baby, widgetAction: Self.undo) }
        case .done:
            guard let id = banner.targetEventIds.first else { return }
            s.reopenFeed(reopen ?? ReopenFeed(eventID: id, pause: FeedPause()), forBaby: baby, widgetAction: Self.undo)
        default:
            for id in banner.targetEventIds { s.deleteEvent(id: id, forBaby: baby, widgetAction: Self.undo) }
            if action == .logBottle { s.forgetLoggedPredictions(of: banner.targetEventIds) }
        }
    }

    private func openSleep(_ r: LullActivityRequest) -> EventDTO? {
        if let id = r.eventId, let e = store.cachedEvent(id, ofBaby: r.babyId), e.type == EventKind.sleep, e.end == nil { return e }
        return r.eventId == nil ? store.openSleep(ofBaby: r.babyId) : nil
    }

    private func openFeed(_ r: LullActivityRequest) -> EventDTO? {
        if let id = r.eventId, let e = store.cachedEvent(id, ofBaby: r.babyId), e.type == EventKind.breast, e.end == nil { return e }
        return r.eventId == nil ? store.runningFeed(ofBaby: r.babyId) : nil
    }
}
