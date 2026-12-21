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
    /// This instance of the sheet (a late onDisappear of an older one must not clear a newer one).
    @State private var token = UUID()
    @State private var failure: String?
    /// Save is in flight: a second tap must not write again.
    @State private var saving = false
    @State private var fitted: CGFloat = 340
    @Environment(\.dynamicTypeSize) private var typeSize

    init(store: AppStore, ask: OpenSleepAsk) {
        self.store = store; self.ask = ask
        _wake = State(initialValue: ask.defaultWake)
        _picking = State(initialValue: ask.isStale)   // a stale sleep goes straight to the one question
    }

    /// Cancel is quiet, not faint: at least 4.5 : 1 in every tint (the night's dim text is about 4 : 1).
    static func cancelColor(_ p: TintPalette) -> Color { p.text }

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
        // At the accessibility sizes the stale question (title, subline, picker, Save, Cancel) is taller than the screen: it scrolls
        // The lifecycle handlers sit on a container that stays when the layout changes (crossing the accessibility-size boundary swaps the
        // branch): on the branches themselves, onDisappear would fire and clear the store's ask under the open sheet. (A ZStack, not a
        // Group: a Group hands its modifiers to each branch.)
        ZStack {
            if Theme.stacksRows(typeSize) { ScrollView { content } } else { content }
        }
        .presentationDetents(Theme.stacksRows(typeSize) ? [.large] : [.height(min(max(fitted + 24, 260), 600)), .large])
        .onAppear { store.openSleepSheetAppeared(askID: ask.id, token: token) }
        .onDisappear { store.openSleepSheetDisappeared(askID: ask.id, token: token) }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text(ask.title).font(Theme.display(24)).foregroundStyle(Theme.text).fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader).accessibilitySortPriority(10).accessibilityIdentifier("open.title")
            if ask.isStale {
                Text(ask.staleSubline).font(Theme.ui(17)).foregroundStyle(Theme.text).accessibilityIdentifier("open.subline")
            }
            if picking {
                TimeSelector(label: "Woke up", date: $wake, now: { ask.latestAllowedWake }, earliest: ask.earliestWake, reference: { ask.now }, id: "wake")
                if let failure { Text(failure).font(Theme.ui(14)).foregroundStyle(Theme.sand).accessibilityIdentifier("open.failure") }
                Button {
                    guard !saving else { return }
                    saving = true
                    Task {
                        switch await store.answerWokeEarlier(ask, at: wake) {
                        case .saved: dismiss()
                        case .beforeStart: failure = "That is before the sleep began."; saving = false
                        case .unreachable: failure = "Couldn't reach Lull. Try again."; saving = false
                        }
                    }
                } label: { Text("Save and start sleep").frame(maxWidth: .infinity) }
                    .buttonStyle(BigButtonStyle(tint: Theme.sun)).disabled(saving).accessibilityIdentifier("open.save")
            } else if !ask.canWakeEarlier {
                stillAsleep()   // a re-open, or nothing can be picked (the open sleep is under a minute old)
            } else if ask.isForgotten {
                wokeEarlier(); stillAsleep()
            } else {
                stillAsleep(); wokeEarlier()
            }
            Button("Cancel") { store.cancelOpenSleepAsk(); dismiss() }
                .font(Theme.ui(16)).foregroundStyle(Self.cancelColor(TintState.shared.palette)).frame(maxWidth: .infinity, minHeight: 44).accessibilityIdentifier("open.cancel")
        }
        .padding(20)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { fitted = $0 }
    }
}

extension OpenSleepAsk {
    /// The picker's rules: capped at the new sleep's start, counting the day and the "ago" line from now.
    func wakeSelection(_ value: Date, calendar: Calendar = .current, locale: Locale = .current) -> TimeSelection {
        TimeSelection(value: value, now: latestAllowedWake, earliest: earliestWake, calendar: calendar, locale: locale, reference: now)
    }
}
