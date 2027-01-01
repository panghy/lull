import Foundation

#if DEBUG
/// LUL-84: switches that make a UI test run faster without changing what it checks. They are read in debug builds only (a release
/// build passes no environment), on the mock server only, and each is off unless a test asks for it:
///
/// - LULL_UITEST_NO_ANIM=1: no UIKit or SwiftUI animation. A test reaches the same state without waiting out each transition.
/// - LULL_CHAT_STREAM_SPEED=N (2-10): the mock chat stream's waits divided by N. The slow server's 12 s of dots and a first wait the
///   test chose (LULL_CHAT_FIRST_TOKEN_MS) are left as they are.
/// - LULL_ONBOARDING_STEP=today: onboarding opens on the today step, for a test of that step's own controls.
/// - LULL_LA_READOUT=1: a hidden element ("liveActivityReadout") whose value is the Live Activities running and the last request's error.
///
/// Pure functions of the environment, so nonisolated (the app target is MainActor by default): LullTests calls them synchronously.
nonisolated enum UITestSwitches {
    static func animationsOff(_ env: [String: String], isMock: Bool) -> Bool {
        isMock && env["LULL_UITEST_NO_ANIM"] == "1"
    }

    nonisolated struct StreamTiming: Equatable {
        var delayMs: Int
        var firstDelayMs: Int
    }

    /// The mock stream's waits for a LULL_CHAT_STREAM mode: slow on purpose, since a UI test needs seconds to look at each stage. At
    /// speed 1 these are the waits the mock always had.
    static func streamTiming(mode: String, env: [String: String]) -> StreamTiming {
        let speed = env["LULL_CHAT_STREAM_SPEED"].flatMap { Int($0) }.map { min($0, 10) }.flatMap { $0 >= 1 ? $0 : nil } ?? 1
        if mode == "long" {
            // a reply several screens long, a paragraph at a time: its own waits (LULL_CHAT_FIRST_TOKEN_MS has never applied to it)
            return StreamTiming(delayMs: 700 / speed, firstDelayMs: 1500 / speed)
        }
        if mode == "longtokens" {
            // the long reply a word at a time (LUL-67, measuring the per-token cost): a fast model's pace
            return StreamTiming(delayMs: 20, firstDelayMs: 1500)
        }
        var t = StreamTiming(delayMs: 2500 / speed, firstDelayMs: mode == "slow" ? 12_000 : 4000 / speed)
        // LULL_CHAT_FIRST_TOKEN_MS: how long the dots show before the first words (as on a fast server, or a busy test machine)
        if let ms = env["LULL_CHAT_FIRST_TOKEN_MS"].flatMap({ Int($0) }) { t.firstDelayMs = ms }
        return t
    }

    /// Whether onboarding opens on the today step (the caller sets OnboardingModel's step, on the main actor).
    static func startsOnTodayStep(_ env: [String: String], isMock: Bool) -> Bool {
        isMock && env["LULL_ONBOARDING_STEP"] == "today"
    }

    static func liveActivityReadoutOn(_ env: [String: String], isMock: Bool) -> Bool {
        isMock && env["LULL_LA_READOUT"] == "1"
    }

    /// LUL-192: forces the mock StoreKit catalog to report intro-offer ineligible so UI & snapshot tests can exercise
    /// the non-trial paywall state deterministically (debug + mock only; zero Release impact).
    static func paywallIntroIneligible(_ env: [String: String], isMock: Bool) -> Bool {
        isMock && env["LULL_PAYWALL_INELIGIBLE"] == "1"
    }

    /// The readout's value: "running=N phases=a,b enabled=1 system=1 error=none". `enabled` is Lull's own switch, `system` iOS
    /// Settings' (either one off means no card); `error` is what ActivityKit said to the last request, if it refused it.
    static func liveActivityReadout(phases: [String], enabled: Bool, systemEnabled: Bool, error: String?) -> String {
        "running=\(phases.count) phases=\(phases.isEmpty ? "none" : phases.joined(separator: ",")) enabled=\(enabled ? 1 : 0) "
            + "system=\(systemEnabled ? 1 : 0) error=\(error ?? "none")"
    }
}
#endif
