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
