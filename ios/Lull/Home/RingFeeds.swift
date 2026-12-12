import SwiftUI

// MARK: Feeds on the ring: values and words

extension DayRingModel.Feed {
    init(event e: EventDTO) {
        self.init(id: e.id, at: e.start, end: e.end, isBottle: e.type == EventKind.bottle,
                  ml: (e.payload["takenMl"] ?? e.payload["offeredMl"])?.doubleValue)
    }
    /// A breast feed's length, when it has one.
    var minutes: Int? { isBottle ? nil : end.map { max(0, Int($0.timeIntervalSince(at) / 60)) }.flatMap { $0 > 0 ? $0 : nil } }
}

extension DayRingModel {
    /// The longest run of feeds one "…" marker stands for, first to last.
    static let maxFeedClusterMinutes = 45.0

    /// The feed marks for one size: a dot per feed, close ones merged, no marker over more than 45 minutes (see `DayRingLayout.feedMarkers`).
    func feedMarkers(layout l: DayRingLayout) -> [DayRingLayout.FeedMarker] {
        let cap = DayRingGeometry.sweep * Self.maxFeedClusterMinutes * 60 / max(1, end.timeIntervalSince(start))
        return l.feedMarkers(feeds.map { DayRingLayout.FeedPoint(id: $0.id, degrees: degrees(at: $0.at)) }, maxSpanDegrees: cap)
    }
}

/// What VoiceOver and the feeds sheet say about the feeds on the ring.
enum RingFeedText {
    static func time(_ d: Date, calendar: Calendar) -> String { RingText.time(d, calendar: calendar) }

    static func title(_ f: DayRingModel.Feed) -> String { f.isBottle ? "Bottle" : "Breast feed" }

    /// "120 ml" for a bottle, "15 min" for a breast feed; empty when it was not logged.
    static func detail(_ f: DayRingModel.Feed) -> String {
        if f.isBottle { return f.ml.map { "\(Int($0.rounded())) ml" } ?? "" }
        return f.minutes.map { "\($0) min" } ?? ""
    }

    /// "Bottle 120 ml at 2:15 PM", "Breast feed 15 min at 2:00 PM".
    static func label(_ f: DayRingModel.Feed, calendar: Calendar) -> String {
        let d = detail(f)
        return "\(title(f))\(d.isEmpty ? "" : " " + d) at \(time(f.at, calendar: calendar))"
    }

    /// "3 feeds, 2:05–2:40 PM": the day part is said once when both ends share it.
    static func clusterLabel(_ fs: [DayRingModel.Feed], calendar: Calendar) -> String {
        let times = fs.map(\.at).sorted()
        guard let a = times.first, let b = times.last else { return "No feeds" }
        return "\(fs.count) feeds, \(RingText.range(a, b, calendar: calendar))"
    }

    struct Row: Equatable { var time: String; var title: String; var detail: String }
    static func row(_ f: DayRingModel.Feed, calendar: Calendar) -> Row { Row(time: time(f.at, calendar: calendar), title: title(f), detail: detail(f)) }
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

/// Something on the ring that can be tapped: a feed's dot, a "…" marker, a badge (a point with a 44 pt area around it), or a sleep's pill
/// (an arc of the track, with 22 pt around it on every side).
struct RingTarget: Identifiable, Equatable {
    enum Action: Equatable {
        case feed(id: String)
        case feeds(ids: [String])
        /// A logged sleep: ended (its editor) or the one in progress (the "now" card).
        case sleep(id: String, isOpen: Bool)
        /// A planned nap or bedtime: a read-only card from its plan row.
        case planned(rowID: String)
    }
    var id: String
    var action: Action
    /// A point target's place, or the middle of an arc (where VoiceOver puts it).
    var center: CGPoint
    /// An arc target's angles; nil for a point.
    var arc: ClosedRange<Double>? = nil
    /// What VoiceOver reads: "Bottle 120 ml at 2:15 PM".
    var label: String
    var hint: String
    /// For UI tests; never shown.
    var identifier: String

    static let hitSize: CGFloat = 44
}

extension DayRingModel {
    /// The tap targets for one size: the sleeps, then what sits on top of them.
    func targets(layout l: DayRingLayout, calendar: Calendar) -> [RingTarget] { sleepTargets(layout: l, calendar: calendar) + feedTargets(layout: l, calendar: calendar) }

    func feedTargets(layout l: DayRingLayout, calendar: Calendar) -> [RingTarget] {
        let byID = Dictionary(feeds.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        return feedMarkers(layout: l).enumerated().compactMap { i, m in
            let fs = m.ids.compactMap { byID[$0] }
            guard let first = fs.first else { return nil }
            let c = l.point(.degrees(m.degrees), radius: l.radius)
            if m.isCluster {
                return RingTarget(id: "feeds-\(i)", action: .feeds(ids: m.ids), center: c, label: RingFeedText.clusterLabel(fs, calendar: calendar),
                                  hint: "Lists them", identifier: "ring.feeds")
            }
            return RingTarget(id: "feed-\(i)", action: .feed(id: first.id), center: c, label: RingFeedText.label(first, calendar: calendar),
                              hint: "Edits it", identifier: "ring.feed")
        }
    }

    /// The target a tap at `p` is for, or nil: a point target (a feed, a badge) whose 44 pt area holds it, the nearest first; else the
    /// nearest arc within 22 pt.
    static func target(at p: CGPoint, in ts: [RingTarget], layout l: DayRingLayout) -> RingTarget? {
        let reach = RingTarget.hitSize / 2
        func dist(_ t: RingTarget) -> CGFloat {
            guard let arc = t.arc else { return hypot(t.center.x - p.x, t.center.y - p.y) }
            // the nearest point of the arc: the tap's angle, held to the arc's ends (angles taken on the ring's 125...485 turn)
            var a = atan2(Double(p.y - l.center.y), Double(p.x - l.center.x)) * 180 / .pi
            while a < DayRingGeometry.startDegrees - 35 { a += 360 }
            while a >= DayRingGeometry.startDegrees + 325 { a -= 360 }
            let q = l.point(.degrees(min(max(a, arc.lowerBound), arc.upperBound)), radius: l.radius)
            return hypot(q.x - p.x, q.y - p.y)
        }
        let points = ts.filter { $0.arc == nil && dist($0) <= reach }
        if let best = points.min(by: { dist($0) < dist($1) }) { return best }
        return ts.filter { $0.arc != nil && dist($0) <= reach }.min { dist($0) < dist($1) }
    }
}

/// Invisible tap areas over the ring. Only the targets' own areas take a tap (the rest of the ring, the centre and the controls around
/// it are untouched); where two areas overlap the tap goes to the nearer target. Each target is also its own VoiceOver button.
struct DayRingHitLayer: View {
    let targets: [RingTarget]
    let layout: DayRingLayout
    var onTap: (RingTarget) -> Void

    var body: some View {
        let r = RingTarget.hitSize / 2
        let area = targets.reduce(into: Path()) { p, t in
            if let arc = t.arc {
                p.addPath(layout.arc(from: .degrees(arc.lowerBound), to: .degrees(arc.upperBound), radius: layout.radius)
                    .strokedPath(StrokeStyle(lineWidth: RingTarget.hitSize, lineCap: .round)))
            } else {
                p.addEllipse(in: CGRect(x: t.center.x - r, y: t.center.y - r, width: 2 * r, height: 2 * r))
            }
        }
        ZStack(alignment: .topLeading) {
            Color.clear
                .contentShape(area)
                .onTapGesture(coordinateSpace: .local) { p in
                    if let t = DayRingModel.target(at: p, in: targets, layout: layout) { Haptics.tap(); onTap(t) }
                }
                .accessibilityHidden(true)
            ForEach(targets) { t in
                Color.clear
                    .frame(width: RingTarget.hitSize, height: RingTarget.hitSize)
                    .contentShape(Circle())
                    .allowsHitTesting(false)
                    .accessibilityElement()
                    .accessibilityLabel(t.label).accessibilityHint(t.hint).accessibilityAddTraits(.isButton)
                    .accessibilityIdentifier(t.identifier)
                    .accessibilityAction { onTap(t) }
                    .position(t.center)
            }
        }
        .frame(width: layout.boxSize.width, height: layout.boxSize.height)
    }
}

// MARK: The feeds sheet

/// The feeds behind a "…" marker: time, type and amount or length, oldest first. A row opens that feed's editor.
struct RingFeedsSheet: View {
    @Bindable var store: AppStore
    let ids: [String]
    @Environment(\.dismiss) private var dismiss
    @State private var editing: EventDTO?

    private var events: [EventDTO] { store.events.filter { ids.contains($0.id) && !$0.deleted }.sorted { $0.start < $1.start } }

    var body: some View {
        NavigationStack {
            List(events) { e in
                let r = RingFeedText.row(DayRingModel.Feed(event: e), calendar: store.calendar)
                Button { editing = e } label: {
                    HStack(spacing: 12) {
                        Image(systemName: EventText.icon(e)).frame(width: 28).foregroundStyle(Theme.lavender)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(r.title).font(Theme.ui(16, weight: .medium))
                            if !r.detail.isEmpty { Text(r.detail).font(Theme.ui(13)).foregroundStyle(Theme.textDim) }
                        }
                        Spacer()
                        Text(r.time).font(Theme.ui(14)).foregroundStyle(Theme.textDim)
                    }
                }
                .foregroundStyle(Theme.text)
                .accessibilityElement(children: .combine)
                .accessibilityHint("Edits it")
                .accessibilityIdentifier("ringFeeds.row")
                .listRowBackground(Theme.card)
            }
            .scrollContentBackground(.hidden).background(Backdrop())
            .navigationTitle("Feeds").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() }.accessibilityIdentifier("ringFeeds.done") } }
            .sheet(item: $editing) { e in EventEditor(store: store, event: e).formSheet() }
            // every feed here was deleted: nothing left to list
            .onChange(of: events.isEmpty) { _, empty in if empty { dismiss() } }
        }
        .presentationDetents([.medium, .large])
        .accessibilityIdentifier("ringFeeds")
    }
}
