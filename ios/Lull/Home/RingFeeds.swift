import SwiftUI

// MARK: Feeds and diapers on the ring: values and words

extension DayRingModel.Feed {
    init(event e: EventDTO) {
        self.init(id: e.id, at: e.start, end: e.end, isBottle: e.type == EventKind.bottle,
                  ml: (e.payload["takenMl"] ?? e.payload["offeredMl"])?.doubleValue, milk: e.text("milk"),
                  sides: (e.payload["sides"]?.arrayValue ?? []).compactMap(\.stringValue))
    }
    /// A breast feed's length, when it has one.
    var minutes: Int? { isBottle ? nil : end.map { max(0, Int($0.timeIntervalSince(at) / 60)) }.flatMap { $0 > 0 ? $0 : nil } }
}

extension DayRingModel {
    /// One badge's worth: a bottle, a breast feed or a diaper, with what its words need.
    struct Entry: Equatable {
        enum Kind: Equatable {
            case bottle(ml: Double?, milk: String?)
            case breast(sides: [String], minutes: Int?)
            case diaper(DiaperKind)
            /// A stir: its signs (slugs) and when he was back asleep, if he was.
            case stir(details: [String], settledAt: Date?)
            var isFeed: Bool { switch self { case .bottle, .breast: true; case .diaper, .stir: false } }
            var isStir: Bool { if case .stir = self { return true }; return false }
        }
        var id: String
        var at: Date
        var kind: Kind

        init(feed f: Feed) {
            id = f.id; at = f.at
            kind = f.isBottle ? .bottle(ml: f.ml, milk: f.milk) : .breast(sides: f.sides, minutes: f.minutes)
        }
        init(diaper d: Diaper) { id = d.id; at = d.at; kind = .diaper(d.kind) }
        init(stir s: Stir) { id = s.id; at = s.at; kind = .stir(details: s.details, settledAt: s.settledAt) }
        /// From a logged event; nil for anything that is not a feed, a diaper or a stir. A stir is settled by the `events` given (see
        /// `StirSettle`): none, and it shows unsettled.
        init?(event e: EventDTO, events: [EventDTO] = [], now: Date = .distantFuture) {
            switch e.type {
            case EventKind.bottle, EventKind.breast: self.init(feed: Feed(event: e))
            case EventKind.diaper: self.init(diaper: Diaper(id: e.id, at: e.start, kind: DiaperKind(rawValue: e.text("kind") ?? "") ?? .wet))
            case EventKind.stir:
                self.init(stir: Stir(id: e.id, at: e.start, details: (e.payload["details"]?.arrayValue ?? []).compactMap(\.stringValue),
                                     settledAt: StirSettle.at(e, events: events, now: now)))
            default: return nil
            }
        }
    }

    /// Every feed (but the one running) and diaper on the ring, in time order.
    var entries: [Entry] { (feeds.map(Entry.init(feed:)) + diapers.map(Entry.init(diaper:)) + stirs.map(Entry.init(stir:))).sorted { $0.at < $1.at } }

    /// The markers for one size: a badge per entry, touching badges merged into "…" markers (see `DayRingLayout.markers`).
    func markers(layout l: DayRingLayout) -> [DayRingLayout.Marker] {
        l.markers(entries.map { DayRingLayout.MarkPoint(id: $0.id, degrees: degrees(at: $0.at)) })
    }

    /// The marker holding exactly these entries (the group whose popover is open), if it is still one.
    func marker(withIDs ids: [String]?, layout l: DayRingLayout) -> DayRingLayout.Marker? {
        guard let ids else { return nil }
        return markers(layout: l).first { $0.ids == ids }
    }

    /// What a "…" marker holds, and so its colour: mint for feeds, peach for diapers, white (ink, or the night knob colour) for both.
    /// Sand for stirs.
    enum GroupTint: Equatable { case feeds, diapers, stirs, mixed }
    func tint(of m: DayRingLayout.Marker) -> GroupTint {
        let kinds = Set(entries.filter { m.ids.contains($0.id) }.map { $0.kind.isFeed ? 0 : ($0.kind.isStir ? 2 : 1) })
        switch kinds { case [0]: return .feeds; case [1]: return .diapers; case [2]: return .stirs; default: return .mixed }
    }
}

/// What VoiceOver and the entries popover say about feeds and diapers on the ring.
enum RingEntryText {
    static func title(_ e: DayRingModel.Entry) -> String {
        switch e.kind { case .bottle: "Bottle"; case .breast: "Breast feed"; case .diaper: "Diaper"; case .stir: "Stirred" }
    }
    static func diaperWords(_ k: DayRingModel.DiaperKind) -> String { k == .both ? "wet and dirty" : k.rawValue }
    private static func milkWords(_ m: String?) -> String? { m.map { $0.replacingOccurrences(of: "_", with: " ") } }
    
    /// "Bottle, 60 millilitres, 2:12 PM", "Breast feed, left, 10:25 AM", "Diaper, wet and dirty, 2:16 PM".
    static func label(_ e: DayRingModel.Entry, calendar: Calendar, unit: VolumeUnit = .ml) -> String {
        if case .stir(_, let settled?) = e.kind {
            return "Stirred at \(RingText.time(e.at, calendar: calendar)), back asleep at \(RingText.time(settled, calendar: calendar))"
        }
        var parts = [title(e)]
        switch e.kind {
        case .bottle(let ml, _): if let ml { parts.append(unit.spoken(ml)) }
        case .breast(let sides, _): if !sides.isEmpty { parts.append(sides.joined(separator: " and ")) }
        case .diaper(let k): parts.append(diaperWords(k))
        case .stir: break
        }
        parts.append(RingText.time(e.at, calendar: calendar))
        if case .stir(let details, _) = e.kind, !details.isEmpty { parts.append(StirDetail.plainWords(.array(details.map { .string($0) }))) }
        return parts.joined(separator: ", ")
    }

    /// "a bottle and a diaper", "a bottle and 2 breast feeds": what a group holds, by kind.
    static func contents(_ es: [DayRingModel.Entry]) -> String {
        let counts: [(Int, String, String)] = [
            (es.filter { if case .bottle = $0.kind { return true }; return false }.count, "a bottle", "bottles"),
            (es.filter { if case .breast = $0.kind { return true }; return false }.count, "a breast feed", "breast feeds"),
            (es.filter { if case .diaper = $0.kind { return true }; return false }.count, "a diaper", "diapers"),
            (es.filter(\.kind.isStir).count, "a stir", "stirs"),
        ]
        let parts = counts.filter { $0.0 > 0 }.map { $0.0 == 1 ? $0.1 : "\($0.0) \($0.2)" }
        return parts.count < 2 ? parts.joined() : parts.dropLast().joined(separator: ", ") + " and " + parts.last!
    }

    /// "2 entries, 2:12 to 2:16 PM: a bottle and a diaper" (the day part said once when both ends share it).
    static func groupLabel(_ es: [DayRingModel.Entry], calendar: Calendar) -> String {
        let times = es.map(\.at).sorted()
        guard let a = times.first, let b = times.last else { return "No entries" }
        let za = Fmt.zoneClock(a, calendar: calendar), zb = Fmt.zoneClock(b, calendar: calendar)
        return "\(es.count) entries, \(za.suffix == zb.suffix ? za.main : za.text) to \(zb.text): \(contents(es))"
    }

    /// The popover's header: "3 entries · 11:42 PM – 11:58 PM".
    static func header(_ es: [DayRingModel.Entry], calendar: Calendar) -> String {
        let times = es.map(\.at).sorted()
        guard let a = times.first, let b = times.last else { return "No entries" }
        return "\(es.count) entries · \(RingText.time(a, calendar: calendar)) – \(RingText.time(b, calendar: calendar))"
    }

    struct Row: Equatable { var time: String; var title: String; var detail: String }
    /// "Bottle" "60 ml formula", "Breast feed" "left, 10 min", "Diaper" "wet and dirty"; nothing made up when it was not logged.
    static func row(_ e: DayRingModel.Entry, calendar: Calendar, unit: VolumeUnit = .ml) -> Row {
        let detail: String
        switch e.kind {
        case .bottle(let ml, let milk): detail = [ml.map { unit.format($0) }, milkWords(milk)].compactMap { $0 }.joined(separator: " ")
        case .breast(let sides, let minutes): detail = [sides.isEmpty ? nil : sides.joined(separator: " and "), minutes.map { "\($0) min" }].compactMap { $0 }.joined(separator: ", ")
        case .diaper(let k): detail = diaperWords(k)
        case .stir(let details, let settled):
            detail = settled.map { "back asleep at \(RingText.time($0, calendar: calendar))" }
                ?? StirDetail.plainWords(.array(details.map { .string($0) }))
        }
        return Row(time: RingText.time(e.at, calendar: calendar), title: title(e), detail: detail)
    }
}

// MARK: Tapping the ring

/// Times as the ring's words say them.
enum RingText {
    /// "2:15 PM", or "14:15" in 24-hour time.
    static func time(_ d: Date, calendar: Calendar) -> String { Fmt.zoneClock(d, calendar: calendar).text }
    /// "2:05–2:40 PM", "11:50 AM–12:10 PM": the day part is said once when both ends share it.
    static func range(_ a: Date, _ b: Date, calendar: Calendar) -> String {
        let za = Fmt.zoneClock(a, calendar: calendar), zb = Fmt.zoneClock(b, calendar: calendar)
        return "\(za.suffix == zb.suffix ? za.main : za.text)–\(zb.text)"
    }
}

/// Something on the ring that can be tapped: a feed or diaper badge, a "…" marker, the bedtime badge (a point with a 44 pt area around it), or a sleep's pill
/// (an arc of the track, with 22 pt around it on every side).
struct RingTarget: Identifiable, Equatable {
    enum Action: Equatable {
        /// One feed or diaper: its editor.
        case entry(id: String)
        /// A "…" marker: the popover listing its entries.
        case entries(ids: [String])
        /// A logged sleep: ended (its editor) or the one in progress (the "now" card).
        case sleep(id: String, isOpen: Bool)
        /// A planned nap or bedtime: a read-only card from its plan row.
        case planned(rowID: String)
        /// A predicted feed's ghost: its card, with Log it.
        case predicted(rowID: String)
        /// One stir: its card (when, its signs, Back asleep).
        case stir(id: String)
    }
    var id: String
    var action: Action
    /// A point target's place, or the middle of an arc (where VoiceOver puts it).
    var center: CGPoint
    /// An arc target's angles; nil for a point.
    var arc: ClosedRange<Double>? = nil
    /// Where it is on the ring, for VoiceOver's order (in time, with the sleeps).
    var degrees: Double = 0
    /// What VoiceOver reads: "Bottle, 60 millilitres, 2:12 PM".
    var label: String
    var hint: String
    /// For UI tests; never shown.
    var identifier: String
    /// Chronological tie-breaker when two targets clamp to the same anchor clearance angle.
    var sortTime: Date? = nil
    /// Whether finger taps land on this target (false for visually absorbed wakes that stay separate VoiceOver elements).
    var hitTestable: Bool = true

    static let hitSize: CGFloat = 44
    /// A feed, diaper or stir badge, or a "…" marker (the "Feeds, diapers and stirs" rotor's stops).
    var isEntry: Bool { switch action { case .entry, .entries, .predicted, .stir: true; default: false } }
}

extension DayRingModel {
    /// The tap targets for one size, in time order (VoiceOver reads them so, with the sleeps).
    func targets(layout l: DayRingLayout, calendar: Calendar, unit: VolumeUnit = .ml) -> [RingTarget] {
        (sleepTargets(layout: l, calendar: calendar)
         + nightWakeTargets(layout: l, calendar: calendar)
         + entryTargets(layout: l, calendar: calendar, unit: unit)
         + predictedTargets(layout: l, calendar: calendar))
            .sorted { a, b in
                if abs(a.degrees - b.degrees) < 1e-9, let ta = a.sortTime, let tb = b.sortTime, ta != tb {
                    return ta < tb
                }
                return a.degrees < b.degrees
            }
    }

    /// LUL-164: one VoiceOver element per logged night wake in segmented night mode, in chronological order.
    /// Absorbed wakes remain separate VoiceOver elements ("Woke 1:55 AM") even when their visual dot merges into a feed badge.
    func nightWakeTargets(layout l: DayRingLayout, calendar: Calendar) -> [RingTarget] {
        guard isNight && segmentedNight else { return [] }
        let merge = segmentedNightWakeMerge(layout: l)
        let lo = DayRingGeometry.startDegrees + l.badgeEndClearance
        let hi = DayRingGeometry.startDegrees + DayRingGeometry.sweep - l.badgeEndClearance
        return nightWakes.sorted { $0.at < $1.at }.map { w in
            let d = min(max(degrees(at: w.at), lo), hi)
            let absorbed = merge.absorbedWakeIDs.contains(w.id)
            return RingTarget(id: "wake-\(w.id)",
                              action: .sleep(id: w.id, isOpen: false),
                              center: l.point(.degrees(d), radius: l.radius),
                              degrees: d,
                              label: "Woke \(RingText.time(w.at, calendar: calendar))",
                              hint: "Edits it",
                              identifier: "ring.wake",
                              sortTime: w.at,
                              hitTestable: !absorbed)
        }
    }

    /// A ghost per predicted feed: "Predicted bottle, about 120 millilitres, most likely 2:40 PM, between 2:25 and 2:55 PM".
    func predictedTargets(layout l: DayRingLayout, calendar: Calendar) -> [RingTarget] {
        predictedFeeds.map { f in
            let d = ghostDegrees(f, layout: l)
            return RingTarget(id: "predicted-\(f.id)", action: .predicted(rowID: f.id), center: l.point(.degrees(d), radius: l.radius), degrees: d,
                              label: PredictedFeedCard(prediction: f, now: now, suggestedSide: nil, calendar: calendar).voiceOver,
                              hint: "Double-tap for details", identifier: "ring.predicted", sortTime: f.isDueNow ? now : f.at)
        }
    }

    func entryTargets(layout l: DayRingLayout, calendar: Calendar, unit: VolumeUnit = .ml) -> [RingTarget] {
        let byID = Dictionary(entries.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        return markers(layout: l).enumerated().compactMap { i, m in
            let es = m.ids.compactMap { byID[$0] }
            guard let first = es.first else { return nil }
            let c = l.point(.degrees(m.degrees), radius: l.radius)
            let avgTime = Date(timeIntervalSinceReferenceDate: es.map { $0.at.timeIntervalSinceReferenceDate }.reduce(0, +) / Double(es.count))
            if m.isGroup {
                return RingTarget(id: "entries-\(i)", action: .entries(ids: m.ids), center: c, degrees: m.degrees,
                                  label: RingEntryText.groupLabel(es, calendar: calendar), hint: "Double-tap to list them", identifier: "ring.entries", sortTime: avgTime)
            }
            if first.kind.isStir {
                return RingTarget(id: "entry-\(i)", action: .stir(id: first.id), center: c, degrees: m.degrees,
                                  label: RingEntryText.label(first, calendar: calendar, unit: unit), hint: "Double-tap for details", identifier: "ring.stir", sortTime: first.at)
            }
            return RingTarget(id: "entry-\(i)", action: .entry(id: first.id), center: c, degrees: m.degrees,
                              label: RingEntryText.label(first, calendar: calendar, unit: unit), hint: "Double-tap to edit", identifier: "ring.entry", sortTime: first.at)
        }
    }

    /// The target a tap at `p` is for, or nil: a point target (a feed, a badge) whose 44 pt area holds it, the nearest first; else the
    /// nearest arc within 22 pt.
    static func target(at p: CGPoint, in ts: [RingTarget], layout l: DayRingLayout) -> RingTarget? {
        let tappable = ts.filter(\.hitTestable)
        let reach = RingTarget.hitSize / 2
        func dist(_ t: RingTarget) -> CGFloat {
            guard let arc = t.arc else { return hypot(t.center.x - p.x, t.center.y - p.y) }
            // the nearest point of the arc: the tap's angle, held to the arc's ends (the open bottom split at 6 o'clock)
            var a = atan2(Double(p.y - l.center.y), Double(p.x - l.center.x)) * 180 / .pi
            while a < DayRingGeometry.startDegrees - DayRingLayout.halfGap { a += 360 }
            while a >= DayRingGeometry.startDegrees + DayRingGeometry.sweep + DayRingLayout.halfGap { a -= 360 }
            let q = l.point(.degrees(min(max(a, arc.lowerBound), arc.upperBound)), radius: l.radius)
            return hypot(q.x - p.x, q.y - p.y)
        }
        let points = tappable.filter { $0.arc == nil && dist($0) <= reach }
        if let best = points.min(by: { dist($0) < dist($1) }) { return best }
        return tappable.filter { $0.arc != nil && dist($0) <= reach }.min { dist($0) < dist($1) }
    }
}

/// Invisible tap areas over the ring. Only the targets' own areas take a tap (the rest of the ring, the centre and the controls around
/// it are untouched); where two areas overlap the tap goes to the nearer target. Each target is also its own VoiceOver button.
struct DayRingHitLayer: View {
    let targets: [RingTarget]
    let layout: DayRingLayout
    var onTap: (RingTarget) -> Void
    @Namespace private var rotor

    /// Where a tap counts: every target's 44 pt area, unioned (added as subpaths, a badge's circle on a pill's stroked arc winds the other
    /// way and cut a hole, so a feed on a sleep could not be tapped).
    static func area(targets: [RingTarget], layout: DayRingLayout) -> Path {
        let r = RingTarget.hitSize / 2
        return targets.filter(\.hitTestable).reduce(into: Path()) { p, t in
            let shape = t.arc.map {
                layout.arc(from: .degrees($0.lowerBound), to: .degrees($0.upperBound), radius: layout.radius)
                    .strokedPath(StrokeStyle(lineWidth: RingTarget.hitSize, lineCap: .round))
            } ?? Path(ellipseIn: CGRect(x: t.center.x - r, y: t.center.y - r, width: 2 * r, height: 2 * r))
            p = p.union(shape)
        }
    }

    var body: some View {
        let area = Self.area(targets: targets, layout: layout)
        ZStack(alignment: .topLeading) {
            Color.clear
                .contentShape(area)
                .onTapGesture(coordinateSpace: .local) { p in
                    if let t = DayRingModel.target(at: p, in: targets, layout: layout) { Haptics.tap(); onTap(t) }
                }
                .accessibilityHidden(true)
            ForEach(Array(targets.enumerated()), id: \.element.id) { idx, t in
                Color.clear
                    .frame(width: RingTarget.hitSize, height: RingTarget.hitSize)
                    .contentShape(Circle())
                    .allowsHitTesting(false)
                    .accessibilityElement()
                    .accessibilityLabel(t.label).accessibilityHint(t.hint).accessibilityAddTraits(.isButton)
                    .accessibilityIdentifier(t.identifier)
                    .accessibilitySortPriority(-Double(idx + 1))
                    .accessibilityAction { onTap(t) }
                    .accessibilityRotorEntry(id: t.id, in: rotor)
                    .position(t.center)
            }
        }
        .frame(width: layout.boxSize.width, height: layout.boxSize.height)
        // "Feeds, diapers and stirs": a rotor that steps through the badges and "…" markers only
        .accessibilityRotor("Feeds, diapers and stirs") {
            ForEach(targets.filter(\.isEntry)) { t in AccessibilityRotorEntry(Text(t.label), id: t.id, in: rotor) }
        }
    }
}

// MARK: The entries popover

/// A feed or diaper glyph in its badge colour, for a popover row (the ring's own glyphs, drawn small).
struct RingEntryGlyph: View {
    let kind: DayRingModel.Entry.Kind
    var palette: RingPalette = .day
    var size: CGFloat = 28
    /// The badge's circle round the glyph (off where the row draws its own, the Today feed).
    var outline = true
    var body: some View {
        Canvas { ctx, sz in
            let c = CGPoint(x: sz.width / 2, y: sz.height / 2), u = sz.width / 26
            let color: Color = switch kind { case .bottle, .breast: palette.mint; case .diaper: palette.diaper; case .stir(_, let settled): settled == nil ? palette.sand : palette.lavender.opacity(0.7) }
            let style = StrokeStyle(lineWidth: 1.6 * u, lineCap: .round, lineJoin: .round)
            if outline { ctx.stroke(Path(ellipseIn: CGRect(x: c.x - 12.2 * u, y: c.y - 12.2 * u, width: 24.4 * u, height: 24.4 * u)), with: .color(color), style: style) }
            switch kind {
            case .bottle: ctx.stroke(RingGlyphs.bottle(at: c, u: u), with: .color(color), style: style)
            case .breast: ctx.stroke(RingGlyphs.drop(at: c, u: u), with: .color(color), style: style)
            case .diaper(let k):
                let g = RingGlyphs.diaper(at: c, u: u, kind: k)
                ctx.stroke(g.stroke, with: .color(color), style: style); ctx.fill(g.fill, with: .color(color))
            case .stir(_, let settled):
                ctx.stroke(settled == nil ? RingGlyphs.stir(at: c, u: u) : RingGlyphs.check(at: c, u: u), with: .color(color), style: style)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// The entries behind a "…" marker, in a popover at the marker (a sheet nowhere): the header with their span, then one row per entry (time,
/// icon, kind and detail), oldest first. A row opens that entry's editor. No Add buttons. `width` lets the iPad make it larger.
struct RingEntriesPopover: View {
    @Bindable var store: AppStore
    let ids: [String]
    var width: CGFloat = 320
    var palette: RingPalette = .day
    /// Shown under the rows when one of them is a stir he can still settle from.
    var onBackAsleep: (() -> Void)? = nil
    var onOpen: (EventDTO) -> Void

    private var offersBackAsleep: Bool {
        events.contains { $0.type == EventKind.stir && (StirCard(stir: $0, events: store.events, now: store.now, calendar: store.calendar)?.offersBackAsleep ?? false) }
    }

    private var events: [EventDTO] { store.events.filter { ids.contains($0.id) && !$0.deleted }.sorted { $0.start < $1.start } }

    var body: some View {
        let rows = events.compactMap { e in DayRingModel.Entry(event: e, events: store.events, now: store.now).map { (e, $0) } }
        VStack(alignment: .leading, spacing: 0) {
            // small caps, as in the mock: "2 ENTRIES · 2:12 PM – 2:16 PM"; VoiceOver reads it in words
            let header = RingEntryText.header(rows.map(\.1), calendar: store.calendar)
            Text(header.uppercased())
                .font(Theme.ui(12, weight: .semibold)).tracking(0.6).foregroundStyle(Theme.textDim)
                .padding(.horizontal, 16).padding(.top, 14).padding(.bottom, 6)
                .accessibilityLabel(header)
                .accessibilityAddTraits(.isHeader).accessibilityIdentifier("ringEntries.header")
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(rows, id: \.0.id) { e, entry in
                        let r = RingEntryText.row(entry, calendar: store.calendar, unit: store.volumeUnit)
                        Button { onOpen(e) } label: {
                            // as in the mock: the time, the icon, the kind over the detail, a chevron
                            HStack(spacing: 12) {
                                Text(r.time).font(Theme.ui(14, weight: .medium)).foregroundStyle(Theme.textDim).monospacedDigit()
                                    .frame(minWidth: 64, alignment: .leading)
                                RingEntryGlyph(kind: entry.kind, palette: palette)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(r.title).font(Theme.ui(16, weight: .medium)).foregroundStyle(Theme.text)
                                    if !r.detail.isEmpty { Text(r.detail).font(Theme.ui(13)).foregroundStyle(Theme.textDim) }
                                    if let n = EventText.note(e) {
                                        Text(n).font(Theme.ui(13).italic()).foregroundStyle(Theme.text.opacity(0.85)).lineLimit(2)
                                            .accessibilityLabel("Note: \(n)")
                                    }
                                    if let by = store.loggedBy(e) { Text(by).font(Theme.ui(12)).foregroundStyle(Theme.textDim).accessibilityLabel(LoggedBy.spoken(by)) }
                                }
                                .fixedSize(horizontal: false, vertical: true)
                                Spacer(minLength: 8)
                                Image(systemName: "chevron.right").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.textDim)
                                    .accessibilityHidden(true)
                            }
                            .padding(.horizontal, 16).padding(.vertical, 6).frame(minHeight: 52).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityElement(children: .combine)
                        .accessibilityHint("Double-tap to edit")
                        .accessibilityIdentifier("ringEntries.row")
                    }
                }
                .padding(.bottom, 8)
                if let onBackAsleep, offersBackAsleep {
                    Button("Back asleep", action: onBackAsleep).buttonStyle(BigButtonStyle(height: 48))
                        .padding(.horizontal, 16).padding(.bottom, 14).accessibilityIdentifier("ringEntries.backAsleep")
                }
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .layoutProbe("ringEntries.content")
        .frame(width: width)
        .frame(maxHeight: 420)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("ringEntries")
    }
}
