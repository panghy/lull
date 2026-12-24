import SwiftUI

/// Screen 3: every baby of the family, with how each one is doing. Only with two babies or more.
struct BabySwitcherSheet: View {
    let store: WatchStore
    let close: () -> Void

    var body: some View {
        List {
            ForEach(store.babies, id: \.id) { baby in
                Button {
                    store.selectBaby(baby.id)
                    close()
                } label: {
                    HStack(spacing: 8) {
                        LullBabyDot(index: baby.colorIndex ?? 0, size: 10)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(baby.name ?? "Baby").font(LullActivityFont.ui(16, .semibold)).lineLimit(1)
                            Text(summary(baby)).font(LullActivityFont.ui(12, .medium)).foregroundStyle(LullPalette.dim).lineLimit(1)
                        }
                        Spacer(minLength: 0)
                        if baby.id == store.activeBabyId { Image(systemName: "checkmark").font(.system(size: 12, weight: .bold)).foregroundStyle(LullPalette.mint) }
                    }
                    .privacySensitive()
                }
            }
        }
        .navigationTitle("Babies")
    }

    /// "Asleep 34m", "Nap in 20m", "Awake".
    private func summary(_ baby: BabyDTO) -> String {
        let now = store.clock()
        return WatchBabySummary.text(store.nowState(for: baby.id, at: now), now: now)
    }
}

nonisolated enum WatchBabySummary {
    /// "Bedtime" for the night's sleep, "Nap" for a day sleep.
    static func nextSleepWord(_ s: WatchNowState) -> String {
        s.isBedtime || s.phaseLabel.localizedCaseInsensitiveContains("bed") ? "Bedtime" : "Nap"
    }

    static func text(_ s: WatchNowState, now: Date) -> String {
        switch (s.mode, s.clock) {
        // countdowns round up (`WatchFmt.countdown`), elapsed times down (`WatchFmt.duration`), as on the phone (LUL-52)
        // a feed ("Feed in 35m", "Dream feed in 20m", "Feed overdue 20m") is not a sleep
        case (.awake, .countDown(let to)) where s.isFeedPhase: return "\(s.phaseLabel) \(WatchFmt.countdown(to.timeIntervalSince(now)))"
        case (.awake, .countUp(let from)) where s.isFeedPhase && s.isOverdue: return "\(s.phaseLabel) \(WatchFmt.duration(now.timeIntervalSince(from)))"
        // asleep: a countdown to the wake or the dream feed, an overdue count-up from it, else how long the baby has slept
        case (.asleep, .countDown(let to)): return "\(s.phaseLabel) \(WatchFmt.countdown(to.timeIntervalSince(now)))"
        case (.asleep, .countUp(let from)) where s.isOverdue: return "\(s.phaseLabel) \(WatchFmt.duration(now.timeIntervalSince(from)))"
        case (.asleep, .countUp(let from)):
            let start = (s.isFeedPhase && !s.isOverdue) ? (s.elapsedSince ?? from) : from
            return "Asleep \(WatchFmt.duration(now.timeIntervalSince(start)))"
        case (.nursing, .countUp(let from)): return "Feeding \(WatchFmt.duration(now.timeIntervalSince(from)))"
        case (.awake, .countDown(let to)): return "\(nextSleepWord(s)) in \(WatchFmt.countdown(to.timeIntervalSince(now)))"
        case (.awake, .countUp(let from)) where s.isOverdue: return "Overdue \(WatchFmt.duration(now.timeIntervalSince(from)))"
        default: return s.phaseLabel
        }
    }
}
