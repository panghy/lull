import SwiftUI

/// What is on the ring, as plain values: built from the events, the plan and now. No drawing, no colours.
struct DayRingModel: Equatable {
    struct Sleep: Equatable { var id: String; var start: Date; var end: Date? }
    /// `at` is the nap's time (label, VoiceOver); `start` is where its pill begins (never before now).
    struct Planned: Equatable { var id: String; var start: Date; var end: Date; var at: Date }
    struct Window: Equatable {
        enum Kind: Equatable { case putDown, wake }
        var kind: Kind
        var opens: Date
        var turns: Date?
        var closes: Date
    }
    /// A finished feed (or one logged with no end): its time, and what VoiceOver and the feeds sheet say about it.
    struct Feed: Equatable {
        var id: String
        var at: Date
        var end: Date? = nil
        var isBottle = true
        /// A bottle's amount taken (else offered), when logged.
        var ml: Double? = nil
        /// A bottle's milk ("formula", "breast_milk"), a breast feed's sides ("left", "right").
        var milk: String? = nil
        var sides: [String] = []
    }
    enum DiaperKind: String, Equatable { case wet, dirty, both }
    /// A diaper change: its time and kind (a missing or unknown kind counts as wet, as the log form's default).
    struct Diaper: Equatable { var id: String; var at: Date; var kind: DiaperKind }
    /// A stir in a sleep: its signs (the slugs) and, once he is back asleep, when (`StirSettle`: the first `settled` after it in its sleep).
    struct Stir: Equatable { var id: String; var at: Date; var details: [String] = []; var settledAt: Date? = nil }
    /// LUL-111: a logged night wake (sleep ending inside the night band) drawn as a filled marker in segmented night mode.
    struct NightWake: Equatable { var id: String; var at: Date }
    struct RunningFeed: Equatable { var start: Date; var isPaused: Bool }
    struct Label: Equatable {
        enum Style: Equatable { case past, open, planned }
        var time: Date; var text: String; var style: Style
        /// How long the sleep (or planned nap) is: when two labels would overprint, the longer one stays (LUL-105).
        var length: TimeInterval = 0
    }
    struct Anchor: Equatable {
        enum Kind: Equatable { case sun, sunset }
        var kind: Kind; var time: Date; var isEstimate: Bool
        /// "7:05 AM", "~7:00 PM": the time as the phone shows it (an estimate has a ~).
        var text: String
        /// LUL-104 r2: past the planned bedtime the caption is that bedtime, drawn in the overdue tint.
        var isOverdue = false
    }

    var start: Date
    var end: Date
    var now: Date
    var isNight: Bool
    var startAnchor: Anchor
    var endAnchor: Anchor
    var sleeps: [Sleep]
    /// Should-wake of the sleep in progress (its expected rest is a dotted pill). Never at night, where it would cover the ring.
    var openSleepExpectedEnd: Date?
    var plannedNaps: [Planned]
    /// The window lines: the wake window of the sleep in progress, and the put-down window of the next sleep.
    var windows: [Window]
    var feeds: [Feed]
    var runningFeed: RunningFeed?
    var labels: [Label]
    /// The plan could not be refreshed: the planned parts (window line, planned pills) are drawn at 45%.
    var planIsStale: Bool
    /// By day, the plan's bedtime row while it is still to come: the end badge then opens its card.
    var bedtimeRowID: String? = nil
    /// LUL-104: by day, when the ring runs on past the planned bedtime: the plan's bedtime. The ring then ends at the later of now and the
    /// last logged event (so also before bedtime, when something logged ends after it) and this time keeps its own place on it; nil
    /// when the ring ends at bedtime, and at night.
    var bedtime: Date? = nil
    /// The stretch of the ring past the planned bedtime, drawn in the overdue tint.
    var pastBedtime: ClosedRange<Date>? { bedtime.flatMap { $0 < end ? $0...end : nil } }
    /// The day's (or night's) diaper changes.
    var diapers: [Diaper] = []
    /// The stirs, a sand badge each (a lavender outline with a check once settled).
    var stirs: [Stir] = []
    /// The planner's predicted feeds on this ring: ghosts (one due now sits at now).
    var predictedFeeds: [FeedPrediction] = []
    /// Overdue: a put-down past its down-by, or a sleep past its must-wake, from then to now (a warm amber arc on the window line).
    var overrun: ClosedRange<Date>? = nil
    /// LUL-111: under-8w segmented night band mode (bedtime-to-morning faint band, hollow planned feed markers, filled logged markers).
    var segmentedNight: Bool = false
    /// LUL-111: logged night wakes (ended night sleep stretches inside the band) in segmented night mode.
    var nightWakes: [NightWake] = []

    func degrees(at t: Date) -> Double { DayRingGeometry(start: start, end: end).degrees(at: t) }
    /// The elapsed part of the track: from the ring's start to now (all of it once the ring's end has passed); nil before the start. It is
    /// drawn with a round end whose tip is now (`DayRingLayout.shadingEnd`), meeting an open sleep's round tip: the ring has no now knob.
    var shading: ClosedRange<Double>? {
        guard now > start else { return nil }
        let s = DayRingGeometry.startDegrees, d = degrees(at: min(now, end))
        return d > s ? s...d : nil
    }
    /// A label and where it is drawn, in degrees.
    struct PlacedLabel: Equatable { var label: Label; var degrees: Double }
    /// The labels where they are drawn. A planned time within one badge width of a badge (or a ghost) moves aside, or is left out.
    func placedLabels(layout l: DayRingLayout, typeSize: DynamicTypeSize = .large) -> [PlacedLabel] {
        let badges = markers(layout: l).map(\.degrees) + predictedFeeds.map { ghostDegrees($0, layout: l) }
        let placed: [PlacedLabel] = labels.compactMap { lab in
            switch lab.style {
            case .open: return PlacedLabel(label: lab, degrees: DayRingLayout.openLabelDegrees(timeAtDegrees: degrees(at: lab.time), night: isNight))
            case .past: return PlacedLabel(label: lab, degrees: degrees(at: lab.time) + DayRingLayout.labelOffset(.past))
            case .planned:
                return DayRingLayout.plannedLabelDegrees(degrees(at: lab.time) + DayRingLayout.labelOffset(.planned), badges: badges, width: l.badgeWidthDegrees)
                    .map { PlacedLabel(label: lab, degrees: $0) }
            }
        }
        // two that would overprint at this text size: the longer sleep's label stays (`RingLabels`)
        let fonts = l.labelFonts(typeSize: typeSize)
        let stay = RingLabels.kept(placed.map {
            .init(length: $0.label.length, time: $0.label.time, box: l.labelBox(text: $0.label.text, style: $0.label.style, degrees: $0.degrees, fonts: fonts))
        })
        return placed.indices.filter(stay.contains).map { placed[$0] }
    }
    /// Where a ghost goes: its likely time, or, due now, just after the now knob; kept clear of both ends like the logged badges
    /// (`DayRingLayout.markers`), so a feed near sunrise sits above the dawn's glow, never on the sun or under the water.
    func ghostDegrees(_ f: FeedPrediction, layout l: DayRingLayout) -> Double {
        let raw = f.isDueNow ? degrees(at: now) + l.dueGhostOffsetDegrees : degrees(at: f.at)
        let lo = DayRingGeometry.startDegrees + l.badgeEndClearance
        let hi = DayRingGeometry.startDegrees + DayRingGeometry.sweep - l.badgeEndClearance
        return min(max(raw, lo), hi)
    }

    /// LUL-164: resolved night-wake and feed-badge merge state on the under-8-weeks segmented night ring.
    /// Any wake whose circular angular distance to a feed badge (logged single/clustered feed or planned hollow feed) is
    /// strictly less than `layout.wakeFeedMergeDegrees` (`badgeRadius + wakeDotRadius` on the drawn ring) is absorbed into
    /// the nearest such feed badge (thin sand outer ring, no separate visual wake dot; VoiceOver keeps both elements).
    struct SegmentedNightWakeMerge: Equatable {
        /// Indices into `DayRingModel.markers(layout:)` that absorbed at least one wake.
        var mergedMarkerIndices: Set<Int>
        /// `predictedFeeds` IDs that absorbed at least one wake.
        var mergedPredictedFeedIDs: Set<String>
        /// `nightWakes` IDs absorbed into a feed badge.
        var absorbedWakeIDs: Set<String>
        /// Clamped ring degrees for wakes that remain standalone visual sand dots.
        var standaloneWakeDegrees: [Double]

        static let empty = SegmentedNightWakeMerge(
            mergedMarkerIndices: [],
            mergedPredictedFeedIDs: [],
            absorbedWakeIDs: [],
            standaloneWakeDegrees: []
        )
    }

    func segmentedNightWakeMerge(layout l: DayRingLayout) -> SegmentedNightWakeMerge {
        guard isNight && segmentedNight else { return .empty }
        let markers = self.markers(layout: l)
        let entryByID = Dictionary(entries.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })

        enum FeedBadgeRef { case marker(Int); case predicted(String) }
        var feedBadges: [(ref: FeedBadgeRef, degrees: Double)] = []
        feedBadges.reserveCapacity(markers.count + predictedFeeds.count)
        for (idx, mk) in markers.enumerated() where mk.ids.contains(where: { entryByID[$0]?.kind.isFeed == true }) {
            feedBadges.append((.marker(idx), mk.degrees))
        }
        for f in predictedFeeds {
            feedBadges.append((.predicted(f.id), ghostDegrees(f, layout: l)))
        }

        let markerLo = DayRingGeometry.startDegrees + l.badgeEndClearance
        let markerHi = DayRingGeometry.startDegrees + DayRingGeometry.sweep - l.badgeEndClearance
        let threshold = l.wakeFeedMergeDegrees

        var mergedMarkers: Set<Int> = []
        var mergedPredicted: Set<String> = []
        var absorbed: Set<String> = []
        var standalone: [Double] = []

        for w in nightWakes {
            let d = min(max(degrees(at: w.at), markerLo), markerHi)
            if let nearest = feedBadges.min(by: {
                DayRingLayout.circularAngularDistanceDegrees(d, $0.degrees) < DayRingLayout.circularAngularDistanceDegrees(d, $1.degrees)
            }), DayRingLayout.circularAngularDistanceDegrees(d, nearest.degrees) + DayRingLayout.wakeFeedMergeEpsilonDegrees < threshold {
                absorbed.insert(w.id)
                switch nearest.ref {
                case .marker(let idx): mergedMarkers.insert(idx)
                case .predicted(let id): mergedPredicted.insert(id)
                }
            } else {
                standalone.append(d)
            }
        }
        return SegmentedNightWakeMerge(
            mergedMarkerIndices: mergedMarkers,
            mergedPredictedFeedIDs: mergedPredicted,
            absorbedWakeIDs: absorbed,
            standaloneWakeDegrees: standalone
        )
    }
    /// Now is inside a put-down window (the chip is then sand). A wake window does not change the chip.
    var windowIsOpen: Bool { windows.contains { $0.kind == .putDown && now >= $0.opens && now <= $0.closes } }

    static func make(events: [EventDTO], plan: PlanDTO?, now: Date, calendar: Calendar, home h: HomeModel, feedPaused: Bool, planIsStale: Bool,
                     loggedPredictions: [String: String] = [:], feedKnowledge: FeedKnowledge = FeedKnowledge(), dreamFeedOn: Bool = true, unit: VolumeUnit = .ml,
                     feedingTypes: [String] = [], baby: BabyDTO? = nil) -> DayRingModel {
        let g = DayRingGeometry.make(events: events, plan: plan, now: now, calendar: calendar)
        let inRange: (Date) -> Bool = { $0 >= g.start.addingTimeInterval(-3600) && $0 < g.end }
        let sleepEvents = events.filter { $0.type == EventKind.sleep && !$0.deleted && inRange($0.start) }.sorted { $0.start < $1.start }
        let sleeps = sleepEvents.map { Sleep(id: $0.id, start: $0.start, end: $0.end) }
        let open = sleepEvents.last(where: { $0.end == nil && $0.start <= now })
        let wakeBy = open.flatMap { g.isNight ? nil : DayRingGeometry.openSleepExpectedEnd(open: $0, row: h.sleepRow) }
        let planned = DayRingGeometry.plannedNaps(plan: plan, now: now, excluding: open == nil ? nil : h.sleepRow?.id).filter { $0.start < g.end }
            .map { Planned(id: $0.id, start: $0.start, end: $0.end, at: $0.at) }

        // the window lines: the wake window while asleep or stirring, and the put-down window of the next sleep
        var windows: [Window] = []
        func putDown(_ gr: Gradient?) -> Window? {
            guard let gr, let o = gr.cueFrom, let c = gr.mustDownBy ?? gr.idealDown else { return nil }
            return Window(kind: .putDown, opens: o, turns: gr.idealDown, closes: c)
        }
        let overdue = h.phase == .awake ? OverdueSleep.find(home: h, plan: plan, now: now) : nil
        // an overdue put-down keeps its own window (once past its down-by Home's next sleep is the one after it)
        if h.phase == .awake { if let w = putDown((overdue?.row ?? h.sleepRow)?.gradient) { windows.append(w) } }
        else {
            if let gr = h.sleepRow?.gradient, let o = gr.canWakeFrom, let c = gr.mustWakeBy ?? gr.shouldWakeBy {
                windows.append(Window(kind: .wake, opens: o, turns: gr.shouldWakeBy, closes: c))
            }
            if !g.isNight, let next = h.upcoming.first(where: { $0.isSleep && $0.id != h.sleepRow?.id }), let w = putDown(next.gradient) { windows.append(w) }
        }
        // by night the morning window is shown whatever the baby is doing (awake at 3 AM too)
        if g.isNight, !windows.contains(where: { $0.kind == .wake }), let bed = plan?.nightBedtimeRow,
           let gr = bed.gradient, let o = gr.canWakeFrom, o > g.start, let c = gr.mustWakeBy ?? gr.shouldWakeBy {
            windows.append(Window(kind: .wake, opens: o, turns: gr.shouldWakeBy, closes: c))
        }

        windows = windows.filter { $0.opens < g.end }   // one that opens after the ring's end would clamp to a dot

        // one mark for every feed except the one running: that one is the mint arc and the ring around the now marker
        let feeds = events.filter { ($0.type == EventKind.breast || $0.type == EventKind.bottle) && !$0.deleted && $0.id != h.openFeed?.id && $0.start >= g.start && $0.start <= g.end }
            .sorted { $0.start < $1.start }.map(Feed.init(event:))
        // diaper changes too, by day and by night
        let diapers = events.filter { $0.type == EventKind.diaper && !$0.deleted && $0.start >= g.start && $0.start <= g.end }
            .sorted { $0.start < $1.start }.map { Diaper(id: $0.id, at: $0.start, kind: DiaperKind(rawValue: $0.text("kind") ?? "") ?? .wet) }
        let running = h.openFeed.map { RunningFeed(start: $0.start, isPaused: feedPaused) }
        // stirs, settled by the first "back asleep" after them in their own sleep
        let stirs = events.filter { $0.type == EventKind.stir && !$0.deleted && $0.start >= g.start && $0.start <= g.end }
            .sorted { $0.start < $1.start }
            .map { e in Stir(id: e.id, at: e.start, details: (e.payload["details"]?.arrayValue ?? []).compactMap(\.stringValue),
                             settledAt: StirSettle.at(e, events: events, now: now)) }

        // labels: a start time near each sleep and planned nap (two that would overprint are settled when drawn, `placedLabels`), a past one not near the ring's start
        var labels: [Label] = []
        for p in planned { labels.append(Label(time: p.at, text: "~" + Fmt.clock(p.at, calendar: calendar), style: .planned, length: p.end.timeIntervalSince(p.start))) }
        for e in sleepEvents {
            if e.end == nil {
                // by night an open sleep that began within minutes of the ring's start has the anchor's time already
                if DayRingLayout.dropsOpenLabel(minutesAfterStart: e.start.timeIntervalSince(g.start) / 60, night: g.isNight) { continue }
                labels.append(Label(time: e.start, text: Fmt.clock(e.start, calendar: calendar), style: .open, length: max(0, now.timeIntervalSince(e.start))))
            } else if !DayRingLayout.omitsPastLabel(atDegrees: g.degrees(at: e.start)) { labels.append(Label(time: e.start, text: Fmt.clock(e.start, calendar: calendar), style: .past, length: max(0, (e.end ?? e.start).timeIntervalSince(e.start)))) }
        }
        labels.sort { $0.time < $1.time }

        // a time that has not happened yet is a plan, not a log: the end of the ring (bedtime by day, the morning by night) is an estimate
        // until it comes; a start is an estimate only when it was guessed
        func anchor(_ kind: Anchor.Kind, _ t: Date, estimate: Bool) -> Anchor {
            Anchor(kind: kind, time: t, isEstimate: estimate, text: (estimate ? "~" : "") + Fmt.clockAmPm(t, calendar: calendar).uppercased())
        }
        // kept on the ring: an overdue time at or past its end draws nothing
        let overdueFrom = overdue.flatMap { $0.pastDownBy ? $0.overdueAt : nil } ?? OverdueWake.find(home: h, plan: plan, now: now)?.mustWakeBy
        let overrun = overdueFrom.flatMap { from -> ClosedRange<Date>? in
            let lo = max(from, g.start), hi = min(now, g.end)
            return lo < hi ? lo...hi : nil
        }
        // LUL-104: past the planned bedtime (the ring has run on to now) bedtime keeps its own place: a tick, and the stretch after it in the
        // overdue tint; the right caption then says the planned bedtime, not the ring's end. The geometry's bedtime is the only one.
        let bedtime = g.isNight ? nil : g.plannedEnd.flatMap { $0 < g.end ? $0 : nil }
        let startAnchor = anchor(g.isNight ? .sunset : .sun, g.start, estimate: g.startIsGuess)
        var endAnchor = anchor(g.isNight ? .sun : .sunset, g.end, estimate: g.endIsGuess || now < g.end)
        if let bedtime { endAnchor = anchor(.sunset, bedtime, estimate: true); endAnchor.isOverdue = true }
        let segmented = g.isNight && (h.segmentedNight || (baby != nil && SegmentedNight.isSegmented(birthDate: baby?.birthDate, dueDate: baby?.dueDate, events: events, nightStart: g.start, now: now, calendar: calendar)))
        let nightWakes: [NightWake] = segmented
            ? sleepEvents.compactMap { s in
                guard let end = s.end, end > g.start, end < g.end, end <= now else { return nil }
                return NightWake(id: s.id, at: end)
            }
            : []
        return DayRingModel(start: g.start, end: g.end, now: now, isNight: g.isNight, startAnchor: startAnchor, endAnchor: endAnchor, sleeps: sleeps,
                            openSleepExpectedEnd: wakeBy.flatMap { $0 > now ? $0 : nil }, plannedNaps: planned, windows: windows, feeds: feeds,
                            runningFeed: running, labels: labels, planIsStale: planIsStale,
                            bedtimeRowID: g.isNight ? nil : plan?.rows.last(where: { $0.kind == PlanKind.bedtime && $0.likely > now })?.id,
                            bedtime: bedtime,
                            diapers: diapers, stirs: stirs,
                            predictedFeeds: FeedPrediction.list(plan: plan, events: events, home: h, now: now, logged: loggedPredictions, knowledge: feedKnowledge, dreamFeedOn: dreamFeedOn, unit: unit, feedingTypes: feedingTypes)
                                .filter { $0.at >= g.start && $0.at <= g.end && !$0.isPastWindow },   // past its window: listed only
                            overrun: overrun,
                            segmentedNight: segmented,
                            nightWakes: nightWakes)
    }
}

extension DayRingModel {
    /// The landing screen's ring (LUL-45): no baby, no events, no plan. A clean track with no elapsed sweep (`now == start`), nothing on
    /// it, and no endpoint times: only the dawn and the moon at its ends. A fixed span, so it never changes between draws.
    static func landing(isNight: Bool) -> DayRingModel {
        let start = Date(timeIntervalSinceReferenceDate: 0), end = start.addingTimeInterval(12 * 3600)
        return DayRingModel(start: start, end: end, now: start, isNight: isNight,
                            startAnchor: Anchor(kind: isNight ? .sunset : .sun, time: start, isEstimate: false, text: ""),
                            endAnchor: Anchor(kind: isNight ? .sun : .sunset, time: end, isEstimate: false, text: ""),
                            sleeps: [], openSleepExpectedEnd: nil, plannedNaps: [], windows: [], feeds: [], runningFeed: nil, labels: [],
                            planIsStale: false)
    }
}

/// The day ring, drawn in one Canvas: the layers of the mock from the track up to the now marker. Badges and the now halo are cut out
/// of the ring layer, so the backdrop and the stars show through them.
struct DayRing: View {
    let model: DayRingModel
    var palette: RingPalette
    var boxWidth: CGFloat
    /// The entries of the "…" marker whose popover is open: that marker gets a sand ring.
    var highlight: [String]? = nil
    /// Increase Contrast: the badges' outlines and glyphs at 2.2 u instead of 1.6 u.
    @Environment(\.colorSchemeContrast) private var contrast
    /// The text size the labels are drawn at (the Home page stops it at xxxLarge): what decides which labels would overprint.
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let l = DayRingLayout(boxWidth: boxWidth)
        let increased = contrast == .increased
        // the ring stops growing at xxxLarge whatever its host does (the iPad chat's did not cap it): what is drawn is what was measured
        let size = min(typeSize, Theme.ringTypeLimit)
        Canvas { ctx, _ in DayRing.draw(&ctx, model: model, palette: palette, layout: l, increasedContrast: increased, highlight: highlight, typeSize: size) }
            .dynamicTypeSize(...Theme.ringTypeLimit)
            .frame(width: l.boxSize.width, height: l.boxSize.height)
            .accessibilityHidden(true)
    }

    /// What the ring draws beyond its shapes: the elapsed shading (lavender 22%, 18% at night, 35% with Increase Contrast:
    /// faint, so the lavender nap tubes stand out from it), the neon arcs'
    /// glow (halved at night, none with Increase Contrast), a 2 pt tick at now with Increase Contrast, and never a now knob.
    struct Style: Equatable {
        var shadingOpacity: Double
        /// The arcs' glow strength: 1, 0.5 at night, 0 with Increase Contrast.
        var glow: Double
        var drawsTick: Bool
        let drawsKnob = false
        /// LUL-111: under-8w segmented night draws a faint bedtime-to-morning band with filled logged markers and hollow planned markers.
        var drawsNightBand: Bool
        var nightBandOpacity: Double
        var fillsLoggedMarkers: Bool
        init(model m: DayRingModel, increasedContrast: Bool) {
            drawsNightBand = m.isNight && m.segmentedNight
            nightBandOpacity = drawsNightBand ? (increasedContrast ? 0.22 : 0.12) : 0
            fillsLoggedMarkers = drawsNightBand
            shadingOpacity = increasedContrast ? 0.35 : (drawsNightBand ? 0.10 : (m.isNight ? 0.18 : 0.22))
            glow = increasedContrast ? 0 : (m.isNight ? 0.5 : 1)
            drawsTick = increasedContrast
        }
    }

    /// The sleeps as neon tubes: a dark fill with each arc's colour at 28%, a glow from the outline inside and out (a 3.2 u falloff at 45%
    /// and a 1.1 u core at 90%, times `glow`: two blurred layers for all the tubes), then a crisp 1.8 u outline in the colour mixed half
    /// with white.
    static func neonTubes(_ L: inout GraphicsContext, _ tubes: [(pill: Path, color: Color)], backdrop: Color, glow: Double, u: CGFloat) {
        for t in tubes {
            L.fill(t.pill, with: .color(backdrop.opacity(0.6)))
            L.fill(t.pill, with: .color(t.color.opacity(0.28)))
        }
        if glow > 0 {
            for (blur, alpha) in [(3.2 * u, 0.45), (1.1 * u, 0.9)] {
                L.drawLayer { G in
                    G.addFilter(.blur(radius: blur))
                    for t in tubes { G.stroke(t.pill, with: .color(t.color.mix(with: .white, by: 0.5).opacity(alpha * glow)), lineWidth: 1.8 * u) }
                }
            }
        }
        for t in tubes { L.stroke(t.pill, with: .color(t.color.mix(with: .white, by: 0.5)), lineWidth: 1.8 * u) }
    }

    /// Both ends dissolve into the horizon glow: clear within 13 u of the sun and the moon, fading in by 34 u (28 u with Increase Contrast).
    /// Erases (`destinationOut`) what `layer` holds there: the arc and sleeps, and, in their own layer, the ghosts and badges.
    static func applyEndpointDissolve(_ layer: inout GraphicsContext, layout l: DayRingLayout, increasedContrast: Bool, end: Bool = true) {
        let u = l.u
        let startA = Angle.degrees(DayRingGeometry.startDegrees), endA = Angle.degrees(DayRingGeometry.startDegrees + DayRingGeometry.sweep)
        let dissolve = SwiftUI.Gradient(stops: [.init(color: .black, location: 0), .init(color: .black.opacity(0.92), location: 0.38),
                                                .init(color: .black.opacity(0.38), location: 0.68), .init(color: .clear, location: 1)])
        let rOuter = (increasedContrast ? 28 : 34) * u
        layer.blendMode = .destinationOut
        for c in end ? [l.point(startA, radius: l.radius), l.point(endA, radius: l.radius)] : [l.point(startA, radius: l.radius)] {
            layer.fill(Path(ellipseIn: CGRect(x: c.x - rOuter, y: c.y - rOuter, width: 2 * rOuter, height: 2 * rOuter)),
                       with: .radialGradient(dissolve, center: c, startRadius: 13 * u, endRadius: rOuter))
        }
    }

    /// A sleep's neon tube: where it is drawn (`DayRingLayout.TubeSpan`) and its outline on the track.
    struct SleepTube { var id: String; var isOpen: Bool; var span: DayRingLayout.TubeSpan; var path: Path }
    /// Every sleep's tube, as the Canvas draws them: from its start (never before the ring's) to its end (never after the ring's), the open
    /// one to now; a short one at least `DayRingLayout.minSleepTubeLength` long (`DayRingLayout.sleepTubeSpans`).
    static func sleepTubes(model m: DayRingModel, layout l: DayRingLayout) -> [SleepTube] {
        let now = m.degrees(at: m.now)
        let raw = m.sleeps.map { s -> (from: Double, to: Double, isOpen: Bool) in
            let from = m.degrees(at: max(s.start, m.start))
            return (from, s.end.map { m.degrees(at: min($0, m.end)) } ?? l.arcEndAtNow(start: from, now: now), s.end == nil)
        }
        return zip(m.sleeps, l.sleepTubeSpans(raw, ring: DayRingGeometry.startDegrees...(DayRingGeometry.startDegrees + DayRingGeometry.sweep))).map { s, span in SleepTube(id: s.id, isOpen: s.end == nil, span: span, path: l.tubePath(span)) }
    }

    /// The running feed's arc, as the Canvas draws it: its outline (the capped arc stroked at the feed's width), its round tip at the
    /// shading's edge (now). A feed younger than its two caps is a dot as wide as the feed, ending at now (like an open sleep): never
    /// drawn into the future. Nil when there is no running feed, or it starts after now.
    static func runningFeedPath(model m: DayRingModel, layout l: DayRingLayout) -> Path? {
        guard let rf = m.runningFeed, rf.start <= m.now else { return nil }
        let now = m.degrees(at: m.now)
        let from = min(m.degrees(at: rf.start), now - 2 * l.capDegrees(l.runningFeedWidth))
        return l.cappedArc(from: .degrees(from), to: .degrees(now), width: l.runningFeedWidth)
            .strokedPath(StrokeStyle(lineWidth: l.runningFeedWidth, lineCap: .round))
    }

    /// An endpoint time is drawn only when it has text: the landing screen's empty ring (`DayRingModel.landing`) has none, so its ends
    /// dissolve straight into the sunrise and the moon.
    /// The sunrise dissolve at the start stays; the end dissolves into the sunset and the moon except past the planned bedtime, where the
    /// end is "now" and the newest data is never faded (LUL-104).
    static func dissolvesStart(_ m: DayRingModel) -> Bool { true }
    static func dissolvesEnd(_ m: DayRingModel) -> Bool { m.bedtime == nil }
    /// A caption's colour: the overdue tint for the planned bedtime past it, else the sun's ink or the moon's lavender (the text colour
    /// with Increase Contrast, which also keeps the overdue one readable).
    static func anchorColor(_ a: DayRingModel.Anchor, palette p: RingPalette, increasedContrast: Bool) -> Color {
        if a.isOverdue { return p.overdue }
        return increasedContrast ? p.text : (a.kind == .sun ? p.sunInk : p.lavender)
    }
    static func drawsAnchorText(_ a: DayRingModel.Anchor) -> Bool { !a.text.isEmpty }

    static func draw(_ ctx: inout GraphicsContext, model m: DayRingModel, palette p: RingPalette, layout l: DayRingLayout, increasedContrast: Bool = false,
                     highlight: [String]? = nil, typeSize: DynamicTypeSize = .large) {
        let u = l.u
        let ringStyle = Style(model: m, increasedContrast: increasedContrast)
        func ang(_ t: Date) -> Angle { .degrees(m.degrees(at: t)) }
        let startA = Angle.degrees(DayRingGeometry.startDegrees), endA = Angle.degrees(DayRingGeometry.startDegrees + DayRingGeometry.sweep)
        let plannedOpacity = m.planIsStale ? 0.45 : 1.0
        let dotted = StrokeStyle(lineWidth: 1.7 * u, lineCap: .round, dash: [0.1 * u, 4.8 * u])
        let markers = m.markers(layout: l)
        let entryByID = Dictionary(m.entries.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let wakeMerge = ringStyle.fillsLoggedMarkers ? m.segmentedNightWakeMerge(layout: l) : .empty
        let wakeRingRadius = l.mergedWakeRingRadius
        let wakeRingWidth = l.mergedWakeRingLineWidth(increasedContrast: increasedContrast)
        let mergedHoleRadius = l.mergedWakeHoleRadius(increasedContrast: increasedContrast)
        // each badge is cut out of the ring layer, so the backdrop shows through it (also over a sleep it covers)
        let markerHoles: [(CGPoint, CGFloat)] = markers.enumerated().map { idx, mk in
            let r = wakeMerge.mergedMarkerIndices.contains(idx) ? mergedHoleRadius : l.badgeRadius
            return (l.point(.degrees(mk.degrees), radius: l.radius), r)
        }
            + m.predictedFeeds.map { f in
                let r = wakeMerge.mergedPredictedFeedIDs.contains(f.id) ? mergedHoleRadius : l.badgeRadius
                return (l.point(.degrees(m.ghostDegrees(f, layout: l)), radius: l.radius), r)
            }
            + wakeMerge.standaloneWakeDegrees.map { (l.point(.degrees($0), radius: l.radius), l.wakeHoleRadius) }

        let mintOpacity = (m.runningFeed?.isPaused ?? false) ? 0.45 : 1.0
        ctx.drawLayer { L in
            // the dome rises out of the water: nothing of the ring layer below the horizon, so no round caps poke under it
            L.clip(to: Path(CGRect(x: 0, y: 0, width: l.boxSize.width, height: l.horizonY)))
            // 1, 2: the track, and the part already passed shaded lavender, its round tip at now: an open sleep's round end sits on it
            // exactly, with no square corners under it (the ring has no now knob)
            let fullArc = l.arc(from: startA, to: endA, radius: l.radius)
            L.stroke(fullArc, with: .color(p.track), style: StrokeStyle(lineWidth: l.trackWidth, lineCap: .round))
            // LUL-111: under-8w segmented night draws a faint bedtime-to-morning band rather than one solid sleep block.
            if ringStyle.drawsNightBand {
                L.stroke(fullArc, with: .color(p.lavender.opacity(ringStyle.nightBandOpacity)), style: StrokeStyle(lineWidth: l.pillWidth, lineCap: .round))
                L.stroke(fullArc, with: .color(p.lavender.opacity(increasedContrast ? 0.42 : 0.24)),
                         style: StrokeStyle(lineWidth: 1.4 * u, lineCap: .round, dash: [3.2 * u, 4.4 * u]))
            }
            if let sh = m.shading {
                L.stroke(l.arc(from: .degrees(sh.lowerBound), to: .degrees(l.shadingEnd(from: sh.lowerBound, to: sh.upperBound)), radius: l.radius),
                         with: .color(p.lavender.opacity(ringStyle.shadingOpacity)), style: StrokeStyle(lineWidth: l.trackWidth, lineCap: .round))
            }
            // the plan's parts: the window line, the planned naps, the open sleep's expected rest (45% when the plan is old)
            L.drawLayer { P in
                P.opacity = plannedOpacity
                for w in m.windows {
                    let a = ang(w.opens), c = ang(w.closes)
                    let line = l.arc(from: a, to: c, radius: l.windowRadius)
                    P.stroke(line, with: .color(p.zone.opacity(0.16)), style: StrokeStyle(lineWidth: 10 * u, lineCap: .round))
                    P.stroke(line, with: .color(p.lavender.opacity(0.75)), style: StrokeStyle(lineWidth: 3 * u, lineCap: .round))
                    if let turn = w.turns { P.stroke(l.arc(from: ang(turn), to: c, radius: l.windowRadius), with: .color(p.zone), style: StrokeStyle(lineWidth: 3 * u, lineCap: .round)) }
                }
                for n in m.plannedNaps {
                    let pill = l.pill(from: ang(n.start), to: ang(min(n.end, m.end)))
                    P.fill(pill, with: .color(p.lavender.opacity(0.13)))
                    P.stroke(pill, with: .color(p.lavender), style: dotted)
                }
                if let open = m.sleeps.last(where: { $0.end == nil }), let by = m.openSleepExpectedEnd {
                    let pill = l.pill(from: ang(open.start), to: ang(min(by, m.end)))
                    P.fill(pill, with: .color(p.lavender.opacity(0.10)))
                    P.stroke(pill, with: .color(p.lavender), style: dotted)
                }
            }
            // overdue: a warm amber arc on the window line from the overdue time to now, with a soft glow
            if let o = m.overrun {
                let line = l.arc(from: ang(o.lowerBound), to: ang(o.upperBound), radius: l.windowRadius)
                if ringStyle.glow > 0 {
                    L.drawLayer { G in
                        G.addFilter(.blur(radius: 3 * u))
                        G.stroke(line, with: .color(p.overdue.opacity(0.5 * ringStyle.glow)), style: StrokeStyle(lineWidth: 6 * u, lineCap: .round))
                    }
                }
                L.stroke(line, with: .color(p.overdue), style: StrokeStyle(lineWidth: (increasedContrast ? 4 : 3) * u, lineCap: .round))
            }
            // LUL-104: the stretch past the planned bedtime in the overdue tint, a tick across the track where bedtime was planned
            if let pb = m.pastBedtime {
                L.stroke(l.arc(from: ang(pb.lowerBound), to: ang(pb.upperBound), radius: l.radius), with: .color(p.overdue.opacity(increasedContrast ? 0.5 : 0.3)),
                         style: StrokeStyle(lineWidth: l.trackWidth, lineCap: .butt))
                var tick = Path(), a = ang(pb.lowerBound), half = l.trackWidth / 2
                tick.move(to: l.point(a, radius: l.radius - half)); tick.addLine(to: l.point(a, radius: l.radius + half))
                L.stroke(tick, with: .color(p.overdue), style: StrokeStyle(lineWidth: (increasedContrast ? 2.6 : 2) * u, lineCap: .round))
            }
            // 3, 4: past sleeps, and the open one whose round end touches the shading's edge: neon tubes
            let tubes: [(pill: Path, color: Color)] = Self.sleepTubes(model: m, layout: l).map { ($0.path, $0.isOpen ? p.napNow : p.nap) }
            Self.neonTubes(&L, tubes, backdrop: p.bg, glow: ringStyle.glow, u: u)
            // the running feed's arc, its round end at the shading's edge
            if let feed = Self.runningFeedPath(model: m, layout: l) { L.fill(feed, with: .color(p.mint.opacity(mintOpacity))) }
            // the badges are cut out, so what is behind the ring shows through them
            L.blendMode = .destinationOut
            for (c, r) in markerHoles { L.fill(Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r)), with: .color(.black)) }
            Self.applyEndpointDissolve(&L, layout: l, increasedContrast: increasedContrast, end: Self.dissolvesEnd(m))
        }

        // 10: a glyph badge for every feed and diaper, on top of the sleeps (mint feeds, peach diapers); badges that would touch are one "…"
        // marker in the colour of what it holds: mint, peach, or white (ink in light, the knob colour at night) when it mixes both
        let lw = (increasedContrast ? 2.2 : 1.6) * u
        let line = StrokeStyle(lineWidth: lw, lineCap: .round, lineJoin: .round)
        // the ghosts and badges are a layer of their own, cut at the horizon and dissolving into both ends like the arc: near the sun or the
        // moon they go behind it (HorizonWaveView's bodies are drawn over the ring), never under the water or over the endpoint times
        ctx.drawLayer { B in
            B.clip(to: Path(CGRect(x: 0, y: 0, width: l.boxSize.width, height: l.horizonY)))
            // predicted feeds first (the logged badges go over them): a ghost badge, never merged, with a dashed mint
            // outline, a 72% fill and its glyph at 60%; inside its window, or due now, a solid outline and a full glyph; the dream feed's has a moon.
            // Due it is sand; overdue the warm amber accent, with a soft halo
            for f in m.predictedFeeds {
                let c = l.point(.degrees(m.ghostDegrees(f, layout: l)), radius: l.radius)
                let r = l.badgeRadius - lw / 2
                let ghost = GhostStyle(f, now: m.now), prominent = ghost.prominent, tint = ghost.color(in: p)
                if ghost.halo {
                    let hr = l.badgeRadius + 3 * u
                    B.stroke(Path(ellipseIn: CGRect(x: c.x - hr, y: c.y - hr, width: 2 * hr, height: 2 * hr)), with: .color(tint.opacity(0.4)), lineWidth: 2 * u)
                }
                if wakeMerge.mergedPredictedFeedIDs.contains(f.id) {
                    // LUL-164: planned hollow feed badge absorbed a nearby night wake — draw thin sand outer ring
                    B.stroke(Path(ellipseIn: CGRect(x: c.x - wakeRingRadius, y: c.y - wakeRingRadius, width: 2 * wakeRingRadius, height: 2 * wakeRingRadius)),
                             with: .color(p.sand), lineWidth: wakeRingWidth)
                }
                B.fill(Path(ellipseIn: CGRect(x: c.x - l.badgeRadius, y: c.y - l.badgeRadius, width: 2 * l.badgeRadius, height: 2 * l.badgeRadius)), with: .color(p.bg.opacity(ringStyle.drawsNightBand ? 1.0 : 0.72)))
                B.stroke(Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r)), with: .color(tint),
                           style: prominent ? line : StrokeStyle(lineWidth: lw, lineCap: .round, dash: [2.6 * u, 2.6 * u]))
                let glyph = ghost.glyph == .drop ? RingGlyphs.drop(at: c, u: u) : RingGlyphs.bottle(at: c, u: u)
                B.stroke(glyph, with: .color(tint.opacity(prominent ? 1 : 0.6)), style: line)
                if ghost.moon {
                    // a dark rim so it reads over the track and the outline, then the moon in the night's lavender
                    let moon = RingGlyphs.moon(at: c, u: u, badgeRadius: l.badgeRadius)
                    B.stroke(moon, with: .color(p.bg), style: StrokeStyle(lineWidth: 2.4 * u, lineJoin: .round))
                    B.fill(moon, with: .color(p.lavender))
                }
            }
            for (idx, mk) in markers.enumerated() {
                let c = l.point(.degrees(mk.degrees), radius: l.radius)
                let r = l.badgeRadius - lw / 2
                let circle = Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r))
                if mk.ids == highlight {
                    // its popover is open: a sand ring around it
                    let hr = l.badgeRadius + 3 * u
                    B.stroke(Path(ellipseIn: CGRect(x: c.x - hr, y: c.y - hr, width: 2 * hr, height: 2 * hr)), with: .color(p.sand), lineWidth: 2 * u)
                } else if wakeMerge.mergedMarkerIndices.contains(idx) {
                    // LUL-164: feed badge absorbed a nearby night wake — draw thin sand outer ring
                    B.stroke(Path(ellipseIn: CGRect(x: c.x - wakeRingRadius, y: c.y - wakeRingRadius, width: 2 * wakeRingRadius, height: 2 * wakeRingRadius)),
                             with: .color(p.sand), lineWidth: wakeRingWidth)
                }
                if mk.isGroup {
                    // drawn like a badge: the dark disc (cut out), the tinted outline and three tinted dots, level whatever its angle on the ring
                    let color: Color = switch m.tint(of: mk) { case .feeds: p.mint; case .diapers: p.diaper; case .stirs: p.sand; case .mixed: p.mixedGroup }
                    let dotColor = ringStyle.fillsLoggedMarkers ? p.bg : color
                    if ringStyle.fillsLoggedMarkers {
                        B.fill(circle, with: .color(color))
                    } else {
                        B.stroke(circle, with: .color(color), style: line)
                    }
                    for dx in [-4.6, 0, 4.6] {
                        let d = CGFloat(dx) * u, dr = 1.7 * u
                        B.fill(Path(ellipseIn: CGRect(x: c.x + d - dr, y: c.y - dr, width: 2 * dr, height: 2 * dr)), with: .color(dotColor))
                    }
                    continue
                }
                guard let e = mk.ids.first.flatMap({ entryByID[$0] }) else { continue }
                // a settled stir: a lavender outline at 70% with a check; a stir: sand with two waves
                let color: Color = switch e.kind { case .bottle, .breast: p.mint; case .diaper: p.diaper; case .stir(_, let s): s == nil ? p.sand : p.lavender.opacity(0.7) }
                // LUL-111: in segmented night mode logged feeds & wakes draw as filled markers; planned feeds stay hollow.
                let glyphColor = ringStyle.fillsLoggedMarkers ? p.bg : color
                if ringStyle.fillsLoggedMarkers {
                    B.fill(circle, with: .color(color))
                } else {
                    B.stroke(circle, with: .color(color), style: line)
                }
                switch e.kind {
                case .bottle: B.stroke(RingGlyphs.bottle(at: c, u: u), with: .color(glyphColor), style: line)
                case .breast: B.stroke(RingGlyphs.drop(at: c, u: u), with: .color(glyphColor), style: line)
                case .diaper(let k):
                    let g = RingGlyphs.diaper(at: c, u: u, kind: k)
                    B.stroke(g.stroke, with: .color(glyphColor), style: line); B.fill(g.fill, with: .color(glyphColor))
                case .stir(_, let s):
                    B.stroke(s == nil ? RingGlyphs.stir(at: c, u: u) : RingGlyphs.check(at: c, u: u), with: .color(glyphColor), style: line)
                }
            }
            for d in wakeMerge.standaloneWakeDegrees {
                let c = l.point(.degrees(d), radius: l.radius), wr = l.wakeDotRadius
                B.fill(Path(ellipseIn: CGRect(x: c.x - wr, y: c.y - wr, width: 2 * wr, height: 2 * wr)), with: .color(p.sand))
            }
            Self.applyEndpointDissolve(&B, layout: l, increasedContrast: increasedContrast, end: Self.dissolvesEnd(m))
        }

        // labels follow the ring: turned to the tangent, flipped on the lower half; a planned time near a badge moves aside or is left out
        let fonts = l.labelFonts(typeSize: typeSize)
        for placed in m.placedLabels(layout: l, typeSize: typeSize) {
            let lab = placed.label
            let place = l.labelPlacement(at: .degrees(placed.degrees))
            var c2 = ctx
            if lab.style == .planned { c2.opacity = plannedOpacity }
            c2.translateBy(x: place.point.x, y: place.point.y)
            c2.rotate(by: place.rotation)
            let font = fonts.text(lab.style)
            let color = lab.style == .past ? p.faint : (lab.style == .open ? p.dim : p.lavender)
            c2.draw(Text(lab.text).font(font).monospacedDigit().foregroundColor(color), at: .zero, anchor: .center)
        }

        // 11, 12: the endpoint times, under the water at each end (the dawn and moon graphics are HorizonWaveView's); "~" marks an estimate
        for (a, at) in [(m.startAnchor, startA), (m.endAnchor, endA)] where drawsAnchorText(a) {
            let c = l.point(at, radius: l.radius)
            let x = at == startA ? max(c.x, 38 * u) : min(c.x, l.boxSize.width - 38 * u)
            let color = anchorColor(a, palette: p, increasedContrast: increasedContrast)
            ctx.draw(Text(a.text).font(Theme.ui(12.5 * u, weight: .semibold)).foregroundColor(color), at: CGPoint(x: x, y: l.timestampY), anchor: .top)
        }

        // Increase Contrast: a 2 pt tick across the track at the shading's edge, in the text colour (no knob either way)
        if ringStyle.drawsTick, let sh = m.shading {
            let a = Angle.degrees(sh.upperBound), half = l.trackWidth / 2 + 3 * u
            var tick = Path()
            tick.move(to: l.point(a, radius: l.radius - half)); tick.addLine(to: l.point(a, radius: l.radius + half))
            ctx.stroke(tick, with: .color(p.text), style: StrokeStyle(lineWidth: 2, lineCap: .round))
        }
    }
}

extension PlanningIndicator {
    /// A ring's light can show: its page is the one showing (`tabActive`) and the app is on screen.
    static func isVisible(tabActive: Bool, scene: ScenePhase) -> Bool { tabActive && scene != .background }
}

/// The planning light, in its own small canvas so the ring is not redrawn every frame; under Reduce Motion a still label instead.
struct PlanningLightView: View {
    let boxWidth: CGFloat
    let mode: PlanningIndicator.Mode
    var palette: RingPalette
    /// Holds the light still (the app is not active).
    var paused = false
    /// A still frame (for reference renders); nil runs the animation.
    var fixedProgress: Double?
    @State private var began = Date()

    /// Under Reduce Motion "Updating plan…" takes the horizon quote's place, centred under the water.
    static func labelPosition(layout l: DayRingLayout) -> CGPoint { CGPoint(x: l.center.x, y: l.quoteY + 7 * l.u) }

    static func draw(_ ctx: inout GraphicsContext, layout l: DayRingLayout, palette: RingPalette, progress: Double) {
        let span = PlanningLight.span(progress: progress)
        // one stroke along the track with a conic gradient: 0 at the light's tail, 30% in the middle, 0 at its head (no seams)
        let len = PlanningLight.lengthDegrees
        let clear = palette.lavender.opacity(0)
        let glow = palette.lavender.opacity(PlanningLight.peak)
        let stops: [SwiftUI.Gradient.Stop] = [
            SwiftUI.Gradient.Stop(color: clear, location: 0),
            SwiftUI.Gradient.Stop(color: glow, location: (len / 2) / 360),
            SwiftUI.Gradient.Stop(color: clear, location: len / 360),
            SwiftUI.Gradient.Stop(color: clear, location: 1),
        ]
        let gradient = SwiftUI.Gradient(stops: stops)
        // a light cut by the ring's start enters from there: its tail is the ring's start
        let tail = span.upperBound - len
        ctx.stroke(l.arc(from: .degrees(span.lowerBound), to: .degrees(span.upperBound), radius: l.radius),
                   with: GraphicsContext.Shading.conicGradient(gradient, center: l.center, angle: .degrees(tail)),
                   style: StrokeStyle(lineWidth: l.trackWidth, lineCap: .butt))
    }

    var body: some View {
        let l = DayRingLayout(boxWidth: boxWidth)
        switch mode {
        case .none: EmptyView()
        case .label:
            Text(PlanningIndicator.labelText).font(Theme.ui(13, weight: .medium)).foregroundStyle(palette.dim)
                .lineLimit(1).minimumScaleFactor(0.7).frame(maxWidth: l.quoteMaxWidth)
                .dynamicTypeSize(...Theme.ringTypeLimit)
                .position(Self.labelPosition(layout: l))
                .frame(width: l.boxSize.width, height: l.boxSize.height)
                .accessibilityIdentifier("updating")
        case .shimmer:
            Group {
                if let p = fixedProgress {
                    Canvas { ctx, _ in Self.draw(&ctx, layout: l, palette: palette, progress: p) }
                } else {
                    TimelineView(.animation(minimumInterval: nil, paused: paused)) { tl in
                        Canvas { ctx, _ in Self.draw(&ctx, layout: l, palette: palette, progress: PlanningIndicator.progress(at: tl.date, since: began)) }
                    }
                }
            }
            .frame(width: l.boxSize.width, height: l.boxSize.height)
            .allowsHitTesting(false)
            .accessibilityElement().accessibilityLabel(PlanningIndicator.labelText).accessibilityIdentifier("updating")
        }
    }
}

/// The centre of the ring: the label, the duration and the context pill (`DayRingChip`), in the dome's centre, at the mock's sizes (fractions
/// of the ring box's width). A long value falls back to a smaller size and then to its short form ("2h 49m").
struct DayRingCenter: View {
    let home: HomeModel
    let ring: DayRingModel
    let palette: RingPalette
    let now: Date
    let stale: Bool
    let metrics: RingMetrics
    var baby: BabyRef = .they
    var calendar: Calendar = .current

    /// The plan: the centre counts down to its next event within the hour.
    var plan: PlanDTO? = nil
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    /// LUL-140 P&D Dynamic Type Cap Policy:
    /// - Ring title, subtitle/elapsed line, and numerals cap at AX1 (`.accessibility1`) so they stay clear of the sky dome's zenith and horizon.
    /// - Context pill (`DayRingChip`) is NOT capped and scales freely up to AX5.
    /// Exact identifiers for Mac Studio's `performAccessibilityAudit(.all)` allowlist of intentionally AX1-capped nodes:
    /// `["ring.title", "ring.subtitle", "ring.elapsed", "ring.timer.number", "ring.timer.unit"]`.
    static let centerTypeLimit = DynamicTypeSize.accessibility1
    static let centerTextStyle: UIFont.TextStyle = .largeTitle
    /// LUL-139: the subtitle / elapsed line ("overdue by", "Awake for", "Put down within") must always stay subordinate to the main title.
    static let maxSubtitleToTitleRatio: CGFloat = 0.9
    static func titleDesignSize(side w: CGFloat) -> CGFloat { 0.054 * w }
    static func subtitleDesignSize(side w: CGFloat) -> CGFloat { 0.036 * w }
    static func renderedTitlePointSize(side w: CGFloat, dynamicTypeSize: DynamicTypeSize) -> CGFloat {
        titleDesignSize(side: w) * Self.centerScaleFactor(for: dynamicTypeSize)
    }
    static func renderedSubtitlePointSize(side w: CGFloat, dynamicTypeSize: DynamicTypeSize) -> CGFloat {
        subtitleDesignSize(side: w) * Self.centerScaleFactor(for: dynamicTypeSize)
    }
    static let cappedAccessibilityIdentifiers: [String] = [
        "ring.title", "ring.subtitle", "ring.elapsed", "ring.timer.number", "ring.timer.unit",
    ]
    static func centerScaleFactor(for dynamicTypeSize: DynamicTypeSize) -> CGFloat {
        let category = DayRingLayout.uiCategory(min(dynamicTypeSize, Self.centerTypeLimit))
        return UIFontMetrics(forTextStyle: Self.centerTextStyle)
            .scaledValue(for: 100, compatibleWith: UITraitCollection(preferredContentSizeCategory: category)) / 100
    }
    /// LUL-140: vertical breathing room for the scaled numerals so AX1 numerals never crowd the subtitle or uncapped context pill while still
    /// clearing the dome's zenith (`winTop`) and waterline (`horizonY`) across SE, 17 Pro, and iPad 13".
    static func timerFrameHeight(baseSize: CGFloat, dynamicTypeSize: DynamicTypeSize) -> CGFloat {
        let scale = Self.centerScaleFactor(for: dynamicTypeSize)
        return baseSize * 1.02 * (1 + (scale - 1) * 0.12)
    }
    /// LUL-140: opaque foreground (1.0) on overdue subtitle and duration units ("min"/"h") so Apple's live pixel contrast audit passes on day & night skies.
    static func subtitleOpacity(increasedContrast: Bool) -> Double { 1.0 }
    static func unitOpacity(increasedContrast: Bool) -> Double { 1.0 }

    var body: some View {
        let w = CGFloat(metrics.side)
        let centre = RingCentre(home: home, plan: plan, now: now, calendar: calendar, feeds: ring.predictedFeeds)
        let ic = contrast == .increased
        VStack(spacing: Self.spacing(showsElapsedWord: centre.showsElapsedWord, layout: metrics.layout)) {
            // the label (semibold, 5.4% of the box); a countdown or "Feed now" in the accent colour, so it reads at a glance. Overdue it is the
            // subject over a smaller "overdue by" ("Nap / overdue by / 45 min"), so the number is plainly how late. Kept inside the dome's
            // chord (46% of the box), wrapping early rather than touching the track
            let header = Self.displayHeader(for: centre.label), tint = Self.labelColor(centre.tone, palette: palette)
            VStack(spacing: 1.5 * metrics.layout.u) {
                Text(header.title).font(Theme.ui(Self.titleDesignSize(side: w), weight: .semibold, relativeTo: Self.centerTextStyle)).foregroundStyle(tint)
                    .lineLimit(2).multilineTextAlignment(.center).minimumScaleFactor(0.85)
                    .accessibilityIdentifier("ring.title")
                    .layoutProbe("stateTitle.text")
                if let sub = header.subtitle {
                    Text(sub).font(Theme.ui(Self.subtitleDesignSize(side: w), weight: .medium, relativeTo: Self.centerTextStyle))
                        .foregroundStyle(tint.opacity(Self.subtitleOpacity(increasedContrast: ic))).lineLimit(1)
                        .accessibilityIdentifier("ring.subtitle")
                        .layoutProbe("stateTitle.subtitle")
                }
            }
            .dynamicTypeSize(...Self.centerTypeLimit)
            .frame(maxWidth: Self.eyebrowMaxWidth(side: w))
            .accessibilityElement(children: .ignore).accessibilityAddTraits(.isStaticText)
            .accessibilityLabel(Self.titleLabel(centre, home: home)).accessibilityIdentifier("stateTitle")
            // the number is named when the title does not say what it counts: "Awake for" under "Nap now" (no down-by), "Put down within"
            // over its countdown, "Since last feed" under "Feed now" (LUL-70, LUL-132). Shares `centerTextStyle` with the title so it always
            // stays subordinate (<= 0.9x) across every Dynamic Type size (LUL-139).
            if centre.showsElapsedWord, let e = centre.elapsedLabel {
                Text(e).font(Theme.ui(Self.subtitleDesignSize(side: w), weight: .medium, relativeTo: Self.centerTextStyle)).foregroundStyle(palette.dim).lineLimit(1)
                    .dynamicTypeSize(...Self.centerTypeLimit)
                    .accessibilityIdentifier("ring.elapsed")
                    .accessibilityHidden(true)
                    .layoutProbe("stateElapsed")
            }
            if let seconds = centre.seconds {
                let parts = HomeModel.durationParts(seconds)
                // readable across the room: heavy (black with Increase Contrast) with fixed-width digits, 21% of the box, 16% for two parts
                let size = (parts.count > 1 ? 0.16 : 0.21) * w
                let ink = Self.timerColor(isOverdue: centre.isOverdue, palette: palette)
                ViewThatFits(in: .horizontal) {
                    Self.durationText(parts, size: size, color: ink, increasedContrast: ic).fixedSize()
                    Self.durationText(parts, size: size * 0.82, color: ink, increasedContrast: ic).fixedSize()
                    Self.durationText(HomeModel.durationCompactParts(seconds), size: size, color: ink, increasedContrast: ic).fixedSize()
                }
                .dynamicTypeSize(...Self.centerTypeLimit)
                .frame(height: Self.timerFrameHeight(baseSize: size, dynamicTypeSize: dynamicTypeSize))
                .accessibilityElement(children: .combine)
                .accessibilityLabel(centre.isCountdown || centre.isDue ? centre.spoken : HomeModel.durationText(seconds)).accessibilityIdentifier("stateTimer")
                .layoutProbe("stateTimer")
            } else {
                Text(HomeModel.firstLogLine(baby)).font(Theme.ui(16)).foregroundStyle(palette.dim).multilineTextAlignment(.center)
                    .accessibilityIdentifier("stateTimer")
                    .layoutProbe("stateTimer")
            }
            // the context pill, under the readout inside the dome (uncapped: scales freely with Dynamic Type up to AX5)
            DayRingChip(home: home, ring: ring, palette: palette, now: now, stale: stale, metrics: metrics, calendar: calendar, plan: plan)
        }
        .frame(width: metrics.innerWidth)
        // first for VoiceOver, taking no room: the time
        .overlay(alignment: .top) {
            Color.clear.frame(width: 1, height: 1)
                .accessibilityElement().accessibilityLabel(Self.summary(now: now, calendar: calendar))
                .accessibilityIdentifier("ringSummary").accessibilitySortPriority(1)
        }
    }

    /// The ring's summary for VoiceOver: the time, what the now knob used to show ("2:40 PM"). The centre's title, timer and chip read the
    /// rest, once.
    /// An overdue title as its subject and "overdue by" ("Dream feed overdue" → "Dream feed", "overdue by"; "Must wake" over "overdue by",
    /// LUL-70 #9); any other title as it is.
    static func displayHeader(for title: String) -> (title: String, subtitle: String?) {
        if title == "Must wake" { return (title, "overdue by") }
        let suffix = " overdue"
        guard title.lowercased().hasSuffix(suffix), title.count > suffix.count else { return (title, nil) }
        return (String(title.dropLast(suffix.count)), "overdue by")
    }
    /// The label's widest: 46% of the box, inside the dome's chord at its height.
    static func eyebrowMaxWidth(side w: CGFloat) -> CGFloat { 0.46 * w }

    /// Between the label, the readout and the pill: 5 u (4 u with the "Awake for" line), in ring units so a small ring stays compact.
    static func spacing(showsElapsedWord: Bool, layout l: DayRingLayout) -> CGFloat { (showsElapsedWord ? 4 : 5) * l.u }
    /// The readout's numerals: heavy, black with Increase Contrast.
    static func numeralWeight(increasedContrast: Bool) -> Font.Weight { increasedContrast ? .black : .heavy }
    /// Their units: semibold, bold with Increase Contrast.
    static func unitWeight(increasedContrast: Bool) -> Font.Weight { increasedContrast ? .bold : .semibold }

    static func summary(now: Date, calendar: Calendar) -> String { RingText.time(now, calendar: calendar) }

    /// What VoiceOver calls the title: the countdown's or "Feed now" label, else the state ("Asleep" while stirring, as the screen shows).
    static func titleLabel(_ c: RingCentre, home: HomeModel) -> String { c.isCountdown || c.isDue ? c.label : home.title }
    /// The window chip is read with the countdown ("Nap in 5 minutes, ideal time 2:55, down by 3:10"), and the elapsed pill with the
    /// centre ("Feed now. … Awake 35 minutes."): not a second time.
    static func chipHiddenFromVoiceOver(_ c: RingCentre) -> Bool { (c.isCountdown || c.isOverdue || c.chipIsElapsed) && c.chip != nil }

    /// The stopwatch's colour: the warm amber overdue accent while it counts how late it is, else the text.
    static func timerColor(isOverdue: Bool, palette: RingPalette) -> Color { isOverdue ? palette.overdue : palette.text }

    /// The label's colour: lavender counting down, sand when due, the warm amber accent overdue, else the text.
    static func labelColor(_ tone: RingCentre.Tone, palette: RingPalette) -> Color {
        switch tone {
        case .countdown: Theme.accent
        case .due: palette.sand
        case .overdue: palette.overdue
        case .normal: palette.text
        }
    }

    /// "18" and "min" smaller beside it: the number at the size (`numeralWeight`; fixed-width digits), its unit at 40% (`unitWeight`) and a
    /// little softer.
    static func durationText(_ parts: [(number: String, unit: String)], size: CGFloat, color: Color, increasedContrast: Bool = false) -> some View {
        // each number sits on one baseline with its unit, a gap between them and a wider one between the two parts
        HStack(alignment: .lastTextBaseline, spacing: 0.16 * size) {
            ForEach(Array(parts.enumerated()), id: \.offset) { _, p in
                HStack(alignment: .lastTextBaseline, spacing: 0.08 * size) {
                    Text(p.number).font(Theme.ui(size, weight: numeralWeight(increasedContrast: increasedContrast), relativeTo: Self.centerTextStyle).monospacedDigit())
                        .tracking(-0.02 * size)
                        .accessibilityIdentifier("ring.timer.number")
                    Text(p.unit).font(Theme.ui(size * 0.40, weight: unitWeight(increasedContrast: increasedContrast), relativeTo: Self.centerTextStyle))
                        .foregroundStyle(color)
                        .accessibilityIdentifier("ring.timer.unit")
                }
            }
        }
        .foregroundStyle(color)
    }
}

/// The context pill ("next nap about 3:35", "ideal 3:35 · down by 4:00", "was due 2:55 · awake 2h 52m"): inside the dome, under the readout
/// (part of `DayRingCenter`). With no pill it takes no room: the centre block is positioned by its middle, nothing outside depends on it.
struct DayRingChip: View {
    /// The chip's ink: the warm amber overdue accent, sand while the window is open or the plan is old, else the text.
    static func color(isOverdue: Bool, windowIsOpen: Bool, stale: Bool, palette: RingPalette) -> Color {
        isOverdue ? palette.overdue : (windowIsOpen || stale ? palette.sand : palette.text)
    }

    /// The pill's widest: 56% of the box, well inside the dome's chord at its height.
    static func maxWidth(side w: CGFloat) -> CGFloat { 0.56 * w }
    /// Its text: 3.5% of the box.
    static func fontSize(side w: CGFloat) -> CGFloat { 0.035 * w }

    /// The pill's icon name: drop for an overdue feed with a last-feed time (LUL-194) or segmented-night next feed,
    /// clock for other overdue states, sunrise at night, flag by day; nil for elapsed pills which carry their own glyph.
    static func systemImage(for centre: RingCentre, chip: String, isNight: Bool) -> String? {
        if centre.chipIsElapsed { return nil }
        if centre.chipShowsLastFeed { return "drop.fill" }
        if centre.isOverdue { return "clock" }
        if chip.hasPrefix("Next feed ~") { return "drop.fill" }
        return isNight ? "sunrise" : "flag"
    }

    /// Minimum scale factor allowed before the overdue-feed ring pill drops its secondary `"· awake/asleep …"` suffix.
    static let overdueFeedFullMinScale: CGFloat = 0.85

    /// LUL-194: deterministic text selection for the overdue-feed ring pill (`"fed 3h 40m ago · awake 56m"` vs `"fed 3h 40m ago"`).
    /// Accessibility text sizes (`AX1`–`AX5`) always use `short`. At non-accessibility sizes, keeps `full` whenever the compact icon + full text
    /// fits inside `maxWidth(side:)` at `>= 85%` scale, dropping cleanly to `short` when tighter (e.g. `XXXL`).
    static func overdueFeedPillText(full: String, short: String, side: CGFloat, dynamicTypeSize: DynamicTypeSize) -> String {
        guard !Theme.stacksRows(dynamicTypeSize) else { return short }
        let layout = DayRingLayout(boxWidth: side)
        let innerBudget = Self.maxWidth(side: side) - 2 * Self.padding(layout: layout).horizontal
        guard innerBudget > 0 else { return short }
        let category = DayRingLayout.uiCategory(dynamicTypeSize)
        let factor = UIFontMetrics(forTextStyle: DayRingCenter.centerTextStyle)
            .scaledValue(for: 100, compatibleWith: UITraitCollection(preferredContentSizeCategory: category)) / 100
        let scaledSize = Self.fontSize(side: side) * factor
        let descriptor = UIFontDescriptor(fontAttributes: [
            .family: "Inter",
            .traits: [UIFontDescriptor.TraitKey.weight: UIFont.Weight.medium],
        ])
        let inter = UIFont(descriptor: descriptor, size: scaledSize)
        let font = inter.familyName == "Inter" ? inter : UIFont.systemFont(ofSize: scaledSize, weight: .medium)
        let textWidth = (full as NSString).size(withAttributes: [.font: font]).width
        let measuredWidth = textWidth + scaledSize * 0.75 + 3.5
        return measuredWidth <= innerBudget / Self.overdueFeedFullMinScale ? full : short
    }

    /// The pill's words: with its icon, or (the elapsed pill) as it is, its short form when the full one does not fit on a line.
    @ViewBuilder static func pillLabel(_ text: String, short: String?, systemImage: String?, preferShort: Bool = false) -> some View {
        let shown = (preferShort ? short : nil) ?? text
        if let systemImage {
            Label(shown, systemImage: systemImage)
        } else if !preferShort, let short {
            ViewThatFits(in: .horizontal) {
                Text(text).fixedSize()
                Text(short)
            }
        } else {
            Text(shown)
        }
    }

    /// The pill's padding, in ring units (9 u by 4.5 u).
    static func padding(layout l: DayRingLayout) -> (horizontal: CGFloat, vertical: CGFloat) { (9 * l.u, 4.5 * l.u) }

    let home: HomeModel
    let ring: DayRingModel
    let palette: RingPalette
    let now: Date
    let stale: Bool
    let metrics: RingMetrics
    var calendar: Calendar = .current
    var plan: PlanDTO? = nil
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let w = CGFloat(metrics.side)
        let centre = RingCentre(home: home, plan: plan, now: now, calendar: calendar, feeds: ring.predictedFeeds)
        let chip = centre.hidesChip ? nil : (centre.chip ?? home.chip(now: now, calendar: calendar, approximate: stale, feeds: ring.predictedFeeds))
        let pad = Self.padding(layout: metrics.layout)
        let preferShort = Theme.stacksRows(dynamicTypeSize)
        Group {
            if let chip {
                // amber overdue, sand while the window is open or the plan is old; no outline. The elapsed pill ("☀ Awake 2h 05m", LUL-70)
                // and overdue feed pill ("fed 3h 40m ago · awake 56m", LUL-194) drop to their short form when tight or at accessibility sizes.
                let icon = Self.systemImage(for: centre, chip: chip, isNight: home.isNight)
                if centre.chipShowsLastFeed, let icon {
                    let displayText = centre.chipShort.map {
                        Self.overdueFeedPillText(full: chip, short: $0, side: w, dynamicTypeSize: dynamicTypeSize)
                    } ?? chip
                    let minScale: CGFloat = (centre.chipShort != nil && displayText == chip) ? Self.overdueFeedFullMinScale : 0.7
                    HStack(spacing: 3.5) {
                        Image(systemName: icon)
                            .imageScale(.small)
                        Text(displayText)
                    }
                    .font(Theme.ui(Self.fontSize(side: w), weight: .medium, relativeTo: DayRingCenter.centerTextStyle))
                    .foregroundStyle(Self.color(isOverdue: centre.isOverdue, windowIsOpen: ring.windowIsOpen, stale: stale, palette: palette))
                    .lineLimit(1).minimumScaleFactor(minScale)
                    .padding(.horizontal, pad.horizontal).padding(.vertical, pad.vertical)
                    .background(Capsule().fill(palette.chipBg))
                    .accessibilityElement(children: .ignore).accessibilityLabel(chip).accessibilityIdentifier("zoneChip")
                    .accessibilityHidden(DayRingCenter.chipHiddenFromVoiceOver(centre))
                    .layoutProbe("zoneChip")
                } else {
                    let chipShort = centre.chipIsElapsed ? centre.chipShort : nil
                    Self.pillLabel(chip, short: chipShort, systemImage: icon, preferShort: preferShort)
                        .font(Theme.ui(Self.fontSize(side: w), weight: .medium, relativeTo: DayRingCenter.centerTextStyle))
                        .foregroundStyle(Self.color(isOverdue: centre.isOverdue, windowIsOpen: ring.windowIsOpen, stale: stale, palette: palette))
                        .lineLimit(1).minimumScaleFactor(0.7)
                        .padding(.horizontal, pad.horizontal).padding(.vertical, pad.vertical)
                        .background(Capsule().fill(palette.chipBg))
                        .accessibilityElement(children: .ignore).accessibilityLabel(chip).accessibilityIdentifier("zoneChip")
                        .accessibilityHidden(DayRingCenter.chipHiddenFromVoiceOver(centre))
                        .layoutProbe("zoneChip")
                }
            }
        }
        .frame(maxWidth: Self.maxWidth(side: w))
    }
}
