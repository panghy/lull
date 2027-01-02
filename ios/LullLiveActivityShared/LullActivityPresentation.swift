import Foundation

/// What a Live Activity shows for one content state: the words, the colour, the timer, the bar and the buttons. Pure values: the views
/// draw them, the tests read them.
///
/// The card cannot tick a model of its own while the phone is locked (it is drawn again only on an update or a push), so every running
/// number is a native timer anchored to a time (`Clock`), and the bar is a native timer progress over a fixed range (`Track`). `now` is
/// read only for the VoiceOver sentence.
nonisolated struct LullActivityPresentation: Equatable {
    enum Tint: Equatable { case lavender, sand, overdue, mint, sun }

    enum Clock: Equatable {
        /// Counts up from the time (asleep for, feeding for, overdue for).
        case countUp(from: Date)
        /// Counts down to the time.
        case countDown(to: Date)
        /// A paused breast feed: the feeding seconds, still.
        case paused(seconds: Int)
        case none
    }

    enum Track: Equatable {
        /// `ProgressView(timerInterval:)` over the semantic track.
        case progress(ClosedRange<Date>)
        /// A phase with no bounded end (no `windowStart`/`windowEnd`). LUL-79: no bar at all (a full bar read as "done" 37 seconds into a
        /// feed); the Island's ring and the Watch's Always-On ring show their still halo.
        case solid

        /// The bar's range, or nil when there is no bar to draw.
        var bar: ClosedRange<Date>? { if case .progress(let r) = self { r } else { nil } }
        /// LUL-79: no bounded end, no bar. A zero-length range is still bounded: an empty bar (LUL-54).
        var showsBar: Bool { bar != nil }
    }

    /// LUL-57: the Island's mini ring around the phase icon.
    enum IslandRing: Equatable {
        /// `ProgressView(timerInterval:countsDown:)`, circular, over the bar's range.
        case progress(ClosedRange<Date>, countsDown: Bool)
        /// No bounded end (an open count-up, a must-wake): a still, faint ring.
        case halo
    }

    /// LUL-57: the Island's compact timer, hours and minutes only ("2h14m", "45m"). It mirrors `clock`.
    enum IslandTimer: Equatable {
        case countUp(from: Date)
        case countDown(to: Date)
        case paused(seconds: Int)
        case none
    }

    /// LUL-70 / LUL-194: "Awake 2 hr, 5 min" / "Asleep 42 min" / "Fed 3 hr, 40 min ago": the word, when the phase began, and an optional
    /// trailing suffix (`" ago"` for overdue feeds); the views draw the time with `Fmt.elapsedText`.
    struct Elapsed: Equatable, Sendable {
        var word: String
        var since: Date
        var suffix: String? = nil
    }

    /// LUL-136 / LUL-137 (P&D Option B): ordered single-line Lock Screen target candidates for awake feed prompts.
    /// `LullLockScreenCard.targetRow` tries all but the last at 100% scale via `ViewThatFits(in: .horizontal)`,
    /// allowing only the final candidate to scale down to 0.8x so the due time is never dropped.
    struct LockScreenTargetCandidate: Equatable, Sendable {
        var includeElapsed: Bool
        var label: String
    }

    struct Pill: Equatable {
        var title: String
        var request: LullActivityRequest
        var prominent: Bool
        var tint: Tint
        var accessibilityLabel: String
        /// A button that opens the app instead of acting (Log feed with no amount to log, Log Actual).
        var link: URL? = nil
    }

    var babyId: String
    /// Always set for decoded states; kept optional for callers that omit it.
    var babyName: String?
    var babyColorIndex: Int
    var babyInitial: String
    /// LUL-57: two babies or more in the family: only then does the Island show the baby's dot or initial.
    var isMultiBaby: Bool
    var phaseLabel: String
    var symbol: String
    var tint: Tint
    var clock: Clock
    /// LUL-138: optional qualifier drawn inline beside a count-up timer (`"late"` when past must-wake).
    var clockSuffix: String?
    var targetLabel: String?
    /// Shorter target line (volume or start side dropped, time kept) when width is tight on the Lock Screen (LUL-136/137).
    var targetLabelFallback: String?
    /// LUL-136 / LUL-137 (P&D Option B): ordered Lock Screen target candidates for awake feed prompts (`feed_upcoming`, `feed_due`,
    /// `feed_overdue` with `elapsed != nil`). Empty for non-feed phases, `.compact` style, or when `elapsed == nil`.
    var lockScreenTargetCandidates: [LockScreenTargetCandidate]
    /// Target line for the expanded Dynamic Island (LUL-136: never includes the breast start side).
    var islandTargetLabel: String?
    /// LUL-194: shorter expanded Dynamic Island target without bottle volume (`"Bottle · was due 11:05 AM"`), used before dropping the target.
    var islandTargetLabelFallback: String?
    /// LUL-194: compact due-time label (`"was due 11:05 AM"`) for expanded Dynamic Island fallback on overdue feeds.
    var islandWasDueLabel: String?
    /// "Asleep · <timer>" under a feed that runs during a sleep.
    var asleepSince: Date?
    /// LUL-70: the target line's elapsed time ("Awake 2 hr, 5 min · Ideal 3:35"); nil keeps the plain target line.
    var elapsed: Elapsed?
    /// "Paused".
    var badge: String?
    var track: Track
    var pills: [Pill]
    var undo: UndoBanner?
    var accessibilityLabel: String
    var bodyURL: URL
    /// What the card says once its stale date has passed with no update (offline, or a late push).
    var staleLine: String

    /// LUL-100 r3: how the times in the target line are written. Every caller chooses; there is no default.
    /// `.full` ("3:00 PM"): the phone's Lock Screen, Live Activity and Dynamic Island. `.compact` ("3:00p"): the Watch's own style (Smart Stack).
    enum TimeStyle: Equatable, Sendable { case full, compact }

    init(babyId: String, style: TimeStyle, state s: LullActivityAttributes.ContentState, now: Date = Date(), calendar: Calendar = .current, includeSide: Bool = true) {
        self.babyId = babyId
        let phase = s.phaseKind ?? .nap
        let name = s.babyName.trimmingCharacters(in: .whitespacesAndNewlines)
        babyName = name.isEmpty ? "Baby" : name
        babyColorIndex = s.babyColorIndex
        babyInitial = name.first.map { String($0).uppercased() } ?? "B"
        isMultiBaby = s.multiBaby
        bodyURL = LullDeepLink.baby(babyId).url
        staleLine = phase.isSleep ? "Still asleep? Open Lull" : (phase == .feedBreast ? "Still feeding? Open Lull" : "Open Lull for the latest")
        tint = Self.tint(phase)
        symbol = Self.symbol(phase)
        phaseLabel = Self.phaseLabel(phase, s)
        badge = s.localFeedPausedSec != nil && phase == .feedBreast ? "Paused" : nil
        asleepSince = phase == .feedBreast || phase.isFeedPrompt ? s.asleepSince : nil
        clock = Self.clock(phase, s)
        clockSuffix = Self.clockSuffix(phase, s, clock: clock)
        // LUL-79: "… in" only beside a number; with nothing to count to, "… soon"
        if clock == .none { phaseLabel = Self.withoutNumber(phaseLabel) }
        targetLabel = Self.targetLabel(phase, s, style: style, calendar: calendar, includeSide: includeSide)
        let reducedTarget = Self.targetLabel(phase, s, style: style, calendar: calendar, includeSide: false, includeVolume: false)
        targetLabelFallback = (reducedTarget != targetLabel) ? reducedTarget : nil
        islandTargetLabel = Self.targetLabel(phase, s, style: style, calendar: calendar, includeSide: false)
        islandTargetLabelFallback = (reducedTarget != islandTargetLabel) ? reducedTarget : nil
        islandWasDueLabel = (phase == .feedOverdue && s.target == .feedNow)
            ? s.targetDate.map { "was due \(style == .full ? Fmt.time($0, calendar: calendar) : Fmt.compactTime($0, calendar: calendar))" }
            : nil
        // VoiceOver always reads the full sentence ("3:00 PM"), never the compact "3:00p"
        let spokenTarget = style == .full ? targetLabel : Self.targetLabel(phase, s, style: .full, calendar: calendar, includeSide: false)
        elapsed = Self.shown(Self.elapsed(phase, s, now: now), clock: clock)
        lockScreenTargetCandidates = Self.lockScreenTargetCandidates(
            phase, s, style: style, calendar: calendar, includeSide: includeSide,
            elapsed: elapsed, asleepSince: asleepSince, fullLabel: targetLabel, methodAndTime: reducedTarget
        )
        if let start = s.windowStart, let end = s.windowEnd, end > start { track = .progress(start...end) } else { track = .solid }
        undo = s.localUndo
        if let u = s.localUndo {
            pills = [Pill(title: "Undo", request: LullActivityRequest(babyId: babyId, action: .undo, token: u.token), prominent: true, tint: tint,
                          accessibilityLabel: "Undo: \(u.label)")]
        } else {
            pills = Self.pills(phase, s, babyId: babyId, tint: tint)
        }
        if s.localUndo == nil, phase == .feedOverdue, let e = elapsed, e.word == "Fed" {
            accessibilityLabel = Self.spokenOverdueFeed(name: babyName, phaseLabel: phaseLabel, clock: clock, lastFeedAt: e.since,
                                                        state: s, style: style, includeSide: includeSide, now: now, calendar: calendar)
        } else {
            accessibilityLabel = Self.spoken(name: babyName, phaseLabel: phaseLabel, clock: clock, target: spokenTarget, undo: s.localUndo,
                                             phase: phase, state: s, now: now, calendar: calendar)
            // whenever the line shows: "…, awake for 2 hours 5 minutes", "…, asleep for 42 minutes"
            if s.localUndo == nil, let e = elapsed {
                accessibilityLabel += ", \(e.word.lowercased()) for \(Self.elapsedMinutes(now.timeIntervalSince(e.since)))"
            }
            // LUL-136: VoiceOver appends "Start on the right/left side." when start side is shown on Lock Screen (.full, includeSide, targetDate present)
            if s.localUndo == nil, s.segmentedNight != true, includeSide, style == .full, s.targetDate != nil, s.target == .feedAt || s.target == .feedNow, let side = Self.validatedSuggestedSide(s) {
                accessibilityLabel += ". Start on the \(side) side."
            }
        }
    }

    /// LUL-70 (P&D option A): the elapsed line only where it adds something: none when the timer already counts up from the same start
    /// (a plain nap, the plain awake face); kept on awake prompts (counting up from a due time) and on countdowns. Every surface uses it.
    static func shown(_ e: Elapsed?, clock: Clock) -> Elapsed? {
        guard let e else { return nil }
        if e.suffix == nil, case .countUp(let from) = clock, from == e.since { return nil }
        return e
    }

    /// LUL-70 / LUL-194: asleep since the sleep began; for `feed_overdue` with `lastFeedAt` while awake, `"Fed"` with suffix `" ago"`;
    /// otherwise awake since the last wake (`awakeSinceAt`, put-down and feed prompts). None for a breast feed (LUL-53's), nor for a feed
    /// during a sleep, which keeps "Asleep · <timer>".
    static func elapsed(_ p: LullActivityPhase, _ s: LullActivityAttributes.ContentState, now: Date) -> Elapsed? {
        if p.isSleep {
            // LUL-138: past must-wake keeps the status line clean ("Was due <time>") instead of prepending "Asleep ...".
            guard p != .napMustWake else { return nil }
            // capped at 24 hours (awake is capped at 18 by the projection and the server)
            guard let start = s.startedDate, now.timeIntervalSince(start) <= Fmt.asleepMax else { return nil }
            return Elapsed(word: "Asleep", since: start)
        }
        guard p.isPutDown || p.isFeedPrompt, s.asleepSince == nil else { return nil }
        if p == .feedOverdue, let fed = s.lastFeedDate {
            return Elapsed(word: "Fed", since: fed, suffix: " ago")
        }
        return s.awakeSince.map { Elapsed(word: "Awake", since: $0) }
    }

    /// The Island's ring: the bar's progress when it has a range, else a halo.
    var islandTrack: IslandRing {
        if case .progress(let range) = track { return .progress(range, countsDown: false) }
        return .halo
    }

    /// The Island's timer: the card's clock, drawn as hours and minutes.
    var islandTimer: IslandTimer {
        switch clock {
        case .countUp(let from): .countUp(from: from)
        case .countDown(let to): .countDown(to: to)
        case .paused(let seconds): .paused(seconds: seconds)
        case .none: .none
        }
    }

    /// LUL-116: true when the Lock Screen / expanded Dynamic Island clock uses live minutes-only elapsed format
    /// (count-up elapsed and paused nursing; never past-must-wake `"late"` and never countdowns).
    var usesMinutesOnlyClock: Bool {
        guard clockSuffix == nil else { return false }
        switch clock {
        case .countUp, .paused: return true
        case .countDown, .none: return false
        }
    }

    // MARK: Words and colours

    static func tint(_ p: LullActivityPhase) -> Tint {
        switch p {
        case .nap, .napStirring, .napWakeSoon, .napWakeOpen, .nightWakeSoon: .lavender
        case .putDownSoon, .putDownIdeal, .napShouldWake, .feedDue: .sand
        case .putDownOverdue, .napMustWake, .feedOverdue: .overdue
        case .feedBreast, .feedUpcoming: .mint
        }
    }

    /// Moon while asleep, sunrise for the wake zone, a crescent with stars before a put-down, a drop for feeds.
    static func symbol(_ p: LullActivityPhase) -> String {
        switch p {
        case .nap, .napStirring: "moon.zzz.fill"
        case .napWakeSoon, .napWakeOpen, .napShouldWake, .napMustWake, .nightWakeSoon: "sun.horizon.fill"
        case .putDownSoon, .putDownIdeal, .putDownOverdue: "moon.stars.fill"
        case .feedUpcoming, .feedDue, .feedOverdue, .feedBreast: "drop.fill"
        }
    }

    static func phaseLabel(_ p: LullActivityPhase, _ s: LullActivityAttributes.ContentState) -> String {
        let bed = s.isBedtime == true, dream = s.isDreamFeed == true
        switch p {
        case .nap: return "Asleep"
        case .napStirring: return "Stirring"
        case .napWakeSoon, .nightWakeSoon: return "Wake in"
        case .napWakeOpen: return "Can wake"
        case .napShouldWake: return "Time to wake"
        case .napMustWake: return "Wake now"
        // LUL-79 (P&D): a label beside a countdown number says "… in", before and inside the cue zone (the tint marks the cue zone)
        case .putDownSoon: return bed ? "Bedtime in" : "Nap in"
        case .putDownIdeal: return bed ? "Bedtime now" : "Nap now"
        case .putDownOverdue: return bed ? "Bedtime overdue" : "Nap overdue"
        case .feedUpcoming: return dream ? "Dream feed in" : "Feed in"
        case .feedDue: return dream ? "Dream feed now" : "Feed now"
        case .feedOverdue: return dream ? "Dream feed overdue" : "Feed overdue"
        case .feedBreast:
            switch s.feedSide { case "left": return "Feeding · Left"; case "right": return "Feeding · Right"; default: return "Feeding" }
        }
    }

    /// LUL-79: the label where no number shows beside it (the Watch face, a widget's VoiceOver line): "Nap in" → "Nap soon",
    /// "Dream feed in" → "Dream feed soon". Every other label is unchanged.
    static func withoutNumber(_ label: String) -> String {
        label.hasSuffix(" in") ? String(label.dropLast(3)) + " soon" : label
    }

    static func clock(_ p: LullActivityPhase, _ s: LullActivityAttributes.ContentState) -> Clock {
        if p == .feedBreast, let paused = s.localFeedPausedSec { return .paused(seconds: paused) }
        // LUL-111: calm segmented night state counts up how long asleep while targetLabel reads "Next feed ~1:30 AM".
        if p == .nap, s.segmentedNight == true, let started = s.startedDate { return .countUp(from: started) }
        let target = s.targetDate
        switch s.target {
        case .snoozed: if let target { return .countDown(to: target) }
        case .wakeIn, .feedAt: if let target { return .countDown(to: target) }
        case .idealDown where p == .putDownSoon: if let target { return .countDown(to: target) }
        case .downBy: if let target { return .countDown(to: target) }
        // LUL-54: "Time to wake" (or a can-wake) with a must-wake counts down to it; asleep and stirring keep counting up
        case .wakeBy where (p == .napShouldWake || p == .napWakeOpen) && s.windowEnd != nil: if let target { return .countDown(to: target) }
        default: break
        }
        switch p {
        case .napMustWake:
            // LUL-138: past must-wake (nap or morning wake), count up from the must-wake time rather than sleep start.
            if let target { return .countUp(from: target) }
            if let started = s.startedDate { return .countUp(from: started) }
        case .putDownIdeal, .putDownOverdue, .feedDue, .feedOverdue:
            // due: how long since it was due (the target is the ideal or likely time)
            if let target { return .countUp(from: target) }
        default:
            if let started = s.startedDate { return .countUp(from: started) }
        }
        return .none
    }

    /// LUL-138: past must-wake (nap or morning wake) with a server/plan must-wake time, qualify the live count-up timer with `"late"`.
    static func clockSuffix(_ p: LullActivityPhase, _ s: LullActivityAttributes.ContentState, clock: Clock) -> String? {
        guard p == .napMustWake, s.targetDate != nil, case .countUp = clock else { return nil }
        return "late"
    }

    /// LUL-136: only `"left"` or `"right"` (allowlisted), and never on a bottle or state with a volume.
    static func validatedSuggestedSide(_ s: LullActivityAttributes.ContentState) -> String? {
        guard s.feedMethod != "bottle", s.feedAmountMl == nil else { return nil }
        guard let raw = s.suggestedSide?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              raw == "left" || raw == "right" else { return nil }
        return raw
    }

    static func targetLabel(_ p: LullActivityPhase, _ s: LullActivityAttributes.ContentState, style: TimeStyle, calendar: Calendar,
                            includeSide: Bool = true, includeVolume: Bool = true) -> String? {
        func clock(_ d: Date) -> String { style == .full ? Fmt.time(d, calendar: calendar) : Fmt.compactTime(d, calendar: calendar) }
        let t = s.targetDate.map(clock)
        switch s.target {
        case .wakeIn: return t.map { "Ideal wake \($0)" }
        case .wakeBy: return t.map { "Wake by \($0)" }
        case .wakeOpen: return "Can wake anytime"
        case .wakeNow: return t.map { "Was due \($0)" } ?? "Wake now"
        case .idealDown: return t.map { "Ideal \($0)" }
        case .downBy: return t.map { "Down by \($0)" }
        case .napOverdue: return t.map { "Was due \($0)" }
        case .snoozed: return t.map { "Snoozed until \($0)" }
        case .feedAt, .feedNow:
            // LUL-111: under-8w segmented night mode shows "Next feed ~1:30 AM" for upcoming night feeds.
            if s.segmentedNight == true, s.target == .feedAt, let t {
                return "Next feed ~\(t)"
            }
            let isBottle = s.feedMethod == "bottle" || (s.feedMethod != "breast" && s.feedAmountMl != nil)
            if isBottle {
                let prefix = s.isDreamFeed == true ? "Dream feed" : (s.feedMethod == "bottle" ? "Bottle" : "Feed")
                let vol = includeVolume ? (s.feedAmountMl.map { " · ~\(s.unit.format($0))" } ?? "") : ""
                guard let t else { return includeVolume ? feedName(s) : prefix }
                guard s.target == .feedNow else { return "\(prefix) ~\(t)\(vol)" }
                return p == .feedOverdue ? "\(prefix) · was due \(t)\(vol)" : "\(prefix) · due \(t)\(vol)"
            }
            let what = s.isDreamFeed == true ? "Dream feed" : (s.feedMethod == "breast" ? "Breast feed" : "Feed")
            let side = (includeSide && style == .full) ? validatedSuggestedSide(s) : nil
            let sideSuffix = side.map { " · start \($0)" } ?? ""
            guard let t else { return what }
            guard s.target == .feedNow else { return "\(what) · \(t)\(sideSuffix)" }
            return p == .feedOverdue ? "\(what) · was due \(t)\(sideSuffix)" : "\(what) · due \(t)\(sideSuffix)"
        case nil:
            if p == .feedBreast, s.asleepSince == nil, let started = s.startedDate { return "Started \(clock(started))" }
            return nil
        }
    }

    /// LUL-136 / LUL-137 (P&D Option B + 1 rule): ordered Lock Screen target candidates for awake feed prompts only
    /// (`feed_upcoming`, `feed_due`, `feed_overdue` with `elapsed != nil`).
    /// - With a suffix (start side or bottle volume): omit the method word first so the suffix fits at 100% scale,
    ///   then drop the suffix (restoring method + time), then drop the method word, then drop `Awake …` as last resort.
    /// - Without a suffix: keep `Awake …` + method + time first, then drop the method word, then drop `Awake …` as last resort.
    static func lockScreenTargetCandidates(
        _ p: LullActivityPhase,
        _ s: LullActivityAttributes.ContentState,
        style: TimeStyle,
        calendar: Calendar,
        includeSide: Bool,
        elapsed: Elapsed?,
        asleepSince: Date?,
        fullLabel: String? = nil,
        methodAndTime: String?
    ) -> [LockScreenTargetCandidate] {
        guard style == .full,
              p.isFeedPrompt,
              (s.segmentedNight != true || (p == .feedOverdue && elapsed?.word == "Fed")),
              asleepSince == nil,
              elapsed != nil,
              s.target == .feedAt || s.target == .feedNow,
              let targetDate = s.targetDate,
              let methodAndTime else { return [] }
        let t = Fmt.time(targetDate, calendar: calendar)
        // Use "due <time>" (or "was due <time>" when overdue) whenever the method word is omitted so a bare time never sits beside "Awake …".
        let timeOnly = (s.target == .feedNow && p == .feedOverdue) ? "was due \(t)" : "due \(t)"
        // LUL-194: overdue feed with "Fed … ago" keeps "Fed …" longest and drops method/volume and due time first:
        // 1. "Fed … ago · Bottle · was due 11:05 AM · ~4 oz"  2. "Fed … ago · was due 11:05 AM"  3. "Fed … ago"
        if p == .feedOverdue, elapsed?.word == "Fed" {
            let full = fullLabel ?? methodAndTime
            var out = [LockScreenTargetCandidate(includeElapsed: true, label: full)]
            if timeOnly != full {
                out.append(LockScreenTargetCandidate(includeElapsed: true, label: timeOnly))
            }
            out.append(LockScreenTargetCandidate(includeElapsed: true, label: ""))
            return out
        }
        let isBottle = s.feedMethod == "bottle" || (s.feedMethod != "breast" && s.feedAmountMl != nil)
        let suffix: String? = isBottle
            ? s.feedAmountMl.map { "~\(s.unit.format($0))" }
            : (includeSide ? validatedSuggestedSide(s).map { "start \($0)" } : nil)
        // LUL-116: Dream feed sublines drop "Awake …" first when < 90% scale would be needed, never dropping the item or its due time.
        if s.isDreamFeed == true {
            let full = fullLabel ?? methodAndTime
            if suffix != nil {
                return [
                    LockScreenTargetCandidate(includeElapsed: true, label: full),
                    LockScreenTargetCandidate(includeElapsed: false, label: full),
                    LockScreenTargetCandidate(includeElapsed: false, label: methodAndTime),
                ]
            }
            return [
                LockScreenTargetCandidate(includeElapsed: true, label: methodAndTime),
                LockScreenTargetCandidate(includeElapsed: false, label: methodAndTime),
            ]
        }
        if let suffix {
            return [
                LockScreenTargetCandidate(includeElapsed: true, label: "\(timeOnly) · \(suffix)"),
                LockScreenTargetCandidate(includeElapsed: true, label: methodAndTime),
                LockScreenTargetCandidate(includeElapsed: true, label: timeOnly),
                LockScreenTargetCandidate(includeElapsed: false, label: methodAndTime),
            ]
        }
        return [
            LockScreenTargetCandidate(includeElapsed: true, label: methodAndTime),
            LockScreenTargetCandidate(includeElapsed: true, label: timeOnly),
            LockScreenTargetCandidate(includeElapsed: false, label: methodAndTime),
        ]
    }

    /// "Bottle ~120 ml" (or "Bottle ~4 oz"), "Dream feed ~110 ml", "Breast feed", "Feed".
    static func feedName(_ s: LullActivityAttributes.ContentState) -> String {
        let amount = s.feedAmountMl.map { " ~\(s.unit.format($0))" } ?? ""
        if s.isDreamFeed == true { return "Dream feed" + (s.feedMethod == "breast" ? "" : amount) }
        switch s.feedMethod {
        case "bottle": return "Bottle" + amount
        case "breast": return "Breast feed"
        default: return "Feed" + amount
        }
    }

    /// `feedName` for VoiceOver: "Bottle about 120 millilitres", "Bottle about 4 fluid ounces".
    static func spokenFeedName(_ s: LullActivityAttributes.ContentState) -> String {
        let named = feedName(s)
        guard let ml = s.feedAmountMl else { return named }
        return named.replacingOccurrences(of: " ~\(s.unit.format(ml))", with: " about \(s.unit.spoken(ml))")
    }

    // MARK: Buttons

    static func pills(_ p: LullActivityPhase, _ s: LullActivityAttributes.ContentState, babyId: String, tint: Tint) -> [Pill] {
        func req(_ a: LullActivityAction, point: String? = nil, amount: Int? = nil) -> LullActivityRequest {
            LullActivityRequest(babyId: babyId, action: a, eventId: s.openEventId, rowId: s.planRowId, isNight: s.night, amountMl: amount, point: point)
        }
        func secondary(_ title: String, _ r: LullActivityRequest, _ spoken: String, link: URL? = nil) -> Pill {
            Pill(title: title, request: r, prominent: false, tint: tint, accessibilityLabel: spoken, link: link)
        }
        func primary(_ title: String, _ r: LullActivityRequest, _ spoken: String, tint t: Tint? = nil, link: URL? = nil) -> Pill {
            Pill(title: title, request: r, prominent: true, tint: t ?? tint, accessibilityLabel: spoken, link: link)
        }
        let awake = primary("Awake", req(.awake), s.night ? "Awake: up for the day" : "Awake: end the nap", tint: .sun)
        switch p {
        case .nap, .napWakeSoon, .napWakeOpen, .nightWakeSoon:
            return [secondary("Stirring", req(.stir), "Log stirring"), awake]
        case .napStirring:
            return [secondary("Back asleep", req(.settle), "Back asleep"), awake]
        case .napShouldWake, .napMustWake:
            let point = p == .napMustWake ? "must_wake_by" : "should_wake_by"
            return [secondary("Push 10 min", req(.tenMore, point: point), "Push 10 minutes"),
                    primary("Awake", req(.wakeNow, point: point), s.night ? "Awake: up for the day" : "Awake: end the nap", tint: .sun)]
        case .putDownSoon, .putDownIdeal:
            return [secondary("Push 10 min", req(.tenMore, point: "must_down_by"), "Push 10 minutes"), primary("Asleep", req(.asleep), "Asleep: start the sleep")]
        case .putDownOverdue:
            // overdue: the sleep may have started without a tap (Log Actual opens the Sleep entry), or starts now
            return [secondary("Log Actual", req(.asleep), "Log actual sleep time in Lull", link: LullDeepLink.sleep(baby: babyId).url),
                    primary("Asleep Now", req(.asleep), "Asleep now: start the sleep")]
        case .feedUpcoming, .feedDue, .feedOverdue:
            let dream = s.isDreamFeed == true
            let second = dream ? secondary("Skip", req(.skip), "Skip the dream feed")
                               : secondary("Push 10 min", req(.tenMore, point: "feed"), "Push 10 minutes")
            let feedLink = LullDeepLink.feed(baby: babyId, rowId: s.planRowId).url
            if s.feedMethod == "bottle" {
                if let ml = s.feedAmountMl {
                    if p == .feedOverdue {
                        return [secondary("Log Actual", req(.logBottle), "Log actual feed in Lull", link: feedLink),
                                primary("Log \(s.unit.format(ml))", req(.logBottle, amount: ml), "Log a \(s.unit.spokenAdjective(ml)) bottle now")]
                    }
                    return [second, primary("Log \(s.unit.format(ml))", req(.logBottle, amount: ml), "Log a \(s.unit.spokenAdjective(ml)) bottle")]
                }
                // no amount: Log feed already opens the Feeding card, so no second link
                return [second, primary("Log feed", req(.logBottle), "Log the feed in Lull", link: feedLink)]
            }
            if p == .feedOverdue {
                return [secondary("Log Actual", req(.startFeed), "Log actual feed in Lull", link: feedLink),
                        primary("Start Now", req(.startFeed), "Start a breast feed now")]
            }
            return [second, primary("Start feed", req(.startFeed), "Start a breast feed")]
        case .feedBreast:
            let paused = s.localFeedPausedSec != nil
            return [paused ? secondary("Resume", req(.resumeFeed), "Resume the feed") : secondary("Pause", req(.pauseFeed), "Pause the feed"),
                    primary("Done", req(.done), "Done: end the feed")]
        }
    }

    // MARK: VoiceOver

    /// LUL-194: VoiceOver sentence for an overdue feed with `lastFeedAt`:
    /// `"Theo, Feed overdue, 36 minutes. Last fed 3 hours 40 minutes ago. Bottle, was due at 11:05 AM, about 4 fluid ounces."`
    static func spokenOverdueFeed(
        name: String?,
        phaseLabel: String,
        clock: Clock,
        lastFeedAt fed: Date,
        state s: LullActivityAttributes.ContentState,
        style: TimeStyle,
        includeSide: Bool,
        now: Date,
        calendar: Calendar
    ) -> String {
        var sentences: [String] = []
        let leadPrefix = name.map { "\($0), \(phaseLabel)" } ?? phaseLabel
        if case .countUp(let from) = clock {
            sentences.append("\(leadPrefix), \(elapsedMinutes(now.timeIntervalSince(from))).")
        } else {
            sentences.append("\(leadPrefix).")
        }
        sentences.append("Last fed \(elapsedMinutes(now.timeIntervalSince(fed))) ago.")
        if let t = s.targetDate {
            let at = Fmt.clockAmPm(t, calendar: calendar)
            let subject: String = s.isDreamFeed == true
                ? "Dream feed"
                : (s.feedMethod == "bottle" ? "Bottle" : (s.feedMethod == "breast" ? "Breast feed" : "Feed"))
            if let ml = s.feedAmountMl, s.feedMethod != "breast" {
                sentences.append("\(subject), was due at \(at), about \(s.unit.spoken(ml)).")
            } else {
                sentences.append("\(subject), was due at \(at).")
            }
            if s.segmentedNight != true, includeSide, style == .full, let side = validatedSuggestedSide(s) {
                sentences.append("Start on the \(side) side.")
            }
        }
        return sentences.joined(separator: " ")
    }

    static func spoken(name: String?, phaseLabel: String, clock: Clock, target: String?, undo: UndoBanner?, phase: LullActivityPhase,
                       state s: LullActivityAttributes.ContentState, now: Date, calendar: Calendar) -> String {
        if let undo { return [name, "\(undo.label). Undo available"].compactMap { $0 }.joined(separator: ". ") }
        var parts: [String] = []
        if let name { parts.append(name) }
        let label = phaseLabel.replacingOccurrences(of: " · ", with: ", ")
        switch clock {
        case .countDown(let to) where phase == .napShouldWake || phase == .napWakeOpen:
            // LUL-54: "Time to wake, 25 minutes left", "Can wake, 55 minutes left" (never "Time to wake in 25 minutes")
            parts.append("\(label), \(minutes(to.timeIntervalSince(now))) left")
        case .countDown(let to):
            // "Nap in 52 minutes", "Feed in 20 minutes" (LUL-79: the label already has its "in")
            let lead = label.hasSuffix(" in") ? label : label + " in"
            parts.append("\(lead) \(minutes(to.timeIntervalSince(now)))")
        case .countUp(let from):
            let elapsed = now.timeIntervalSince(from)
            if phase == .napMustWake, s.targetDate != nil {
                parts.append("\(label), \(latePhrase(elapsed))")
            } else {
                let since = elapsedMinutes(elapsed)
                parts.append([.putDownOverdue, .putDownIdeal, .feedDue, .feedOverdue].contains(phase) ? "\(label), due \(since) ago" : "\(label) for \(since)")
            }
        case .paused(let seconds): parts.append("\(label), paused at \(elapsedMinutes(TimeInterval(seconds)))")
        case .none: parts.append(label)
        }
        if let t = s.targetDate, s.target != nil {
            let at = Fmt.clockAmPm(t, calendar: calendar)
            switch s.target {
            case .feedAt where s.segmentedNight == true: parts.append("next feed around \(at)")
            case .feedAt, .feedNow: parts.append("\(spokenFeedName(s)) at \(at)")
            case .wakeIn: parts.append("ideal wake at \(at)")
            case .idealDown: parts.append("ideal at \(at)")
            case .downBy: parts.append("down by \(at)")
            case .wakeBy: parts.append("wake by \(at)")
            case .napOverdue, .wakeNow: parts.append("was due at \(at)")
            case .snoozed: parts.append("snoozed until \(at)")
            default: if let target { parts.append(target) }
            }
        } else if let target { parts.append(target) }
        if let since = s.asleepSince, phase == .feedBreast || phase.isFeedPrompt { parts.append("asleep since \(Fmt.clockAmPm(since, calendar: calendar))") }
        let joined = parts.joined(separator: ", ")
        if phase == .napMustWake, s.targetDate != nil {
            return joined + "."
        }
        return joined
    }

    /// LUL-138: spoken late phrase past must-wake. Under 60 s speaks `"due now"` (never `"0 minutes late"` or `"under a minute late"`);
    /// from 60 s onward uses whole elapsed minutes rounded down to match the live timer and Home (`RingCentre.overdue`).
    static func latePhrase(_ seconds: TimeInterval) -> String {
        let m = Int(max(0, seconds) / 60)
        if m < 1 { return "due now" }
        if m < 60 { return m == 1 ? "1 minute late" : "\(m) minutes late" }
        let h = m / 60, r = m % 60
        let hours = h == 1 ? "1 hour" : "\(h) hours"
        return r == 0 ? "\(hours) late" : "\(hours) \(r) minute\(r == 1 ? "" : "s") late"
    }

    /// LUL-116: spoken elapsed duration rounded down to whole minutes to match the live minutes-only timer
    /// ("under a minute", "1 minute", "14 minutes", "1 hour 5 minutes").
    static func elapsedMinutes(_ seconds: TimeInterval) -> String {
        let m = Int(max(0, seconds) / 60)
        if m < 1 { return "under a minute" }
        if m < 60 { return m == 1 ? "1 minute" : "\(m) minutes" }
        let h = m / 60, r = m % 60
        let hours = h == 1 ? "1 hour" : "\(h) hours"
        return r == 0 ? hours : "\(hours) \(r) minute\(r == 1 ? "" : "s")"
    }

    /// "45 minutes", "1 hour 5 minutes", "under a minute".
    static func minutes(_ seconds: TimeInterval) -> String {
        let m = Int((max(0, seconds) / 60).rounded(.up))
        if m < 1 { return "under a minute" }
        if m < 60 { return m == 1 ? "1 minute" : "\(m) minutes" }
        let h = m / 60, r = m % 60
        let hours = h == 1 ? "1 hour" : "\(h) hours"
        return r == 0 ? hours : "\(hours) \(r) minute\(r == 1 ? "" : "s")"
    }
}
