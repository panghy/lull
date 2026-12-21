import Foundation

/// LUL-112: starting a sleep while one is open asks instead (STUB: the tests come first).
enum LullCaps {
    static let header = "X-Lull-Caps"
    static let openSleepAsk = "open-sleep-ask"
}

/// The open sleep, as the server's 409 `open_sleep` answer gives it.
nonisolated struct OpenSleepInfo: Codable, Equatable {
    nonisolated struct StartedBy: Codable, Equatable { var memberId: String; var name: String? }
    var id: String
    var start: Date
    var isNight: Bool
    var expectedWakeAt: Date?
    var startedBy: StartedBy?
}

/// What the sheet asks, and what it allows.
struct OpenSleepAsk: Equatable, Identifiable {
    var open: OpenSleepInfo
    var newStart: Date
    var location: String
    var now: Date
    var baby: BabyRef
    /// The latest wake the plan allowed for the open sleep, if it said.
    var latestWake: Date?
    var id: String { open.id }

    var title: String { "" }
    var isForgotten: Bool { false }
    var defaultWake: Date { now }
    var latestAllowedWake: Date { now }
    func clamped(_ t: Date) -> Date { t }
    func isAllowedWake(_ t: Date) -> Bool { true }
}

extension EventDTO {
    /// LUL-112: the server closed this sleep when a later one started (`endedBy: "auto"`).
    var endedAutomatically: Bool { false }
}

extension AppStore {
    enum SleepStart: Equatable { case started(EventDTO), ask(OpenSleepAsk), refused }
    /// The Asleep sheet's confirm, or the + sheet's still-asleep: starts the sleep, or asks when one is open.
    func startSleep(_ c: SleepConfirm) -> SleepStart { .refused }
    /// Still asleep: the new sleep is cancelled.
    func answerStillAsleep() {}
    /// Woke earlier: the open sleep ends at `end`, then the new one starts. False (nothing changed) when `end` is not allowed.
    func answerWokeEarlier(at end: Date) async -> Bool { false }
    func cancelOpenSleepAsk() {}
}
