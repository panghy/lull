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
    /// Optional: the code alone is enough to drop the write and ask; the app then reads the open sleep from a refresh.
    var openSleep: OpenSleepInfo?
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

    /// A new sleep that starts less than this long after the open one's start is a double tap (or two caregivers tapping together).
    static let doubleTapWindow: TimeInterval = 2 * 60
    /// Strictly under the window, measured from the open sleep's start to the new sleep's start (not to now).
    static func isDoubleTap(openStart: Date, newStart: Date) -> Bool {
        newStart >= openStart && newStart.timeIntervalSince(openStart) < doubleTapWindow
    }

    /// A sleep still open more than 2 h after the plan's latest wake was most likely forgotten: the sheet leads with "Woke earlier".
    static let forgottenAfter: TimeInterval = 2 * 3600
    var isForgotten: Bool { latestWake.map { now > $0.addingTimeInterval(Self.forgottenAfter) } ?? false }

    /// A sleep open longer than this (onboarding's longest night) cannot still be going: "Still asleep" is not offered, one question is.
    static let staleAfter: TimeInterval = BackfillDraft.maxNight
    /// Not for a re-open (Woke earlier makes no sense there) or a sleep under a minute old.
    var isStale: Bool { canWakeEarlier && now.timeIntervalSince(open.start) > Self.staleAfter }
    var showsStillAsleep: Bool { !isStale }
    var staleSubline: String { "When did \(baby.nameOr(baby.subject)) wake?" }
    var kindPhrase: String { open.isNight ? "night sleep" : "nap" }
    /// "yesterday at 6:10 PM", "Sat at 6:10 PM", "Dec 14 at 6:10 PM"; just the time when the sleep began today.
    var startedAt: String { Fmt.dayAndTime(open.start, now: now, calendar: calendar) }
    private var startedToday: Bool { calendar.isDate(open.start, inSameDayAs: now) }
    /// The night's default wake: the next 6:30 AM after the start, in the store's calendar.
    var staleNightWake: Date {
        calendar.nextDate(after: open.start, matching: DateComponents(hour: 6, minute: 30), matchingPolicy: .nextTime) ?? open.start.addingTimeInterval(8 * 3600)
    }

    var startedByOther: String? {
        let n = open.startedBy?.name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return n.isEmpty ? nil : n
    }

    /// The open sleep lasted at least a minute: the wake is strictly after its start.
    var earliestWake: Date { open.start.addingTimeInterval(60) }
    /// Woke earlier is offered only when a wake time can be picked (not for a re-open; not when the open sleep is under a minute old).
    var canWakeEarlier: Bool { !reopening && !rangeIsEmpty }
    /// Nothing can be picked: the new sleep starts (or now is) less than a minute after the open one began, or before it.
    var rangeIsEmpty: Bool { latestAllowedWake < earliestWake }
    /// For a 409 on a baby that is not on screen.
    static func offScreenMessage(baby: BabyRef) -> String {
        let owner = baby.possessiveName
        return "\(owner.prefix(1).uppercased() + owner.dropFirst()) sleep wasn't saved: another sleep is open. Check History."
    }

    var title: String {
        if isStale { return "A \(kindPhrase) from \(startedAt) was never ended." }
        let t = Fmt.time(open.start, calendar: calendar)
        let still = baby.pronoun == .they && baby.alertName == nil ? "Are they" : "Is \(baby.nameOr(baby.subject))"
        if let who = startedByOther {
            return "\(who) started \(open.isNight ? "a night sleep" : "a nap") \(startedToday ? "at \(t)" : startedAt). \(still) still asleep?"
        }
        let owner = baby.possessiveName
        let cap = owner.prefix(1).uppercased() + owner.dropFirst()
        let going: String
        if startedToday { going = open.isNight ? "\(cap) night sleep from \(t) is still going." : "\(cap) \(t) nap is still going." }
        else { going = "\(cap) \(kindPhrase) from \(startedAt) is still going." }
        return "\(going) \(still) still asleep?"
    }

    /// The latest time the open sleep can end: now, and not after the new sleep starts (it would overlap). Equal to the new start is allowed.
    var latestAllowedWake: Date { min(now, newStart) }
    func clamped(_ t: Date) -> Date { min(max(t, earliestWake), latestAllowedWake) }
    func isAllowedWake(_ t: Date) -> Bool { t >= earliestWake && t <= latestAllowedWake }

    /// The picker's start: the expected wake (when it passed, or the sleep was forgotten, that is what it says), else a sensible length.
    var defaultWake: Date {
        if isStale { return clamped(open.isNight ? staleNightWake : open.start.addingTimeInterval(3600)) }
        if let e = open.expectedWakeAt { return clamped(e) }
        return clamped(latestAllowedWake)   // no plan: now, so the readout, the hint and the Now chip agree
    }
}

extension EventDTO {
    /// The server closed this sleep when a later one started (`endedBy: "auto"`).
    var endedAutomatically: Bool { endedBy?.lowercased() == "auto" }
}

/// Whether the root must present the ask again: it asked for it, and the sheet never appeared (a sheet that a tab was still closing
/// can drop the presentation, and the root's own `sheet` then still says "ask").
enum OpenSleepPresentation {
    static let firstWait: Duration = .milliseconds(1200)   // a slow device, or the Log panel's own dismissal, needs this long to show the sheet
    static let retryAfter: Duration = .milliseconds(700)
    static let maxRetries = 3
    static func needsRetry(askID: String?, requestedID: String, shownID: String?) -> Bool { askID == requestedID && shownID != requestedID }
}

/// What Woke earlier did: saved both; the time is outside the allowed range; or the open sleep could not be found (offline).
enum WokeEarlierResult: Equatable { case saved, beforeStart, unreachable }

extension AppStore {
    enum SleepStart: Equatable { case started(EventDTO), ask(OpenSleepAsk), refused, dropped }

    /// The ask for `open`, as this phone knows the sleep (its plan row, who started it).
    func openSleepAsk(for open: EventDTO, newStart: Date, location: String) -> OpenSleepAsk {
        let row = home.sleepRow
        // A stale sleep (open past 16 h) is a night by when it began, not by whether it is night now
        let stale = now.timeIntervalSince(open.start) > OpenSleepAsk.staleAfter
        let night = home.openSleep?.id == open.id && !stale ? home.isNight : HomeModel.isNightSleep(open, plan: plan, calendar: calendar)
        let expected = night ? (row?.gradient?.shouldWakeBy ?? row?.gradient?.mustWakeBy) : DayRingGeometry.openSleepExpectedEnd(open: open, row: row)
        let latest = row?.gradient?.mustWakeBy ?? row?.gradient?.shouldWakeBy ?? expected
        let name = loggedBy(open)
        let info = OpenSleepInfo(id: open.id, start: open.start, isNight: night, expectedWakeAt: expected,
                                 startedBy: open.memberId.map { OpenSleepInfo.StartedBy(memberId: $0, name: name) })
        return OpenSleepAsk(open: info, newStart: newStart, location: location, now: now, baby: ref, latestWake: latest, calendar: calendar)
    }

    /// The Asleep sheet's confirm, or the + sheet's still-asleep: starts the sleep, or asks when one is open.
    /// `willAsk` runs just before the sheet is set, so the sheet that asked can close first (History's + presents the Log sheet itself).
    func startSleep(_ c: SleepConfirm, willAsk: () -> Void = {}) -> SleepStart {
        if let open = home.openSleep {
            // A sleep that began before the open one is an overlap, not a question: the old overlap message stays.
            guard c.start >= open.start else { return .refused }
            // A double tap (under 2 minutes after the open sleep began): no question; the open sleep stays and the sheet closes as if saved
            if OpenSleepAsk.isDoubleTap(openStart: open.start, newStart: c.start) {
                noteDoubleTap(openStart: open.start, by: open.memberId, name: loggedBy(open))
                return .dropped
            }
            let a = openSleepAsk(for: open, newStart: c.start, location: c.location)
            willAsk()
            openSleepAsk = a
            return .ask(a)
        }
        return confirm(c).map { .started($0) } ?? .refused
    }

    /// The server said 409 `open_sleep` to a sleep this phone started: drop that sleep and ask with the server's open sleep.
    func askAfterConflict(_ found: OpenSleepInfo?, rejected e: EventDTO, reopening: Bool = false) {
        guard let found else {
            // The 409 named no sleep: a refresh (after this flush ends) finds the open one, else the parent gets a plain line
            Task { [weak self] in
                guard let self else { return }
                await self.flush()   // let the flush in progress end first: a refresh inside it would wait on it
                await self.refresh()
                if let open = self.home.openSleep, open.id != e.id {
                    let a = self.openSleepAsk(for: open, newStart: e.start, location: e.text("location") ?? self.prefs.lastLocation)
                    self.askAfterConflict(a.open, rejected: e, reopening: reopening)
                } else { self.lastError = "Another sleep is open. Check History." }
            }
            return
        }
        var info = found
        if !reopening, OpenSleepAsk.isDoubleTap(openStart: info.start, newStart: e.start) {
            noteDoubleTap(openStart: info.start, by: info.startedBy?.memberId, name: info.startedBy?.name)
            return
        }
        // A sleep this phone's own member started is not "another caregiver's"
        if let mine = familyAccount()?.member.id.lowercased(), info.startedBy?.memberId.lowercased() == mine { info.startedBy = nil }
        openSleepAsk = OpenSleepAsk(open: info, newStart: e.start, location: e.text("location") ?? prefs.lastLocation, now: now, baby: ref,
                                    latestWake: nil, calendar: calendar, reopening: reopening)
    }

    /// One line on Home when a double tap was dropped and ANOTHER caregiver started the open sleep. Silent for this phone's own member (or
    /// when nobody is known). The name is the one the server sent, else the family member's.
    func noteDoubleTap(openStart: Date, by memberId: String?, name: String?) {
        guard let account = familyAccount(), let m = memberId?.lowercased(), m != account.member.id.lowercased() else { return }
        func clean(_ s: String?) -> String? { let t = s?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""; return t.isEmpty ? nil : t }
        let who = clean(name) ?? clean(account.members.first { $0.id.lowercased() == m }?.displayName)
        let t = Fmt.time(openStart, calendar: calendar)
        let text = who.map { "\($0) started this sleep at \(t)." } ?? "This sleep was started at \(t)."
        openSleepNotice = text
        // VoiceOver hears it, a moment later: it drops an announcement made while the sheet is still closing
        Task { [weak self] in
            try? await Task.sleep(for: self?.openSleepAnnounceDelay ?? .milliseconds(600))
            guard let self, self.openSleepNotice == text else { return }
            self.announce(text)
        }
        Task { [weak self] in
            try? await Task.sleep(for: self?.openSleepNoticeLifetime ?? .seconds(8))
            // sighted users: it goes by itself; with VoiceOver running it stays until tapped
            if let self, self.openSleepNotice == text, !self.voiceOverRunning() { self.openSleepNotice = nil }
        }
    }

    /// True while any retry is closing and re-presenting an ask's sheet.
    var openSleepRepresenting: Bool { openSleepRepresentingCount > 0 }

    /// The sheet shows (`token` is that instance's), or goes away. A going-away sheet clears the ask unless it is an older instance, or the
    /// root's retry closed it.
    func openSleepSheetAppeared(askID: String, token: UUID) { openSleepShownID = askID; openSleepShownToken = token }
    func openSleepSheetDisappeared(askID: String, token: UUID) {
        guard openSleepShownToken == token else { return }   // an older sheet going away after a newer one appeared: not ours to clear
        openSleepShownID = nil; openSleepShownToken = nil
        if openSleepRepresenting { return }                  // the root's retry closed it: the ask stays
        if openSleepAsk?.id == askID { openSleepAsk = nil }
    }
    /// The root's sheet was dismissed. The retry's own dismissal is not the parent's: the pending decision stays.
    func rootSheetDismissed() { if !openSleepRepresenting { cancelPendingDecision() } }

    /// Presents the ask's sheet again, only if it never appeared. `present(false)` closes the root's sheet, `present(true)` opens the ask.
    /// Everything is re-checked before each step, and the retry's own dismissal leaves the ask and the pending decision alone.
    func presentOpenSleepAsk(_ a: OpenSleepAsk, present: (Bool) -> Void, wait: (Duration) async -> Void) async {
        func wanted() -> Bool { OpenSleepPresentation.needsRetry(askID: openSleepAsk?.id, requestedID: a.id, shownID: openSleepShownID) }
        var counted = false
        defer { if counted { openSleepRepresentingCount -= 1 } }   // a counter: another ask's retry is not cleared by this one's end
        await wait(OpenSleepPresentation.firstWait)
        for _ in 0..<OpenSleepPresentation.maxRetries {
            guard wanted() else { return }
            if !counted { counted = true; openSleepRepresentingCount += 1 }
            present(false)
            await wait(.milliseconds(350))
            guard wanted() else { return }
            present(true)
            await wait(OpenSleepPresentation.retryAfter)
        }
    }

    /// Still asleep: the new sleep is cancelled.
    func answerStillAsleep() { openSleepAsk = nil }
    func cancelOpenSleepAsk() { openSleepAsk = nil }

    /// Woke earlier: the open sleep ends at `end` (capped at now), then the new one starts; both go to the server in one batch.
    /// `.beforeStart` (nothing changes) when no time between the open sleep's start + 1 minute and the new start / now can be picked, or
    /// `end` is before that; `.unreachable` when the open sleep is not in the cache and the refresh fails.
    func answerWokeEarlier(at end: Date) async -> WokeEarlierResult {
        guard let a = openSleepAsk else { return .beforeStart }
        return await answerWokeEarlier(a, at: end)
    }

    /// The sheet answers from the ask it shows: the store's copy can be cleared by a stray onDisappear while the sheet is still up.
    func answerWokeEarlier(_ a: OpenSleepAsk, at end: Date) async -> WokeEarlierResult {
        guard !a.rangeIsEmpty, end >= a.earliestWake else { return .beforeStart }
        let at = a.clamped(end)
        if event(id: a.open.id) == nil { await refresh() }   // another phone's sleep: bring it in first
        // never invent the open sleep: without it (offline) nothing is written
        guard var open = event(id: a.open.id) else { return .unreachable }
        // Another sleep is already open for this baby (a second tap on Save, or another caregiver's start): nothing more to write
        if let other = home.openSleep, other.id != a.open.id { return .saved }
        // Their real wake time is never overwritten: only an open sleep gets our end
        if open.end == nil {
            open.end = at
            update(open, forcePut: true)
        }
        logSleep(start: a.newStart, end: nil, location: a.location)
        completeDecision("putting_down", at: a.newStart)
        openSleepAsk = nil
        return .saved
    }
}

extension Fmt {
    /// How far back `d` is, in the calendar's days: today 0, yesterday 1.
    private static func daysBack(_ d: Date, now: Date, calendar: Calendar) -> Int {
        calendar.dateComponents([.day], from: calendar.startOfDay(for: d), to: calendar.startOfDay(for: now)).day ?? 0
    }
    /// The day part of a past moment, or nil for today (LUL-110's ladder): "yesterday", the weekday ("Sun") for 2–6 days, the short month
    /// and day ("Dec 14", "14 Dec") for 7 or more, in the calendar's locale and time zone.
    static func dayWord(_ d: Date, now: Date, calendar: Calendar) -> String? {
        let back = daysBack(d, now: now, calendar: calendar)
        if back <= 0 { return nil }
        if back == 1 { return "yesterday" }
        let f = DateFormatter()
        f.locale = calendar.locale ?? .autoupdatingCurrent; f.calendar = calendar; f.timeZone = calendar.timeZone
        f.setLocalizedDateFormatFromTemplate(back <= 6 ? "EEE" : "MMMd")
        return f.string(from: d)
    }
    /// "6:10 PM" today; "yesterday at 6:10 PM", "Sun at 6:10 PM", "Dec 14 at 6:10 PM" before.
    static func dayAndTime(_ d: Date, now: Date, calendar: Calendar) -> String {
        let t = time(d, calendar: calendar)
        return dayWord(d, now: now, calendar: calendar).map { "\($0) at \(t)" } ?? t
    }
}
