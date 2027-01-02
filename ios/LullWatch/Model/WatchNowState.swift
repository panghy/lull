import Foundation

/// Where the baby is right now, as the Now screen and the watch-face complication say it. Pure values: built from the cached events and
/// plan, so Now draws the moment the app opens, before any network call.
nonisolated struct WatchNowState: Equatable, Sendable {
    enum Mode: Equatable, Sendable { case awake, asleep, nursing }

    /// LUL-111: normalized 0...1 geometry of tonight's segmented night band for the Watch ring (no PII, fixed fractions only).
    struct SegmentedNightBand: Equatable, Sendable {
        var start: Date
        var end: Date
        /// Logged sleep stretches tonight as normalized 0...1 fractions along `[start, end]`.
        var sleepStretches: [ClosedRange<Double>]
        /// Upcoming planned night feeds as normalized 0...1 fractions (drawn as hollow markers).
        var plannedFeeds: [Double]
        /// Logged night feeds tonight as normalized 0...1 fractions (drawn as filled markers).
        var loggedFeeds: [Double]
        /// Logged night wakes and stirs tonight as normalized 0...1 fractions (drawn as filled markers).
        var loggedWakes: [Double]
    }

    var mode: Mode
    var phaseLabel: String
    var symbol: String
    var tint: LullActivityPresentation.Tint
    var clock: LullActivityPresentation.Clock
    var track: LullActivityPresentation.Track
    /// "ideal 3:35p", "wake by 4:45p", "down by 8:00p", "feed 10:30a · start R", "feed 10:30a · ~115 ml".
    var subline: String?
    /// Shorter time-only subline when a feed subline's side or volume does not fit (LUL-136/137: drop side/volume, never truncate time).
    var sublineFallback: String? = nil
    /// VoiceOver wording for `subline` when it expands abbreviations ("Start on the right side.", "about 115 millilitres").
    var spokenSubline: String? = nil
    var isOverdue: Bool
    var openSleepId: String?
    var openFeedId: String?
    /// The next planned sleep is the night's, so the switcher says "Bedtime" and not "Nap".
    var isBedtime = false
    /// LUL-70: when the phase began, for "Awake 2 hr, 5 min" in place of the subline: awake since the last wake (within 18 hours), asleep
    /// since the sleep began. Nil while nursing (its timer already counts up from the start; "Started 4:40p" is its subline, LUL-53) or with no
    /// wake logged. `subline` stays, for VoiceOver.
    var elapsedSince: Date? = nil
    /// "Awake" or "Asleep", with `elapsedSince`.
    var elapsedWord: String? = nil
    /// A nap or bedtime countdown inside its cue window (from `cueFrom`). LUL-79: the words stay "Nap in" / "Bedtime in"; the Watch face,
    /// which shows no number, says "Nap soon" / "Bedtime soon" from here.
    var inCueZone = false
    /// LUL-134: structured target kind for the unified Watch `Now` calm stack.
    enum NextTargetKind: Equatable, Sendable { case nap, bedtime, feed, dreamFeed, wake, nextNightFeed }

    /// LUL-111: populated while in under-8w segmented night mode so the Watch ring draws a faint night band with hollow planned and filled logged markers.
    var segmentedNightBand: SegmentedNightBand? = nil
    /// LUL-134: small label directly under the big number in `"Feed now"` / `"Dream feed now"` so the count-up is never unlabelled:
    /// `"since feed"` when counting from the last logged feed, or `"awake"` (or `"asleep"` while asleep) in the fallback.
    var clockLabel: String? = nil
    /// LUL-134: structured next-event kind and timestamp for the Watch `Now` calm stack.
    var nextTargetKind: NextTargetKind? = nil
    var nextTargetAt: Date? = nil
    /// LUL-134/137: predicted bottle volume in ml (only when bottle history qualifies and feed is not breast).
    var predictedFeedMl: Int? = nil
    var volumeUnit: VolumeUnit = .ml
    /// LUL-134: allowlisted active nursing side (`"left"` or `"right"`) for `"12:34 · left side"`.
    var nursingSide: String? = nil
    /// LUL-134/136: allowlisted start side (`"left"` or `"right"`) shown on the Breast tile (never in the hero).
    var suggestedStartSide: String? = nil
    /// LUL-194: start of the last logged feed in Home's window, populated on overdue feeds so Now, AOD, and VoiceOver show time since last feed.
    var lastFeedAt: Date? = nil

    var isAsleep: Bool { mode == .asleep }

    /// "Feed in", "Feed now", "Feed overdue", "Dream feed in", "Dream feed now".
    var isFeedPhase: Bool { mode != .nursing && (phaseLabel.hasPrefix("Feed") || phaseLabel.hasPrefix("Dream feed")) }
    /// In the cue window (from `cueFrom`), or "Nap now" / "Bedtime now". "Nap in" / "Bedtime in" before `cueFrom` is still the awake look.
    private var isPutDownPhase: Bool { !isFeedPhase && (inCueZone || phaseLabel.contains("now")) }

    /// The generic, name-free cue the Watch face may show.
    func complication(now: Date) -> ComplicationSnapshot {
        let target: Date? = switch clock {
        case .countUp(let from): from
        case .countDown(let to): to
        case .paused, .none: nil
        }
        let icon: String = switch mode {
        case .asleep: isFeedPhase ? "drop.fill" : "moon.zzz.fill"
        case .nursing: "drop.fill"
        case .awake: isFeedPhase ? "drop.fill" : (isOverdue || isPutDownPhase ? "moon.stars.fill" : "sun.max.fill")
        }
        let label: String = switch mode {
        case .asleep: isFeedPhase ? (isOverdue ? "Overdue" : "Feed") : "Asleep"
        case .nursing: "Feeding"
        case .awake: isOverdue ? "Overdue" : (isFeedPhase ? "Feed" : (isPutDownPhase ? (isBedtime ? "Bedtime soon" : "Nap soon") : "Awake"))
        }
        let tint: ComplicationTint = switch mode {
        case .asleep: isOverdue ? .overdue : (isFeedPhase ? .feeding : .asleep)
        case .nursing: .feeding
        case .awake: isOverdue ? .overdue : (isFeedPhase ? .feeding : (isPutDownPhase ? .cue : .awake))
        }
        var bounds: ClosedRange<Date>?
        if case .progress(let range) = track, range.upperBound > range.lowerBound { bounds = range }
        return ComplicationSnapshot(phaseIcon: icon, targetDate: target, phaseLabel: label, updatedAt: now,
                                    tint: tint, trackStart: bounds?.lowerBound, trackEnd: bounds?.upperBound,
                                    elapsedSince: elapsedSince, elapsedWord: elapsedWord)
    }

    /// The state from the cached log and plan.
    static func compute(events: [EventDTO], plan: PlanDTO?, now: Date, dreamFeedOn: Bool = true,
                        unit: VolumeUnit = .ml, feedingTypes: [String] = [],
                        birthDate: String? = nil, dueDate: String? = nil, calendar: Calendar = .current) -> WatchNowState {
        var s = computePhase(events: events, plan: plan, now: now, dreamFeedOn: dreamFeedOn, unit: unit, feedingTypes: feedingTypes,
                             birthDate: birthDate, dueDate: dueDate, calendar: calendar)
        let live = events.filter { !$0.deleted }
        switch s.mode {
        case .asleep:
            if let id = s.openSleepId, let sleep = live.first(where: { $0.id == id }), now.timeIntervalSince(sleep.startAt) <= Fmt.asleepMax {
                s.elapsedSince = sleep.startAt; s.elapsedWord = "Asleep"
            }
        case .awake:
            // the same last wake as the awake count-up below; dropped past 18 hours, as the server's `awakeSinceAt`
            let lastWake = EventDTO.lastWake(in: live, now: now, clockSkew: 120)
            if let w = lastWake, now.timeIntervalSince(w) <= Fmt.elapsedMax { s.elapsedSince = w; s.elapsedWord = "Awake" }
        case .nursing:
            break
        }
        // P&D option A: not where the timer already counts up from the same start (the shared rule); a wake up to 2 minutes ahead reads now
        if let since = s.elapsedSince, let word = s.elapsedWord {
            let shown = LullActivityPresentation.shown(LullActivityPresentation.Elapsed(word: word, since: since), clock: s.clock)
            s.elapsedSince = shown.map { min($0.since, now) }; s.elapsedWord = shown?.word
        }
        // LUL-134/136: start side lives on the Breast tile across all non-nursing states (nil for formula/pumped-only or >24h)
        s.volumeUnit = unit
        if s.mode != .nursing && (feedingTypes.isEmpty || feedingTypes.contains("breast")) {
            s.suggestedStartSide = Self.suggestedStartSide(events: live, now: now)
        }
        return s
    }

    /// The phase, the clock, the bar and the subline (everything but the LUL-70 elapsed time).
    private static func computePhase(events: [EventDTO], plan: PlanDTO?, now: Date, dreamFeedOn: Bool,
                                     unit: VolumeUnit, feedingTypes: [String],
                                     birthDate: String?, dueDate: String?, calendar: Calendar) -> WatchNowState {
        let live = events.filter { !$0.deleted }
        let openSleep = live.filter { $0.type == EventKind.sleep && $0.endAt == nil && $0.startAt <= now.addingTimeInterval(120) }
            .max { $0.startAt < $1.startAt }
        let openFeed = live.filter { $0.type == EventKind.breast && $0.endAt == nil && $0.startAt <= now.addingTimeInterval(120) }
            .max { $0.startAt < $1.startAt }

        let lastWake = EventDTO.lastWake(in: live, now: now, clockSkew: 120)

        if let s = openSleep {
            return asleepState(s, plan: plan, live: live, now: now, lastWake: lastWake, dreamFeedOn: dreamFeedOn,
                               openFeedId: openFeed?.id, unit: unit, feedingTypes: feedingTypes,
                               birthDate: birthDate, dueDate: dueDate, calendar: calendar)
        }
        if let f = openFeed {
            // LUL-53 (P&D: one word across surfaces, as the Lock Screen): "Feeding · Left" / "Feeding · Right", else "Feeding"; the side only
            // through the allowlist (CISO), never the payload's own text
            // the same lookup as WatchQuickLog.currentSide (Watch-only; this file is also built into the iPhone app)
            let side = validatedSide(f.payload["sides"]?.arrayValue?.last?.stringValue ?? f.text("side"))
            return WatchNowState(mode: .nursing, phaseLabel: side.map { "Feeding · " + $0.capitalized } ?? "Feeding", symbol: "drop.fill", tint: .mint,
                                 clock: .countUp(from: f.startAt), track: .solid, subline: "Started " + WatchFmt.short(f.startAt), isOverdue: false,
                                 openSleepId: nil, openFeedId: f.id, nursingSide: side)
        }

        let elapsed: LullActivityPresentation.Clock = lastWake.map { .countUp(from: $0) } ?? .none
        func progress(to end: Date) -> LullActivityPresentation.Track { lastWake.flatMap { $0 < end ? .progress($0...end) : nil } ?? .solid }
        let sleepRow = nextSleepRow(plan: plan, live: live, now: now)
        let ideal = sleepRow.map { $0.gradient?.idealDown ?? $0.likely }
        let bed = sleepRow?.kind == PlanKind.bedtime

        // 1. A nap or bedtime that is due or overdue comes before anything (HomeV2.RingCentre: OverdueSleep first)
        if let row = sleepRow, let ideal {
            let downBy = row.gradient?.mustDownBy ?? row.latest
            if now >= downBy {
                return WatchNowState(mode: .awake, phaseLabel: bed ? "Bedtime overdue" : "Nap overdue", symbol: "clock.fill", tint: .overdue,
                                     clock: .countUp(from: downBy), track: .solid,
                                     subline: "down by " + WatchFmt.short(downBy), isOverdue: true, openSleepId: nil, openFeedId: nil, isBedtime: bed,
                                     nextTargetKind: bed ? .bedtime : .nap, nextTargetAt: downBy)
            }
            if now >= ideal {
                return WatchNowState(mode: .awake, phaseLabel: bed ? "Bedtime now" : "Nap now", symbol: "moon.stars.fill", tint: .sand,
                                     clock: .countDown(to: downBy), track: progress(to: downBy),
                                     subline: "down by " + WatchFmt.short(downBy), isOverdue: false, openSleepId: nil, openFeedId: nil, isBedtime: bed,
                                     nextTargetKind: bed ? .bedtime : .nap, nextTargetAt: downBy)
            }
        }

        // awake, a dream feed shows only while the night is open (up in the night), never by day; left out before the planner's one-due rule,
        // so a stale dream feed never takes the place of a regular feed that is due
        let nightOpen = isNightOpen(plan, at: now)
        let feeds = predictedFeeds(plan: plan, live: live, now: now, lastWake: lastWake,
                                   dreamFeedOn: dreamFeedOn && nightOpen, unit: unit, feedingTypes: feedingTypes)
        let awakeNightStart = nightOpen ? SegmentedNight.nightStart(events: live, plan: plan, now: now, calendar: calendar) : nil
        let awakeNightEnd = awakeNightStart.map { SegmentedNight.nightEnd(nightStart: $0, plan: plan, calendar: calendar) }
        let awakeSegmented = nightOpen && awakeNightStart.map {
            SegmentedNight.isSegmented(birthDate: birthDate, dueDate: dueDate, events: live, nightStart: $0, now: now, calendar: calendar)
        } ?? false
        let awakeBand = (awakeSegmented && awakeNightStart != nil && awakeNightEnd != nil)
            ? buildSegmentedNightBand(live: live, plan: plan, nightStart: awakeNightStart!, nightEnd: awakeNightEnd!, now: now, feeds: feeds)
            : nil
        let awakeNextNightFeed = (awakeSegmented && awakeNightStart != nil && awakeNightEnd != nil)
            ? feeds.filter { !$0.isDueNow && $0.likely > now && $0.likely >= awakeNightStart! && $0.likely <= awakeNightEnd! }.min { $0.likely < $1.likely }
            : nil
        // 2. A feed that is due now ("Feed now"), or 15 minutes late ("Feed overdue", counting up from its likely time)
        let awakeFeedNight = Self.isAwakeFeedNight(plan: plan, live: live, now: now, calendar: calendar)
        if let due = feeds.last(where: \.isDueNow) {
            let dueKind: NextTargetKind = due.isDreamFeed ? .dreamFeed : .feed
            if due.isOverdue {
                let fed = Self.lastFeedAt(in: live, now: now, isNight: awakeFeedNight, calendar: calendar)
                let sub = fed.map { overdueFeedSublines(due, lastFeedAt: $0, now: now, unit: unit, calendar: calendar) }
                    ?? feedSublines(due, unit: unit, due: true, calendar: calendar)
                return WatchNowState(mode: .awake, phaseLabel: due.dueLabel, symbol: "drop.fill", tint: .overdue, clock: .countUp(from: due.likely), track: .solid,
                                     subline: sub.full, sublineFallback: sub.fallback, spokenSubline: sub.spoken, isOverdue: true, openSleepId: nil, openFeedId: nil, isBedtime: bed,
                                     segmentedNightBand: awakeBand, nextTargetKind: dueKind, nextTargetAt: due.likely, predictedFeedMl: due.amountMl, volumeUnit: unit, lastFeedAt: fed)
            }
            let sub = feedSublines(due, unit: unit, due: true, calendar: calendar)
            let feedClock: LullActivityPresentation.Clock
            let clockLabel: String?
            if let fed = Self.lastFeedAt(in: live, now: now, isNight: awakeFeedNight, calendar: calendar) {
                feedClock = .countUp(from: fed)
                clockLabel = "since feed"
            } else if let wake = lastWake {
                feedClock = .countUp(from: wake)
                clockLabel = "awake"
            } else {
                feedClock = .none
                clockLabel = nil
            }
            return WatchNowState(mode: .awake, phaseLabel: due.dueLabel, symbol: "drop.fill", tint: .sand, clock: feedClock, track: .solid,
                                 subline: sub.full, sublineFallback: sub.fallback, spokenSubline: sub.spoken, isOverdue: false, openSleepId: nil, openFeedId: nil, isBedtime: bed,
                                 segmentedNightBand: awakeBand, clockLabel: clockLabel, nextTargetKind: dueKind, nextTargetAt: due.likely, predictedFeedMl: due.amountMl, volumeUnit: unit)
        }

        // 3. Within the hour, the soonest countdown; a tie goes to the sleep
        let upcoming = feeds.filter { !$0.isDueNow }.sorted { $0.likely < $1.likely }
        let feedSoon = upcoming.first { $0.likely > now && $0.likely.timeIntervalSince(now) <= 3600 }
        if let f = feedSoon, ideal.map({ f.likely < $0 }) ?? true {
            let kind: NextTargetKind = f.isDreamFeed ? .dreamFeed : .feed
            if awakeSegmented, let nf = awakeNextNightFeed {
                return WatchNowState(mode: .awake, phaseLabel: f.isDreamFeed ? "Dream feed in" : "Feed in", symbol: "drop.fill", tint: .sun,
                                     clock: .countDown(to: f.likely), track: progress(to: f.likely),
                                     subline: SegmentedNight.nextFeedText(at: nf.likely, calendar: calendar),
                                     sublineFallback: nil,
                                     spokenSubline: SegmentedNight.nextFeedSpoken(at: nf.likely, calendar: calendar),
                                     isOverdue: false, openSleepId: nil, openFeedId: nil, isBedtime: bed, segmentedNightBand: awakeBand,
                                     nextTargetKind: kind, nextTargetAt: f.likely, predictedFeedMl: f.amountMl, volumeUnit: unit)
            }
            let sub = feedSublines(f, unit: unit, due: false, omitFeedPrefix: true, calendar: calendar)
            return WatchNowState(mode: .awake, phaseLabel: f.isDreamFeed ? "Dream feed in" : "Feed in", symbol: "drop.fill", tint: .sun,
                                 clock: .countDown(to: f.likely), track: progress(to: f.likely),
                                 subline: sub.full, sublineFallback: sub.fallback, spokenSubline: sub.spoken, isOverdue: false, openSleepId: nil, openFeedId: nil, isBedtime: bed,
                                 segmentedNightBand: awakeBand, nextTargetKind: kind, nextTargetAt: f.likely, predictedFeedMl: f.amountMl, volumeUnit: unit)
        }
        if let row = sleepRow, let ideal, ideal.timeIntervalSince(now) <= 3600 {
            // LUL-79: "Nap in" / "Bedtime in" beside the countdown either side of cueFrom; the cue window (the same boundary as the Live
            // Activity: cueFrom ?? earliest, never after ideal) changes only the Watch face
            let cueFrom = min(row.gradient?.cueFrom ?? row.earliest, ideal)
            return WatchNowState(mode: .awake, phaseLabel: bed ? "Bedtime in" : "Nap in", symbol: "moon.stars.fill", tint: .sun,
                                 clock: .countDown(to: ideal), track: progress(to: ideal),
                                 subline: "ideal " + WatchFmt.short(ideal), isOverdue: false, openSleepId: nil, openFeedId: nil, isBedtime: bed,
                                 inCueZone: now >= cueFrom, segmentedNightBand: awakeBand,
                                 nextTargetKind: bed ? .bedtime : .nap, nextTargetAt: ideal)
        }

        // 4. Nothing within the hour: how long the baby has been awake (0:00 right after "Woke up"), and what is planned next
        let nextFeed = upcoming.first { $0.likely > now }
        let subline: String?
        var sublineFallback: String? = nil
        var spokenSubline: String? = nil
        var nextKind: NextTargetKind? = nil
        var nextAt: Date? = nil
        if awakeSegmented, let nf = awakeNextNightFeed {
            subline = SegmentedNight.nextFeedText(at: nf.likely, calendar: calendar)
            spokenSubline = SegmentedNight.nextFeedSpoken(at: nf.likely, calendar: calendar)
            nextKind = .nextNightFeed; nextAt = nf.likely
        } else if let f = nextFeed, ideal.map({ f.likely < $0 }) ?? true {
            let sub = feedSublines(f, unit: unit, due: false, calendar: calendar)
            subline = sub.full; sublineFallback = sub.fallback; spokenSubline = sub.spoken
            nextKind = f.isDreamFeed ? .dreamFeed : .feed; nextAt = f.likely
        }
        else if let ideal {
            subline = (bed ? "bed " : "nap ") + WatchFmt.short(ideal)
            nextKind = bed ? .bedtime : .nap; nextAt = ideal
        }
        else { subline = nil }
        return WatchNowState(mode: .awake, phaseLabel: "Awake", symbol: "sun.max.fill", tint: .sun, clock: elapsed,
                             track: ideal.map(progress(to:)) ?? .solid, subline: subline, sublineFallback: sublineFallback,
                             spokenSubline: spokenSubline, isOverdue: false, openSleepId: nil, openFeedId: nil, isBedtime: bed,
                             segmentedNightBand: awakeBand, nextTargetKind: nextKind, nextTargetAt: nextAt)
    }

    private static func buildSegmentedNightBand(live: [EventDTO], plan: PlanDTO?, nightStart: Date, nightEnd: Date, now: Date,
                                                feeds: [PredictedFeed]) -> SegmentedNightBand {
        let span = max(1, nightEnd.timeIntervalSince(nightStart))
        func frac(_ d: Date) -> Double { min(1, max(0, d.timeIntervalSince(nightStart) / span)) }
        let sleeps = live.filter { $0.type == EventKind.sleep && $0.startAt >= nightStart.addingTimeInterval(-3600) && $0.startAt < nightEnd }
            .sorted { $0.startAt < $1.startAt }
        let stretches: [ClosedRange<Double>] = sleeps.compactMap { s in
            guard (s.endAt ?? now) > nightStart else { return nil }
            let lo = frac(max(s.startAt, nightStart))
            let hi = frac(min(s.endAt ?? now, nightEnd))
            return hi >= lo ? lo...hi : nil
        }
        let planned = feeds.filter { !$0.isDueNow && $0.likely > now && $0.likely >= nightStart && $0.likely <= nightEnd }
            .sorted { $0.likely < $1.likely }
            .map { frac($0.likely) }
        let loggedFeeds = live.filter { ($0.type == EventKind.bottle || $0.type == EventKind.breast) && $0.startAt >= nightStart && $0.startAt <= nightEnd && $0.startAt <= now }
            .sorted { $0.startAt < $1.startAt }
            .map { frac($0.startAt) }
        let wakeEnds = sleeps.compactMap { s -> Date? in
            guard let end = s.endAt, end > nightStart, end < nightEnd, end <= now else { return nil }
            return end
        }
        let stirs = live.filter { $0.type == EventKind.stir && $0.startAt >= nightStart && $0.startAt <= nightEnd && $0.startAt <= now }.map(\.startAt)
        let loggedWakes = (wakeEnds + stirs).sorted().map(frac)
        return SegmentedNightBand(start: nightStart, end: nightEnd, sleepStretches: stretches,
                                  plannedFeeds: planned, loggedFeeds: loggedFeeds, loggedWakes: loggedWakes)
    }

    /// The open sleep, as `HomeV2.RingCentre` reads it while asleep: the wake only from a real `shouldWakeBy` / `mustWakeBy` after the sleep
    /// began (never the put-down limits `latest` / `hardLimit`), and the dream feed alongside it.
    private static func asleepState(_ s: EventDTO, plan: PlanDTO?, live: [EventDTO], now: Date, lastWake: Date?, dreamFeedOn: Bool,
                                    openFeedId: String?, unit: VolumeUnit, feedingTypes: [String],
                                    birthDate: String?, dueDate: String?, calendar: Calendar) -> WatchNowState {
        let row = plan?.rows.first { $0.sleepEventId == s.id } ?? s.plannedRow
        func real(_ g: Gradient?) -> Gradient? { g.flatMap { $0.shouldWakeBy != nil || $0.mustWakeBy != nil ? $0 : nil } }
        func after(_ d: Date?) -> Date? { d.flatMap { $0 > s.startAt ? $0 : nil } }
        let isNight = Self.isNightSleep(s, row: row, plan: plan)
        let nightStart = isNight ? SegmentedNight.nightStart(events: live, plan: plan, now: now, calendar: calendar) : nil
        let nightEnd = nightStart.map { SegmentedNight.nightEnd(nightStart: $0, plan: plan, calendar: calendar) }
        let isSegmented = isNight && nightStart.map {
            SegmentedNight.isSegmented(birthDate: birthDate, dueDate: dueDate, events: live, nightStart: $0, now: now, calendar: calendar)
        } ?? false
        let allNightFeeds = isSegmented ? predictedFeeds(plan: plan, live: live, now: now, lastWake: lastWake, dreamFeedOn: dreamFeedOn, unit: unit, feedingTypes: feedingTypes) : []
        let segBand = (isSegmented && nightStart != nil && nightEnd != nil)
            ? buildSegmentedNightBand(live: live, plan: plan, nightStart: nightStart!, nightEnd: nightEnd!, now: now, feeds: allNightFeeds)
            : nil
        let nextNightFeed = (isSegmented && nightStart != nil && nightEnd != nil)
            ? allNightFeeds.filter { !$0.isDueNow && $0.likely > now && $0.likely >= nightStart! && $0.likely <= nightEnd! }.min { $0.likely < $1.likely }
            : nil
        var gradient = real(row?.gradient)
        if after(gradient?.shouldWakeBy) == nil, after(gradient?.mustWakeBy) == nil, row == nil || row?.kind == PlanKind.bedtime {
            // by night, the bedtime row's morning: only when this sleep is the night's, so an unplanned daytime nap never borrows tonight's wake
            let night = isNight ? real(plan?.rows.last(where: { $0.kind == PlanKind.bedtime })?.gradient) : nil
            if after(night?.shouldWakeBy) != nil || after(night?.mustWakeBy) != nil { gradient = night }
        }
        var wakeBy = after(gradient?.shouldWakeBy), mustWake = after(gradient?.mustWakeBy)
        // past the morning overrun the wake is over (as on the iPhone): no stale "wake by <past time>"
        if let anchor = mustWake ?? wakeBy, now >= anchor.addingTimeInterval(Self.morningOverrun) { wakeBy = nil; mustWake = nil }
        let wakeTarget = wakeBy ?? mustWake
        func make(_ label: String, _ symbol: String, _ tint: LullActivityPresentation.Tint, overdue: Bool = false, clock: LullActivityPresentation.Clock,
                  track: LullActivityPresentation.Track = .solid, subline: String?, sublineFallback: String? = nil, spokenSubline: String? = nil,
                  clockLabel: String? = nil, nextTargetKind: NextTargetKind? = nil, nextTargetAt: Date? = nil, predictedFeedMl: Int? = nil,
                  lastFeedAt: Date? = nil) -> WatchNowState {
            WatchNowState(mode: .asleep, phaseLabel: label, symbol: symbol, tint: tint, clock: clock, track: track,
                          subline: subline, sublineFallback: sublineFallback, spokenSubline: spokenSubline,
                          isOverdue: overdue, openSleepId: s.id, openFeedId: openFeedId, segmentedNightBand: segBand,
                          clockLabel: clockLabel, nextTargetKind: nextTargetKind, nextTargetAt: nextTargetAt,
                          predictedFeedMl: predictedFeedMl, volumeUnit: unit, lastFeedAt: lastFeedAt)
        }
        func wakeBySubline(_ d: Date) -> String { "wake by " + WatchFmt.short(d) }

        // 1. Past the must-wake time (for the morning overrun)
        if let mustWake, now >= mustWake {
            return make("Wake now", "sun.horizon.fill", .overdue, overdue: true, clock: .countUp(from: mustWake), subline: wakeBySubline(mustWake),
                        nextTargetKind: .wake, nextTargetAt: mustWake)
        }
        // 2. Past the should-wake time
        if let wakeBy, now >= wakeBy {
            let must = mustWake.flatMap { $0 > now ? $0 : nil }
            // LUL-54: counts down to the must-wake, as the Live Activity does, over its ideal → must bar; with no must-wake, how long it has slept
            return make("Time to wake", "sun.horizon.fill", .sand, clock: must.map { .countDown(to: $0) } ?? .countUp(from: s.startAt),
                        track: timeToWakeTrack(idealWake: wakeBy, mustWake: must), subline: (mustWake ?? wakeBy).map(wakeBySubline),
                        nextTargetKind: .wake, nextTargetAt: mustWake ?? wakeBy)
        }
        // 3. A night feed (in segmented mode) or dream feed that is due: only in the night's sleep (a 9 AM nap never says "dream feed 10:30p")
        let dueSource = isSegmented
            ? allNightFeeds
            : predictedFeeds(plan: plan, live: live, now: now, lastWake: lastWake, dreamFeedOn: dreamFeedOn && isNight,
                             unit: unit, feedingTypes: feedingTypes).filter(\.isDreamFeed)
        if let due = dueSource.last(where: \.isDueNow) {
            let dueKind: NextTargetKind = due.isDreamFeed ? .dreamFeed : .feed
            if due.isOverdue {
                let fed = Self.lastFeedAt(in: live, now: now, isNight: isNight, calendar: calendar)
                let sub = fed.map { overdueFeedSublines(due, lastFeedAt: $0, now: now, unit: unit, calendar: calendar) }
                    ?? feedSublines(due, unit: unit, due: true, calendar: calendar)
                return make(due.dueLabel, "drop.fill", .overdue, overdue: true, clock: .countUp(from: due.likely),
                            subline: sub.full, sublineFallback: sub.fallback, spokenSubline: sub.spoken,
                            nextTargetKind: dueKind, nextTargetAt: due.likely, predictedFeedMl: due.amountMl, lastFeedAt: fed)
            }
            let sub = feedSublines(due, unit: unit, due: true, calendar: calendar)
            let feedClock: LullActivityPresentation.Clock
            let clockLabel: String
            if let fed = Self.lastFeedAt(in: live, now: now, isNight: isNight, calendar: calendar) {
                feedClock = .countUp(from: fed)
                clockLabel = "since feed"
            } else {
                feedClock = .countUp(from: s.startAt)
                clockLabel = "asleep"
            }
            return make(due.dueLabel, "drop.fill", .sand, clock: feedClock,
                        subline: sub.full, sublineFallback: sub.fallback, spokenSubline: sub.spoken,
                        clockLabel: clockLabel, nextTargetKind: dueKind, nextTargetAt: due.likely, predictedFeedMl: due.amountMl)
        }
        // 4. Within the hour, the soonest countdown; a tie goes to the wake
        let wakeSoon = wakeTarget.flatMap { $0 > now && $0.timeIntervalSince(now) <= 3600 ? $0 : nil }
        if isSegmented, let f = nextNightFeed {
            let text = SegmentedNight.nextFeedText(at: f.likely, calendar: calendar)
            let spoken = SegmentedNight.nextFeedSpoken(at: f.likely, calendar: calendar)
            if let wakeTarget, let w = wakeSoon, w <= f.likely {
                return make("Wake in", "sun.horizon.fill", .lavender, clock: .countDown(to: w), track: .progress(s.startAt...w), subline: wakeBySubline(wakeTarget),
                            nextTargetKind: .wake, nextTargetAt: wakeTarget)
            }
            if f.likely.timeIntervalSince(now) <= 3600 {
                return make(f.isDreamFeed ? "Dream feed in" : "Feed in", "drop.fill", .mint, clock: .countDown(to: f.likely),
                            track: s.startAt < f.likely ? .progress(s.startAt...f.likely) : .solid,
                            subline: text, spokenSubline: spoken,
                            nextTargetKind: f.isDreamFeed ? .dreamFeed : .feed, nextTargetAt: f.likely, predictedFeedMl: f.amountMl)
            }
            return make("Asleep for", "moon.zzz.fill", .lavender, clock: .countUp(from: s.startAt),
                        track: .solid, subline: text, spokenSubline: spoken,
                        nextTargetKind: .nextNightFeed, nextTargetAt: f.likely)
        }
        let dreams = dueSource.filter(\.isDreamFeed)
        let nextDream = dreams.filter { !$0.isDueNow && $0.likely > now }.min { $0.likely < $1.likely }
        let dreamSoon = nextDream.flatMap { $0.likely.timeIntervalSince(now) <= 3600 ? $0 : nil }
        if let f = dreamSoon, wakeSoon.map({ f.likely < $0 }) ?? true {
            let sub = feedSublines(f, unit: unit, due: false, calendar: calendar)
            return make("Dream feed in", "drop.fill", .mint, clock: .countDown(to: f.likely),
                        track: s.startAt < f.likely ? .progress(s.startAt...f.likely) : .solid,
                        subline: sub.full, sublineFallback: sub.fallback, spokenSubline: sub.spoken,
                        nextTargetKind: .dreamFeed, nextTargetAt: f.likely, predictedFeedMl: f.amountMl)
        }
        if let wakeTarget, let w = wakeSoon {
            return make("Wake in", "sun.horizon.fill", .lavender, clock: .countDown(to: w), track: .progress(s.startAt...w), subline: wakeBySubline(wakeTarget),
                        nextTargetKind: .wake, nextTargetAt: wakeTarget)
        }
        // 5. Otherwise how long, and the soonest thing ahead
        if let f = nextDream, wakeTarget.map({ f.likely < $0 }) ?? true {
            let sub = feedSublines(f, unit: unit, due: false, calendar: calendar)
            return make("Asleep for", "moon.zzz.fill", .lavender, clock: .countUp(from: s.startAt),
                        track: s.startAt < f.likely ? .progress(s.startAt...f.likely) : .solid,
                        subline: sub.full, sublineFallback: sub.fallback, spokenSubline: sub.spoken,
                        nextTargetKind: .dreamFeed, nextTargetAt: f.likely)
        }
        return make("Asleep for", "moon.zzz.fill", .lavender, clock: .countUp(from: s.startAt),
                    track: wakeTarget.map { .progress(s.startAt...$0) } ?? .solid, subline: wakeTarget.map(wakeBySubline),
                    nextTargetKind: wakeTarget != nil ? .wake : nil, nextTargetAt: wakeTarget)
    }

    /// LUL-53 (CISO): the only sides a label may name: "left" or "right" (trimmed, any case); anything else (both, a typo, free text) is nil, so the
    /// label is plain "Feeding".
    static func validatedSide(_ raw: String?) -> String? {
        guard let s = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), s == "left" || s == "right" else { return nil }
        return s
    }

    /// LUL-136: how recent the last finished breast feed must be for start-side alternation (24 hours).
    static let suggestedStartSideWindow: TimeInterval = 24 * 3600
    /// LUL-137: how many live bottles in the last 7 days are required before showing a predicted bottle volume.
    static let bottleHistoryWindow: TimeInterval = 7 * 24 * 3600
    static let minBottleCountForVolume = 3

    /// LUL-136: the side to start the next breast feed on — the opposite of the side the newest finished breast feed STARTED on (`sides.first`),
    /// only when that feed finished within 24 hours of `now` (with 120 s future clock-skew tolerance). Open, deleted, stale, or invalid-side feeds return nil.
    static func suggestedStartSide(events: [EventDTO], now: Date) -> String? {
        guard let last = events
            .filter({ $0.type == EventKind.breast && !$0.deleted && ($0.end.map { $0 <= now.addingTimeInterval(120) } ?? false) })
            .max(by: { ($0.end ?? $0.start) < ($1.end ?? $1.start) }),
              let finish = last.end,
              now.timeIntervalSince(finish) <= suggestedStartSideWindow
        else { return nil }
        let rawStart = (last.payload["sides"]?.arrayValue ?? []).compactMap(\.stringValue).first ?? last.text("side")
        guard let startSide = validatedSide(rawStart) else { return nil }
        return startSide == "left" ? "right" : "left"
    }

    /// LUL-137: true when at least 3 live `feed_bottle` events exist in `[now - 7d, now]`.
    static func hasBottleVolumeHistory(events: [EventDTO], now: Date) -> Bool {
        let cutoff = now.addingTimeInterval(-bottleHistoryWindow)
        var count = 0
        for e in events where e.type == EventKind.bottle && !e.deleted && e.start >= cutoff && e.start <= now {
            count += 1
            if count >= minBottleCountForVolume { return true }
        }
        return false
    }

    /// LUL-136 + LUL-137: whether a predicted feed row may show a breast start side.
    /// Never on bottles; never for formula-only or pumped-only babies; allowed on breast rows, and on pre-LUL-137 unknown-method rows only
    /// when `feedingTypes` includes `"breast"` and the row has no volume.
    static func allowsStartSide(method: String?, hasVolume: Bool, feedingTypes: [String]) -> Bool {
        if method == "bottle" { return false }
        if !feedingTypes.isEmpty && !feedingTypes.contains("breast") { return false }
        if method == "breast" { return true }
        return feedingTypes.contains("breast") && !hasVolume
    }

    /// VoiceOver sentence appended whenever a breast start side is shown.
    static func spokenStartSide(_ side: String) -> String {
        "Start on the \(side) side."
    }

    /// LUL-134: morning close time for a night starting at `start`, matching `HomeModel.morningStarts`:
    /// earliest bedtime row `canWakeFrom` in `(start, start + 18h]`, else 5:00 AM after `start`.
    static func nightMorningClose(forStart start: Date, plan: PlanDTO?, calendar: Calendar) -> Date {
        let can = (plan?.rows ?? []).filter { $0.kind == PlanKind.bedtime }.compactMap { $0.gradient?.canWakeFrom }
            .filter { $0 > start && $0.timeIntervalSince(start) <= 18 * 3600 }.min()
        if let can { return can }
        let day = calendar.startOfDay(for: start)
        let fivePlus = calendar.date(byAdding: .day, value: calendar.component(.hour, from: start) < 5 ? 0 : 1, to: day) ?? day
        return calendar.date(bySettingHour: 5, minute: 0, second: 0, of: fivePlus) ?? fivePlus
    }

    /// LUL-134: whether an awake baby is still in night mode for Home's `"Since last feed"` window (`HomeModel.nightStatus` parity).
    /// When `plan.nightKnown` is true and the night is open, ends the night once `now` reaches morning close (`canWakeFrom ?? 5:00 AM`),
    /// a sleep ended at or after morning close, or a `day_start` was logged after the night began.
    static func isAwakeFeedNight(plan: PlanDTO?, live: [EventDTO], now: Date, calendar: Calendar) -> Bool {
        if let p = plan, p.nightKnown {
            guard let n = p.night, n.isOpen, now >= n.startedAt, now.timeIntervalSince(n.startedAt) < 18 * 3600 else { return false }
            let close = nightMorningClose(forStart: n.startedAt, plan: p, calendar: calendar)
            if now >= close { return false }
            let wokePastClose = live.contains { e in
                e.type == EventKind.sleep && (e.end.map { $0 > n.startedAt && $0 >= close && $0 <= now } ?? false)
            }
            if wokePastClose { return false }
            let upForDay = live.contains { $0.type == EventKind.dayStart && $0.start > n.startedAt && $0.start <= now }
            if upForDay { return false }
            return true
        }
        return calendar.component(.hour, from: now) < 5
    }

    /// LUL-134: start of the last logged non-deleted bottle or breast feed in Home's `"Since last feed"` window
    /// (`HomeModel.lastFeedAt` parity): today from midnight, or from yesterday's midnight while in night mode before noon.
    static func lastFeedAt(in events: [EventDTO], now: Date, isNight: Bool, calendar: Calendar = .current) -> Date? {
        let today = calendar.startOfDay(for: now)
        let feedsFrom = isNight && calendar.component(.hour, from: now) < 12
            ? (calendar.date(byAdding: .day, value: -1, to: today) ?? today)
            : today
        return events
            .filter { !$0.deleted && ($0.type == EventKind.bottle || $0.type == EventKind.breast) && $0.start <= now && $0.start >= feedsFrom }
            .map(\.start)
            .max()
    }

    /// LUL-134: spoken timer phrase when `clockLabel` is set (`"2 hours 40 minutes since last feed"`, `"awake for 1 hour 15 minutes"`).
    func spokenClock(at now: Date) -> String? {
        guard let clockLabel else { return nil }
        let since: Date? = switch clock {
        case .countUp(let from): from
        case .countDown(let to): to
        case .paused(let seconds): now.addingTimeInterval(-TimeInterval(max(0, seconds)))
        case .none: nil
        }
        guard let since else { return nil }
        let total = ComplicationFormatter.totalMinutes(target: since, now: now)
        let duration = total < 1 ? "under a minute" : ComplicationFormatter.spokenDuration(hours: total / 60, minutes: total % 60)
        switch clockLabel {
        case "since feed": return "\(duration) since last feed"
        case "awake": return "awake for \(duration)"
        case "asleep": return "asleep for \(duration)"
        default: return "\(duration) \(clockLabel)"
        }
    }

    /// LUL-194: compact hours/minutes duration matching `HomeModel.durationCompact` ("42m", "3h", "3h 40m").
    static func durationCompact(_ s: TimeInterval) -> String {
        let m = max(0, Int(s / 60))
        if m < 60 { return "\(m)m" }
        return m % 60 == 0 ? "\(m / 60)h" : "\(m / 60)h \(m % 60)m"
    }

    /// VoiceOver label for `WatchHero` (and AOD when `clockLabel != nil` or overdue feed with `lastFeedAt`).
    func heroAccessibilityLabel(at now: Date) -> String {
        if isOverdue, isFeedPhase, lastFeedAt != nil, let sub = spokenSubline {
            return "\(phaseLabel). \(sub)"
        }
        if let clockPhrase = spokenClock(at: now) {
            var parts = [phaseLabel.replacingOccurrences(of: " · ", with: ", "), clockPhrase]
            if let sub = spokenSubline ?? subline { parts.append(sub) }
            let joined = parts.joined(separator: ", ")
            return joined.hasSuffix(".") ? joined : joined + "."
        }
        let sub = spokenSubline ?? subline.map { Self.sentenceCase($0) }
        return "\(phaseLabel)\(sub.map { ", \($0)" } ?? "")"
    }

    private static func sentenceCase(_ s: String) -> String {
        s.prefix(1).uppercased() + s.dropFirst()
    }

    /// LUL-194: overdue feed subline with `lastFeedAt` ("fed 3h 40m ago · ~4 oz" / "fed 3h 40m ago · start L"),
    /// dropping volume/side before "fed …" when tight, while keeping the due time in VoiceOver.
    private static func overdueFeedSublines(_ f: PredictedFeed, lastFeedAt fed: Date, now: Date, unit: VolumeUnit, calendar: Calendar) -> (full: String, fallback: String?, spoken: String) {
        let ago = max(0, now.timeIntervalSince(fed))
        let base = "fed \(durationCompact(ago)) ago"
        let totalMin = Int(ago / 60)
        let spokenAgo = totalMin < 1 ? "under a minute" : ComplicationFormatter.spokenDuration(hours: totalMin / 60, minutes: totalMin % 60)
        let dueAt = Fmt.time(f.likely, calendar: calendar)
        if let side = f.suggestedSide {
            let short = side == "left" ? "L" : "R"
            return ("\(base) · start \(short)", base, "Last fed \(spokenAgo) ago. Was due at \(dueAt). \(spokenStartSide(side))")
        }
        if let ml = f.amountMl {
            return ("\(base) · ~\(unit.format(ml))", base, "Last fed \(spokenAgo) ago. Was due at \(dueAt), about \(unit.spoken(ml)).")
        }
        return (base, nil, "Last fed \(spokenAgo) ago. Was due at \(dueAt).")
    }

    private static func feedSublines(_ f: PredictedFeed, unit: VolumeUnit, due: Bool, omitFeedPrefix: Bool = false, calendar: Calendar = .current) -> (full: String, fallback: String?, spoken: String) {
        let prefix = due ? "due " : (f.isDreamFeed ? "dream feed " : (omitFeedPrefix ? "" : "feed "))
        let base = prefix + WatchFmt.short(f.likely, calendar: calendar)
        let spokenBase = due ? "due at \(Fmt.time(f.likely, calendar: calendar))" : sentenceCase(base)
        if let side = f.suggestedSide {
            let short = side == "left" ? "L" : "R"
            return ("\(base) · start \(short)", base, "\(spokenBase). \(spokenStartSide(side))")
        }
        if let ml = f.amountMl {
            return ("\(base) · ~\(unit.format(ml))", base, "\(spokenBase), about \(unit.spoken(ml))")
        }
        return (base, nil, spokenBase)
    }

    /// LUL-54 (P&D option B): the "Time to wake" bar, as the Lock Screen card's for this phase: the ideal (should) wake → the must-wake. No
    /// must-wake: solid. An ideal wake at or after the must-wake (bad data): an empty bar (a zero-length range, never a reversed one).
    static func timeToWakeTrack(idealWake: Date, mustWake: Date?) -> LullActivityPresentation.Track {
        guard let mustWake else { return .solid }
        return mustWake > idealWake ? .progress(idealWake...mustWake) : .progress(mustWake...mustWake)
    }

    /// How long after the night began a sleep with no morning to go by can still be the night's.
    static let nightSpan: TimeInterval = 12 * 3600

    /// The morning of a night that began at `start`: the bedtime row's must / should wake when it is after `start` (within 18 hours), else
    /// `nightSpan` later.
    static func nightMorning(from start: Date, plan: PlanDTO?) -> Date {
        let g = plan?.rows.last(where: { $0.kind == PlanKind.bedtime })?.gradient
        return (g?.mustWakeBy ?? g?.shouldWakeBy).flatMap { $0 > start && $0.timeIntervalSince(start) <= 18 * 3600 ? $0 : nil }
            ?? start.addingTimeInterval(nightSpan)
    }

    /// The plan says the night is open and its morning has not come: a cached night still open at 9 AM (no re-plan yet) is over.
    static func isNightOpen(_ plan: PlanDTO?, at now: Date) -> Bool {
        guard let n = plan?.night, n.isOpen else { return false }
        return now >= n.startedAt && now < nightMorning(from: n.startedAt, plan: plan)
    }

    /// Whether the open sleep `s` is the night's: tied to the bedtime row or the plan's night, or (no row of its own) begun in the open night or
    /// from the bedtime row's window on, and before that night's morning. The morning is the bedtime row's must / should wake when it is after
    /// the night began (within 18 hours), else `nightSpan` later: yesterday's cached bedtime row or a stale open night never makes a 9 AM nap the night.
    static func isNightSleep(_ s: EventDTO, row: PlanRow?, plan: PlanDTO?) -> Bool {
        if row?.kind == PlanKind.bedtime || (plan?.night?.sleepEventId).map({ $0.lowercased() == s.id.lowercased() }) == true { return true }
        guard row == nil else { return false }
        func ofTheNight(from start: Date) -> Bool { s.startAt >= start && s.startAt < nightMorning(from: start, plan: plan) }
        if let n = plan?.night, n.isOpen, ofTheNight(from: n.startedAt) { return true }
        guard let bed = plan?.rows.last(where: { $0.kind == PlanKind.bedtime }) else { return false }
        // a night the plan closed (ended at 6:30 AM) is not opened again by yesterday's bedtime row
        if let ended = plan?.night?.endedAt, ended > bed.earliest { return false }
        return ofTheNight(from: bed.earliest)
    }

    /// A feed the planner predicts, as `FeedPrediction.list` decides it on the iPhone.
    struct PredictedFeed: Equatable {
        var id: String
        var likely: Date
        var isDreamFeed: Bool
        var isDueNow: Bool
        var isOverdue: Bool
        var method: String? = nil
        var amountMl: Int? = nil
        var suggestedSide: String? = nil
        var dueLabel: String { (isDreamFeed ? "Dream feed" : "Feed") + (isOverdue ? " overdue" : " now") }
    }

    /// How long before its window an early feed still counts as that feed; how long after it was due (`dueAt ?? likely`) a due feed is
    /// overdue (never before its likely time); how long after it was due it stops showing (`FeedPrediction.earlyLead`,
    /// `LiveActivityProjection.overdueAfter`, `feedReminderWindow`; LUL-64). The Watch does not compile the projection: a test keeps them equal.
    /// How long past the must-wake time (or the should-wake, with no must) the wake is still shown (`LiveActivityProjection.morningOverrun`).
    static let morningOverrun: TimeInterval = 2 * 3600
    static let feedEarlyLead: TimeInterval = 3600, feedOverdueAfter: TimeInterval = 15 * 60, feedWindowEnd: TimeInterval = 3600

    /// The plan's feed and dream feed rows that no logged feed accounts for, past-window ones left out. At most one is due: the latest.
    /// - A feed the plan did not see (written after it was made) covers the nearest row it can be (from an hour before the window).
    /// - A row whose likely time passed (or the server's `dueNow`) is due, unless a feed since an hour before its window superseded it.
    /// - A skipped dream feed, one past its latest time after the baby woke for the day, and every dream feed while the switch is off, are gone.
    static func predictedFeeds(plan: PlanDTO?, live: [EventDTO], now: Date, lastWake: Date?, dreamFeedOn: Bool,
                               unit: VolumeUnit = .ml, feedingTypes: [String] = []) -> [PredictedFeed] {
        guard let plan else { return [] }
        let rows = plan.rows.filter { $0.kind == PlanKind.feed || ($0.kind == PlanKind.dreamFeed && dreamFeedOn) }.sorted { $0.likely < $1.likely }
        // only what the plan did not see: a feed it knew is already in its rows
        let unseen = live.filter { ($0.type == EventKind.bottle || $0.type == EventKind.breast) && $0.start <= now && $0.updatedAt > plan.createdAt }
        var taken = Set<String>()
        for f in unseen {
            let canBe = rows.filter { f.start >= $0.earliest.addingTimeInterval(-feedEarlyLead) }
            if let nearest = canBe.min(by: { abs($0.likely.timeIntervalSince(f.start)) < abs($1.likely.timeIntervalSince(f.start)) }) { taken.insert(nearest.id) }
        }
        let bottleHistoryOK = hasBottleVolumeHistory(events: live, now: now)
        let startSide = suggestedStartSide(events: live, now: now)
        var out: [PredictedFeed] = []
        for r in rows where !taken.contains(r.id) {
            let dream = r.kind == PlanKind.dreamFeed
            if now >= r.feedDue.addingTimeInterval(feedWindowEnd) { continue }
            if dream {
                let skipped = live.contains { e in
                    guard e.type == EventKind.decision, e.text("choice") == "skip", e.start >= r.earliest.addingTimeInterval(-feedEarlyLead) else { return false }
                    return e.text("promptId")?.hasPrefix("\(r.id):") == true || e.text("category") == "DREAM_FEED"
                }
                if skipped { continue }
                if now > r.latest, let lastWake, lastWake > r.likely, plan.night?.isOpen != true { continue }
            }
            let due = dream ? r.likely <= now : (r.dueNow == true || r.likely <= now)
            if due, unseen.contains(where: { $0.start >= r.earliest.addingTimeInterval(-feedEarlyLead) }) { continue }
            let amountMl: Int? = if r.method != "breast", bottleHistoryOK, let v = r.volumeMl {
                unit.plannedAmountMl(min: v.min, max: v.max)
            } else {
                nil
            }
            let side = allowsStartSide(method: r.method, hasVolume: amountMl != nil, feedingTypes: feedingTypes) ? startSide : nil
            out.append(PredictedFeed(id: r.id, likely: r.likely, isDreamFeed: dream, isDueNow: due,
                                     isOverdue: due && now >= max(r.likely, r.feedDue.addingTimeInterval(feedOverdueAfter)),
                                     method: r.method, amountMl: amountMl, suggestedSide: side))
        }
        let dueOnes = out.filter(\.isDueNow)
        if dueOnes.count > 1 { out.removeAll { $0.isDueNow && $0.id != dueOnes.last!.id } }
        return out
    }

    /// The first planned sleep that nobody has started yet.
    static func nextSleepRow(plan: PlanDTO?, live: [EventDTO], now: Date) -> PlanRow? {
        guard let plan else { return nil }
        let sleeps = live.filter { $0.type == EventKind.sleep }
        return plan.rows.filter(\.isSleep).sorted { $0.likely < $1.likely }.first { row in
            if let id = row.sleepEventId, sleeps.contains(where: { $0.id == id }) { return false }
            return !sleeps.contains { $0.startAt >= row.earliest.addingTimeInterval(-1800) && $0.startAt <= now.addingTimeInterval(120) }
        }
    }
}

/// Times as the Watch writes them: "3:35p", or "15:35" on a 24-hour wrist.
nonisolated enum WatchFmt {
    static func short(_ d: Date, calendar: Calendar = .current) -> String {
        Fmt.compactTime(d, calendar: calendar)
    }

    /// "38m", "1h 05m": the short duration of a log row.
    static func duration(_ s: TimeInterval) -> String {
        let m = max(0, Int(s / 60))
        return m < 60 ? "\(m)m" : String(format: "%dh %02dm", m / 60, m % 60)
    }

    /// "23m", "1h 01m": the time left of a countdown, rounded up to the minute as the phone's ring, so it says "1m" while any time remains.
    /// "0m" only once the time has come.
    static func countdown(_ s: TimeInterval) -> String { duration(s > 0 ? ceil(s / 60) * 60 : 0) }
}
