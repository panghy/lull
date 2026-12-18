import Foundation

/// Which baby a widget shows. The widget's configuration only ever carries an id: the name always comes from the live snapshot, so a
/// baby WidgetKit remembers from before (removed, or the account signed out) can never show.
nonisolated enum WidgetBabyResolver {
    /// The configured baby when the snapshot still has it (an id of any case), else the active baby, else the first. Nil with no snapshot
    /// (signed out, wiped): the configuration is ignored and the widget says "Open Lull".
    static func resolve(snapshot: WidgetSnapshot?, configuredId: String?) -> WidgetBabySnapshot? {
        guard let snapshot, !snapshot.babies.isEmpty else { return nil }
        if let id = configuredId?.lowercased(), let pinned = snapshot.babies.first(where: { $0.id == id }) { return pinned }
        if let active = snapshot.activeBabyId?.lowercased(), let b = snapshot.babies.first(where: { $0.id == active }) { return b }
        return snapshot.babies.first
    }
}

/// The babies a widget's "Baby" choice may offer: only those in the live snapshot, none when signed out, never a made-up one.
nonisolated enum WidgetBabyDirectory {
    struct Entry: Equatable, Sendable { var id: String; var name: String }

    static func all(_ snapshot: WidgetSnapshot?) -> [Entry] {
        (snapshot?.babies ?? []).map { Entry(id: $0.id, name: $0.name) }
    }

    /// The entries for `ids` (any case), in the snapshot's order; an id the snapshot does not have gives nothing.
    static func entries(for ids: [String], in snapshot: WidgetSnapshot?) -> [Entry] {
        let wanted = Set(ids.map { $0.lowercased() })
        return all(snapshot).filter { wanted.contains($0.id) }
    }
}

/// The links a widget taps open. A baby id that is not a UUID (a snapshot someone altered) gets no link at all, and never reaches
/// `LullDeepLink.url`, which force-unwraps its string.
nonisolated struct WidgetLinks: Equatable, Sendable {
    var baby: URL?
    var feed: URL?
    var sleep: URL?

    init(babyId: String) {
        guard Self.isValid(babyId) else { baby = nil; feed = nil; sleep = nil; return }
        let id = babyId.lowercased()
        baby = LullDeepLink.baby(id).url
        feed = LullDeepLink.feed(baby: id, rowId: nil).url
        sleep = LullDeepLink.sleep(baby: id).url
    }

    static func isValid(_ id: String) -> Bool { UUID(uuidString: id) != nil }
}

/// A clock time as the widgets write it: "3:35p" on a 12-hour phone, "15:35" on a 24-hour one.
nonisolated enum WidgetClock {
    static func short(_ d: Date, calendar: Calendar = .current) -> String {
        if Fmt.phoneUses24h { return Fmt.clock(d, calendar: calendar) }
        return Fmt.clock(d, calendar: calendar) + (calendar.component(.hour, from: d) < 12 ? "a" : "p")
    }
}

/// What a widget draws for one baby at one moment, worked out from the snapshot's dates alone: the same words as the Live Activity
/// (`LullActivityPresentation`), so "Next nap in", "Nap soon", "Nap now" and "Nap overdue" read the same on the Lock Screen and in the app.
/// Pure: the views draw it, the tests read it.
nonisolated struct WidgetDisplay: Equatable {
    enum Kind: Equatable {
        /// Awake with a nap or bedtime to come ("Next nap in", "Nap soon", "Nap now", "Nap overdue").
        case putDown
        case awake, asleep, feeding
        /// The snapshot is too old to trust: "Open Lull · Tap to refresh".
        case stale
        /// Signed out, or no baby: "Open Lull".
        case empty
    }

    /// How long the app's plan overdue grace runs when no down-by is known (`LiveActivityProjection.overdueAfter`).
    static let overdueAfter: TimeInterval = 15 * 60
    /// A snapshot older than this, awake or asleep by day, no longer shows a running timer.
    static let staleAfter: TimeInterval = 6 * 3600
    static let staleAfterNight: TimeInterval = 14 * 3600
    static let staleAfterFeeding: TimeInterval = 3 * 3600
    /// A put-down shows for this long past its down-by or ideal time, then goes stale.
    static let overdueWindow: TimeInterval = 2 * 3600

    var kind: Kind
    var babyId: String?
    /// Shown under `.privacySensitive()`, and never on the circular and inline widgets.
    var babyName: String?
    var colorIndex = 0
    var phaseLabel: String
    var symbol: String
    var tint: LullActivityPresentation.Tint
    var clock: LullActivityPresentation.Clock
    /// "Ideal 3:35p", "Wake by 4:45p", "Was due 3:35p".
    var targetLabel: String?
    var track: LullActivityPresentation.Track
    var feedLine: String?
    var nextFeedLine: String?
    var daySummary: String?
    var isAsleep: Bool { kind == .asleep }
    /// The moment this was worked out for (the timeline entry's date).
    var asOf = Date(timeIntervalSince1970: 0)

    /// Where a countdown's range starts: never after `asOf`, so a native timer is never drawn before its range begins (it would sit still at
    /// the range's full length). The bar's own window (`track`) can start later, when the next nap is hours away.
    var countdownStart: Date? {
        let barStart: Date? = if case .progress(let r) = track { r.lowerBound } else { nil }
        guard case .countDown(let to) = clock else { return barStart }
        return min(barStart ?? asOf, asOf, to)
    }

    /// The time the running timer counts to (or from), and which way it runs.
    var clockDate: Date? {
        switch clock { case .countUp(let d), .countDown(let d): d; default: nil }
    }
    var hasRunningClock: Bool { clockDate != nil }
    var countsDown: Bool { if case .countDown = clock { true } else { false } }
    /// How far along its window the phase is at `date`, 0...1: the Lock Screen gauge's arc. Overdue and open-ended phases read full.
    func progress(at date: Date) -> Double {
        switch track {
        case .progress(let r):
            let span = r.upperBound.timeIntervalSince(r.lowerBound)
            return span > 0 ? min(1, max(0, date.timeIntervalSince(r.lowerBound) / span)) : 1
        case .solid:
            return kind == .empty || kind == .stale ? 0 : 1
        }
    }

    /// The range an inline `Text(timerInterval:)` runs over: a count-up for up to a night, or a countdown from when it was drawn.
    func inlineRange(end: Date) -> ClosedRange<Date> {
        countsDown ? min(countdownStart ?? end, end)...end : end...end.addingTimeInterval(18 * 3600)
    }

    static let openLull = WidgetDisplay(kind: .empty, phaseLabel: "Open Lull", symbol: "moon.stars.fill", tint: .lavender, clock: .none, targetLabel: "Tap to start", track: .solid)

    // MARK: Staleness

    /// When this baby's widget stops showing a timer: `min(updatedAt + 6 h, downBy + 2 h)` awake, `updatedAt + 14 h` for a night's sleep.
    static func staleDate(_ b: WidgetBabySnapshot, updatedAt: Date) -> Date {
        switch b.phaseKind {
        case .asleep:
            return updatedAt.addingTimeInterval(b.isNight ? staleAfterNight : staleAfter)
        case .feeding:
            return updatedAt.addingTimeInterval(staleAfterFeeding)
        case .awake:
            let base = updatedAt.addingTimeInterval(staleAfter)
            guard let end = b.downBy ?? b.ideal else { return base }
            return min(base, end.addingTimeInterval(overdueWindow))
        }
    }

    /// The moments the awake baby's words change: the cue zone opens, the ideal time, overdue. Only those still ahead of `now`.
    static func overdueDate(_ b: WidgetBabySnapshot) -> Date? {
        guard let ideal = b.ideal else { return nil }
        return max(ideal, b.downBy ?? ideal.addingTimeInterval(overdueAfter))
    }

    /// The times after `now` at which this baby's widget must be drawn again, in order, ending at the stale date when that is ahead.
    static func boundaries(_ b: WidgetBabySnapshot, updatedAt: Date, now: Date) -> [Date] {
        var times: [Date] = []
        if b.phaseKind == .awake, !b.isNight {
            times += [b.cueFrom, b.ideal, overdueDate(b)].compactMap { $0 }
        }
        let stale = staleDate(b, updatedAt: updatedAt)
        // a change after the stale date would draw the same "Open Lull" again
        var ahead = Array(Set(times.filter { $0 > now && $0 < stale })).sorted()
        if stale > now { ahead.append(stale) }
        return ahead
    }

    // MARK: The words

    init(kind: Kind, babyId: String? = nil, babyName: String? = nil, colorIndex: Int = 0, phaseLabel: String, symbol: String,
         tint: LullActivityPresentation.Tint, clock: LullActivityPresentation.Clock, targetLabel: String? = nil,
         track: LullActivityPresentation.Track, feedLine: String? = nil, daySummary: String? = nil) {
        self.kind = kind; self.babyId = babyId; self.babyName = babyName; self.colorIndex = colorIndex; self.phaseLabel = phaseLabel
        self.symbol = symbol; self.tint = tint; self.clock = clock; self.targetLabel = targetLabel; self.track = track
        self.feedLine = feedLine; self.daySummary = daySummary
    }

    /// `snapshot`'s baby `b` at `now`.
    init(baby b: WidgetBabySnapshot, updatedAt: Date, now: Date, calendar: Calendar = .current) {
        babyId = b.id; babyName = b.name; colorIndex = b.colorIndex; asOf = now
        feedLine = Self.feedLine(b); nextFeedLine = b.nextFeedLabel; daySummary = b.daySummary
        func state(_ phase: LullActivityPhase, cue: Bool = false) -> LullActivityAttributes.ContentState {
            LullActivityAttributes.ContentState(babyName: "", babyColorIndex: 0, showBabyName: false, phase: phase, isBedtime: b.isBedtime, inCueZone: cue)
        }
        func clock(_ d: Date) -> String { WidgetClock.short(d, calendar: calendar) }

        if now >= Self.staleDate(b, updatedAt: updatedAt) {
            kind = .stale; phaseLabel = "Open Lull"; symbol = "moon.stars.fill"; tint = .lavender; self.clock = .none
            targetLabel = "Tap to refresh"; track = .solid; feedLine = nil; nextFeedLine = nil; daySummary = nil
            return
        }

        switch b.phaseKind {
        case .feeding:
            kind = .feeding; phaseLabel = LullActivityPresentation.phaseLabel(.feedBreast, state(.feedBreast)); symbol = "drop.fill"; tint = .mint
            self.clock = b.started.map { .countUp(from: $0) } ?? .none
            targetLabel = nil; track = .solid
        case .asleep:
            kind = .asleep; phaseLabel = "Asleep"; symbol = "moon.zzz.fill"; tint = .lavender
            self.clock = b.started.map { .countUp(from: $0) } ?? .none
            if let by = b.wakeBy { targetLabel = "Wake by \(clock(by))" } else if let ideal = b.ideal { targetLabel = "Ideal wake \(clock(ideal))" } else { targetLabel = nil }
            if let s = b.windowStart ?? b.started, let e = b.windowEnd ?? b.ideal, e > s { track = .progress(s...e) } else { track = .solid }
        case .awake:
            guard !b.isNight, let ideal = b.ideal else {
                kind = .awake; phaseLabel = b.isNight ? "Night" : "Awake"; symbol = b.isNight ? "moon.stars.fill" : "sun.max.fill"; tint = b.isNight ? .lavender : .sun
                self.clock = b.isNight ? .none : (b.started.map { .countUp(from: $0) } ?? .none)
                targetLabel = nil; track = .solid
                return
            }
            kind = .putDown; symbol = "moon.stars.fill"
            let overdueAt = Self.overdueDate(b) ?? ideal
            if now >= overdueAt {
                phaseLabel = LullActivityPresentation.phaseLabel(.putDownOverdue, state(.putDownOverdue)); tint = .overdue
                self.clock = .countUp(from: ideal); targetLabel = "Was due \(clock(ideal))"; track = .solid
            } else if now >= ideal {
                phaseLabel = LullActivityPresentation.phaseLabel(.putDownIdeal, state(.putDownIdeal)); tint = .sand
                if let must = b.downBy, must > ideal {
                    self.clock = .countDown(to: must); targetLabel = "Down by \(clock(must))"; track = .progress(ideal...must)
                } else {
                    self.clock = .countUp(from: ideal); targetLabel = "Ideal \(clock(ideal))"; track = .solid
                }
            } else {
                let cue = b.cueFrom.map { now >= min($0, ideal) } ?? false
                phaseLabel = LullActivityPresentation.phaseLabel(.putDownSoon, state(.putDownSoon, cue: cue)); tint = cue ? .sand : .sun
                self.clock = .countDown(to: ideal); targetLabel = "Ideal \(clock(ideal))"
                let start = b.windowStart ?? b.cueFrom ?? ideal.addingTimeInterval(-LiveActivityWindow.putDownLead)
                track = ideal > start ? .progress(start...ideal) : .solid
            }
        }
    }

    /// "Bottle 120 ml · 2:10p", or just the label.
    static func feedLine(_ b: WidgetBabySnapshot) -> String? {
        switch (b.lastFeedLabel, b.lastFeedTime) {
        case let (label?, time?): "\(label) · \(time)"
        case let (label?, nil): label
        default: nil
        }
    }

    // MARK: Timeline

    /// `entries` with extra ones every `step` between neighbours (the same words, a later date), so a gauge that cannot tick on its own moves
    /// along. No reload and no network: WidgetKit shows each entry at its date. At most `limit` entries.
    static func ticked(_ entries: [Entry], baby b: WidgetBabySnapshot, updatedAt: Date, every step: TimeInterval, limit: Int = 60, calendar: Calendar = .current) -> [Entry] {
        var out: [Entry] = []
        // the boundary entries always stay (the last is the stale one): the ticks share what is left of `limit`
        var room = max(0, limit - entries.count)
        for (i, e) in entries.enumerated() {
            out.append(e)
            guard i + 1 < entries.count, e.display.kind != .stale else { continue }
            var d = e.date.addingTimeInterval(step)
            while d < entries[i + 1].date, room > 0 {
                out.append(Entry(date: d, display: WidgetDisplay(baby: b, updatedAt: updatedAt, now: d, calendar: calendar)))
                room -= 1
                d = d.addingTimeInterval(step)
            }
        }
        return out
    }

    /// A timeline always runs to the stale date and ends there: nothing needs a look by itself in between (no network, no polling), and the
    /// app reloads it whenever it writes a changed snapshot.
    enum ReloadPolicy: Equatable { case never }

    struct Entry: Equatable { var date: Date; var display: WidgetDisplay }

    /// The entries of a timeline started at `now`: the baby as it is now, then at each boundary ahead (cue zone, ideal, overdue, stale).
    /// The words flip with no network and no reload; the numbers tick natively.
    static func timeline(baby b: WidgetBabySnapshot, updatedAt: Date, now: Date, calendar: Calendar = .current) -> (entries: [Entry], policy: ReloadPolicy) {
        let marks = [now] + boundaries(b, updatedAt: updatedAt, now: now)
        let entries = marks.map { Entry(date: $0, display: WidgetDisplay(baby: b, updatedAt: updatedAt, now: $0, calendar: calendar)) }
        return (entries, .never)
    }
}

/// The put-down lead shared with the Live Activity's bar (`LiveActivityProjection.putDownLead`, which lives in the app only).
nonisolated enum LiveActivityWindow {
    static let putDownLead: TimeInterval = 60 * 60
}
