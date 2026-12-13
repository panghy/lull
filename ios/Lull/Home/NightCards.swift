import SwiftUI

/// The quiet line under the status card at night: "Stirred at 1:20 AM" with Back asleep, or, awake late at night, "Awake since
/// 4:55 AM. Up for good?" with Up for the day. A thin divider above it.
struct NightLine: View {
    let text: String
    let icon: String
    let iconTint: Color
    let pill: String
    var pillIcon: String? = nil
    let pillID: String
    let action: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Rectangle().fill(Theme.line).frame(height: 0.5)
            // the pill beside the line, or under it when the line would not fit (an iPhone SE)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { label.fixedSize(); Spacer(minLength: 6); pillButton }
                VStack(alignment: .leading, spacing: 8) { label; pillButton }
            }
            .accessibilityElement(children: .contain)
        }
    }
}

extension NightLine {
    fileprivate var label: some View {
        HStack(spacing: 8) {
            Image(systemName: icon).font(.system(size: 13, weight: .semibold)).foregroundStyle(iconTint).accessibilityHidden(true)
            Text(text).font(Theme.ui(14)).foregroundStyle(Theme.textDim).accessibilityIdentifier("nightLine")
        }
    }
    fileprivate var pillButton: some View {
        Button(action: { Haptics.tap(); action() }) {
            HStack(spacing: 5) {
                if let pillIcon { Image(systemName: pillIcon).font(.system(size: 12, weight: .semibold)) }
                Text(pill).font(Theme.ui(14, weight: .semibold))
            }
            .padding(.horizontal, 12).frame(minHeight: 34)
        }
        .buttonStyle(.glass).foregroundStyle(Theme.text).fixedSize()
        .accessibilityIdentifier(pillID)
    }
}

/// Back asleep after a stir: the shared card with the time control ("Fell back asleep", not before the last stir, not after now).
struct BackAsleepSheet: View {
    @Bindable var store: AppStore
    @Environment(\.dismiss) private var dismiss
    @State private var at: Date
    private let lastStir: Date?

    init(store: AppStore) {
        self.store = store
        lastStir = StirLine.make(events: store.events, now: store.now, calendar: store.calendar)?.lastStir
        _at = State(initialValue: store.now)
    }

    var body: some View {
        let time = Fmt.zoneClock(at, calendar: store.calendar).text
        ActionCard(kind: "settled", eyebrow: ActionCard<EmptyView>.eyebrow("Back asleep", at, calendar: store.calendar), title: "Back asleep",
                   hint: lastStir.map { "Not before the last stir, \(Fmt.zoneClock($0, calendar: store.calendar).text)" },
                   actionTitle: "Back asleep · \(time)", actionID: "settled.log",
                   onAction: { store.logSettled(at: at); dismiss() }) {
            TimeSelector(label: "Fell back asleep", date: $at, now: { store.now }, earliest: lastStir, id: "start", compact: true)
        }
    }
}

/// Up for the day, while awake late at night: the shared card ("Up at", from the waking to now). It ends the night.
struct UpForTheDaySheet: View {
    @Bindable var store: AppStore
    @Environment(\.dismiss) private var dismiss
    @State private var at: Date
    private let since: Date?

    init(store: AppStore) {
        self.store = store
        since = store.home.sinceKnown ? store.home.since : nil
        _at = State(initialValue: store.now)
    }

    var body: some View {
        ActionCard(kind: "dayStart", eyebrow: ActionCard<EmptyView>.eyebrow("Up for the day", at, calendar: store.calendar),
                   title: UpText.title(store.ref), hint: UpText.hint,
                   actionTitle: "Up for the day", actionTint: Theme.sun, actionID: "dayStart.log",
                   onAction: { store.upForTheDay(at: at); dismiss() }) {
            TimeSelector(label: "Up at", date: $at, now: { store.now }, earliest: since, id: "start", compact: true)
        }
    }
}

enum UpText {
    static func title(_ b: BabyRef) -> String { b.pronoun == .they ? "Are they up for the day?" : "Is \(b.subject) up for the day?" }
    static let hint = "This ends the night. Lull plans the day from this time."
}

/// When a stir was settled: the first Back asleep at or after it, up to now, in the stir's own sleep. A settle naming a sleep
/// (`payload.sleepId`) counts only for that sleep; one without an id counts while the stir's sleep had not ended. So a Back asleep
/// in a later sleep never puts a check on an earlier stir.
enum StirSettle {
    /// The stir's sleep: the one it names, else the latest sleep it falls in.
    static func sleep(of s: EventDTO, in events: [EventDTO]) -> EventDTO? {
        let sleeps = events.filter { $0.type == EventKind.sleep && !$0.deleted }
        if let id = s.payload["sleepId"]?.stringValue?.lowercased(), let named = sleeps.first(where: { $0.id == id }) { return named }
        return sleeps.filter { $0.start <= s.start && ($0.end ?? .distantFuture) >= s.start }.max { $0.start < $1.start }
    }

    static func at(_ s: EventDTO, events: [EventDTO], now: Date) -> Date? {
        let sleep = sleep(of: s, in: events)
        let sleepID = sleep?.id ?? s.payload["sleepId"]?.stringValue?.lowercased()
        return events.filter { e in
            guard e.type == EventKind.settled, !e.deleted, e.start >= s.start, e.start <= now else { return false }
            if let id = e.payload["sleepId"]?.stringValue?.lowercased() { return id == sleepID }
            guard let sleep else { return false }
            return e.start <= (sleep.end ?? .distantFuture)
        }.map(\.start).min()
    }
}

/// A stir's card, from its badge on the ring: "Stirred", when (how long ago, how far into the sleep), its signs, whether he is still
/// counted as asleep, and Edit / Back asleep.
struct StirCard: Equatable {
    var stirID: String
    var title = "Stirred"
    /// "1:20 AM · 6 min ago · 1 h 15 min into the sleep"
    var subtitle: String
    var signs: [String]
    /// "Still counted as asleep", "Back asleep at 1:38 AM", "The sleep ended at 2:10 AM"
    var note: String
    /// In the open sleep and not settled yet: Back asleep is the main action.
    var offersBackAsleep: Bool

    init?(stir s: EventDTO, events: [EventDTO], now: Date, calendar: Calendar) {
        guard s.type == EventKind.stir else { return nil }
        stirID = s.id
        let sleep = StirSettle.sleep(of: s, in: events)
        let settled = StirSettle.at(s, events: events, now: now)
        var parts = [RingText.time(s.start, calendar: calendar), "\(Fmt.duration(now.timeIntervalSince(s.start))) ago"]
        if let sl = sleep { parts.append("\(Fmt.duration(s.start.timeIntervalSince(sl.start))) into the sleep") }
        subtitle = parts.joined(separator: " · ")
        signs = (s.payload["details"]?.arrayValue ?? []).compactMap(\.stringValue)
            .map { StirDetail(rawValue: $0)?.label ?? $0.replacingOccurrences(of: "_", with: " ").capitalized }
        if let settled { note = "Back asleep at \(RingText.time(settled, calendar: calendar))"; offersBackAsleep = false }
        else if let end = sleep?.end { note = "The sleep ended at \(RingText.time(end, calendar: calendar))"; offersBackAsleep = false }
        else { note = "Still counted as asleep"; offersBackAsleep = sleep != nil }
    }
}

/// The stir's popover at its badge (the marker style of the ring's other popovers).
struct StirPopover: View {
    let card: StirCard
    var width: CGFloat = 320
    let onEdit: () -> Void
    let onBackAsleep: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(card.title).font(Theme.display(22, weight: .semibold)).foregroundStyle(Theme.text).accessibilityIdentifier("stirCard.title")
            Text(card.subtitle).font(Theme.ui(14)).foregroundStyle(Theme.textDim).fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("stirCard.subtitle")
            if !card.signs.isEmpty {
                FlowRow(spacing: 6) {
                    ForEach(card.signs, id: \.self) { s in
                        Text(s).font(Theme.ui(14, weight: .medium)).foregroundStyle(Theme.text)
                            .padding(.horizontal, 12).frame(minHeight: 32).background(Capsule().fill(Theme.card))
                    }
                }
            }
            Label(card.note, systemImage: card.offersBackAsleep ? "moon.zzz" : "checkmark").font(Theme.ui(14)).foregroundStyle(Theme.textDim)
                .accessibilityIdentifier("stirCard.note")
            HStack(spacing: 10) {
                Button("Edit", action: onEdit).buttonStyle(BigButtonStyle(filled: false, height: 48)).accessibilityIdentifier("stirCard.edit")
                if card.offersBackAsleep {
                    Button("Back asleep", action: onBackAsleep).buttonStyle(BigButtonStyle(height: 48)).accessibilityIdentifier("stirCard.backAsleep")
                }
            }
        }
        .padding(16)
        .frame(width: width)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("stirCard")
    }
}
