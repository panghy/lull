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

    var isHolding: Bool { pressedAt != nil }

    /// 0 → 1 over `holdDuration`; 0 at rest.
    func progress(at now: Date) -> Double {
        guard let pressedAt else { return 0 }
        return min(1, max(0, now.timeIntervalSince(pressedAt) / Self.holdDuration))
    }

    func showsHint(at now: Date) -> Bool { hintUntil.map { now < $0 } ?? false }

    /// The moment the hold completes, for scheduling the single completion tick.
    var completesAt: Date? { pressedAt?.addingTimeInterval(Self.holdDuration) }

    /// A finger lands. Ignored while dimmed (Always-On) or when a hold is already running.
    mutating func pressDown(at now: Date, dimmed: Bool) -> Outcome {
        guard !dimmed, pressedAt == nil else { return .none }
        pressedAt = now
        hintUntil = nil
        return .started
    }

    /// Time passes. Completes the hold once, when the full duration has elapsed.
    mutating func tick(at now: Date) -> Outcome {
        guard let pressedAt, now.timeIntervalSince(pressedAt) >= Self.holdDuration else { return .none }
        self.pressedAt = nil
        return .completed
    }

    /// The finger lifts. Before the full duration it cancels, resets, fires nothing and shows the "Hold 2s" cue.
    mutating func release(at now: Date) -> Outcome {
        guard pressedAt != nil else { return .none }
        let outcome = tick(at: now)
        if outcome == .completed { return .completed }
        pressedAt = nil
        hintUntil = now.addingTimeInterval(Self.hintDuration)
        return .none
    }

    /// The finger dragged off the capsule: cancels at once, no action, no cue.
    mutating func dragOff() { pressedAt = nil }

    /// The wrist dropped (Always-On): any hold in flight is cancelled and reset, the cue cleared.
    mutating func setDimmed(_ dimmed: Bool) {
        guard dimmed else { return }
        pressedAt = nil
        hintUntil = nil
    }

    /// Clears an expired cue.
    mutating func expireHint(at now: Date) {
        if let hintUntil, now >= hintUntil { self.hintUntil = nil }
    }
}
