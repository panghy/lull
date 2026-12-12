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

/// Tapping Stirring opens this card first: pick any details, then Log stirring. Nothing is logged (and the plan does not run) until then.
struct StirDetailsSheet: View {
    @Bindable var store: AppStore
    /// The sleep that was open when the card opened.
    let sleepID: String?
    @Environment(\.dismiss) private var dismiss
    @State private var picked: Set<StirDetail> = []
    @State private var openedAt: Date

    init(store: AppStore, sleepID: String?) {
        self.store = store; self.sleepID = sleepID
        _openedAt = State(initialValue: store.now)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 6) {
                Text("STIRRING · \(Fmt.clock(openedAt, calendar: store.calendar))").font(Theme.ui(13, weight: .semibold)).tracking(0.8).foregroundStyle(Theme.textDim)
                Text(StirDetail.question(store.ref)).font(Theme.display(26, weight: .semibold)).foregroundStyle(Theme.text)
                    .accessibilityAddTraits(.isHeader).accessibilityIdentifier("stir.question")
                Text("Pick any. Nothing is logged until you tap Log.").font(Theme.ui(15)).foregroundStyle(Theme.textDim)
            }
            FlowRow(spacing: 10) {
                ForEach(StirDetail.allCases) { d in chip(d) }
            }
            Spacer(minLength: 0)
            HStack(spacing: 12) {
                Button("Cancel") { dismiss() }
                    .buttonStyle(BigButtonStyle(filled: false)).accessibilityIdentifier("stir.cancel")
                Button("Log stirring") {
                    Haptics.ok()
                    store.logStir(sleepID: sleepID, details: Array(picked), at: openedAt)   // the time the card shows
                    dismiss()
                }
                .buttonStyle(BigButtonStyle()).accessibilityIdentifier("stir.log")
            }
        }
        .padding(.horizontal, 20).padding(.top, 24).padding(.bottom, 12)
        .background(Backdrop())
        .presentationDetents([.height(370)])
        .presentationDragIndicator(.visible)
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
