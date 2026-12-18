import SwiftUI
import WatchKit

/// The primary pill ("Asleep" / "Woke up"): a 2-second press and hold with a left-to-right fill. Resting, a solid capsule with dark ink; held, a
/// recessed tinted track that the solid fill sweeps across, the dark label masked to the fill so the ink stays readable at 0%, 50% and 100%.
/// A quick tap flashes "Hold 2s". Disabled while dimmed.
struct HoldToConfirmButton: View {
    let title: String
    let symbol: String
    let fill: Color
    let height: CGFloat
    let dimmed: Bool
    let onConfirm: () -> Void

    @Environment(\.scenePhase) private var scenePhase
    @State private var machine = HoldToConfirmState()
    @State private var hintClear: Task<Void, Never>?

    #if DEBUG
    /// Debug demo: freeze the look at a progress (`hold`) or on the cue (`holdhint`).
    private var demoProgress: Double? { WatchDemo.scenario == "hold" ? 0.5 : nil }
    private var demoHint: Bool { WatchDemo.scenario == "holdhint" }
    #else
    private var demoProgress: Double? { nil }
    private var demoHint: Bool { false }
    #endif

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: !machine.isHolding)) { context in
            let progress = demoProgress ?? machine.progress(at: context.date)
            let hint = demoHint || machine.showsHint(at: context.date)
            pill(progress: progress, hint: hint)
        }
        .frame(maxWidth: .infinity, minHeight: height, maxHeight: height)
        .opacity(dimmed ? 0.18 : 1)
        .onChange(of: dimmed) { _, now in if now { cancelHold() } }
        .onChange(of: scenePhase) { _, phase in if phase != .active { cancelHold() } }
        .onDisappear { cancelHold() }
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel(title)
        .accessibilityHint("Press and hold for 2 seconds")
        .accessibilityAction { if !dimmed { onConfirm() } }
    }

    private func pill(progress: Double, hint: Bool) -> some View {
        let holding = progress > 0
        return GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(holding ? fill.opacity(0.28) : fill)
                if holding { Capsule().strokeBorder(fill.opacity(0.7), lineWidth: 1.5) }
                // the solid progress, left to right
                Capsule().fill(fill).frame(width: geo.size.width * progress).clipShape(Capsule())
                    .frame(maxWidth: .infinity, alignment: .leading)
                // light ink on the recessed track, dark ink over the fill
                label(hint: hint).foregroundStyle(holding ? LullPalette.text : LullPalette.onAccent)
                    .frame(width: geo.size.width, height: geo.size.height)
                if holding {
                    label(hint: hint).foregroundStyle(LullPalette.onAccent)
                        .frame(width: geo.size.width, height: geo.size.height)
                        .frame(width: geo.size.width * progress, alignment: .leading)
                        .clipped()
                }
            }
            .clipShape(Capsule())
            .contentShape(Capsule())
            // the system owns the press: it ends it (pressing == false) for a lift, a drag past 24 pt, a vertical-page swipe, a sheet, anything
            .onLongPressGesture(minimumDuration: HoldToConfirmState.holdDuration, maximumDistance: 24, perform: complete,
                                onPressingChanged: { pressing in pressing ? press() : pressingEnded() })
        }
    }

    private func label(hint: Bool) -> some View {
        HStack(spacing: 6) {
            if !hint { Image(systemName: symbol).font(.system(size: 15, weight: .semibold)) }
            Text(hint ? HoldToConfirmState.hintText : title).font(LullActivityFont.ui(18, .semibold)).lineLimit(1)
        }
    }

    private func press() {
        guard machine.press(at: .now, dimmed: dimmed) == .started else { return }
        hintClear?.cancel()
        WKInterfaceDevice.current().play(.start)
    }

    /// SwiftUI's 2-second recognizer succeeded with the finger still down (it may report the press ending first): fires once.
    private func complete() {
        guard !dimmed, machine.gesturePerformed() == .completed else { return }
        hintClear?.cancel()
        WKInterfaceDevice.current().play(.success)
        onConfirm()
    }

    /// The press ended for any reason: reset; an early end flashes "Hold 2s".
    private func pressingEnded() {
        machine.pressingEnded(at: .now)
        guard machine.showsHint(at: .now) else { return }
        hintClear?.cancel()
        hintClear = Task { @MainActor in
            try? await Task.sleep(for: .seconds(HoldToConfirmState.hintDuration))
            guard !Task.isCancelled else { return }
            machine.expireHint(at: .now)
        }
    }

    /// The pill goes away, the app leaves the foreground or the wrist drops: whatever is in flight is cancelled, silently.
    private func cancelHold() {
        machine.cancel()
        hintClear?.cancel()
    }
}
