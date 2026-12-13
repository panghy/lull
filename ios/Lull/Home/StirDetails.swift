import SwiftUI

/// What the parent saw when the baby stirred. The slugs are the app's own: the server takes up to 8 lower-case names
/// (`^[a-z][a-z0-9_]{0,31}$`) in the stir's `details` and keeps the level as it was.
enum StirDetail: String, CaseIterable, Identifiable {
    case crying, fussing, rolling
    case eyesOpen = "eyes_open"
    case babbling
    case hungryCues = "hungry_cues"

    static let maxCount = 8
    static let pattern = #"^[a-z][a-z0-9_]{0,31}$"#

    var id: String { rawValue }

    var label: String {
        switch self {
        case .crying: "Crying"
        case .fussing: "Fussing"
        case .rolling: "Rolling"
        case .eyesOpen: "Eyes open"
        case .babbling: "Babbling"
        case .hungryCues: "Hungry cues"
        }
    }

    /// The slugs to send, in the card's order, once each.
    static func slugs(_ picked: some Collection<StirDetail>) -> [String] {
        let set = Set(picked)
        return allCases.filter(set.contains).prefix(maxCount).map(\.rawValue)
    }

    /// "crying, eyes open": the details of a logged stir in plain words. A name this version does not know (a newer phone sent it)
    /// still reads as words.
    static func plainWords(_ value: JSONValue?) -> String {
        let slugs = (value?.arrayValue ?? []).compactMap(\.stringValue)
        return slugs.map { (StirDetail(rawValue: $0)?.label ?? $0.replacingOccurrences(of: "_", with: " ")).lowercased() }.joined(separator: ", ")
    }

    /// The stir's level (the server's `stirring`, `fussing`, `crying`): Crying sets crying, else Fussing sets fussing.
    static func level(for picked: some Collection<StirDetail>) -> String {
        if picked.contains(.crying) { return "crying" }
        if picked.contains(.fussing) { return "fussing" }
        return "stirring"
    }

    /// The details in plain words, without the one the level already says ("Crying · eyes open", not "Crying · crying, eyes open").
    static func plainWords(_ value: JSONValue?, level: String?) -> String {
        let rest = (value?.arrayValue ?? []).filter { $0.stringValue != level || level == "stirring" }
        return plainWords(.array(rest))
    }

    static func question(_ b: BabyRef) -> String { b.pronoun == .they ? "What are they doing?" : "What is \(b.subject) doing?" }
}

/// When a stir happened: from the sleep's start to now, or to its end when the wake was logged meanwhile (on another phone, while the
/// card was open). A parent can log one from 10 minutes ago, not before he fell asleep.
enum StirTime {
    static func clamp(_ t: Date, sleepStart: Date?, sleepEnd: Date? = nil, now: Date) -> Date {
        let capped = min(t, min(sleepEnd ?? now, now))
        guard let s = sleepStart else { return capped }
        return max(capped, min(s, now))
    }
}

/// Tapping Stirring opens this modal, the same as Feeding, Awake and Asleep: when (Now, −1, −5, +1, +5 or the wheel, from the sleep's
/// start to now), the signs (any of them), then Log stirring. Nothing is logged (and the plan does not run) until then.
struct StirDetailsSheet: View {
    @Bindable var store: AppStore
    /// The sleep that was open when the card opened.
    let sleepID: String?
    @Environment(\.dismiss) private var dismiss
    @State private var picked: Set<StirDetail> = []
    @State private var at: Date

    init(store: AppStore, sleepID: String?) {
        self.store = store; self.sleepID = sleepID
        _at = State(initialValue: store.now)
    }

    private var sleepStart: Date? { sleepID.flatMap { store.event(id: $0)?.start } }
    private var sleepEnd: Date? { sleepID.flatMap { store.event(id: $0)?.end } }
    /// The latest the time can go: now, or the wake if another phone logged it while the card is open.
    private var latest: Date { min(sleepEnd ?? store.now, store.now) }

    var body: some View {
        ActionCard(kind: "stir", eyebrow: ActionCard<EmptyView>.eyebrow("Stirring", at, calendar: store.calendar),
                   title: StirDetail.question(store.ref), titleID: "stir.question",
                   actionTitle: "Log stirring", actionID: "stir.log",
                   onAction: {
                       store.logStir(sleepID: sleepID, details: Array(picked), at: StirTime.clamp(at, sleepStart: sleepStart, sleepEnd: sleepEnd, now: store.now))
                       dismiss()
                   }) {
            VStack(alignment: .leading, spacing: 8) {
                TimeSelector(label: "When", date: $at, now: { latest }, earliest: sleepStart, id: "start", compact: true)
                FlowRow(spacing: 6) {
                    ForEach(StirDetail.allCases) { d in chip(d) }
                }
            }
        }
    }

    private func chip(_ d: StirDetail) -> some View {
        let on = picked.contains(d)
        return Button {
            Haptics.tap()
            if on { picked.remove(d) } else { picked.insert(d) }
        } label: {
            Text(d.label).font(Theme.ui(15, weight: .medium)).foregroundStyle(Theme.text)
                .padding(.horizontal, 14).frame(minHeight: 46)   // at least 44 pt on screen (the inset sheet draws slightly smaller)
                .background(Capsule().fill(on ? Theme.lavender.opacity(0.22) : Theme.card))
                .overlay(Capsule().stroke(on ? Theme.lavender : Theme.line, lineWidth: on ? 2 : 1))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
        .accessibilityIdentifier("stirDetail.\(d.rawValue)")
    }
}
