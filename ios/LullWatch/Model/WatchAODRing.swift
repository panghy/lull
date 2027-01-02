import Foundation

/// LUL-53 (TF43): what the Watch's Always-On (wrist-down) ring shows for a `WatchNowState`. Pure values: `WatchAODRingView` draws them, the
/// tests read them.
///
/// P&D reconcile: the arc is the same track decision as the Live Activity and the Watch Now bar. A bounded phase fills as the Lock Screen
/// does (`LullZoneBar.filled`; a zero-length range is an empty arc); a phase with no end (`Track.solid`: nursing, awake with no plan, asleep
/// with no wake target) is a still halo; overdue is a full amber arc with the pip.
/// CISO: the label and the subline are fixed strings and formatted times only (`allowedLabels`, `isAllowedSubline`); no name, note, payload
/// text, planner text or decision text reaches the ring.
nonisolated enum WatchAODRing {
    /// The wrist-raise cross-fade, in seconds (instant under Reduce Motion).
    static let crossFade: TimeInterval = 0.22
    /// The halo: the phase tint at 30%, the progress stroke's width, no pip and no grey track behind it.
    static let haloOpacity: Double = 0.3

    /// LUL-164: segmented night ring marker geometry (multipliers of ring `lineWidth`) and thin sand outer ring for wake-merged feeds.
    static let feedBadgeScale: Double = 1.15
    static let wakeDotScale: Double = 0.95
    static let mergedWakeRingLineWidth: Double = 1.5
    static let mergedWakeGap: Double = 1.0
    /// Floating-point boundary epsilon (degrees) so an exact-threshold wake never merges due to IEEE-754 rounding drift.
    static let wakeFeedMergeEpsilonDegrees: Double = 1e-9

    /// Drawn ring track radius for a Watch AOD ring of outer `diameter` and stroke `lineWidth`.
    static func segmentedNightRingRadius(diameter: Double, lineWidth: Double) -> Double {
        max(0, diameter / 2 - lineWidth / 2)
    }

    /// LUL-164: angular threshold in degrees below which a wake dot merges into a feed badge on the drawn Watch ring:
    /// `(badgeRadius + wakeRadius) / ringRadius * (180 / .pi)`.
    static func wakeFeedMergeDegrees(diameter: Double, lineWidth: Double) -> Double {
        let r = segmentedNightRingRadius(diameter: diameter, lineWidth: lineWidth)
        guard r > 0 else { return 0 }
        let badgeRadius = lineWidth * feedBadgeScale / 2
        let wakeRadius = lineWidth * wakeDotScale / 2
        return ((badgeRadius + wakeRadius) / r) * (180 / .pi)
    }

    /// Circular angular distance in degrees on `[0, 180]`, accounting for wrap-around across 0°/360°.
    static func circularAngularDistanceDegrees(_ a: Double, _ b: Double) -> Double {
        let diff = abs(a - b).truncatingRemainder(dividingBy: 360)
        return min(diff, 360 - diff)
    }

    /// LUL-164: resolved wake-before-feed merge state for a `SegmentedNightBand` on a Watch ring of `(diameter, lineWidth)`.
    struct SegmentedNightWakeMerge: Equatable, Sendable {
        var mergedLoggedFeedIndices: Set<Int>
        var mergedPlannedFeedIndices: Set<Int>
        var absorbedWakeIndices: Set<Int>
        var standaloneWakeFractions: [Double]
    }

    static func resolveSegmentedNightWakes(
        band: WatchNowState.SegmentedNightBand,
        diameter: Double,
        lineWidth: Double
    ) -> SegmentedNightWakeMerge {
        let threshold = wakeFeedMergeDegrees(diameter: diameter, lineWidth: lineWidth)
        func deg(_ f: Double) -> Double { min(1, max(0, f)) * 360 }

        enum FeedRef { case logged(Int); case planned(Int) }
        var feedBadges: [(ref: FeedRef, degrees: Double)] = []
        feedBadges.reserveCapacity(band.loggedFeeds.count + band.plannedFeeds.count)
        for (i, f) in band.loggedFeeds.enumerated() {
            feedBadges.append((.logged(i), deg(f)))
        }
        for (i, f) in band.plannedFeeds.enumerated() {
            feedBadges.append((.planned(i), deg(f)))
        }

        var mergedLogged: Set<Int> = []
        var mergedPlanned: Set<Int> = []
        var absorbed: Set<Int> = []
        var standalone: [Double] = []

        for (wi, wf) in band.loggedWakes.enumerated() {
            let wd = deg(wf)
            if let nearest = feedBadges.min(by: {
                circularAngularDistanceDegrees(wd, $0.degrees) < circularAngularDistanceDegrees(wd, $1.degrees)
            }), circularAngularDistanceDegrees(wd, nearest.degrees) + wakeFeedMergeEpsilonDegrees < threshold {
                absorbed.insert(wi)
                switch nearest.ref {
                case .logged(let i): mergedLogged.insert(i)
                case .planned(let i): mergedPlanned.insert(i)
                }
            } else {
                standalone.append(wf)
            }
        }
        return SegmentedNightWakeMerge(
            mergedLoggedFeedIndices: mergedLogged,
            mergedPlannedFeedIndices: mergedPlanned,
            absorbedWakeIndices: absorbed,
            standaloneWakeFractions: standalone
        )
    }

    struct Model: Equatable, Sendable {
        enum Arc: Equatable, Sendable {
            /// 0...1 of the ring, in the phase tint at full opacity, with the pip.
            case progress(Double)
            /// No bounded end: a still circle at `haloOpacity`.
            case halo
            /// LUL-111: under-8w segmented night band with real sleep stretches, hollow planned feed markers, and filled logged markers.
            case segmentedNight(WatchNowState.SegmentedNightBand)
        }

        var label: String
        /// `12:—` under an hour, `1h26m` from an hour (`ComplicationFormatter.reducedTimer`): one redraw a minute, never live seconds.
        var timer: String
        /// LUL-134: small label directly under the big number in `"Feed now"` / `"Dream feed now"` (`"since feed"`, `"awake"`, or `"asleep"`).
        var timerLabel: String? = nil
        var subline: String?
        var tint: LullActivityPresentation.Tint
        var arc: Arc
        var overdue: Bool
        /// VoiceOver: the label, the timer, the subline.
        var spoken: String

        /// A progress arc ends in the pip; the halo and segmented night band have none.
        var showsPip: Bool {
            if case .progress = arc { return true }
            return false
        }

        static func from(state s: WatchNowState, now: Date) -> Model {
            // P&D: count-ups read "Asleep for" / "Awake for"; every other label is Watch Now's own. With no clock (no wake logged) there is
            // no number, so plain "Awake"
            let counts: Bool = if case .countUp = s.clock { true } else { false }
            let label = s.mode == .awake && s.phaseLabel == "Awake" && counts ? "Awake for" : s.phaseLabel
            let since: Date? = switch s.clock {
            case .countUp(let from): from
            case .countDown(let to): to
            case .paused(let seconds): now.addingTimeInterval(-TimeInterval(max(0, seconds)))
            case .none: nil
            }
            let timer = since.map { ComplicationFormatter.reducedTimer(target: $0, now: now) } ?? ""
            let timerLabel: String? = since != nil ? s.clockLabel.flatMap { WatchAODRing.allowedTimerLabels.contains($0) ? $0 : nil } : nil
            let subline: String?, spokenSubline: String?
            if s.segmentedNightBand != nil, let sub = s.subline, sub.hasPrefix("Next feed ~") {
                subline = sub
                spokenSubline = s.spokenSubline ?? sub
            } else if s.isOverdue, s.isFeedPhase, s.lastFeedAt != nil {
                // LUL-194: overdue feed with a recent feed keeps "Fed 3h 40m ago · ~4 oz" on AOD instead of "Awake …"
                subline = s.subline.map(WatchAODRing.sentenceCase)
                spokenSubline = s.spokenSubline ?? subline
            } else if timerLabel != nil {
                // LUL-134: keep "Due 9:15a" under the labelled timer on AOD (never replace with the elapsed line)
                subline = s.subline.map(WatchAODRing.sentenceCase)
                spokenSubline = s.spokenSubline ?? subline
            } else if let start = s.elapsedSince, let word = s.elapsedWord {
                // LUL-70's elapsed line, kept wrist down as on Watch Now (E&R), in whole minutes (no seconds); VoiceOver hears the units
                let elapsed = max(0, now.timeIntervalSince(start))
                subline = word + " " + WatchFmt.duration(elapsed)
                spokenSubline = WatchAODRing.spokenElapsed(word: word, seconds: elapsed)
            } else {
                subline = s.subline.map(WatchAODRing.sentenceCase)
                spokenSubline = s.spokenSubline ?? subline
            }
            let arc: Arc
            if s.isOverdue { arc = .progress(1) }
            else if let band = s.segmentedNightBand { arc = .segmentedNight(band) }
            else if let range = s.track.bar { arc = .progress(LullZoneBar.filled(range, at: now)) }
            else { arc = .halo }
            let spoken: String
            if timerLabel != nil || (s.isOverdue && s.isFeedPhase && s.lastFeedAt != nil) {
                spoken = s.heroAccessibilityLabel(at: now)
            } else {
                var parts = [label.replacingOccurrences(of: " · ", with: ", ")]
                if let since { parts.append(WatchAODRing.spokenMinutes(ComplicationFormatter.totalMinutes(target: since, now: now))) }
                if let spokenSubline { parts.append(spokenSubline) }
                spoken = parts.joined(separator: ", ")
            }
            return Model(label: label, timer: timer, timerLabel: timerLabel, subline: subline, tint: s.isOverdue ? .overdue : s.tint, arc: arc, overdue: s.isOverdue,
                         spoken: spoken)
        }
    }

    /// "Wake by 3:00p" from Watch Now's "wake by 3:00p": the first letter up.
    static func sentenceCase(_ s: String) -> String { s.prefix(1).uppercased() + s.dropFirst() }

    /// The elapsed line for VoiceOver: "Asleep 38 minutes", "Awake 1 hour 20 minutes" (the screen's "38m" would be read as metres).
    static func spokenElapsed(word: String, seconds: TimeInterval) -> String {
        word + " " + spokenMinutes(Int(max(0, seconds) / 60))
    }

    /// "under a minute", "12 minutes", "1 hour 26 minutes".
    static func spokenMinutes(_ total: Int) -> String {
        if total < 1 { return "under a minute" }
        return ComplicationFormatter.spokenDuration(hours: total / 60, minutes: total % 60)
    }

    /// TF45 (P&D): a label with a side ("Feeding · Left") that cannot fit one line wraps as its two parts, the dot dropped: "Feeding" /
    /// "Left". Nil for every other label (they wrap at a space as before; "Feeding" alone never wraps). On screen only: VoiceOver reads the
    /// model's words.
    /// P&D (B): how far the one-line label may shrink before it wraps (keeps "Feeding · Right" on one line at default text, 42 and 49 mm).
    /// The wrapped form never shrinks.
    static let oneLineMinimumScale: CGFloat = 0.9

    /// P&D (B, NoMac run 3): the label whose width decides one line or two, and the shrink: for "Feeding · <side>" the wider
    /// "Feeding · Right", so Left and Right render the same and Switch never changes the text. Any other label is its own reference.
    static func fitReference(_ label: String) -> String {
        guard let parts = wrappedLabel(label) else { return label }
        return parts[0] + " · Right"
    }

    /// The one scale a line is drawn at: 1 when the reference fits `available`, down to `minimum`; nil past that (two lines).
    static func sharedLineScale(available: Double, referenceWidth: Double, minimum: Double) -> Double? {
        guard referenceWidth > 0 else { return 1 }
        let s = available / referenceWidth
        if s >= 1 { return 1 }
        return s >= minimum - 1e-9 ? s : nil
    }

    static func wrappedLabel(_ label: String) -> [String]? {
        let parts = label.components(separatedBy: " · ")
        guard parts.count == 2, parts.allSatisfy({ !$0.isEmpty }) else { return nil }
        return parts
    }

    /// Every label the ring can show: Watch Now's phases (`WatchNowState`), with "Awake for" for the plain awake count-up and plain "Awake"
    /// when there is no clock (no wake logged).
    static let allowedLabels: Set<String> = [
        "Wake in", "Time to wake", "Wake now", "Asleep for", "Awake for", "Awake", "Nap in", "Bedtime in", "Nap now", "Bedtime now",
        "Nap overdue", "Bedtime overdue", "Overdue",
        "Feed in", "Dream feed in", "Feed now", "Feed overdue", "Dream feed now", "Dream feed overdue", "Feeding", "Feeding · Left", "Feeding · Right",
    ]

    /// LUL-134 (CISO): the only small timer labels the AOD ring may draw directly under the big number.
    static let allowedTimerLabels: Set<String> = ["since feed", "awake", "asleep"]

    /// A subline is a formatted time with an optional fixed prefix ("Wake by 3:00p", "Ideal 15:35", "10:49a") and optional fixed feed suffix
    /// (" · start R", " · ~115 ml", " · ~4 oz"), or the elapsed word and a duration ("Awake 1h 20m", "Asleep 42m").
    static func isAllowedSubline(_ s: String) -> Bool {
        let at = #"^((Wake by|Ideal|Down by|Due|Feed|Dream feed|Nap|Bed|Started) )?\d{1,2}:\d{2}[ap]?( · (start [LR]|~\d+(?:\.\d)? (?:ml|oz)))?$"#
        let elapsed = #"^(Awake|Asleep) (\d+h \d{2}m|\d+m)$"#
        let fedAgo = #"^Fed (?:\d+h(?: \d{1,2}m)?|\d+m) ago(?: · (?:start [LR]|~\d+(?:\.\d)? (?:ml|oz)))?$"#
        let nextFeed = #"^Next feed ~\d{1,2}:\d{2}(?: [AP]M|[ap])?$"#
        return s.range(of: at, options: .regularExpression) != nil
            || s.range(of: elapsed, options: .regularExpression) != nil
            || s.range(of: fedAgo, options: .regularExpression) != nil
            || s.range(of: nextFeed, options: .regularExpression) != nil
    }
}
