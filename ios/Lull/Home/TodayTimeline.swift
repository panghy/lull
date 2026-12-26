import SwiftUI

/// The day as a feed: the iPhone's second Home page and the iPad's right column. Two headed sections:
/// - "Coming up": predicted feeds, the next nap and bedtime, soonest first ("~2:40 PM for ~120 ml").
/// - "Earlier today" ("Earlier tonight" at night), newest first (an ended sleep where it ended): each feed and diaper with who logged it and its note, the sleeps with
///   their times and length, the decisions as question → answer, and the wake-up last. A quiet summary on its heading
///   ("600 ml taken · breast 35 min · 2 diapers").
/// At night, after "Earlier tonight" (from when the night began), the day the night belongs to, from its midnight until the night began:
/// "Earlier today" before midnight, "Yesterday" after, with its own summary.
/// When the view asks (`nowRow`), a separate "Now" section sits above Coming up: "Awake now · since 1:25 PM · 2h 05m" (LUL-70, LUL-159).
/// An empty section is left out. Plain words only.
enum TodayTimeline {
    struct Entry: Identifiable, Equatable {
        enum Kind: Equatable { case wake, feed, diaper, sleep, decision, planned, predicted, now }
        /// The icon: a ring glyph (a feed or a diaper), or a symbol for the rest.
        enum Symbol: Equatable { case glyph(DayRingModel.Entry.Kind), sleep, bedtime, decision, wake }
        /// What a Coming up row opens when tapped (LUL-185): the same ring card as tapping the ring. LUL-186: the Woke up row opens the
        /// Woke up card, with the events behind the wake-up (none: only the plan's day start, by day).
        enum TapTarget: Equatable {
            case planned(rowID: String), predicted(id: String)
            case wakeUp(dayStartID: String?, sleepIDs: [String], at: Date)
            /// The Woke up card's target, for `.wakeUp`.
            var wakeUp: WakeUpTarget? {
                if case .wakeUp(let d, let s, let at) = self { return WakeUpTarget(dayStartID: d, sleepIDs: s, at: at) }
                return nil
            }
        }
        var id: String
        var kind: Kind
        var time: Date
        var title: String
        var detail: String
        /// The third line: who logged it when it was someone else, and the note: "Sam · “He pushed the last bit away.”".
        var footnote: String? = nil
        /// What VoiceOver reads for the footnote: the name with "Logged by" / "Answered by" ("Logged by Sam, note: …").
        var spokenFootnote: String? = nil
        /// Right-aligned: a sleep's length ("1 h 34", "2 h 9 so far").
        var trailing: String? = nil
        var symbol: Symbol
        var isFuture: Bool
        /// The logged events behind the entry (to open them).
        var eventIDs: [String] = []
        /// The Coming up ring-card target behind the entry (LUL-185).
        var tapTarget: TapTarget? = nil
        /// VoiceOver hint when the row opens an editor or ring card (LUL-185).
        var accessibilityHint: String? = nil
        /// Whether tapping the row opens an editor or ring card.
        var isTappable: Bool { !eventIDs.isEmpty || tapTarget != nil }
        /// What VoiceOver reads, when it is not the title and the detail ("Bottle, around 2:40 PM, about 120 ml").
        var spoken: String? = nil
        /// Where it sits in "Earlier": an ended sleep where it ended (the 7:10 to 11:40 PM night above a 10:30 PM feed), the rest at
        /// their time.
        var sortTime: Date? = nil
        /// In "Coming up": what kind of planned event it is (the collapsed list shows the next of each).
        var role: ComingUp.Role? = nil
        /// A dream feed past its window: its row offers Skip (the push's skip, for that row).
        var skipDreamFeedRowID: String? = nil
    }

    struct Section: Identifiable, Equatable {
        enum ID: String { case now, comingUp, earlier, day }
        var id: ID
        var title: String
        /// "600 ml taken · breast 35 min · 2 diapers" (not on Now or Coming up), nil when there is nothing to add up.
        var summary: String?
        var entries: [Entry]
    }

    /// LUL-133: the pinned Now row keeps its live duration on compact width (where the ring lives on another page); on regular width
    /// (`mode.usesRail`, iPad and unfolded Duo), the ring pill already shows the live timer on the same screen, so the Now row omits it.
    static func showsNowDuration(for mode: LayoutMode) -> Bool { !mode.usesRail }

    static func sections(events: [EventDTO], plan: PlanDTO?, now: Date, calendar: Calendar, baby: BabyRef, feeds: [FeedPrediction] = [],
                         account: AccountDTO? = nil, home: HomeModel? = nil, unit: VolumeUnit = .ml, nowRow: Bool = false,
                         showNowDuration: Bool = true) -> [Section] {
        let g = DayRingGeometry.make(events: events, plan: plan, now: now, calendar: calendar)
        let clock: (Date) -> String = { Fmt.clockAmPm($0, calendar: calendar) }

        // MARK: Coming up
        var up: [Entry] = []
        // a planned sleep whose time passed with no sleep stays, first, until it is over: "Nap now", "was due 2:55 PM · down by 3:10 PM"
        // Home's model when the caller has it (the view: the store's), else made here
        let h = home ?? HomeModel.make(events: events, plan: plan, now: now, calendar: calendar)
        let over = OverdueSleep.find(home: h, plan: plan, now: now)
        if let o = over {
            let detail = o.detail(calendar: calendar)
            let tap = plannedTapTarget(for: o.row, calendar: calendar)
            up.append(Entry(id: "plan-\(o.row.id)", kind: .planned, time: now, title: o.label, detail: detail,
                            symbol: o.isBedtime ? .bedtime : .sleep, isFuture: true,
                            tapTarget: tap.target, accessibilityHint: tap.hint,
                            spoken: "\(o.label), \(detail)",
                            role: o.isBedtime ? .bedtime : .nap))
        }
        for row in (plan?.rows ?? []) where row.isSleep && row.likely > now && row.id != over?.row.id {
            let at = row.gradient?.idealDown ?? row.likely
            let tap = plannedTapTarget(for: row, calendar: calendar)
            if row.kind == PlanKind.nap {
                // when and how long, the length the ring draws for it (with or without the plan's gradient)
                let minutes = DayRingGeometry.plannedNapMinutes(row)
                let detail = "~\(clock(at)) for ~\(HomeModel.durationText(TimeInterval(minutes * 60)))"
                up.append(Entry(id: "plan-\(row.id)", kind: .planned, time: at, title: "Next nap", detail: detail, symbol: .sleep, isFuture: true,
                                tapTarget: tap.target, accessibilityHint: tap.hint, role: .nap))
            } else {
                up.append(Entry(id: "plan-\(row.id)", kind: .planned, time: at, title: "Bedtime", detail: "~\(clock(at))", symbol: .bedtime, isFuture: true,
                                tapTarget: tap.target, accessibilityHint: tap.hint, role: .bedtime))
            }
        }
        // predicted feeds and the dream feed (LUL-136 / LUL-137):
        // nursing: "Feed ~10:30 AM · start right" / "Feed now · start right"; bottle: "Bottle ~10:30 AM · ~115 ml" / "~4 oz"
        for f in feeds {
            let isBottle = f.method == .bottle || (f.method == .unknown && f.amountMl != nil)
            let rowName = f.isDreamFeed ? "Dream feed" : (isBottle ? "Bottle" : "Feed")
            let amount = isBottle ? f.amountMl : nil
            let side = isBottle ? nil : f.suggestedSide
            let sideSuffix = side.map { " · start \($0)" } ?? ""
            let spokenSide = side.map { ". " + WatchNowState.spokenStartSide($0) } ?? ""
            let spokenWhen = f.isOverdue ? "overdue, was due " + clock(f.likely) : f.isDueNow ? "now" : "around " + clock(f.likely)
            let title: String
            let detail: String
            if f.isDueNow {
                if f.isDreamFeed {
                    title = f.dueLabel
                    detail = (amount.map { "~\(f.unit.format($0)) · " } ?? "") + "was due " + clock(f.likely) + sideSuffix
                } else if isBottle {
                    title = "\(rowName) · \(f.dueLabel.lowercased())"
                    detail = f.isOverdue
                        ? (amount.map { "~\(f.unit.format($0)) · " } ?? "") + "was due " + clock(f.likely)
                        : "now" + (amount.map { " · ~\(f.unit.format($0))" } ?? "")
                } else {
                    title = f.isOverdue ? f.dueLabel : f.dueLabel + sideSuffix
                    detail = "was due " + clock(f.likely) + (f.isOverdue ? sideSuffix : "")
                }
            } else {
                title = rowName
                detail = "~" + clock(f.likely) + (amount.map { " · ~\(f.unit.format($0))" } ?? "") + sideSuffix
            }
            let spoken = "\(rowName), \(spokenWhen)"
                + (amount.map { ", about \(f.unit == .oz ? f.unit.spoken($0) : f.unit.format($0))" } ?? "")
                + spokenSide
            up.append(Entry(id: "predicted-\(f.id)", kind: .predicted, time: f.at, title: title,
                            detail: detail,
                            symbol: .glyph(isBottle ? .bottle(ml: nil, milk: nil) : .breast(sides: [], minutes: nil)), isFuture: true,
                            tapTarget: .predicted(id: f.id),
                            accessibilityHint: "Shows this feed. You can log it from there.",
                            spoken: spoken, role: f.isDreamFeed ? .dreamFeed : .feed,
                            skipDreamFeedRowID: f.isDreamFeed && now > f.latest ? f.id : nil))
        }
        // at night only what comes before the morning (a night feed); tomorrow's naps and bedtime wait for the day
        if g.isNight { up.removeAll { $0.time > g.end } }
        up.sort { $0.time < $1.time }
        // LUL-70, LUL-133, LUL-159, LUL-185: how long awake or asleep, in its own "Now" section above Coming up
        let pinnedNow = nowRow ? nowEntry(home: h, events: events, now: now, calendar: calendar, account: account, showDuration: showNowDuration) : nil
        // Only deduplicate an in-progress open sleep from Earlier; an ended sleep linked to Awake now stays in Earlier today.
        let pinnedOpenSleepID = h.phase == .asleep ? pinnedNow?.eventIDs.first : nil

        // MARK: Earlier
        /// What happened from `start` until (not including) `end`, newest first, with its summary. `nightOnly`: every sleep in it is
        /// the night's. `wake`: the wake-up row to add, when it is inside the window.
        /// `planOnlyWake`: a wake-up that only the plan's day start knows still opens the card (by day; never at night, LUL-186).
        func earlier(from start: Date, until end: Date, nightOnly: Bool, wake: Date?, planOnlyWake: Bool = true) -> (entries: [Entry], summary: String?) {
            var past: [Entry] = []
            let window = events.filter { !$0.deleted && $0.start >= start && $0.start < end && $0.start <= now && !DecisionText.hidesInTimeline($0) }
            for e in window {
                switch e.type {
                case EventKind.bottle, EventKind.breast, EventKind.diaper:
                    guard let entry = DayRingModel.Entry(event: e, events: events, now: now) else { continue }
                    let row = RingEntryText.row(entry, calendar: calendar, unit: unit)
                    let isDiaper = e.type == EventKind.diaper
                    past.append(Entry(id: (isDiaper ? "diaper-" : "feed-") + e.id, kind: isDiaper ? .diaper : .feed, time: e.start, title: isDiaper ? "Diaper" : row.title,
                                      detail: [clock(e.start), row.detail].filter { !$0.isEmpty }.joined(separator: " · "),
                                      footnote: footnote(e, account: account), spokenFootnote: spokenFootnote(e, account: account),
                                      symbol: .glyph(entry.kind), isFuture: false, eventIDs: [e.id]))
                case EventKind.sleep:
                    if e.id == pinnedOpenSleepID { continue }
                    let location = sleepLocation(e).map { " · " + $0 } ?? ""
                    let night = nightOnly || HomeModel.isNightSleep(e, plan: plan, events: events, now: now, calendar: calendar)
                    let title: String, detail: String, trailing: String
                    if let end = e.end {
                        title = night ? "Night sleep" : PadNapDetail.napNumber(of: e, events: events, plan: plan, calendar: calendar).map { "Nap \($0)" } ?? "Nap"
                        detail = "\(clock(e.start)) – \(clock(end))" + location
                        trailing = shortDuration(end.timeIntervalSince(e.start))
                    } else {
                        title = "Asleep"
                        detail = "since \(clock(e.start))" + location
                        trailing = shortDuration(now.timeIntervalSince(e.start)) + " so far"
                    }
                    past.append(Entry(id: "sleep-\(e.id)", kind: .sleep, time: e.start, title: title, detail: detail,
                                      footnote: footnote(e, account: account), spokenFootnote: spokenFootnote(e, account: account), trailing: trailing,
                                      symbol: .sleep, isFuture: false, eventIDs: [e.id], sortTime: e.end ?? now))
                case EventKind.decision:
                    past.append(Entry(id: "decision-\(e.id)", kind: .decision, time: e.start, title: DecisionText.question(e, baby: baby),
                                      detail: "\(clock(e.start)) → " + DecisionText.answer(e, baby: baby),
                                      footnote: footnote(e, account: account), spokenFootnote: spokenFootnote(e, account: account, answered: true),
                                      symbol: .decision, isFuture: false, eventIDs: [e.id]))
                default: break
                }
            }
            if let wake, wake >= start, wake < end, wake <= now {
                let target = wakeUpTarget(at: wake, events: events, planOnlyTappable: planOnlyWake)
                past.append(Entry(id: "wake", kind: .wake, time: wake, title: "Woke up", detail: clock(wake), symbol: .wake, isFuture: false,
                                  tapTarget: target, accessibilityHint: target == nil ? nil : wakeUpHint))
            }
            past.sort { a, b in
                let ta = a.sortTime ?? a.time, tb = b.sortTime ?? b.time
                if ta != tb { return ta > tb }
                if (a.kind == .wake) != (b.kind == .wake) { return b.kind == .wake }   // the wake-up last among equals
                return a.id < b.id   // a strict, stable order for same-time rows
            }
            return (past, summary(Totals(window), unit: unit))
        }
        /// The day's wake-up: the plan's day start when it is that day's, else when the night's sleep ended that morning.
        func wakeUp(from start: Date, until end: Date) -> Date? {
            if let d = plan?.dayStart, d >= start, d < end { return d }
            return events.filter { $0.type == EventKind.sleep && !$0.deleted }.compactMap(\.end).filter { $0 >= start && $0 < end && $0 <= now }.min()
        }

        var out: [Section] = []
        if let n = pinnedNow { out.append(Section(id: .now, title: "Now", summary: nil, entries: [n])) }
        if !up.isEmpty { out.append(Section(id: .comingUp, title: "Coming up", summary: nil, entries: up)) }
        if g.isNight {
            // tonight, then the day the night belongs to: from its midnight until the night began ("Earlier today" before midnight,
            // "Yesterday" after)
            let tonight = earlier(from: g.start, until: .distantFuture, nightOnly: true, wake: nil)
            if !tonight.entries.isEmpty { out.append(Section(id: .earlier, title: "Earlier tonight", summary: tonight.summary, entries: tonight.entries)) }
            let dayStart = nightsDay(nightStart: g.start, plan: plan, calendar: calendar)
            // a back-dated day_start at night could get in the way of closing the night: only logged events open the card here
            let day = earlier(from: dayStart, until: g.start, nightOnly: false, wake: wakeUp(from: dayStart, until: g.start), planOnlyWake: false)
            if !day.entries.isEmpty {
                let title = calendar.isDate(now, inSameDayAs: dayStart) ? "Earlier today" : "Yesterday"
                out.append(Section(id: .day, title: title, summary: day.summary, entries: day.entries))
            }
        } else {
            let from = calendar.startOfDay(for: now)
            let today = earlier(from: from, until: .distantFuture, nightOnly: false, wake: wakeUp(from: from, until: .distantFuture))
            if !today.entries.isEmpty { out.append(Section(id: .earlier, title: "Earlier today", summary: today.summary, entries: today.entries)) }
        }
        return out
    }

    private static func sleepLocation(_ e: EventDTO) -> String? {
        guard let raw = e.text("location")?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return nil }
        return raw.replacingOccurrences(of: "_", with: " ").lowercased()
    }

    private static func footnote(_ e: EventDTO, account: AccountDTO?) -> String? {
        let by = LoggedBy.text(memberId: e.memberId, account: account)
        let note = EventText.note(e).map { "“\($0)”" }
        let parts = [by, note].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private static func spokenFootnote(_ e: EventDTO, account: AccountDTO?, answered: Bool = false) -> String? {
        let by = LoggedBy.text(memberId: e.memberId, account: account).map { LoggedBy.spoken($0, answered: answered) }
        let note = EventText.note(e).map { "note: \($0)" }
        let parts = [by, note].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: ", ")
    }

    /// LUL-186: VoiceOver's hint on a Woke up row that opens the Woke up card.
    static let wakeUpHint = "Opens the wake-up time to change it"

    /// LUL-186: what is behind the Woke up row at `w` (within 60 s, as `nowEntry` matches; deleted events are left out): (a) a live
    /// `day_start`, the latest when there are several, with any ended sleep ending then (the Up for the day pair); (b) only ended
    /// sleeps ending then; (c) nothing logged, only the plan's day start: tappable only when `planOnlyTappable` (by day). Nil: a plain row.
    static func wakeUpTarget(at w: Date, events: [EventDTO], planOnlyTappable: Bool) -> Entry.TapTarget? {
        let live = events.filter { !$0.deleted }
        let near: (Date) -> Bool = { abs($0.timeIntervalSince(w)) <= 60 }
        let dayStart = live.filter { $0.type == EventKind.dayStart && near($0.start) }.max { ($0.start, $0.id) < ($1.start, $1.id) }
        let sleeps = live.compactMap { e -> (end: Date, id: String)? in
            guard e.type == EventKind.sleep, let end = e.end, near(end) else { return nil }
            return (end, e.id)
        }.sorted { ($0.end, $0.id) < ($1.end, $1.id) }.map(\.id)
        if dayStart == nil && sleeps.isEmpty && !planOnlyTappable { return nil }
        return .wakeUp(dayStartID: dayStart?.id, sleepIDs: sleeps, at: w)
    }

    /// LUL-185: a planned sleep row is tappable only when `PlannedSleepCard(row:calendar:)` succeeds.
    static func plannedTapTarget(for row: PlanRow, calendar: Calendar) -> (target: Entry.TapTarget?, hint: String?) {
        guard PlannedSleepCard(row: row, calendar: calendar) != nil else { return (nil, nil) }
        return (.planned(rowID: row.id), "Shows the plan for this sleep")
    }

    /// The pinned Now row (LUL-70, LUL-133, LUL-159, LUL-185): "Awake now" (or "Napping now", "Asleep now" by night), "since 1:25 PM"
    /// (with location when asleep), and on compact width (`showDuration == true`) "2h 05m"; regular width drops the live duration so one
    /// live timer shows per screen (the ring pill). When asleep, carries the open sleep's event ID, location, and footnote; when awake,
    /// links to the ended sleep (or logged wake-up) within 60 s of `elapsed.since` so tapping opens its editor, and stays non-tappable
    /// when `since` came only from `plan.dayStart`. Not a planned event (`ComingUp` neither collapses nor counts it). Nil when nothing
    /// says how long (`HomeModel.elapsed`).
    static func nowEntry(home h: HomeModel, events: [EventDTO] = [], now: Date, calendar: Calendar, account: AccountDTO? = nil, showDuration: Bool = true) -> Entry? {
        guard let e = h.elapsed(now: now) else { return nil }
        let title = h.phase == .awake ? "Awake now" : (h.isNight ? "Asleep now" : "Napping now")
        let since = Fmt.clockAmPm(e.since, calendar: calendar), length = now.timeIntervalSince(e.since)
        let open = h.phase == .asleep ? h.openSleep : nil
        let eventIDs: [String]
        let hint: String?
        if h.phase == .asleep {
            eventIDs = open.map { [$0.id] } ?? []
            hint = open != nil ? "Opens this sleep to edit" : nil
        } else {
            let live = events.filter { !$0.deleted }
            if let lastSleep = live
                .compactMap({ ev -> (event: EventDTO, end: Date)? in
                    guard ev.type == EventKind.sleep, let end = ev.end, abs(end.timeIntervalSince(e.since)) <= 60 else { return nil }
                    return (ev, end)
                })
                .max(by: { a, b in
                    if a.end != b.end { return a.end < b.end }
                    if a.event.start != b.event.start { return a.event.start < b.event.start }
                    return a.event.id < b.event.id
                }) {
                eventIDs = [lastSleep.event.id]
                hint = "Opens the last sleep to edit"
            } else if let wake = live
                .filter({ $0.type == EventKind.dayStart && abs($0.start.timeIntervalSince(e.since)) <= 60 })
                .max(by: { a, b in
                    if a.start != b.start { return a.start < b.start }
                    return a.id < b.id
                }) {
                eventIDs = [wake.id]
                hint = "Opens the wake-up to edit"
            } else {
                eventIDs = []
                hint = nil
            }
        }
        let location = open.flatMap(sleepLocation)
        let detail = location.map { "since \(since) · \($0)" } ?? "since \(since)"
        let note = open.flatMap { footnote($0, account: account) }
        let spokenNote = open.flatMap { spokenFootnote($0, account: account) }
        let spokenDuration = showDuration ? HomeModel.spoken(HomeModel.durationText(length)) : nil
        let spokenParts = [title, "since \(since)", location, spokenDuration, spokenNote]
            .compactMap { $0 }
        return Entry(id: "now", kind: .now, time: now, title: title, detail: detail, footnote: note, spokenFootnote: spokenNote,
                     trailing: showDuration ? Fmt.elapsedHM(length) : nil, symbol: h.phase == .awake ? .wake : .sleep, isFuture: false,
                     eventIDs: eventIDs, accessibilityHint: hint,
                     spoken: spokenParts.joined(separator: ", "))
    }

    /// The midnight that starts the day a night belongs to. Usually the night's own date; a night that began after midnight (down at
    /// 12:30 AM) belongs to the day before: the plan's day start says which, else the night's start less 6 hours.
    static func nightsDay(nightStart: Date, plan: PlanDTO?, calendar: Calendar) -> Date {
        if let d = plan?.dayStart, d < nightStart, nightStart.timeIntervalSince(d) < 24 * 3600 { return calendar.startOfDay(for: d) }
        return calendar.startOfDay(for: nightStart.addingTimeInterval(-6 * 3600))
    }

    /// What a section adds up: the milk taken from bottles (each bottle's takenMl, else its offeredMl), whatever its kind; the time at
    /// the breast; the diaper changes. Deleted events are left out.
    struct Totals: Equatable {
        /// Every bottle: formula, breast milk, or of no known kind.
        var takenMl: Double = 0
        /// Each bottle's amount, so an ounce total adds the bottles one by one (6 × 4 oz reads 24 oz).
        var bottleMls: [Double] = []
        /// The breast feeds' time: each side's seconds when logged, else the feed's length (a feed still running is not counted).
        var breastSeconds: Double = 0
        var diapers = 0

        init(_ events: [EventDTO]) {
            for e in events where !e.deleted {
                switch e.type {
                case EventKind.bottle:
                    let ml = (e.payload["takenMl"] ?? e.payload["offeredMl"])?.doubleValue ?? 0
                    takenMl += ml
                    bottleMls.append(ml)
                case EventKind.breast:
                    if let per = e.payload["sideSeconds"]?.objectValue, !per.isEmpty {
                        breastSeconds += per.values.compactMap(\.doubleValue).reduce(0, +)
                    } else if let end = e.end {
                        breastSeconds += max(0, end.timeIntervalSince(e.start))
                    }
                case EventKind.diaper: diapers += 1
                default: break
                }
            }
        }
    }

    /// "600 ml taken · breast 35 min · 2 diapers": what was taken from bottles, the time at the breast, the diaper changes. Anything that
    /// is zero is left out; nil when nothing is left.
    static func summary(_ t: Totals, unit: VolumeUnit = .ml) -> String? {
        var parts: [String] = []
        let taken = unit.total(t.bottleMls)
        if (unit == .ml ? taken.rounded() > 0 : taken >= 0.1) { parts.append("\(unit.formatShown(taken)) taken") }
        let minutes = Int((t.breastSeconds / 60).rounded())
        if minutes > 0 { parts.append("breast " + HomeModel.durationText(TimeInterval(minutes * 60))) }
        if t.diapers > 0 { parts.append("\(t.diapers) diaper\(t.diapers == 1 ? "" : "s")") }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// "54 min", "1 h 34", "2 h": a sleep's length at the end of its row.
    static func shortDuration(_ s: TimeInterval) -> String {
        let m = max(0, Int(s / 60))
        if m < 60 { return "\(m) min" }
        return m % 60 == 0 ? "\(m / 60) h" : "\(m / 60) h \(m % 60)"
    }
}

/// The feed's sections: a heading in the Settings section style (the summary quiet on its right), then a frosted card with hairline
/// dividers. A row: its icon in a circle (dashed for what is coming up), the title, the detail, a third line for who logged it and the
/// note, and a sleep's length on the right.
/// "Coming up", collapsed by default: the next nap, the next feed (bottle or breast, whichever comes first), the dream feed and bedtime,
/// in time order; every planned event when expanded. The choice is kept on the phone until the next day starts (the plan's day start).
enum ComingUp {
    enum Role: Equatable { case nap, feed, dreamFeed, bedtime }

    /// The next entry of each kind, in time order (the entries are in time order).
    static func collapsed(_ all: [TodayTimeline.Entry]) -> [TodayTimeline.Entry] {
        var seen: [Role] = []
        return all.filter { e in
            guard let r = e.role else { return true }
            if seen.contains(r) { return false }
            seen.append(r); return true
        }
    }
    static func hiddenCount(_ all: [TodayTimeline.Entry]) -> Int { all.count - collapsed(all).count }
    static func rows(_ all: [TodayTimeline.Entry], expanded: Bool) -> [TodayTimeline.Entry] {
        expanded || hiddenCount(all) == 0 ? all : collapsed(all)
    }

    /// The toggle's words: in the header ("Show all 10"), in a footer row at accessibility sizes ("6 more planned"), and for VoiceOver.
    struct Toggle: Equatable { var header: String; var footer: String; var spoken: String }
    /// Nil when nothing is hidden.
    static func toggle(_ all: [TodayTimeline.Entry], expanded: Bool) -> Toggle? {
        let hidden = hiddenCount(all)
        guard hidden > 0 else { return nil }
        // the planned events only: the pinned Now row (LUL-70) is not one
        let planned = all.filter { $0.kind != .now }.count
        return expanded ? Toggle(header: "Show less", footer: "Show less", spoken: "Show fewer planned events")
                        : Toggle(header: "Show all \(planned)", footer: "\(hidden) more planned", spoken: "Show all \(planned) planned events")
    }

    /// The day the choice belongs to: the plan's day start (the wake-up) when it has come, else the calendar day.
    static func dayKey(plan: PlanDTO?, now: Date, calendar: Calendar) -> String {
        let start = plan?.dayStart.flatMap { $0 <= now && now.timeIntervalSince($0) < 36 * 3600 ? $0 : nil } ?? calendar.startOfDay(for: now)
        return String(Int(start.timeIntervalSince1970))
    }
    static func isExpanded(stored: String, plan: PlanDTO?, now: Date, calendar: Calendar) -> Bool {
        !stored.isEmpty && stored == dayKey(plan: plan, now: now, calendar: calendar)
    }
    static let storageKey = "comingUpExpandedDay"
}

/// A section's header: the heading, with the Coming up toggle on its right; the summary always on its own line under them, wrapping
/// between its parts, on every width. LUL-71: on the heading's line (where it fitted on the 6.9" iPhone) it ran across the ambient sun.
struct TimelineSectionHeader<Trailing: View>: View {
    let section: TodayTimeline.Section
    let toggle: Trailing
    @Environment(\.dynamicTypeSize) private var typeSize
    init(section: TodayTimeline.Section, @ViewBuilder toggle: () -> Trailing) {
        self.section = section
        self.toggle = toggle()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline) {
                heading
                Spacer(minLength: 8)
                toggle
            }
            if let summary = section.summary { summaryText(summary).fixedSize(horizontal: false, vertical: true) }
        }
    }

    private var heading: some View {
        // one line: at xxxLarge on 320 pt, "COMING UP" shrinks a little beside "Show all 10" rather than wrap; at accessibility sizes
        // (the toggle in the footer) it may wrap, so it is never cut off
        Text(section.title).textCase(.uppercase).font(Theme.ui(13, weight: .semibold)).foregroundStyle(Theme.textDim)
            .lineLimit(typeSize.isAccessibilitySize ? nil : 1).minimumScaleFactor(0.85)
            .accessibilityAddTraits(.isHeader).accessibilityIdentifier("timeline.heading.\(section.id.rawValue)")
            .layoutProbe("timeline.heading.\(section.id.rawValue)")
    }

    /// Wraps only between its parts ("breast 15 min" stays on one line): the spaces inside a part do not break. At accessibility sizes,
    /// where a part can be wider than the line, plain spaces, so it breaks between words rather than inside one.
    static func summaryLine(_ s: String, accessibilitySize: Bool) -> String {
        if accessibilitySize { return s }
        return s.components(separatedBy: " · ").map { $0.replacingOccurrences(of: " ", with: "\u{00A0}") }.joined(separator: " · ")
    }

    private func summaryText(_ s: String) -> some View {
        Text(Self.summaryLine(s, accessibilitySize: typeSize.isAccessibilitySize)).font(Theme.ui(13, weight: .medium)).foregroundStyle(Theme.textDim)
            .accessibilityLabel(s).accessibilityIdentifier("timeline.summary").layoutProbe("timeline.summary")
    }
}

struct TodayTimelineView: View {
    @Bindable var store: AppStore
    var open: (TodayTimeline.Entry, CGRect) -> Void = { _, _ in }
    @AppStorage(ComingUp.storageKey) private var expandedDay = ""
    @Environment(\.layoutMode) private var mode
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let sections = TodayTimeline.sections(events: store.events, plan: store.plan, now: store.now, calendar: store.calendar, baby: store.ref,
                                              feeds: store.feedPredictions, account: store.familyAccount(), home: store.home, unit: store.volumeUnit,
                                              nowRow: true, showNowDuration: TodayTimeline.showsNowDuration(for: mode))
        let palette: RingPalette = store.home.isNight ? .night : .day
        let expanded = ComingUp.isExpanded(stored: expandedDay, plan: store.plan, now: store.now, calendar: store.calendar)
        VStack(alignment: .leading, spacing: 18) {
            ForEach(sections) { section in
                let comingUp = section.id == .comingUp
                let toggle = comingUp ? ComingUp.toggle(section.entries, expanded: expanded) : nil
                let entries = comingUp ? ComingUp.rows(section.entries, expanded: expanded) : section.entries
                // the toggle in the header, on the right; at accessibility sizes, where the header cannot hold both, a footer row
                let footerToggle = typeSize.isAccessibilitySize
                VStack(alignment: .leading, spacing: 8) {
                    TimelineSectionHeader(section: section) {
                        if let toggle, !footerToggle { toggleButton(toggle.header, toggle.spoken, expanded: expanded).fixedSize() }
                    }
                    .padding(.horizontal, 6)
                    VStack(spacing: 0) {
                        ForEach(Array(entries.enumerated()), id: \.element.id) { i, r in
                            if i > 0 { Rectangle().fill(Theme.line).frame(height: 0.5) }
                            row(r, palette: palette)
                                .transition(reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .top)))
                        }
                        if let toggle, footerToggle {
                            Rectangle().fill(Theme.line).frame(height: 0.5)
                            toggleButton(toggle.footer, toggle.spoken, expanded: expanded, header: false)
                                .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 16).padding(.vertical, 14)
                        }
                    }
                    .background(Theme.timelineCard, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(Theme.line, lineWidth: 0.5))
                    .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                    .layoutProbe("timeline.card.\(section.id.rawValue)")
                }
                .accessibilityElement(children: .contain).accessibilityIdentifier("timeline.section.\(section.id.rawValue)")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain).accessibilityIdentifier("todayTimeline")   // keeps each row's own id
    }

    /// "Show all 10 ⌄" / "Show less ⌃", in the lavender link colour: expanded until the next day starts.
    private func toggleButton(_ title: String, _ spoken: String, expanded: Bool, header: Bool = true) -> some View {
        Button {
            let key = ComingUp.dayKey(plan: store.plan, now: store.now, calendar: store.calendar)
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.25)) { expandedDay = expanded ? "" : key }
        } label: {
            HStack(spacing: 4) {
                Text(title)
                Image(systemName: expanded ? "chevron.up" : "chevron.down").font(.system(size: 12, weight: .semibold))
            }
            .font(Theme.ui(15, weight: .semibold)).foregroundStyle(Theme.lavender)
            // in the header: a 44 pt tall target around the text, its extra height taken back so the header row keeps its look
            .frame(minHeight: header ? 44 : nil).contentShape(Rectangle())
            .layoutProbe("comingUp.toggle")
            .padding(.vertical, header ? -12 : 0)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(spoken).accessibilityIdentifier("comingUp.toggle")
    }

    /// A tappable row opens its editor or ring card; a non-tappable row is plain (not a dimmed, disabled button).
    @ViewBuilder private func row(_ r: TodayTimeline.Entry, palette: RingPalette) -> some View {
        if let rowID = r.skipDreamFeedRowID {
            // a dream feed past its window: tapping the row opens its card while Skip stays a separate button beside it
            HStack(spacing: 0) {
                if r.isTappable {
                    TimelineRowButton(label: label(r), hint: r.accessibilityHint, identifier: "timeline.\(r.id)", action: { open(r, $0) }) {
                        rowContent(r, palette: palette)
                    }
                } else {
                    rowContent(r, palette: palette)
                        .accessibilityElement(children: .combine)
                        .accessibilityLabel(label(r))
                        .accessibilityIdentifier("timeline.\(r.id)")
                }
                Button("Skip") { store.skipDreamFeed(rowID: rowID) }
                    .font(Theme.ui(15, weight: .semibold)).foregroundStyle(Theme.lavender)
                    .padding(.horizontal, 14).frame(minHeight: 44).contentShape(Rectangle())
                    .buttonStyle(.plain)
                    .accessibilityLabel("Skip the dream feed").accessibilityIdentifier("timeline.skipDreamFeed")
            }
        } else if !r.isTappable {
            rowContent(r, palette: palette)
                .accessibilityElement(children: .combine)
                .accessibilityLabel(label(r))
                .accessibilityIdentifier("timeline.\(r.id)")
        } else {
            TimelineRowButton(label: label(r), hint: r.accessibilityHint, identifier: "timeline.\(r.id)", action: { open(r, $0) }) {
                rowContent(r, palette: palette)
            }
        }
    }

    private func label(_ r: TodayTimeline.Entry) -> Text {
        r.spoken.map { Text($0) } ?? Text([r.title, r.detail, r.trailing, r.spokenFootnote ?? r.footnote].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ", "))
    }

    /// LUL-106: keeps clock AM/PM suffixes, en-dash time ranges ("9:10 AM – 10:20 AM"), and durations/amounts ("1 h 20", "120 ml")
    /// intact when timeline rows wrap at accessibility text sizes.
    static func displayText(_ s: String) -> String {
        Fmt.keepingTimesTogether(Fmt.keepingAmountsTogether(s))
    }

    @ViewBuilder private func rowContent(_ r: TodayTimeline.Entry, palette: RingPalette) -> some View {
        if Theme.stacksRows(typeSize) {
            // LUL-106: at AX sizes stack vertically (matching HistoryRow) so detail & duration get the full column width on iPad's
            // 340 pt side column and never force an emergency break inside "10:20 AM" or "1 h 20".
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .center, spacing: 10) {
                    TimelineIcon(symbol: r.symbol, future: r.isFuture, palette: palette)
                    Text(Self.displayText(r.title)).font(Theme.ui(16, weight: .semibold)).foregroundStyle(Theme.text)
                        .accessibilityLabel(r.title)
                }
                if !r.detail.isEmpty {
                    Text(Self.displayText(r.detail)).font(Theme.ui(14, weight: .medium)).foregroundStyle(Theme.textDim)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityLabel(r.detail)
                }
                if let f = r.footnote {
                    Text(Self.displayText(f)).font(Theme.ui(13, weight: .medium)).foregroundStyle(Theme.textDim).lineLimit(2)
                        .accessibilityLabel(f)
                }
                if let t = r.trailing {
                    Text(Self.displayText(t)).font(Theme.ui(14, weight: .medium).monospacedDigit()).foregroundStyle(Theme.textDim)
                        .accessibilityLabel(t)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 14).padding(.vertical, 10).frame(minHeight: 56).contentShape(Rectangle())
        } else {
            HStack(alignment: .center, spacing: 12) {
                TimelineIcon(symbol: r.symbol, future: r.isFuture, palette: palette)
                VStack(alignment: .leading, spacing: 1) {
                    Text(Self.displayText(r.title)).font(Theme.ui(16, weight: .semibold)).foregroundStyle(Theme.text)
                        .accessibilityLabel(r.title)
                    if !r.detail.isEmpty {
                        Text(Self.displayText(r.detail)).font(Theme.ui(14, weight: .medium)).foregroundStyle(Theme.textDim)
                            .accessibilityLabel(r.detail)
                    }
                    if let f = r.footnote {
                        Text(Self.displayText(f)).font(Theme.ui(13, weight: .medium)).foregroundStyle(Theme.textDim).lineLimit(2)
                            .accessibilityLabel(f)
                    }
                }
                Spacer(minLength: 8)
                if let t = r.trailing {
                    Text(Self.displayText(t)).font(Theme.ui(14, weight: .medium).monospacedDigit()).foregroundStyle(Theme.textDim)
                        .accessibilityLabel(t)
                }
            }
            .padding(.horizontal, 14).padding(.vertical, 10).frame(minHeight: 56).contentShape(Rectangle())
        }
    }
}

/// Captures a timeline row's global frame so iPad/Duo popovers anchor directly to the tapped row (LUL-185).
private struct TimelineRowButton<Content: View>: View {
    let label: Text
    let hint: String?
    let identifier: String
    let action: (CGRect) -> Void
    @ViewBuilder let content: () -> Content
    @State private var frame: CGRect = .zero

    var body: some View {
        Button { action(frame) } label: { content() }
            .buttonStyle(.plain)
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame = $0 }
            .accessibilityElement(children: .combine)
            .accessibilityLabel(label)
            .accessibilityHint(hint ?? "")
            .accessibilityIdentifier(identifier)
    }
}

/// A row's icon: the ring's glyph for a feed or a diaper, a symbol for the rest, in a 36 pt circle; dashed and tinted for what is
/// coming up, on a dark disc for what happened.
private struct TimelineIcon: View {
    let symbol: TodayTimeline.Entry.Symbol
    let future: Bool
    let palette: RingPalette

    private var tint: Color {
        switch symbol {
        case .glyph(let k): k.isFeed ? palette.mint : palette.diaper
        case .sleep: palette.lavender
        case .bedtime: palette.sunset
        case .decision: Theme.text
        case .wake: palette.sunInk
        }
    }

    var body: some View {
        ZStack {
            if future {
                Circle().strokeBorder(tint.opacity(0.8), style: StrokeStyle(lineWidth: 1.2, dash: [2.5, 2.5]))
            } else {
                Circle().fill(Color.black.opacity(0.22))
            }
            switch symbol {
            case .glyph(let k): RingEntryGlyph(kind: k, palette: palette, size: 30, outline: false).opacity(future ? 0.9 : 1)
            case .sleep: Image(systemName: "moon").font(.system(size: 15, weight: .medium)).foregroundStyle(tint)
            case .bedtime: Image(systemName: "sunset").font(.system(size: 14, weight: .medium)).foregroundStyle(tint)
            case .decision: Image(systemName: "questionmark.circle").font(.system(size: 16)).foregroundStyle(tint)
            case .wake: Image(systemName: "sun.max").font(.system(size: 15, weight: .medium)).foregroundStyle(tint)
            }
        }
        .frame(width: 36, height: 36)
        .accessibilityHidden(true)
    }
}
