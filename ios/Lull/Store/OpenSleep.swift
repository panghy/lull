import Foundation

/// LUL-112: starting a sleep while one is open asks instead of saving a second open sleep.
enum LullCaps {
    static let header = "X-Lull-Caps"
    /// Sent by the app and the Watch on every request, but not by Lock Screen or widget writes (the server closes the old sleep for those).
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

/// The 409 body: `{ "error": { "code": "open_sleep", "message": … }, "openSleep": { … } }`.
nonisolated struct OpenSleepConflictBody: Decodable {
    nonisolated struct Err: Decodable { var code: String }
    var error: Err
    var openSleep: OpenSleepInfo
}

/// What the sheet asks, and what it allows.
struct OpenSleepAsk: Equatable, Identifiable {
    var open: OpenSleepInfo
    /// When the new sleep would start.
    var newStart: Date
    var location: String
    var now: Date
    var baby: BabyRef
    /// The latest wake the plan allowed for the open sleep, when it said.
    var latestWake: Date? = nil
    var calendar: Calendar = .current
    /// The new sleep is an old one the parent re-opened: Woke earlier makes no sense (the open sleep began after it), so it is not offered.
    var reopening = false
    var id: String { open.id }

    /// A sleep still open more than 2 h after the plan's latest wake was most likely forgotten: the sheet leads with "Woke earlier".
    static let forgottenAfter: TimeInterval = 2 * 3600
    var isForgotten: Bool { latestWake.map { now > $0.addingTimeInterval(Self.forgottenAfter) } ?? false }

    var startedByOther: String? {
        let n = open.startedBy?.name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return n.isEmpty ? nil : n
    }

    var earliestWake: Date { open.start }
    static func offScreenMessage(baby: BabyRef) -> String { "" }

    var title: String {
        let t = Fmt.time(open.start, calendar: calendar)
        let kind = open.isNight ? "night sleep" : "nap"
        if let who = startedByOther {
            let still = baby.pronoun == .they && baby.alertName == nil ? "Are they" : "Is \(baby.nameOr(baby.subject))"
            return "\(who) started \(open.isNight ? "a night sleep" : "a nap") at \(t). \(still) still asleep?"
        }
        let owner = baby.possessiveName
        let cap = owner.prefix(1).uppercased() + owner.dropFirst()
        return open.isNight ? "\(cap) \(kind) from \(t) is still going." : "\(cap) \(t) \(kind) is still going."
    }

    /// The latest time the open sleep can end: now, and not after the new sleep starts (it would overlap). Equal to the new start is allowed.
    var latestAllowedWake: Date { min(now, newStart) }
    func clamped(_ t: Date) -> Date { min(max(t, open.start), latestAllowedWake) }
    func isAllowedWake(_ t: Date) -> Bool { t >= open.start && t <= latestAllowedWake }

    /// The picker's start: the expected wake (when it passed, or the sleep was forgotten, that is what it says), else a sensible length.
    var defaultWake: Date {
        if let e = open.expectedWakeAt { return clamped(e) }
        return clamped(open.start.addingTimeInterval(open.isNight ? 10 * 3600 : 3600))
    }
}

extension EventDTO {
    /// The server closed this sleep when a later one started (`endedBy: "auto"`).
    var endedAutomatically: Bool { endedBy?.lowercased() == "auto" }
}

/// What Woke earlier did: saved both; the time is outside the allowed range; or the open sleep could not be found (offline).
enum WokeEarlierResult: Equatable { case saved, beforeStart, unreachable }

extension AppStore {
    enum SleepStart: Equatable { case started(EventDTO), ask(OpenSleepAsk), refused }

    /// The ask for `open`, as this phone knows the sleep (its plan row, who started it).
    func openSleepAsk(for open: EventDTO, newStart: Date, location: String) -> OpenSleepAsk {
        let row = home.sleepRow
        let night = home.openSleep?.id == open.id ? home.isNight : HomeModel.isNightSleep(open, plan: plan, calendar: calendar)
        let expected = night ? (row?.gradient?.shouldWakeBy ?? row?.gradient?.mustWakeBy) : DayRingGeometry.openSleepExpectedEnd(open: open, row: row)
        let latest = row?.gradient?.mustWakeBy ?? row?.gradient?.shouldWakeBy ?? expected
        let name = loggedBy(open)
        let info = OpenSleepInfo(id: open.id, start: open.start, isNight: night, expectedWakeAt: expected,
                                 startedBy: open.memberId.map { OpenSleepInfo.StartedBy(memberId: $0, name: name) })
        return OpenSleepAsk(open: info, newStart: newStart, location: location, now: now, baby: ref, latestWake: latest, calendar: calendar)
    }

    /// The Asleep sheet's confirm, or the + sheet's still-asleep: starts the sleep, or asks when one is open.
    func startSleep(_ c: SleepConfirm) -> SleepStart {
        if let open = home.openSleep {
            let a = openSleepAsk(for: open, newStart: c.start, location: c.location)
            openSleepAsk = a
            return .ask(a)
        }
        return confirm(c).map { .started($0) } ?? .refused
    }

    /// The server said 409 `open_sleep` to a sleep this phone started: drop that sleep and ask with the server's open sleep.
    func askAfterConflict(_ info: OpenSleepInfo, rejected e: EventDTO, reopening: Bool = false) {
        openSleepAsk = OpenSleepAsk(open: info, newStart: e.start, location: e.text("location") ?? prefs.lastLocation, now: now, baby: ref,
                                    latestWake: nil, calendar: calendar, reopening: reopening)
    }

    /// Still asleep: the new sleep is cancelled.
    func answerStillAsleep() { openSleepAsk = nil }
    func cancelOpenSleepAsk() { openSleepAsk = nil }

    /// Woke earlier: the open sleep ends at `end` (capped at now), then the new one starts; both go to the server in one batch.
    /// False, and nothing changes, when `end` is before the open sleep's start.
    func answerWokeEarlier(at end: Date) async -> WokeEarlierResult {
        guard let a = openSleepAsk, end >= a.open.start else { return .beforeStart }
        let at = a.clamped(end)
        if event(id: a.open.id) == nil { await refresh() }   // another phone's sleep: bring it in first
        var open = event(id: a.open.id) ?? EventDTO(id: a.open.id, type: EventKind.sleep, start: a.open.start, payload: ["location": .string(a.location)], source: "tap")
        open.end = at
        update(open, forcePut: true)
        logSleep(start: a.newStart, end: nil, location: a.location)
        completeDecision("putting_down", at: a.newStart)
        openSleepAsk = nil
        return .saved
    }
}
