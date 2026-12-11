import Foundation

// MARK: What the Log sheet remembers

/// The last kind of feed, the last amount and place, and the order of the + tiles. Kept on this phone.
@Observable final class LogPrefs {
    enum FeedKind: String { case breast, bottle }
    enum Tile: String, CaseIterable { case feed, sleep, diaper }

    /// The kind the Feed entry opens on, from Feeding or from the Feed tile: the kind used last, but a running timer always shows.
    static func openingKind(feedRunning: Bool, last: FeedKind) -> FeedKind { feedRunning ? .breast : last }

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
    var lastMilk: String {
        get { defaults.string(forKey: "log.lastMilk") ?? "formula" }
        set { defaults.set(newValue, forKey: "log.lastMilk") }
    }
    var lastLocation: String {
        get { defaults.string(forKey: "log.lastLocation") ?? "crib" }
        set { defaults.set(newValue, forKey: "log.lastLocation") }
    }
    /// The type used last comes first.
    var tileOrder: [Tile] {
        let saved = (defaults.stringArray(forKey: "log.tiles") ?? []).compactMap(Tile.init)
        return saved + Tile.allCases.filter { !saved.contains($0) }
    }
    func used(_ t: Tile) { defaults.set(([t] + tileOrder.filter { $0 != t }).map(\.rawValue), forKey: "log.tiles") }
}

struct SavedLine: Equatable {
    var text: String
    var eventIDs: [String]
    var at: Date
}

enum BottleAmount {
    static let step = 5, maxMl = 1000
    static let presets = [60, 90, 120, 150]
    static func stepped(_ ml: Int, by steps: Int) -> Int { min(maxMl, max(0, ml + steps * step)) }
}

// MARK: The breast-feed timer

/// Pause state of one running breast feed. The server only has the open event; this is the phone's own.
struct FeedPause: Codable, Equatable {
    var pausedAt: Date?
    var pausedTotal: TimeInterval = 0
    /// The side feeding now, when the parent switched back to a side already used.
    var currentSide: String?
}

/// The one running breast feed: the open `feed_breast` event plus the phone's pause state.
struct FeedSession: Equatable {
    var eventID: String
    var startedAt: Date
    var sides: [String]
    var pausedAt: Date?
    var pausedTotal: TimeInterval
    var current: String?

    var currentSide: String? { current ?? sides.last }
    var isPaused: Bool { pausedAt != nil }

    /// Time spent feeding: not counting the time it was paused.
    func activeElapsed(now: Date) -> TimeInterval { max(0, (pausedAt ?? now).timeIntervalSince(startedAt) - pausedTotal) }
    /// When the feed ended, counting only the active time.
    func end(now: Date) -> Date { startedAt.addingTimeInterval(activeElapsed(now: now)) }
}

// MARK: Sleep: overlap and the confirm sheets

enum SleepOverlap {
    struct Found { var event: EventDTO; var fixedStart: Date?; var fixedEnd: Date? }

    /// A logged sleep that the new one (start, end or still asleep) runs into, with the one-tap fix.
    static func find(start: Date, end: Date?, among events: [EventDTO], ignoring id: String? = nil) -> Found? {
        let far = Date.distantFuture
        for e in events where e.type == EventKind.sleep && !e.deleted && e.id != id {
            let eEnd = e.end ?? far, nEnd = end ?? far
            guard start < eEnd, e.start < nEnd else { continue }
            // the new one starts inside the other: start where it ended; it starts before: end where the other began
            if start >= e.start { return Found(event: e, fixedStart: e.end, fixedEnd: nil) }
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

    static func asleep(now: Date, location: String) -> SleepConfirm { SleepConfirm(kind: .asleep, start: now, earliest: nil, location: location, sleepID: nil) }
    static func awake(sleep: EventDTO, now: Date) -> SleepConfirm? {
        guard sleep.type == EventKind.sleep, sleep.end == nil else { return nil }
        return SleepConfirm(kind: .awake, start: now, earliest: sleep.start, location: sleep.text("location") ?? "crib", sleepID: sleep.id)
    }
}

extension AppStore {
    // MARK: Breast feed

    /// The running breast feed, if any.
    var feed: FeedSession? {
        guard let e = home.openFeed, e.type == EventKind.breast else { return nil }
        let sides = (e.payload["sides"]?.arrayValue ?? []).compactMap(\.stringValue)
        let p = feedPauses[e.id] ?? FeedPause()
        return FeedSession(eventID: e.id, startedAt: e.start, sides: sides, pausedAt: p.pausedAt, pausedTotal: p.pausedTotal, current: p.currentSide)
    }

    @discardableResult
    func startFeed(side: String, at start: Date) -> EventDTO {
        prefs.feedKind = .breast; prefs.used(.feed)
        return log(EventKind.breast, start: start, payload: ["sides": [.string(side)]])
    }

    func switchFeedSide(to side: String) {
        guard let f = feed, var e = event(id: f.eventID) else { return }
        // switching while paused resumes: he is feeding on the other side now
        if f.isPaused { resumeFeed() }
        if !f.sides.contains(side) {
            e.payload["sides"] = .array((f.sides + [side]).map { .string($0) })
            update(e)
        }
        editPause(f.eventID) { $0.currentSide = side }
    }

    func pauseFeed() {
        guard let f = feed, !f.isPaused else { return }
        editPause(f.eventID) { $0.pausedAt = now }
    }

    func resumeFeed() {
        guard let f = feed, let at = f.pausedAt else { return }
        let gap = now.timeIntervalSince(at)
        editPause(f.eventID) { $0.pausedAt = nil; $0.pausedTotal += gap }
    }

    private func editPause(_ id: String, _ change: (inout FeedPause) -> Void) {
        var p = feedPauses[id] ?? FeedPause()
        change(&p)
        feedPauses[id] = p
        saveBlob("feedPauses", feedPauses)
    }

    /// Ends the running feed after its active time (or at `end`). The side it ended on goes last in the list.
    @discardableResult
    func finishFeed(at end: Date? = nil) -> EventDTO? {
        guard let f = feed, var e = event(id: f.eventID) else { return nil }
        let finish = end ?? f.end(now: now)
        if let c = f.currentSide { e.payload["sides"] = .array((f.sides.filter { $0 != c } + [c]).map { .string($0) }) }
        e.end = finish
        update(e)
        feedPauses[f.eventID] = nil
        saveBlob("feedPauses", feedPauses)
        return event(id: f.eventID)
    }

    /// The side the last finished feed ended on.
    var lastSide: String? {
        events.filter { $0.type == EventKind.breast && $0.end != nil }.max(by: { ($0.end ?? $0.start) < ($1.end ?? $1.start) })
            .flatMap { ($0.payload["sides"]?.arrayValue ?? []).compactMap(\.stringValue).last }
    }
    /// The side not used last. Nil before the first feed.
    var suggestedSide: String? { lastSide.map { $0 == "left" ? "right" : "left" } }

    // MARK: Quick entries

    @discardableResult
    func logBottle(ml: Int, milk: String, offered: Int?, at start: Date) -> EventDTO {
        prefs.feedKind = .bottle; prefs.lastMl = ml; prefs.lastMilk = milk; prefs.used(.feed)
        let payload: [String: JSONValue] = ["milk": .string(milk.replacingOccurrences(of: " ", with: "_")),
                                            "takenMl": .number(Double(ml)), "offeredMl": .number(Double(max(ml, offered ?? ml)))]
        let e = log(EventKind.bottle, start: start, end: start, payload: payload)
        saved("Bottle saved", [e.id])
        return e
    }

    @discardableResult
    func logDiaper(kind: String, at start: Date) -> EventDTO {
        prefs.used(.diaper)
        let e = log(EventKind.diaper, start: start, end: start, payload: ["kind": .string(kind)])
        saved("Diaper saved", [e.id])
        return e
    }

    @discardableResult
    func logSleep(start: Date, end: Date?, location: String) -> EventDTO {
        prefs.lastLocation = location; prefs.used(.sleep)
        return log(EventKind.sleep, start: start, end: end, payload: ["location": .string(location)])
    }

    @discardableResult
    func logStir(sleepID: String?) -> EventDTO {
        var p: [String: JSONValue] = ["level": "stirring"]
        if let sleepID { p["sleepId"] = .string(sleepID) }
        let e = log(EventKind.stir, payload: p)
        saved("Stirring saved", [e.id])
        return e
    }

    /// Confirms an Asleep or Awake sheet. Nothing was logged before this.
    @discardableResult
    func confirm(_ c: SleepConfirm) -> EventDTO? {
        switch c.kind {
        case .asleep: return logSleep(start: c.start, end: nil, location: c.location)
        case .awake:
            guard let id = c.sleepID, let s = event(id: id), s.end == nil else { return nil }
            endOpen(s, at: max(c.start, s.start))
            return event(id: id)
        }
    }

    // MARK: Undo

    private func saved(_ text: String, _ ids: [String]) { lastSaved = SavedLine(text: text, eventIDs: ids, at: now) }

    static let savedLineSeconds: TimeInterval = 8
    func visibleSaved(now: Date) -> SavedLine? {
        guard let s = lastSaved, now.timeIntervalSince(s.at) < Self.savedLineSeconds else { return nil }
        return s
    }
    func undoLastSaved() {
        guard let s = lastSaved else { return }
        lastSaved = nil
        for id in s.eventIDs { delete(id: id) }
    }
}
