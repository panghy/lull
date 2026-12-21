import SwiftUI

/// The Breast quick-pick. Idle: Left and Right, the side after the last feed highlighted, one tap starts the timer on it. While a feed runs:
/// its timer and side, a Switch to the other side, and Done.
struct BreastSheet: View {
    let store: WatchStore
    let close: () -> Void
    @Environment(\.isLuminanceReduced) private var systemDimmed
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Wrist down (LUL-53): the same ring as Now, in place of the card.
    private var dimmed: Bool {
        #if DEBUG
        if WatchDemo.forcesAOD { return true }
        #endif
        return systemDimmed
    }

    private var openFeed: EventDTO? {
        guard let id = store.nowState(at: store.clock()).openFeedId else { return nil }
        return store.snapshot.events.values.joined().first { $0.id == id && !$0.deleted }
    }

    var body: some View {
        ZStack {
            // TF45: wrist down the AOD screen sits in no scroll view of ours, so it keeps Now's full size and place (TF44 put it in one and
            // the ring came out small and low). P&D: if hiding the scroll bar ever costs ring geometry, the bar stays.
            if dimmed {
                TimelineView(.everyMinute) { context in WatchAODScreen(store: store, date: context.date) }
                    // the UI tests measure the sheet's own ring, never Now's behind the sheet
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier("breastAOD")
                    .transition(.opacity)
            } else {
                // wrist up only the card scrolls, in its own ScrollView
                ScrollView {
                    Group {
                        if let feed = openFeed { nursing(feed) } else { idle }
                    }
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier("breastCard")
                }
                .transition(.opacity)
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: WatchAODRing.crossFade), value: dimmed)
        .navigationTitle(dimmed ? "" : "Breast")
        // P&D should-fix: wrist down the sheet's close ✕ (in its navigation bar) stayed bright over the baby header; it goes. It was already
        // no hit target wrist down.
        .toolbar(dimmed ? .hidden : .automatic, for: .navigationBar)
        .scrollIndicators(dimmed ? .hidden : .automatic)
    }

    private var idle: some View {
        let suggested = WatchQuickLog.suggestedSide(events: store.activeBabyId.map { store.snapshot.liveEvents(for: $0) } ?? [])
        return VStack(spacing: 6) {
            ForEach(["left", "right"], id: \.self) { side in
                Button {
                    store.perform(.breastStart(side: side))
                    close()
                } label: {
                    VStack(spacing: 0) {
                        Text(side.capitalized).font(LullActivityFont.ui(20, .semibold))
                        if suggested == side { Text("Next side").font(LullActivityFont.ui(10.5, .medium)).foregroundStyle(LullPalette.onAccent.opacity(0.7)) }
                    }
                    .foregroundStyle(suggested == side ? LullPalette.onAccent : LullPalette.text)
                    .frame(maxWidth: .infinity, minHeight: 56)
                    .background(Capsule().fill(suggested == side ? LullPalette.sun : Color.white.opacity(0.14)))
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Start on the \(side) side\(suggested == side ? ", next side" : "")")
            }
        }
        .padding(.horizontal, 4)
    }

    private func nursing(_ feed: EventDTO) -> some View {
        let side = WatchQuickLog.currentSide(of: feed)
        let other = WatchQuickLog.otherSide(side ?? "left")
        return VStack(spacing: 6) {
            VStack(spacing: 0) {
                Text(timerInterval: feed.startAt...feed.startAt.addingTimeInterval(18 * 3600), countsDown: false)
                    .font(LullActivityFont.display(30, .bold, relativeTo: .title)).monospacedDigit().foregroundStyle(LullPalette.text)
                    .lineLimit(1).minimumScaleFactor(0.75)
                // LUL-53: the Now screen's words, the side through the allowlist
                Text(WatchNowState.validatedSide(side).map { "Feeding · \($0.capitalized)" } ?? "Feeding").font(LullActivityFont.ui(12, .medium)).foregroundStyle(LullPalette.dim)
            }
            Button {
                store.perform(.breastSwitch(to: other))
            } label: {
                Text("Switch → \(other == "left" ? "L" : "R")").font(LullActivityFont.ui(15, .semibold)).foregroundStyle(LullPalette.text)
                    .frame(maxWidth: .infinity, minHeight: 36)
                    .background(Capsule().fill(Color.white.opacity(0.14)))
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Switch to the \(other) side")
            Button {
                store.perform(.breastStop)
                close()
            } label: {
                Text("Done").font(LullActivityFont.ui(17, .semibold)).foregroundStyle(LullPalette.onAccent)
                    .frame(maxWidth: .infinity, minHeight: 40)
                    .background(Capsule().fill(LullPalette.mint))
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 4)
    }
}
