import SwiftUI

/// LUL-112: a sleep is still open and the parent started another (or another phone did). Still asleep cancels the new one; Woke earlier
/// ends the open one at a time the parent picks (default: the expected wake, capped at now) and starts the new one; Cancel does nothing.
/// A forgotten sleep (more than 2 h past the plan's latest wake) leads with Woke earlier.
struct OpenSleepSheet: View {
    @Bindable var store: AppStore
    let ask: OpenSleepAsk
    @Environment(\.dismiss) private var dismiss
    @State private var picking: Bool
    @State private var wake: Date
    @State private var failed = false

    init(store: AppStore, ask: OpenSleepAsk) {
        self.store = store; self.ask = ask
        _wake = State(initialValue: ask.defaultWake)
        _picking = State(initialValue: false)
    }

    /// Cancel is quiet, not faint: at least 4.5 : 1 in every tint (the night's dim text is about 4 : 1).
    static func cancelColor(_ p: TintPalette) -> Color { p.dim }

    private func stillAsleep() -> some View {
        Button { store.answerStillAsleep(); dismiss() } label: { Text("Still asleep").frame(maxWidth: .infinity) }
            .buttonStyle(BigButtonStyle(filled: !ask.isForgotten)).accessibilityIdentifier("open.still")
    }
    private func wokeEarlier() -> some View {
        Button { picking = true } label: { Text("Woke earlier").frame(maxWidth: .infinity) }
            .buttonStyle(BigButtonStyle(tint: Theme.sun, filled: ask.isForgotten)).accessibilityLabel("Woke earlier, choose a time")
            .accessibilityIdentifier("open.woke")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text(ask.title).font(Theme.display(24)).foregroundStyle(Theme.text).fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader).accessibilitySortPriority(10).accessibilityIdentifier("open.title")
            if picking {
                TimeSelector(label: "Woke up", date: $wake, now: { ask.latestAllowedWake }, earliest: ask.open.start, id: "wake")
                if failed { Text("That is before the sleep began.").font(Theme.ui(14)).foregroundStyle(Theme.sand) }
                Button {
                    Task { if await store.answerWokeEarlier(at: wake) == .saved { dismiss() } else { failed = true } }
                } label: { Text("Save and start sleep").frame(maxWidth: .infinity) }
                    .buttonStyle(BigButtonStyle(tint: Theme.sun)).accessibilityIdentifier("open.save")
            } else if ask.reopening {
                stillAsleep()
            } else if ask.isForgotten {
                wokeEarlier(); stillAsleep()
            } else {
                stillAsleep(); wokeEarlier()
            }
            Button("Cancel") { store.cancelOpenSleepAsk(); dismiss() }
                .font(Theme.ui(16)).foregroundStyle(Theme.textDim).frame(maxWidth: .infinity, minHeight: 44).accessibilityIdentifier("open.cancel")
        }
        .padding(20)
        .onDisappear { if store.openSleepAsk?.id == ask.id { store.openSleepAsk = nil } }
    }
}
