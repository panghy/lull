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

/// When a stir happened: from the sleep's start to now (a parent can log one from 10 minutes ago, not before he fell asleep).
enum StirTime {
    static func clamp(_ t: Date, sleepStart: Date?, now: Date) -> Date {
        let capped = min(t, now)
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

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    TimeSelector(label: "When", date: $at, now: { store.now }, earliest: sleepStart, id: "start")
                    VStack(alignment: .leading, spacing: 4) {
                        Text(StirDetail.question(store.ref)).font(Theme.display(24, weight: .semibold)).foregroundStyle(Theme.text)
                            .accessibilityAddTraits(.isHeader).accessibilityIdentifier("stir.question")
                        Text("Pick any. Nothing is logged until you tap Log.").font(Theme.ui(15)).foregroundStyle(Theme.textDim)
                    }
                    FlowRow(spacing: 10) {
                        ForEach(StirDetail.allCases) { d in chip(d) }
                    }
                }
                .padding(20)
            }
            .safeAreaBar(edge: .bottom) {
                BigAction(title: "Log stirring", tint: Theme.lavender, id: "stir.log") {
                    Haptics.ok()
                    store.logStir(sleepID: sleepID, details: Array(picked), at: StirTime.clamp(at, sleepStart: sleepStart, now: store.now))
                    dismiss()
                }
                .padding(.horizontal, 20).padding(.bottom, 12)
            }
            .navigationTitle("Stirring").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.accessibilityIdentifier("stir.cancel") } }
        }
        .presentationDetents([.large])
    }

    private func chip(_ d: StirDetail) -> some View {
        let on = picked.contains(d)
        return Button {
            Haptics.tap()
            if on { picked.remove(d) } else { picked.insert(d) }
        } label: {
            Text(d.label).font(Theme.ui(16, weight: .medium)).foregroundStyle(Theme.text)
                .padding(.horizontal, 16).frame(minHeight: 46)
                .background(Capsule().fill(on ? Theme.lavender.opacity(0.22) : Theme.card))
                .overlay(Capsule().stroke(on ? Theme.lavender : Theme.line, lineWidth: on ? 2 : 1))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
        .accessibilityIdentifier("stirDetail.\(d.rawValue)")
    }
}
