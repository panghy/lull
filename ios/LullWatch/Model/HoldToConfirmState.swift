import Foundation

/// The primary "Asleep" / "Woke up" pill asks for a 2-second press and hold, so a brush of the wrist never logs a sleep. Pure and
/// deterministic: every transition takes the time it happens at, so the whole machine is unit-tested without a clock or a view.
nonisolated struct HoldToConfirmState: Equatable, Sendable {
    /// How long the pill is held to confirm.
    static let holdDuration: TimeInterval = 2.0
    /// How long the inline "Hold 2s" cue stays after a quick tap.
    static let hintDuration: TimeInterval = 1.2
    static let hintText = "Hold 2s"

    /// What the caller does for a transition: the haptic to play, and (on `.completed`) the action to fire, exactly once.
    enum Outcome: Equatable, Sendable {
        case none
        /// Press down: `WKHapticType.start`.
        case started
        /// The 2 seconds elapsed: `WKHapticType.success`, then fire the action.
        case completed
    }

    private(set) var pressedAt: Date?
    private(set) var hintUntil: Date?
    /// A press is live, or ended just short of the end and may still be answered by `gesturePerformed`; cleared by a cancel, a confirm or an early end.
    private(set) var isArmed = false

    /// How close to the full duration an end still counts as the finished hold (no cue; `perform` follows or has just run).
    private static let endSlack: TimeInterval = 0.15
    /// How close an end may be for `gesturePerformed` to still be honoured (SwiftUI may report the end first).
    private static let performSlack: TimeInterval = 0.25

    var isHolding: Bool { pressedAt != nil }

    /// 0 → 1 over `holdDuration`; 0 at rest.
    func progress(at now: Date) -> Double {
        guard let pressedAt else { return 0 }
        return min(1, max(0, now.timeIntervalSince(pressedAt) / Self.holdDuration))
    }

    func showsHint(at now: Date) -> Bool { hintUntil.map { now < $0 } ?? false }

    /// A finger lands. Ignored while dimmed (Always-On) or when a hold is already running.
    mutating func press(at now: Date, dimmed: Bool) -> Outcome {
        guard !dimmed, pressedAt == nil else { return .none }
        pressedAt = now
        hintUntil = nil
        isArmed = true
        return .started
    }

    /// The press ended (SwiftUI's `onPressingChanged(false)`), for any reason: a lift, a drag off, the system. Callback-order independent: SwiftUI
    /// may call this just before `gesturePerformed` when the 2 seconds are up. Resets the progress; an early end shows "Hold 2s", a near-full one
    /// does not (and stays armed for the `perform` that follows).
    mutating func pressingEnded(at now: Date) {
        guard let pressedAt else { return }
        let elapsed = now.timeIntervalSince(pressedAt)
        self.pressedAt = nil
        if elapsed < Self.holdDuration - Self.endSlack { hintUntil = now.addingTimeInterval(Self.hintDuration) }
        if elapsed < Self.holdDuration - Self.performSlack { isArmed = false }
    }

    /// SwiftUI's own 2-second recognizer succeeded (`perform`): confirms exactly once per press, unless cancelled, dimmed or never pressed.
    mutating func gesturePerformed() -> Outcome {
        guard isArmed else { return .none }
        isArmed = false
        pressedAt = nil
        hintUntil = nil
        return .completed
    }

    /// The pill disappeared, the app left the foreground or the wrist dropped: whatever is in flight is cancelled, silently, and a stray
    /// `perform` is ignored.
    mutating func cancel() {
        isArmed = false
        pressedAt = nil
        hintUntil = nil
    }

    /// Clears an expired cue.
    mutating func expireHint(at now: Date) {
        if let hintUntil, now >= hintUntil { self.hintUntil = nil }
    }
}
