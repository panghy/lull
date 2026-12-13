import SwiftUI

// MARK: Predicted feeds (plan rows of kind "feed")

/// What the plan in force saw of the logged feeds: decided by the write, not the feed's start (a bottle logged late, backdated, is new to a
/// plan made before it was written).
struct FeedKnowledge: Equatable {
    /// Feeds this phone has not had answered yet (queued or being sent): no plan has seen them.
    var unsynced: Set<String> = []
    /// The revision each of this phone's answered writes produced: the plan saw it once its `logRev` reaches it.
    var writeRevs: [String: Int] = [:]

    /// Whether `plan` was made knowing `e`: its own write's revision against the plan's `logRev` when both are known, else (another phone's
    /// write, or after a relaunch) the write's clock against the plan's.
    func planSaw(_ e: EventDTO, plan: PlanDTO) -> Bool {
        if unsynced.contains(e.id) { return false }
        if let rev = writeRevs[e.id], let seen = plan.logRev { return rev <= seen }
        // the writer's clock against the server's: when that clock is behind, a late write can look known, but only until the re-plan
        return e.updatedAt <= plan.createdAt
    }
}

/// A feed the planner predicts: where its ghost goes on the ring, whether it is due now, and what Log it logs.
struct FeedPrediction: Equatable, Identifiable {
    enum Method: Equatable { case bottle, breast, unknown }
    var id: String
    var method: Method
    var earliest: Date
    var likely: Date
    var latest: Date
    var volume: VolumeRange?
    var why: String?
    /// Its time passed with nothing logged (the server's `dueNow`, or the app's own check between plans): "Feed now", shown at now.
    var isDueNow: Bool
    /// Where the ghost sits: the likely time, or now when it is due.
    var at: Date

    func isInWindow(now: Date) -> Bool { now >= earliest && now <= latest }
    /// Log it logs at the predicted time, or now when that is still ahead.
    func logTime(now: Date) -> Date { likely <= now ? likely : now }
    /// How long before its window an early feed still counts as that feed.
    static let earlyLead: TimeInterval = 60 * 60

    /// The amount to offer: the middle of the range, to 5 ml.
    var amountMl: Int? { volume.map { Int((($0.min + $0.max) / 2 / 5).rounded()) * 5 } }

    /// The predictions to show: feed rows no logged feed accounts for.
    /// - Each logged feed the plan did not see (`knowledge`) goes to one row: of the rows it can be (from an hour before their window), the one whose
    ///   likely time is nearest. A row takes one feed; a second feed for it (a top-up) covers nothing more. A coming row is hidden once it
    ///   has its feed.
    /// - A row whose likely time has passed (or the server marked `dueNow`) is due now ("Feed now", at now), awake or asleep (a night feed),
    ///   unless a feed the plan did not see started from an hour before its window: it was fed, early, late or as the next one.
    /// - `logged`: predictions this phone pressed Log it on (`loggedKey`), with the event logged: that row is covered while the event exists.
    /// At most one is due at a time.
    static func list(plan: PlanDTO?, events: [EventDTO], home: HomeModel, now: Date, logged: [String: String] = [:],
                     knowledge: FeedKnowledge = FeedKnowledge()) -> [FeedPrediction] {
        guard let plan else { return [] }
        var feeds = events.filter { ($0.type == EventKind.bottle || $0.type == EventKind.breast) && !$0.deleted && $0.start <= now }
            .sorted { $0.start < $1.start }
        let rows = plan.rows.filter { $0.kind == PlanKind.feed }.sorted { $0.likely < $1.likely }
        var taken = Set<String>()
        for r in rows {
            if let e = logged[loggedKey(r)], let i = feeds.firstIndex(where: { $0.id == e }) { feeds.remove(at: i); taken.insert(r.id) }
        }
        // only what the plan did not see: a feed it knew is already in its rows
        feeds = feeds.filter { !knowledge.planSaw($0, plan: plan) }
        let allFeeds = feeds
        for f in feeds {
            let rowsItCanBe = rows.filter { f.start >= $0.earliest.addingTimeInterval(-earlyLead) }
            if let nearest = rowsItCanBe.min(by: { abs($0.likely.timeIntervalSince(f.start)) < abs($1.likely.timeIntervalSince(f.start)) }) {
                taken.insert(nearest.id)
            }
        }
        var out: [FeedPrediction] = []
        for r in rows where !taken.contains(r.id) {
            let overdue = r.dueNow == true || r.likely <= now
            // fed since an hour before its window (a feed the plan did not see): superseded, never "Feed now" right after a feed
            if overdue, allFeeds.contains(where: { $0.start >= r.earliest.addingTimeInterval(-earlyLead) }) { continue }
            let method: Method = r.method == "bottle" ? .bottle : (r.method == "breast" ? .breast : .unknown)
            out.append(FeedPrediction(id: r.id, method: method, earliest: r.earliest, likely: r.likely, latest: r.latest, volume: r.volumeMl,
                                      why: r.why?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty, isDueNow: overdue, at: overdue ? now : r.likely))
        }
        // several overdue rows: only the latest is "now"
        let due = out.filter(\.isDueNow)
        if due.count > 1 { out.removeAll { $0.isDueNow && $0.id != due.last!.id } }
        return out
    }

    /// Log it is remembered for that feed: the row's id with its window, as the server reuses ids ("feed-1" is the next feed of each plan).
    static func loggedKey(_ r: PlanRow) -> String { "\(r.id)@\(Int(r.earliest.timeIntervalSince1970))" }
    static func loggedKey(_ p: FeedPrediction) -> String { "\(p.id)@\(Int(p.earliest.timeIntervalSince1970))" }
}

private extension String { var nilIfEmpty: String? { isEmpty ? nil : self } }

/// The card a ghost opens: "Predicted feed", "Bottle, in about 25 min", the window, the most likely time, the amount to offer (or the side
/// to start on), the planner's reason, and Not now / Log it.
struct PredictedFeedCard: Equatable {
    var kicker: String
    var title: String
    var lines: [RingCardLine]
    var why: String?
    var logLabel: String
    var voiceOver: String
    var isBottle: Bool

    init(prediction p: FeedPrediction, now: Date, suggestedSide: String?, calendar: Calendar) {
        let name: String = switch p.method { case .bottle: "Bottle"; case .breast: "Breast feed"; case .unknown: "Feed" }
        kicker = p.isDueNow ? "Feed now" : "Predicted feed"
        title = p.isDueNow ? "\(name), now" : "\(name), in about \(HomeModel.durationText(max(60, ceil(p.likely.timeIntervalSince(now) / 60) * 60)))"
        isBottle = p.method == .bottle || (p.method == .unknown && p.amountMl != nil)
        var lines = [RingCardLine(label: "Window", value: RingText.spacedRange(p.earliest, p.latest, calendar: calendar)),
                     RingCardLine(label: "Most likely", value: RingText.time(p.likely, calendar: calendar))]
        if isBottle, let ml = p.amountMl { lines.append(RingCardLine(label: "Offer", value: "about \(ml) ml")) }
        if p.method == .breast, let side = suggestedSide { lines.append(RingCardLine(label: "Start on", value: "the \(side) side")) }
        self.lines = lines
        why = p.why
        logLabel = isBottle ? "Log this bottle now" : (p.method == .breast ? "Start this breast feed" : "Log this feed now")
        let za = Fmt.zoneClock(p.earliest, calendar: calendar), zb = Fmt.zoneClock(p.latest, calendar: calendar)
        let between = "\(za.suffix == zb.suffix ? za.main : za.text) and \(zb.text)"
        let amount = isBottle ? p.amountMl.map { ", about \($0) millilitres" } ?? "" : ""
        voiceOver = p.isDueNow
            ? "Feed now: \(name.lowercased())\(amount), predicted for \(RingText.time(p.likely, calendar: calendar))"
            : "Predicted \(name.lowercased())\(amount), most likely \(RingText.time(p.likely, calendar: calendar)), between \(between)"
    }
}

extension AppStore {
    /// The predicted feeds for now, as the ring, the centre and the headline show them.
    var feedPredictions: [FeedPrediction] {
        FeedPrediction.list(plan: plan, events: events, home: home, now: now, logged: loggedPredictions, knowledge: feedKnowledge)
    }

    /// Log it: a predicted bottle is logged at its predicted time (or now, when that is still ahead), offered and taken both the amount
    /// to offer, in the milk used last, with Undo. Nil for a breast feed (the feed sheet opens instead: its sides and length are not known).
    @discardableResult
    func logPredicted(_ p: FeedPrediction) -> EventDTO? {
        let bottle = p.method == .bottle || (p.method == .unknown && p.amountMl != nil)
        guard bottle else { return nil }
        let ml = p.amountMl ?? prefs.lastMl
        let e = logBottle(ml: ml, milk: prefs.lastMilk, offered: ml, at: p.logTime(now: now))
        loggedPredictions[FeedPrediction.loggedKey(p)] = e.id   // its ghost goes, whatever time the bottle was logged at (and comes back on Undo)
        return e
    }
}

// MARK: The popover

/// A ghost's card, in a popover at the ghost (340 pt on the iPhone, 440 on the iPad): Not now and Log it.
struct PredictedFeedPopover: View {
    let card: PredictedFeedCard
    var width: CGFloat = 340
    var onLog: () -> Void
    var onClose: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(card.kicker.uppercased()).font(Theme.ui(12, weight: .semibold)).tracking(0.6).foregroundStyle(Theme.textDim)
                    .accessibilityLabel(card.kicker)
                Text(card.title).font(Theme.ui(19, weight: .semibold)).foregroundStyle(Theme.text).accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("predictedFeed.title")
            }
            VStack(spacing: 6) {
                ForEach(Array(card.lines.enumerated()), id: \.offset) { _, l in
                    HStack {
                        Text(l.label).font(Theme.ui(14)).foregroundStyle(Theme.textDim)
                        Spacer()
                        Text(l.value).font(Theme.ui(15, weight: .semibold)).foregroundStyle(Theme.text).monospacedDigit()
                    }
                    .accessibilityElement(children: .combine)
                }
            }
            if let why = card.why {
                Text(why).font(Theme.ui(14)).foregroundStyle(Theme.textDim).fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("predictedFeed.why")
            }
            HStack(spacing: 10) {
                Button("Not now") { onClose() }
                    .font(Theme.ui(15, weight: .semibold)).foregroundStyle(Theme.text)
                    .frame(maxWidth: .infinity, minHeight: 46).background(Capsule().fill(Theme.card))
                    .accessibilityIdentifier("predictedFeed.notNow")
                Button(action: onLog) { Text("Log it").font(Theme.ui(15, weight: .semibold)).frame(maxWidth: .infinity, minHeight: 46) }
                    .foregroundStyle(Theme.onAccent).background(Capsule().fill(Theme.accent))
                    .accessibilityLabel(card.logLabel).accessibilityIdentifier("predictedFeed.log")
            }
            .buttonStyle(.plain)
        }
        .padding(18)
        .frame(width: width)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("predictedFeed")
    }
}
