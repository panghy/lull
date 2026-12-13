import SwiftUI

// MARK: Sleeps on the ring: tap targets

extension DayRingModel {
    /// A target for every sleep pill (logged, the one in progress with its expected rest, planned) and, by day, the bedtime badge.
    func sleepTargets(layout l: DayRingLayout, calendar: Calendar) -> [RingTarget] {
        func arc(_ a: Date, _ b: Date) -> ClosedRange<Double> {
            let x = degrees(at: max(a, start)), y = degrees(at: min(b, end))
            return x...max(x, y)
        }
        func mid(_ r: ClosedRange<Double>) -> CGPoint { l.point(.degrees((r.lowerBound + r.upperBound) / 2), radius: l.radius) }
        var out: [RingTarget] = []
        let name = isNight ? "Sleep" : "Nap"
        for (i, s) in sleeps.enumerated() {
            if let e = s.end {
                let r = arc(s.start, e)
                out.append(RingTarget(id: "sleep-\(i)", action: .sleep(id: s.id, isOpen: false), center: mid(r), arc: r, degrees: r.lowerBound,
                                      label: "\(name) \(RingText.range(s.start, e, calendar: calendar))", hint: "Edits it", identifier: "ring.sleep"))
            } else {
                // the sleep in progress, and its dotted expected rest
                let r = arc(s.start, max(now, openSleepExpectedEnd ?? now))
                out.append(RingTarget(id: "sleep-\(i)", action: .sleep(id: s.id, isOpen: true), center: mid(r), arc: r, degrees: r.lowerBound,
                                      label: "Asleep since \(RingText.time(s.start, calendar: calendar))", hint: "Shows the wake window", identifier: "ring.sleepNow"))
            }
        }
        for (i, n) in plannedNaps.enumerated() {
            let r = arc(n.start, n.end)
            out.append(RingTarget(id: "planned-\(i)", action: .planned(rowID: n.id), center: mid(r), arc: r, degrees: r.lowerBound,
                                  label: "Planned nap about \(RingText.time(n.at, calendar: calendar))", hint: "Shows the plan for it", identifier: "ring.planned"))
        }
        if let bed = bedtimeRowID {
            out.append(RingTarget(id: "bedtime", action: .planned(rowID: bed), center: l.point(.degrees(DayRingGeometry.startDegrees + DayRingGeometry.sweep), radius: l.radius),
                                  degrees: DayRingGeometry.startDegrees + DayRingGeometry.sweep,
                                  label: "Bedtime about \(RingText.time(end, calendar: calendar))", hint: "Shows the plan for it", identifier: "ring.bedtime"))
        }
        return out
    }
}

// MARK: The cards

/// A line of a card: "Ideal put-down", "2:55 PM".
struct RingCardLine: Equatable { var label: String; var value: String }

/// A planned nap or bedtime, read only: the ideal put-down time, the put-down window, the expected length and the plan's reason.
struct PlannedSleepCard: Equatable {
    var rowID: String
    var isBedtime: Bool
    var title: String
    var lines: [RingCardLine]
    /// The plan row's own explanation, when it has one.
    var why: String?
    /// The message "Ask about this nap" starts Chat with: it names the nap and its times, and the parent writes the rest.
    var askText: String

    init?(row: PlanRow, calendar: Calendar) {
        guard row.isSleep else { return nil }
        let g = row.gradient
        let ideal = g?.idealDown ?? row.likely
        let from = g?.cueFrom ?? row.earliest, to = g?.mustDownBy ?? row.latest
        let length = g?.shouldWakeBy.map { $0.timeIntervalSince(ideal) }.flatMap { $0 > 0 ? HomeModel.durationText($0) : nil }
        rowID = row.id
        isBedtime = row.kind == PlanKind.bedtime
        title = isBedtime ? "Bedtime" : "Next nap"
        let at = RingText.time(ideal, calendar: calendar), window = RingText.range(from, to, calendar: calendar)
        lines = [RingCardLine(label: "Ideal put-down", value: at), RingCardLine(label: "Put-down window", value: window)]
            + (length.map { [RingCardLine(label: "Expected length", value: "about \($0)")] } ?? [])
        let why = row.why?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.why = why?.isEmpty == false ? why : nil
        askText = "About \(isBedtime ? "bedtime" : "the nap") at about \(at) (put down \(window)\(length.map { ", about \($0)" } ?? "")): "
    }
}

/// The sleep in progress: when it began, how long so far, the wake window, and the existing actions (wake up, edit the start).
struct CurrentSleepCard: Equatable {
    var sleepID: String
    var title: String
    var lines: [RingCardLine]
    var askText: String

    /// Nil when nothing is asleep. The wake window is the sleep's own row's; by night, for a later sleep of the night, the bedtime row's
    /// morning window (as the ring shows it).
    init?(home h: HomeModel, plan: PlanDTO?, now: Date, calendar: Calendar) {
        guard let s = h.openSleep else { return nil }
        let own = h.sleepRow?.gradient.flatMap { $0.shouldWakeBy != nil || $0.mustWakeBy != nil ? $0 : nil }
        let g = own ?? (h.isNight ? plan?.rows.last(where: { $0.kind == PlanKind.bedtime })?.gradient : nil)
        sleepID = s.id
        title = h.isNight ? "Asleep now" : "Nap now"
        let since = RingText.time(s.start, calendar: calendar)
        let should = g?.shouldWakeBy.map { RingText.time($0, calendar: calendar) }, must = g?.mustWakeBy.map { RingText.time($0, calendar: calendar) }
        lines = [RingCardLine(label: "Fell asleep", value: since), RingCardLine(label: "Asleep for", value: HomeModel.durationText(now.timeIntervalSince(s.start)))]
            + (should.map { [RingCardLine(label: "Should wake by", value: $0)] } ?? [])
            + (must.map { [RingCardLine(label: "Must wake by", value: $0)] } ?? [])
        let parts = ["asleep since \(since)"] + (should.map { ["should wake by \($0)"] } ?? []) + (must.map { ["must wake by \($0)"] } ?? [])
        askText = "About the \(h.isNight ? "night sleep" : "nap") now (\(parts.joined(separator: ", "))): "
    }
}

// MARK: The card sheet

/// A card from the ring, in a small sheet: the lines, the plan's reason, the actions and "Ask about this nap".
struct RingSleepCardSheet: View {
    enum Content { case current(CurrentSleepCard), planned(PlannedSleepCard) }
    let content: Content
    /// The sleep buttons wait while the plan for a sleep change is on its way.
    var sleepLocked = false
    var onWakeUp: () -> Void = {}
    var onEditStart: () -> Void = {}
    var onAsk: (String) -> Void
    @Environment(\.dismiss) private var dismiss

    private var title: String { switch content { case .current(let c): c.title; case .planned(let c): c.title } }
    private var lines: [RingCardLine] { switch content { case .current(let c): c.lines; case .planned(let c): c.lines } }
    private var askText: String { switch content { case .current(let c): c.askText; case .planned(let c): c.askText } }
    /// "Ask about this nap", "Ask about bedtime", "Ask about this sleep" (by night).
    private var askLabel: String {
        switch content {
        case .current(let c): c.title == "Asleep now" ? "Ask about this sleep" : "Ask about this nap"
        case .planned(let c): c.isBedtime ? "Ask about bedtime" : "Ask about this nap"
        }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 14) {
                    VStack(spacing: 0) {
                        ForEach(Array(lines.enumerated()), id: \.offset) { i, line in
                            if i > 0 { Divider().overlay(Theme.line) }
                            HStack {
                                Text(line.label).font(Theme.ui(15)).foregroundStyle(Theme.textDim)
                                Spacer()
                                Text(line.value).font(Theme.ui(16, weight: .semibold)).foregroundStyle(Theme.text).monospacedDigit()
                            }
                            .padding(.horizontal, 14).frame(minHeight: 48)
                            .accessibilityElement(children: .combine)
                        }
                    }
                    .background(RoundedRectangle(cornerRadius: 16).fill(Theme.card)).overlay(RoundedRectangle(cornerRadius: 16).stroke(Theme.line))
                    .accessibilityIdentifier("ringCard.lines")
                    if case .planned(let c) = content, let why = c.why {
                        Text(why).font(Theme.ui(15)).foregroundStyle(Theme.text).frame(maxWidth: .infinity, alignment: .leading)
                            .accessibilityIdentifier("ringCard.why")
                    }
                    if case .current = content {
                        HStack(spacing: 12) {
                            Button("Edit start") { onEditStart() }
                                .buttonStyle(BigButtonStyle(filled: false)).accessibilityIdentifier("ringCard.editStart")
                            Button("Wake up") { Haptics.tap(); onWakeUp() }
                                .buttonStyle(BigButtonStyle(tint: Theme.sun)).disabled(sleepLocked).opacity(sleepLocked ? 0.5 : 1)
                                .accessibilityIdentifier("ringCard.wakeUp")
                        }
                    }
                    Button { onAsk(askText) } label: { Label(askLabel, systemImage: "bubble.left") }
                        .font(Theme.ui(16, weight: .semibold)).foregroundStyle(Theme.lavender).frame(maxWidth: .infinity, minHeight: 44)
                        .accessibilityIdentifier("ringCard.ask")
                }
                .padding(20)
            }
            .background(Backdrop())
            .navigationTitle(title).navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() }.accessibilityIdentifier("ringCard.done") } }
        }
        .presentationDetents([.medium, .large])
        .accessibilityIdentifier("ringCard")
    }
}
