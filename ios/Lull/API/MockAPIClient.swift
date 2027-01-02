import Foundation

/// A scripted stand-in for the server, for UI tests, previews and development.
/// Turn it on with the `LULL_MOCK=1` environment variable (see `AppEnvironment`).
///
/// Events, sync, push, delete, sign-in and device follow the real server (panghy/lull `server/README.md`):
/// a revision cursor with `hasMore`, per-event push results, one clock per event, 404 and 409 on delete,
/// and a port of the server's payload rules. Chat, questions, settings and the plan `update` are the
/// proposed routes (`ios/API.md`); `servesPlan` and `missingRoutes` switch them off like the real server today.
final class MockAPIClient: APIClient {
    var clock: () -> Date
    var calendar: Calendar = .current
    var offline = false
    private var stored: [String: (rev: Int, event: EventDTO)] = [:]
    private var revision = 0
    var events: [String: EventDTO] { stored.mapValues(\.event) }
    private(set) var chat: [ChatMessageDTO] = []
    private(set) var plan: PlanDTO
    /// Tests: the plan the next pull returns.
    func usePlan(_ p: PlanDTO) { plan = p }
    private var statuses: [String] = []
    private var model = "anthropic/claude-sonnet-5.5"
    private var reasoning = "medium"
    private var key: String? = "sk-or-v1-9f3a1c7e2b"
    /// LUL-193: deterministic mock Home question presets (`LULL_QUESTION=1|diapers|temp|two`, debug/mock only).
    nonisolated enum QuestionPreset: String, Equatable, Sendable {
        case standard = "1"
        case diapers = "diapers"
        case temp = "temp"
        case two = "two"
    }

    private var hasDecision = false
    private var hasQuestion = false
    var questionPreset: QuestionPreset? {
        didSet { if questionPreset != nil { hasQuestion = true } }
    }
    /// The baby's profile on the server: empty for a new account.
    /// The oldest baby: colour slot 0, as the server gives the account's first baby.
    var baby = BabyDTO(id: "9b1d2c3e-0000-4000-8000-0000000000b1", name: nil, birthDate: nil, dueDate: nil, feedingTypes: [], colorIndex: 0) {
        didSet { if baby.colorIndex == nil { baby.colorIndex = 0 } }
    }
    /// The last key the app sent (a real server stores it encrypted and never shows it again).
    private(set) var keyReceived: String?
    private(set) var lastSettingsUpdate: (model: String?, reasoning: String?)?
    /// LUL-7: the last `preferByok` the app sent, and how often it deleted the key.
    private(set) var lastPreferByok: Bool?
    private(set) var deleteKeyCalls = 0
    /// Tests: a family without a stored key.
    func clearKeyForTests() { key = nil; syncByokBilling() }
    private(set) var lastAnswers: [QuestionAnswer]?
    private(set) var planReasons: [String] = []
    private(set) var apnsToken: String?
    private(set) var lastDevice: DeviceInfo?
    private(set) var deleted = false
    private(set) var signedOut = false

    // Billing state (defaults to active BYOK so existing tests keep working unless set to .free or managed).
    var billingStatusValue: BillingStatusDTO = .sample(tier: .byok)
    private(set) var syncBillingCalls: [BillingSyncRequest] = []
    var duplicateSubscriptionOnAccept = false

    // Test knobs: make the scripted server behave like a real one that can fail or disagree.
    /// Errors thrown once by the named call ("put", "delete", "snapshot", "answer", "registerDevice", "deleteAccount", "signOut").
    var failOnce: [String: APIError] = [:]
    /// The next chat turn fails as the server's does when the model cannot be reached: it saves the message and its failure line.
    var chatModelFailOnce = false
    /// Errors thrown every time by the named call.
    var failAlways: [String: APIError] = [:]
    /// Rejects a PUT, like a 400/422 from the server.
    var rejectPut: (EventDTO) -> APIError? = { _ in nil }
    /// Kept for old tests: the real server always answers 404 for an id it never saw.
    var strictDelete = false
    /// The push is stored but the 2xx body does not decode.
    var undecodablePut = false
    /// The next key save is stored, then answers 2xx with a body the app cannot read.
    var undecodableKeyOnce = false
    /// Runs inside the call, before it answers: lets a test change the app while a request is in flight.
    var onPut: (() async -> Void)?
    var onSnapshot: (() async -> Void)?
    var onSend: (() async -> Void)?
    var onSettings: (() async -> Void)?
    var onQuestions: (() async -> Void)?
    var onFetchPlan: (() async -> Void)?
    var onAnswer: (() async -> Void)?
    /// Server clock minus this phone's clock, like the real client reads from the `Date` header.
    var serverTimeOffset: TimeInterval = 0
    private(set) var planPulls = 0
    /// Set on every plan `update` the mock sends: one more model call waits (the planner's `replanAt`).
    var replanAt: Date?
    /// `replanAt` of the update `GET /api/plan` answers with (nil: nothing waits any more).
    var fetchReplanAt: () -> Date? = { nil }
    /// A flagged plan with this note (the planner's `plan.status == "flagged"`).
    var planFlaggedNote: String?
    /// LUL-110: the plan carries `likelyUnloggedSleep` with this wake time.
    var planUnloggedSleepSince: Date?
    /// LUL-110: the sleeps the unlogged-sleep switch says were never logged: those running or ended after `t` leave the seeded day.
    func dropSleeps(endingAfter t: Date) {
        for (id, v) in stored where v.event.type == EventKind.sleep && (v.event.endAt.map { $0 > t } ?? true) { stored[id] = nil }
    }
    /// LUL-110: the one sleep the switch's wake ends: the ring's "Awake for" counts from its end, as the plan's `lastWakeAt` says.
    func logWake(at t: Date) {
        put(EventDTO(id: "seed-unlogged-wake", type: EventKind.sleep, start: t.addingTimeInterval(-3600), end: t, payload: ["location": "crib"], updatedAt: t))
    }
    func seedReasoning(_ r: String) { reasoning = r }
    var onPlan: (() async -> Void)?
    /// The plan the server has is a shifted one (the model did not answer), until a re-plan works.
    func markPlanShifted() { plan.status = "shifted" }
    /// The next PUT is stored by the server, then fails with this error (the response was lost).
    var putStoredThenFail: APIError?
    /// Events pushed so far, over all pushes.
    private(set) var putCount = 0
    private(set) var deleteCalls: [String] = []
    private(set) var deleteRequests: [(id: String, updatedAt: Date?)] = []
    /// `since` of every sync request, in order (nil for the first page).
    private(set) var syncRequests: [String?] = []
    /// Called at each sync pull, before it answers (a test looks at the store while a refresh is under way).
    var onSync: (() async -> Void)?
    var snapshotCount: Int { syncRequests.count }
    var snapshotLikeCalls: Int { syncRequests.count }
    /// The ids of every push, in order.
    private(set) var pushBatches: [[String]] = []
    /// Every event of every push, as the app sent it.
    private(set) var pushedEvents: [EventDTO] = []
    /// Every edit sent with PATCH, as the app sent it.
    private(set) var patchRequests: [EventDTO] = []
    /// Answer every push result with this status (for a status the app does not know).
    var pushStatusOverride: PushResult.Status?
    private(set) var lastPushStatuses: [PushResult.Status] = []
    /// Events the port of the server's rules refused, as "id: reason".
    private(set) var rejectedByValidation: [String] = []
    private(set) var registerCount = 0
    private(set) var chatHistoryCalls = 0
    /// Whole next push refused with this error (for example a 400), before any event is looked at.
    var failBatchOnce: APIError?
    /// LUL-112: another phone has this sleep open on the server (`LULL_OPEN_SLEEP_RACE=1`): a new open sleep is answered 409 `open_sleep`.
    var openSleepConflict: OpenSleepInfo?
    /// LUL-112: answer the 409 without its `openSleep` body
    var openSleepConflictBodyless = false
    /// Smaller pages than the app asks for, to test paging.
    var pageLimit: Int?
    /// Answers carry the plan `update` (the planner's proposal). Off, the server is as it is today.
    var servesPlan = true
    /// Proposed routes that answer 404: "chat", "questions", "settings", "debug", "onboarding", "plan".
    var missingRoutes: Set<String> = []

    var liveEvents: [EventDTO] { events.values.filter { !$0.deleted } }
    /// A write made by the other phone.
    func serverUpsert(_ e: EventDTO) { put(e) }
    /// The server loses an event entirely (as if it was never there).
    func forget(_ id: String) { stored.removeValue(forKey: id.lowercased()) }
    /// The other phone deletes an event.
    func serverDelete(_ id: String) {
        guard var e = stored[id.lowercased()]?.event else { return }
        e.updatedAt = e.updatedAt.addingTimeInterval(1); e.deleted = true; e.deletedAt = e.updatedAt
        put(e)
    }
    /// `n` events written by the other phone, one a minute.
    func seedServerEvents(_ n: Int) {
        let t0 = clock().addingTimeInterval(-86_400)
        for i in 0..<n {
            put(EventDTO(type: EventKind.note, start: t0.addingTimeInterval(Double(i) * 60), payload: ["text": .string("n\(i)")], updatedAt: t0.addingTimeInterval(Double(i) * 60)))
        }
    }
    private func put(_ e: EventDTO) { revision += 1; stored[e.id] = (revision, e) }
    private func missing(_ route: String) throws { if missingRoutes.contains(route) { throw APIError.server(404, "not found") } }
    func seedChat(_ msgs: [ChatMessageDTO]) { chat += msgs }
    func setDecision(_ on: Bool) { hasDecision = on }
    private func gate(_ name: String) throws {
        if offline { throw APIError.offline }
        if let e = failOnce.removeValue(forKey: name) { throw e }
        if let e = failAlways[name] { throw e }
    }

    init(clock: @escaping () -> Date, seed: Bool = true, decision: Bool = false, question: Bool = false, offline: Bool = false,
         hasKey: Bool = true, lastNight: Bool = false, planNight: String? = nil, calendar: Calendar = .current) {
        self.clock = clock
        self.calendar = calendar   // before the seed: the seeded plan and events are built in it (LUL-108 r5)
        seedsLastNight = lastNight
        self.offline = offline
        if !hasKey { key = nil }
        self.plan = PlanDTO(rows: [])
        hasDecision = decision; hasQuestion = question
        if seed { seedDay() }
        // LULL_STATS_HISTORY=n: n days before today, for Stats
        if seed, let n = ProcessInfo.processInfo.environment["LULL_STATS_HISTORY"].flatMap(Int.init), n > 0 { seedHistory(days: n) }
        // LULL_BOTTLE_HISTORY=n: n finished 120 ml bottles (>= 36 h before now, no sleeps), for UI tests exercising LUL-137's >=3-bottles-in-7d rule.
        if seed, let n = ProcessInfo.processInfo.environment["LULL_BOTTLE_HISTORY"].flatMap(Int.init), n > 0 {
            seedBottleHistory(count: n)
        }
        // LULL_PLAN_NIGHT=open|none: the plan carries `night` (open from the seeded night sleep, or null), like the server that has the field.
        if let planNight, seed {
            self.plan.nightKnown = true
            if planNight == "open" { self.plan.night = NightDTO(sleepEventId: Self.seedNightID, startedAt: at(19, 45, dayOffset: -1)) }
        }
        // LUL-187: mock server feed prep kill switch and caregiver pre-enabled settings for UI tests.
        let env = ProcessInfo.processInfo.environment
        if env["LULL_FEED_PREP_SERVER_ENABLED"] == "0" { feedPrepServerEnabled = false }
        if let raw = env["LULL_FEED_PREP_ENABLED"] { feedPrepEnabled = (raw == "1" || raw.lowercased() == "true") }
        if let lead = env["LULL_FEED_PREP_LEAD"].flatMap(Int.init), PrepareReminders.leadOptions.contains(lead) { feedPrepLeadMin = lead }
    }

    private func at(_ h: Int, _ m: Int, dayOffset: Int = 0) -> Date {
        let base = calendar.startOfDay(for: clock())
        let d = calendar.date(byAdding: .day, value: dayOffset, to: base)!
        return calendar.date(bySettingHour: h, minute: m, second: 0, of: d)!
    }

    /// What the planner says after a stir, in the mock.
    static let stirLine = "A short stir mid-nap is normal. Give him a few minutes to settle."

    func napRow(id: String, likely: Date, kind: String = PlanKind.nap) -> PlanRow {
        let m: (Int) -> Date = { likely.addingTimeInterval(Double($0) * 60) }
        return PlanRow(id: id, kind: kind, earliest: m(-20), likely: likely, latest: m(20), hardLimit: m(15),
                       why: "Wake window about 2 h 15 for this age.",
                       gradient: Gradient(cueFrom: m(-25), idealDown: m(-10), mustDownBy: m(15), canWakeFrom: m(40),
                                          shouldWakeBy: m(95), mustWakeBy: m(110)))
    }

    /// LULL_FEED_PREDICTIONS=1: a predicted bottle in about 25 minutes (110–130 ml) and a breast feed in about 2 hours; `=due`: the bottle
    /// was due 10 minutes ago and nothing was logged ("Feed now"); `=overdue`: due 20 minutes ago (or `LULL_FEED_OVERDUE_MIN` in DEBUG),
    /// past the 15 minute overdue mark.
    static func feedRows(now: Date) -> [PlanRow] {
        #if DEBUG
        let env = ProcessInfo.processInfo.environment
        let mode = env["LULL_FEED_PREDICTIONS"]
        guard mode == "1" || mode == "due" || mode == "overdue" else { return [] }
        let overdueMin = env["LULL_FEED_OVERDUE_MIN"].flatMap(Double.init).flatMap { $0 >= 15 ? $0 : nil } ?? 20
        let m: (Double) -> Date = { now.addingTimeInterval($0 * 60) }
        let likely = mode == "due" ? -10.0 : (mode == "overdue" ? -overdueMin : 25)
        var bottle = PlanRow(id: "feed-1", kind: PlanKind.feed, earliest: m(likely - 15), likely: m(likely), latest: m(likely + 15),
                             why: "About 3 hours since the last bottle.")
        bottle.method = "bottle"; bottle.volumeMl = VolumeRange(min: 110, max: 130); bottle.dueNow = mode == "due" || mode == "overdue" ? true : nil
        var breast = PlanRow(id: "feed-2", kind: PlanKind.feed, earliest: m(105), likely: m(120), latest: m(135), why: "After the nap.")
        breast.method = "breast"
        return [bottle, breast]
        #else
        return []
        #endif
    }

    /// `days` days before today, varied but repeatable: a night (with a waking on some), two or three naps, bottles of formula and of breast
    /// milk (taken of offered), breast feeds (one side, or both), diapers; a short night with teething logged three days ago.
    func seedHistory(days: Int) {
        let now = clock()
        func v(_ k: Int, _ salt: Int, _ span: Int) -> Int { ((k * 7919 + salt * 104_729) % 997) % span }
        // minutes past the hour may run over 59: added, never set
        func at(_ h: Int, _ m: Int, dayOffset: Int) -> Date { self.at(h, 0, dayOffset: dayOffset).addingTimeInterval(Double(m) * 60) }
        for k in 1...days {
            let teething = k == 3
            // the night that ends on day -k+1's morning starts on day -k
            let bed = at(19, 5 + v(k, 1, 30), dayOffset: -k)
            let wake = at(6, 35 + v(k, 2, 35), dayOffset: -k + 1)
            if teething {
                put(EventDTO(type: EventKind.sleep, start: at(20, 40, dayOffset: -k), end: at(1, 10, dayOffset: -k + 1), payload: ["location": "crib"], updatedAt: now))
                put(EventDTO(type: EventKind.sleep, start: at(2, 0, dayOffset: -k + 1), end: at(5, 30, dayOffset: -k + 1), payload: ["location": "crib"], updatedAt: now))
                put(EventDTO(type: EventKind.status, start: at(18, 0, dayOffset: -k), payload: ["kind": "teething"], source: "chat", updatedAt: now))
            } else if k == 1 && seedsLastNight {
                // seedDay logs last night
            } else if v(k, 3, 3) == 0 {
                let waking = at(1, 10 + v(k, 4, 40), dayOffset: -k + 1)
                put(EventDTO(type: EventKind.sleep, start: bed, end: waking, payload: ["location": "crib"], updatedAt: now))
                put(EventDTO(type: EventKind.sleep, start: waking.addingTimeInterval(25 * 60), end: wake, payload: ["location": "crib"], updatedAt: now))
            } else {
                put(EventDTO(type: EventKind.sleep, start: bed, end: wake, payload: ["location": "crib"], updatedAt: now))
            }
            // naps on day -k
            let naps = v(k, 5, 4) == 0 ? [(9, 15, 70), (12, 40, 85), (16, 10, 30)] : [(9, 20, 65 + v(k, 6, 25)), (13, 0, 70 + v(k, 7, 40))]
            for (h, m, len) in naps {
                let a = at(h, m + v(k, 8, 15), dayOffset: -k)
                put(EventDTO(type: EventKind.sleep, start: a, end: a.addingTimeInterval(Double(len) * 60), payload: ["location": "crib"], updatedAt: now))
            }
            // bottles: formula mostly, one of breast milk
            for (i, (h, m)) in [(7, 10), (10, 40), (14, 30), (18, 20)].enumerated() {
                let offered = 120.0, taken = Double(90 + v(k, 10 + i, 31))
                let milk = i == 2 ? "breast_milk" : "formula"
                let a = at(h, m, dayOffset: -k)
                put(EventDTO(type: EventKind.bottle, start: a, end: a, payload: ["milk": .string(milk), "offeredMl": .number(offered), "takenMl": .number(taken)], updatedAt: a))
            }
            // breast feeds: one side in the morning, both at night
            let b1 = at(5, 0, dayOffset: -k + 1), b2 = at(17, 0, dayOffset: -k)
            put(EventDTO(type: EventKind.breast, start: b2, end: b2.addingTimeInterval(Double(12 + v(k, 20, 8)) * 60),
                         payload: ["sides": .array([.string(k % 2 == 0 ? "left" : "right")])], updatedAt: now))
            if k > 1 {
                put(EventDTO(type: EventKind.breast, start: b1, end: b1.addingTimeInterval(Double(10 + v(k, 21, 10)) * 60),
                             payload: ["sides": .array([.string(k % 2 == 0 ? "right" : "left")])], updatedAt: now))
            }
            for (i, h) in [7, 11, 15, 19, 22].enumerated() where i < 4 + v(k, 30, 2) {
                let kind = i == 1 ? "both" : (i == 3 ? "dirty" : "wet")
                put(EventDTO(type: EventKind.diaper, start: at(h, 5, dayOffset: -k), payload: ["kind": .string(kind)], updatedAt: now))
            }
        }
    }

    /// LULL_MORNING_WAKE=1 (launched between midnight and 8 AM): down for the night at 7:10 PM and still asleep, the bedtime row with all
    /// three morning markers (can wake 5:30, ideal 6:45, should wake 7:30): the night's morning wake zone bar (LUL-46).
    private func seedMorningWake(_ now: Date) {
        put(EventDTO(id: Self.seedNightID, type: EventKind.sleep, start: at(19, 10, dayOffset: -1), end: nil,
                     payload: ["location": "crib"], source: "tap", updatedAt: now))
        var bed = napRow(id: "p-bed", likely: at(19, 0, dayOffset: -1), kind: PlanKind.bedtime)
        bed.gradient = Gradient(cueFrom: at(18, 40, dayOffset: -1), idealDown: at(19, 0, dayOffset: -1), mustDownBy: at(19, 20, dayOffset: -1),
                                canWakeFrom: at(5, 30), shouldWakeBy: at(6, 45), mustWakeBy: at(7, 30))
        bed.sleepEventId = Self.seedNightID
        plan = PlanDTO(rows: [bed], dayStart: at(6, 50, dayOffset: -1), createdAt: at(19, 10, dayOffset: -1))
        plan.night = NightDTO(sleepEventId: Self.seedNightID, startedAt: at(19, 10, dayOffset: -1)); plan.nightKnown = true
    }

    /// A real night in the log (7:30 PM yesterday to 6:50 AM today), like every account has: LULL_LAST_NIGHT=1.
    private var seedsLastNight = false

    private func seedDay() {
        let now = clock()
        if ProcessInfo.processInfo.environment["LULL_EVENING"] == "1" { seedEvening(now); return }
        if ProcessInfo.processInfo.environment["LULL_MORNING_WAKE"] == "1" { seedMorningWake(now); return }
        if calendar.component(.hour, from: now) < 6 {
            // LULL_OPEN_NIGHT=1: the night is still going (he has not woken since 7:45 PM)
            let open = ProcessInfo.processInfo.environment["LULL_OPEN_NIGHT"] == "1"
            let s = EventDTO(id: Self.seedNightID, type: EventKind.sleep, start: at(19, 45, dayOffset: -1), end: open ? nil : at(0, 10),
                             payload: ["location": "crib"], source: "tap", updatedAt: now)
            put(s)
            // the dream feed: a bottle of about 120 ml around 3:30, a predicted feed on the night ring
            var df = PlanRow(id: "p-df", kind: PlanKind.dreamFeed, earliest: at(3, 0), likely: at(3, 30), latest: at(4, 0), hardLimit: nil,
                             why: "A top-up before the long stretch to morning.", gradient: nil)
            df.method = "bottle"; df.volumeMl = VolumeRange(min: 110, max: 130)
            // the switch is on, as for a baby the server plans a dream feed for; LULL_DREAM_FEED=off: switched off after this plan was made
            if baby.dreamFeed == nil { baby.dreamFeed = ProcessInfo.processInfo.environment["LULL_DREAM_FEED"] == "off" ? .off : .open }
            plan = PlanDTO(rows: [df,
                                  napRow(id: "p-n1", likely: at(9, 20)), napRow(id: "p-bed", likely: at(19, 10), kind: PlanKind.bedtime)],
                            dayStart: at(0, 10), createdAt: now)
            // LULL_DAWN_FEED=1: a predicted bottle at 6:50, just before the night ring's 7:00 sunrise (its ghost stays clear of the rising sun)
            if ProcessInfo.processInfo.environment["LULL_DAWN_FEED"] == "1" {
                var dawn = PlanRow(id: "feed-dawn", kind: PlanKind.feed, earliest: at(6, 35), likely: at(6, 50), latest: at(7, 5), why: "About 3 hours since the dream feed.")
                dawn.method = "bottle"; dawn.volumeMl = VolumeRange(min: 110, max: 130)
                plan.rows.append(dawn)
            }
            return
        }
        if seedsLastNight {
            put(EventDTO(id: "seed-last-night", type: EventKind.sleep, start: at(19, 30, dayOffset: -1), end: at(6, 50), payload: ["location": "crib"], source: "tap", updatedAt: now))
        }
        for (i, (a, b)) in [((9, 10), (10, 20)), ((12, 5), (13, 25))].enumerated() {
            var e = EventDTO(id: "seed-nap\(i)", type: EventKind.sleep, start: at(a.0, a.1), end: at(b.0, b.1), payload: ["location": "crib"], updatedAt: now)
            // as the server keeps it: the row each nap was planned with, though today's plan has dropped it
            e.plannedRow = napRow(id: "p-n\(i + 1)", likely: at(a.0, a.1).addingTimeInterval(10 * 60))
            if e.start < now { put(e) }
        }
        // a past bottle was last written when it was logged, not now: BottleFollowUp reads a recent write as a late log (LUL-81).
        // LUL-194 (DEBUG): LULL_LAST_FEED_AGO_MIN=none omits today's feed; =<minutes> places the last feed that many minutes before `now`.
        #if DEBUG
        let lastFeedOverride = ProcessInfo.processInfo.environment["LULL_LAST_FEED_AGO_MIN"]
        #else
        let lastFeedOverride: String? = nil
        #endif
        if lastFeedOverride == "none" {
            // no feed logged today
        } else if let raw = lastFeedOverride, let mins = Double(raw), mins >= 0 {
            let t = now.addingTimeInterval(-mins * 60)
            put(EventDTO(id: "seed-bottle", type: EventKind.bottle, start: t, end: t,
                         payload: ["milk": "formula", "offeredMl": 120, "takenMl": 120], updatedAt: t))
        } else {
            put(EventDTO(id: "seed-bottle", type: EventKind.bottle, start: at(13, 40), end: at(13, 40),
                         payload: ["milk": "formula", "offeredMl": 120, "takenMl": 120], updatedAt: at(13, 40)))
        }
        // LULL_BOTTLE_FOLLOWUP=1: a 120 ml formula bottle logged 4 minutes ago, finished (Home's follow-up card asks about it, LUL-81)
        if ProcessInfo.processInfo.environment["LULL_BOTTLE_FOLLOWUP"] == "1" {
            let t = now.addingTimeInterval(-4 * 60)
            put(EventDTO(id: "b0000000-0000-4000-8000-0000000000b1", type: EventKind.bottle, start: t, end: t,
                         payload: ["milk": "formula", "offeredMl": 120, "takenMl": 120], updatedAt: t))
        }
        // LULL_EARLY_FEED=1: a bottle at 7:20, just after waking: a badge low on the left of the ring
        if ProcessInfo.processInfo.environment["LULL_EARLY_FEED"] == "1" {
            put(EventDTO(id: "seed-early-bottle", type: EventKind.bottle, start: at(7, 20), end: at(7, 20),
                         payload: ["milk": "formula", "offeredMl": 90, "takenMl": 90], updatedAt: at(7, 20)))
        }
        // LULL_RING_FEEDS=1: three feeds and a diaper within 25 minutes (one mixed "…" marker on the ring); the first is a bottle as chat
        // logs it, with no end
        if ProcessInfo.processInfo.environment["LULL_RING_FEEDS"] == "1" {
            put(EventDTO(id: "seed-feed-a", type: EventKind.bottle, start: at(10, 40), end: nil, payload: ["milk": "formula", "takenMl": 90], source: "chat", updatedAt: at(10, 40)))
            put(EventDTO(id: "seed-feed-b", type: EventKind.breast, start: at(10, 48), end: at(11, 3), payload: ["sides": ["left"]], updatedAt: now))
            put(EventDTO(id: "seed-feed-c", type: EventKind.bottle, start: at(10, 58), end: at(10, 58), payload: ["milk": "formula", "takenMl": 60], updatedAt: at(10, 58)))
            put(EventDTO(id: "seed-diaper-d", type: EventKind.diaper, start: at(11, 5), end: at(11, 5), payload: ["kind": "both"], updatedAt: now))
        }
        // LULL_IDEAL=down: the next nap's ideal put-down time was 2 minutes ago (Home's own put-down card); =overdue: overdue nap (LUL-194);
        // =wake: a short nap since 1:42 PM whose ideal wake (should wake by 2:05) has passed (Home's own wake card)
        var n3 = napRow(id: "p-n3", likely: at(15, 45))
        #if DEBUG
        switch ProcessInfo.processInfo.environment["LULL_IDEAL"] {
        case "down": n3 = napRow(id: "p-n3", likely: now.addingTimeInterval(8 * 60))
        case "overdue": n3 = napRow(id: "p-n3", likely: now.addingTimeInterval(-30 * 60))
        case "wake":
            let open = EventDTO(id: Self.seedOpenNapID, type: EventKind.sleep, start: at(13, 42), end: nil, payload: ["location": "crib"], updatedAt: now)
            put(open)
            n3 = PlanRow(id: "p-n3", kind: PlanKind.nap, earliest: at(13, 30), likely: at(13, 45), latest: at(14, 0), hardLimit: at(13, 55),
                         why: "A short catnap to reach bedtime.",
                         gradient: Gradient(cueFrom: at(13, 25), idealDown: at(13, 40), mustDownBy: at(13, 55), canWakeFrom: at(13, 55),
                                            shouldWakeBy: at(14, 5), mustWakeBy: at(14, 25)), sleepEventId: open.id)
        default: break
        }
        #endif
        // LULL_BOTTLE_FOLLOWUP=1: the next nap an hour away, so no put-down card takes the follow-up card's place
        if ProcessInfo.processInfo.environment["LULL_BOTTLE_FOLLOWUP"] == "1" { n3 = napRow(id: "p-n3", likely: now.addingTimeInterval(60 * 60)) }
        plan = PlanDTO(rows: [n3, napRow(id: "p-bed", likely: at(19, 10), kind: PlanKind.bedtime)] + Self.feedRows(now: now),
                       dayStart: at(6, 50), createdAt: now)
    }

    /// LULL_IDEAL=wake: the nap in progress (a real UUID, so ending it is an edit the mock takes).
    static let seedOpenNapID = "9b1d2c3e-0000-4000-8000-00000000a7e3"

    /// LULL_EVENING=1: a whole day, then the night it ends in. The day: up at 6:50, naps at 9:10 and 12:05, a breast feed (left 10 min,
    /// right 5 min), bottles of formula (120 ml) and breast milk (90 ml), two diapers. Down at 7:10 PM; a dream feed (60 ml breast milk)
    /// at 8:30 PM. Before 6 AM the day is yesterday's and the night goes on: awake 11:40 PM, a diaper at 11:45 PM, back down at 12:05 AM.
    private func seedEvening(_ now: Date) {
        let d = calendar.component(.hour, from: now) < 6 ? -1 : 0
        func t(_ h: Int, _ m: Int, _ next: Bool = false) -> Date { at(h, m, dayOffset: d + (next ? 1 : 0)) }
        func put(_ id: String, _ type: String, _ start: Date, _ end: Date?, _ p: [String: JSONValue]) {
            // a bottle was last written when it was logged (its end, else start), not now: BottleFollowUp reads a recent write as a late log
            self.put(EventDTO(id: id, type: type, start: start, end: end, payload: p, updatedAt: type == EventKind.bottle ? min(now, end ?? start) : now))
        }
        // LUL-186: LULL_NO_LAST_NIGHT=1: last night was not logged (the day's wake-up is only the plan's day start); LULL_DAY_START=1:
        // the morning's Up for the day pair (the night's end and a day_start at 6:50)
        let env = ProcessInfo.processInfo.environment
        if env["LULL_NO_LAST_NIGHT"] != "1" { put("seed-last-night", EventKind.sleep, at(19, 30, dayOffset: d - 1), t(6, 50), ["location": "crib"]) }
        if env["LULL_DAY_START"] == "1" { put("seed-day-start", EventKind.dayStart, t(6, 50), t(6, 50), [:]) }
        put("seed-nap0", EventKind.sleep, t(9, 10), t(10, 20), ["location": "crib"])
        put("seed-nap1", EventKind.sleep, t(12, 5), t(13, 25), ["location": "crib"])
        #if DEBUG
        let eveningLastFeed = env["LULL_LAST_FEED_AGO_MIN"]
        #else
        let eveningLastFeed: String? = nil
        #endif
        if eveningLastFeed == "none" {
            // no feed logged today
        } else if let raw = eveningLastFeed, let mins = Double(raw), mins >= 0 {
            let f = now.addingTimeInterval(-mins * 60)
            put("seed-bottle", EventKind.bottle, f, f, ["milk": "formula", "offeredMl": 120, "takenMl": 120])
        } else {
            put("seed-breast", EventKind.breast, t(10, 45), t(11, 3), ["sides": ["left", "right"], "sideSeconds": ["left": 600, "right": 300]])
            put("seed-bottle", EventKind.bottle, t(13, 40), t(13, 40), ["milk": "formula", "offeredMl": 120, "takenMl": 120])
            put("seed-bottle-bm", EventKind.bottle, t(16, 30), t(16, 30), ["milk": "breast_milk", "offeredMl": 90, "takenMl": 90])
            put("seed-dream", EventKind.bottle, t(20, 30), t(20, 30), ["milk": "breast_milk", "offeredMl": 60, "takenMl": 60])
        }
        put("seed-diaper-a", EventKind.diaper, t(11, 5), t(11, 5), ["kind": "wet"])
        put("seed-diaper-b", EventKind.diaper, t(17, 0), t(17, 0), ["kind": "dirty"])
        // LULL_BOTTLE_FOLLOWUP=1: a dream-feed bottle 4 minutes ago (Home's follow-up card at night, LUL-81)
        if ProcessInfo.processInfo.environment["LULL_BOTTLE_FOLLOWUP"] == "1" {
            let b = now.addingTimeInterval(-4 * 60)
            self.put(EventDTO(id: "b0000000-0000-4000-8000-0000000000b2", type: EventKind.bottle, start: b, end: b,
                              payload: ["milk": "breast_milk", "offeredMl": 90, "takenMl": 90], updatedAt: b))
        }
        if d == -1 {
            put(Self.seedNightID, EventKind.sleep, t(19, 10), t(23, 40), ["location": "crib"])
            put("seed-night-diaper", EventKind.diaper, t(23, 45), t(23, 45), ["kind": "wet"])
            put("9b1d2c3e-0000-4000-8000-00000000a7e2", EventKind.sleep, t(0, 5, true), nil, ["location": "crib"])
        } else {
            put(Self.seedNightID, EventKind.sleep, t(19, 10), nil, ["location": "crib"])
        }
        if d == -1 {
            // after midnight: the night's plan, as the seeded night has (tomorrow's nap and bedtime; the night told by the sleeps)
            plan = PlanDTO(rows: [napRow(id: "p-n1", likely: at(9, 20)), napRow(id: "p-bed", likely: at(19, 10), kind: PlanKind.bedtime)] + Self.feedRows(now: now),
                           dayStart: nil, createdAt: now)
        } else {
            plan = PlanDTO(rows: [napRow(id: "p-bed", likely: t(19, 10), kind: PlanKind.bedtime)] + Self.feedRows(now: now), dayStart: t(6, 50), createdAt: now)
            plan.night = NightDTO(sleepEventId: Self.seedNightID, startedAt: t(19, 10)); plan.nightKnown = true
        }
    }

    /// The seeded night (before 6 AM): a real UUID, so ending it (Night waking, Up for the day) is an edit the mock takes.
    static let seedNightID = "9b1d2c3e-0000-4000-8000-00000000a7e1"

    /// LULL_DECISION=putdown: the overdue-nap prompt (Putting down / 10 more min / Not tired) instead of the wake one.
    var decisionIsPutDown = false
    private var decisionDTO: DecisionDTO? {
        if hasDecision && decisionIsPutDown {
            return DecisionDTO(id: "nap-3:must_down_by", text: "Arden is overdue for the nap. Put him down by 3:10.", actions: [
                DecisionAction(id: "a1", label: "Putting down", choice: "putting_down"),
                DecisionAction(id: "a2", label: "10 more minutes", choice: "ten_more"),
                DecisionAction(id: "a3", label: "Not tired", choice: "not_tired")], deadline: nil)
        }
        return hasDecision ? DecisionDTO(id: "d1", text: "Wake him by 4:00 to protect bedtime.", actions: [
            DecisionAction(id: "a1", label: "Wake now", choice: "waking_now"),
            DecisionAction(id: "a2", label: "10 more minutes", choice: "ten_more"),
            DecisionAction(id: "a3", label: "Let him sleep", choice: "let_sleep")], deadline: nil) : nil
    }
    /// Items of the open set that were already answered (a partial answer leaves the others open).
    private var answeredItemIDs: Set<String> = []
    private var questionDTO: QuestionDTO? {
        guard hasQuestion else { return nil }
        let now = clock()
        let preset = questionPreset ?? .standard
        let (id, items, ttl): (String, [QuestionItem], TimeInterval) = switch preset {
        case .standard:
            ("q1", [
                QuestionItem(id: "i1", text: "Is he still hungry?", options: ["Yes", "A little", "No"]),
                QuestionItem(id: "i2", text: "Did he take the full bottle?", options: ["Full", "Half", "Less"]),
            ], 600)
        case .diapers:
            ("q-diapers", [
                QuestionItem(id: "d1", text: "Has Arden had wet diapers as usual this morning?",
                             options: ["Yes, as usual", "Fewer than usual", "None since waking", "Not sure"]),
            ], 660)
        case .temp:
            ("q-temp", [
                QuestionItem(id: "t1", text: "Temperature?",
                             options: ["No fever", "Under 38 °C / 100.4 °F", "38 °C / 100.4 °F or higher", "Not checked"]),
            ], 660)
        case .two:
            ("q-two", [
                QuestionItem(id: "b1", text: "Did he take the full bottle?",
                             options: ["Yes, all of it", "Some of it"]),
            ], 660)
        }
        let remaining = items.filter { !answeredItemIDs.contains($0.id) }
        return remaining.isEmpty ? nil : QuestionDTO(id: id, items: remaining, askedAt: now, expiresAt: now.addingTimeInterval(ttl))
    }

    /// The planner's escalation rule, simplified: the word "fever" in what the parent wrote or answered.
    static func escalates(_ text: String) -> Bool { text.lowercased().contains("fever") }
    /// As a server from before LUL-86 (or rolled back past it): doctor lines carry no `safetyOrigin`.
    var untaggedDoctorLines = false
    /// The server's `safetyOrigin` (LUL-86): where the words that triggered the line were given.
    private func doctorLine(_ now: Date, origin: DoctorLineOrigin) -> ChatMessageDTO {
        ChatMessageDTO(kind: "model", text: "A fever in a baby needs a doctor. Please call your doctor now.", createdAt: now, safety: "doctor",
                       safetyOrigin: untaggedDoctorLines ? nil : origin.rawValue)
    }
    private func update(line: String? = nil, replanAt: Date? = nil) -> PlanUpdate {
        var p: PlanDTO? = plan.rows.isEmpty ? nil : plan
        if let note = planFlaggedNote, p != nil { p?.status = "flagged"; p?.note = note }
        if let t = planUnloggedSleepSince, p != nil { p?.likelyUnloggedSleep = LikelyUnloggedSleepDTO(lastWakeAt: t) }
        return PlanUpdate(plan: p, statusLine: demoActive ? demoStatusLine : line, decision: decisionDTO, question: questionDTO, activeStatuses: statuses,
                          replanAt: replanAt ?? self.replanAt)
    }

    func fetchPlan() async throws -> PlanUpdate {
        try gate("fetchPlan"); try missing("plan"); try scope(write: false)
        planPulls += 1
        if let onFetchPlan { await onFetchPlan() }
        var u = update(line: "pulled")
        u.replanAt = fetchReplanAt()
        return u
    }
    private func check() throws { if offline { throw APIError.offline } }

    /// What the last sign-in sent, so tests can check the nonce, the code and the time zone.
    private(set) var lastSignIn: SignInBody?
    func signIn(identityToken: String, nonce: String?, authorizationCode: String?, timeZone: String?) async throws -> SessionDTO {
        try check()
        let device = SignInDevice(appBuild: DeviceRegistrar.bundleBuild())
        lastSignIn = SignInBody(identityToken: identityToken, nonce: nonce, authorizationCode: authorizationCode, timeZone: timeZone, volumeUnit: VolumeUnit.localeDefault.rawValue, device: device)
        lastDevice = DeviceInfo(appBuild: device.appBuild) // the sign-in registers the device, with its manifest
        return SessionDTO(token: "mock-token", memberId: "2f1c0a9e-0000-4000-8000-000000000001", created: baby.name == nil, baby: baby, family: FamilyInfoDTO(volumeUnit: volumeUnit))
    }

    /// LUL-34: the family's unit on the mock server; `PATCH /settings { volumeUnit }` changes it (owner only).
    var volumeUnit: VolumeUnit = .ml
    private(set) var volumeUnitPatches: [VolumeUnit] = []
    func setVolumeUnit(_ unit: VolumeUnit) async throws -> SettingsDTO {
        try check(); try gate("settings"); try missing("settings"); try ownerOnly()
        volumeUnitPatches.append(unit)
        volumeUnit = unit
        return settingsDTO()
    }

    func sync(since: String?, limit: Int) async throws -> SyncPage {
        try gate("snapshot"); try scope(write: false)
        syncRequests.append(since)
        if let onSync { await onSync() }
        let after = since.flatMap(Int.init) ?? 0
        let size = min(limit, pageLimit ?? limit)
        let newer = stored.values.filter { $0.rev > after }.sorted { $0.rev < $1.rev }
        let page = Array(newer.prefix(size))
        let copy = page.map(\.event)
        let hasMore = newer.count > page.count
        let cursor = String(page.last?.rev ?? after)
        let babyAtRead = scopedBaby   // a page is read before the hook, like the server's: a change made while it is out is not in it
        if let onSnapshot { await onSnapshot() }
        // LULL_STATUS_LINE: the planner's line, e.g. a long one (the status box's full text)
        let line = ProcessInfo.processInfo.environment["LULL_STATUS_LINE"] ?? "Mostly on track. Nap near 3:45."
        let upd = servesPlan && !hasMore ? update(line: plan.rows.isEmpty ? nil : line) : nil
        return SyncPage(events: copy, cursor: cursor, hasMore: hasMore, update: upd, serverTime: servesPlan ? clock() : nil, baby: babyAtRead, family: FamilyInfoDTO(volumeUnit: volumeUnit))
    }

    func pushEvents(_ events: [EventDTO]) async throws -> PushResponse {
        try gate("put"); try gate("push"); try scope(write: true)
        pushBatches.append(events.map(\.id)); pushedEvents += events
        pushHeaders.append((events.map(\.id), BabyScope.current))
        widgetActions.append(("put", events.map(\.id), WidgetActionScope.current))
        if let err = failBatchOnce { failBatchOnce = nil; throw err }
        // LUL-112: with the capability, a batch that would start a second open sleep gets 409 for the whole batch; one that ends the open
        // sleep first and then starts the new one passes (the events are checked in order).
        if let open = openSleepConflict {
            var stillOpen = true
            for e in events where e.type == EventKind.sleep && !e.deleted {
                if e.id == open.id { if e.end != nil { stillOpen = false } }
                else if e.end == nil && stillOpen { seedConflictSleep(open); throw APIError.openSleep(openSleepConflictBodyless ? nil : open) }
            }
            if !stillOpen { openSleepConflict = nil }
        }
        putCount += events.count
        // A 5xx for one event fails the whole push, like a database error would.
        for e in events { if let err = rejectPut(e), case .server(let code, _) = err, code >= 500 { throw err } }
        if let onPut { await onPut() }
        var results: [PushResult] = []
        var touchedDecision = false
        for e in events {
            if let err = rejectPut(e) {
                rejectedByValidation.append("\(e.id): \(err)")
                results.append(PushResult(id: e.id, status: .rejected, error: .init(code: "invalid_event", message: "\(err)")))
                continue
            }
            if let problem = Self.validate(e) {
                rejectedByValidation.append("\(e.id): \(problem)")
                results.append(PushResult(id: e.id, status: .rejected, error: .init(code: "invalid_event", message: problem)))
                continue
            }
            if e.type == EventKind.decision { touchedDecision = true }
            if let old = stored[e.id]?.event {
                if Self.sameContent(old, e) { results.append(PushResult(id: e.id, status: .unchanged, event: old)) }
                else if e.updatedAt > old.updatedAt {
                    var n = e; n.source = old.source; n.memberId = old.memberId; n.plannedRow = plannedRow(for: n, old: old)
                    put(n); results.append(PushResult(id: e.id, status: .updated, event: n))
                } else { results.append(PushResult(id: e.id, status: .stale, event: old)) }
            } else {
                var n = e; n.plannedRow = plannedRow(for: e, old: nil); n.memberId = memberForWrites   // the server stamps who wrote it
                put(n); results.append(PushResult(id: e.id, status: .created, event: n))
            }
        }
        if let o = pushStatusOverride { results = results.map { PushResult(id: $0.id, status: o, event: $0.event, error: $0.error) } }
        lastPushStatuses = results.map(\.status)
        if let err = putStoredThenFail { putStoredThenFail = nil; throw err }
        if undecodablePut { throw APIError.undecodable }
        plan.status = "fresh"
        followDayStart(events)
        if touchedDecision { hasDecision = false }
        for e in events { replanAfterBottleFollowUp(e) }
        var line: String?
        if events.contains(where: { $0.type == EventKind.cue && $0.payload["kind"] == "yawning" }) {
            line = "Yawning is a sleepy cue. I moved his nap up to around 1:40."
        }
        // the planner's own words after a stir (the app writes none)
        if events.contains(where: { $0.type == EventKind.stir }) { line = Self.stirLine }
        return PushResponse(results: results, update: servesPlan ? update(line: line) : nil)
    }

    func patchEvent(_ e: EventDTO) async throws -> EventResponse {
        try gate("put"); try gate("patch"); try scope(write: true)
        patchRequests.append(e); putCount += 1
        if e.id == openSleepConflict?.id, e.end != nil { openSleepConflict = nil }
        // LUL-112: re-opening a sleep while another is open is 409 `open_sleep`, like a new one
        if let c = openSleepConflict, e.type == EventKind.sleep, e.end == nil, e.id != c.id { throw APIError.openSleep(openSleepConflictBodyless ? nil : c) }
        widgetActions.append(("patch", [e.id], WidgetActionScope.current))
        if let err = rejectPut(e) {
            if case .server(let code, _) = err, code >= 500 { throw err }
            throw APIError.server(400, #"{"error":{"code":"invalid_request","message":"\#(err)"}}"#)
        }
        if let onPut { await onPut() }
        // An edit of a deleted or unknown event is a 404, so it cannot bring the event back.
        guard let old = stored[e.id]?.event, !old.deleted else { throw APIError.server(404, #"{"error":{"code":"not_found","message":"There is no such event."}}"#) }
        if let problem = Self.validate(e) { rejectedByValidation.append("\(e.id): \(problem)"); throw APIError.server(400, #"{"error":{"code":"invalid_request","message":"\#(problem)"}}"#) }
        if e.updatedAt <= old.updatedAt { throw APIError.stale(old) }
        var n = e; n.source = old.source; n.deletedAt = nil; n.memberId = old.memberId; n.plannedRow = plannedRow(for: n, old: old)
        n.endedBy = e.end == old.end ? old.endedBy : nil   // the server owns the mark: a new end removes it
        put(n)
        plan.status = "fresh"
        followDayStart([n])
        replanAfterBottleFollowUp(n)
        return EventResponse(event: n, update: servesPlan ? update() : nil)
    }

    /// The plan's own day start, before any `day_start` was written here (LUL-186).
    private var planOwnDayStart: Date??

    /// LUL-186, the server's day start (`dayState`) simplified: after a `day_start` is written, edited or deleted, the plan's day start is
    /// the latest live one of the last 18 hours, else the plan's own. So moving the wake-up from the Woke up card (or its Undo) re-plans
    /// the day from the new time, as on the server, instead of the next answer putting the seeded time back.
    private func followDayStart(_ written: [EventDTO]) {
        guard written.contains(where: { $0.type == EventKind.dayStart }) else { return }
        if planOwnDayStart == nil { planOwnDayStart = .some(plan.dayStart) }
        let t = clock()
        let latest = stored.values.map(\.event)
            .filter { $0.type == EventKind.dayStart && !$0.deleted && $0.start <= t && t.timeIntervalSince($0.start) <= 18 * 3600 }
            .map(\.start).max()
        plan.dayStart = latest ?? planOwnDayStart.flatMap { $0 }
    }

    /// LUL-81, the planner simplified: a bottle answered as under half taken (or not taken) brings the next feed forward, to an hour after
    /// the bottle; a quiet answer changes nothing.
    private func replanAfterBottleFollowUp(_ e: EventDTO) {
        guard e.type == EventKind.bottle, e.payload["followUp"] != nil, BottleFollowUp.replans(e) else { return }
        let likely = (e.end ?? e.start).addingTimeInterval(60 * 60)
        var row = PlanRow(id: "feed-after-bottle", kind: PlanKind.feed, earliest: likely.addingTimeInterval(-15 * 60), likely: likely,
                          latest: likely.addingTimeInterval(15 * 60), why: "The last bottle was barely taken.")
        row.method = "bottle"; row.volumeMl = VolumeRange(min: 110, max: 130)
        plan.rows.removeAll { $0.id == row.id }
        plan.rows.append(row)
        plan.createdAt = clock()
    }

    func deleteEvent(id: String, updatedAt given: Date?) async throws -> DeleteResponse {
        try gate("delete"); try scope(write: true)
        let id = id.lowercased()
        deleteCalls.append(id); deleteRequests.append((id, given))
        widgetActions.append(("delete", [id], WidgetActionScope.current))
        guard var e = stored[id]?.event else { throw APIError.server(404, #"{"error":{"code":"not_found"}}"#) }
        if e.deleted { return DeleteResponse(event: e, update: servesPlan ? update() : nil) }
        // Without `updatedAt` the server uses its own time.
        let updatedAt = given ?? max(clock(), e.updatedAt.addingTimeInterval(0.001))
        if updatedAt <= e.updatedAt { throw APIError.stale(e) }
        e.updatedAt = updatedAt; e.deletedAt = updatedAt
        put(e)
        followDayStart([e])
        return DeleteResponse(event: e, update: servesPlan ? update() : nil)
    }

    // MARK: The server's rules for an event (server/lib/events/validation.ts), ported

    private static let sources: Set<String> = ["tap", "chat", "watch", "siri", "widget", "import", "model"]
    private static let types: Set<String> = ["sleep", "feed_breast", "feed_bottle", "diaper", "cue", "stir", "decision", "note", "status", "settled", "day_start"]

    /// A sleep keeps the plan row it was planned with (server #102): the stored one, else the plan's row for it when it is first stored.
    private func plannedRow(for e: EventDTO, old: EventDTO?) -> PlanRow? {
        guard e.type == EventKind.sleep else { return nil }
        return old?.plannedRow ?? HomeModel.row(for: e, rows: plan.rows)
    }

    static func sameContent(_ a: EventDTO, _ b: EventDTO) -> Bool {
        a.type == b.type && a.startAt == b.startAt && a.endAt == b.endAt && a.payload == b.payload && a.deletedAt == b.deletedAt
    }

    /// The reason the server would refuse this event with `rejected`, or nil.
    static func validate(_ e: EventDTO) -> String? {
        let uuid = #"^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$"#
        if e.id.range(of: uuid, options: .regularExpression) == nil { return "id: must be a UUID" }
        if !types.contains(e.type) { return "type: unknown type \(e.type)" }
        if !sources.contains(e.source) { return "source: unknown source" }
        if let end = e.endAt, end < e.startAt { return "endAt: must not be before startAt" }
        let p = e.payload
        // the note on a feed, a diaper or a sleep, as the server checks it
        if let n = p["note"] {
            guard [EventKind.bottle, EventKind.breast, EventKind.diaper, EventKind.sleep].contains(e.type), let s = n.stringValue else { return "payload.note: not allowed" }
            if s.unicodeScalars.contains(where: { $0.properties.generalCategory == .control }) { return "payload.note: must not contain control characters" }
            if s.trimmingCharacters(in: .whitespaces).utf16.count > 280 { return "payload.note: must be at most 280 characters" }
        }
        func oneOf(_ k: String, _ options: [String], required: Bool = false) -> String? {
            guard let v = p[k] else { return required ? "payload.\(k): required" : nil }
            guard let s = v.stringValue, options.contains(s) else { return "payload.\(k): must be one of \(options)" }
            return nil
        }
        func slug(_ k: String) -> String? {
            guard let s = p[k]?.stringValue else { return "payload.\(k): required" }
            return s.range(of: #"^[a-z][a-z0-9_]{0,39}$"#, options: .regularExpression) == nil ? "payload.\(k): must be a lower-case name" : nil
        }
        func ml(_ k: String) -> String? {
            guard let v = p[k] else { return nil }
            guard let d = v.doubleValue, d >= 0, d <= 1000 else { return "payload.\(k): must be a number from 0 to 1000" }
            return nil
        }
        switch e.type {
        case "sleep": if let r = oneOf("location", ["crib", "contact", "stroller", "car"]) ?? oneOf("settled", ["pacifier", "rocked", "fed", "own"]) { return r }
        case "feed_breast":
            if let v = p["sides"] {
                guard let a = v.arrayValue, a.count <= 2, a.allSatisfy({ ["left", "right"].contains($0.stringValue ?? "") }) else { return "payload.sides: must be a list of left or right" }
            }
        case "feed_bottle": if let r = oneOf("milk", ["breast_milk", "formula"]) ?? ml("offeredMl") ?? ml("takenMl") ?? oneOf("followUp", ["all", "less", "none"]) { return r }
        case "diaper": if let r = oneOf("kind", ["wet", "dirty", "both"], required: true) { return r }
        case "cue": if let r = slug("kind") { return r }
        case "stir":
            if let r = oneOf("level", ["stirring", "fussing", "crying", "awake"], required: true) { return r }
            if let v = p["details"] {
                guard let a = v.arrayValue, a.count <= StirDetail.maxCount,
                      a.allSatisfy({ ($0.stringValue ?? "").range(of: StirDetail.pattern, options: .regularExpression) != nil })
                else { return "payload.details: must be up to \(StirDetail.maxCount) lower-case names like eyes_open" }
            }
        case "decision": if let r = slug("choice") { return r }
        case "note": if (p["text"]?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return "payload.text: must not be empty" }
        case "status": if let r = oneOf("kind", ["teething", "sick", "travel", "regression"], required: true) { return r }
        default: break
        }
        if let data = try? LullJSON.encoder.encode(p), data.count > 8192 { return "payload: too long" }
        return nil
    }

    /// Tests: the other parent's phone wrote to the chat.
    func injectOtherPhone(message: ChatMessageDTO) { chat.append(message) }
    /// A message already on the server (for tests).
    func addChatRow(_ m: ChatMessageDTO) { chat.append(m) }

    /// LULL_SEED_CHAT_COUNT, the long seeded thread's length: 24 unless it is a number, and never negative (0..<-1 traps) (LUL-67).
    static func longSeedChatCount(_ raw: String?) -> Int { max(0, Int(raw ?? "") ?? 24) }

    func chatHistory() async throws -> ChatHistoryDTO {
        try check(); try scope(write: false)
        chatHistoryCalls += 1
        try missing("chat")
        if chat.isEmpty && ProcessInfo.processInfo.environment["LULL_SEED_CHAT"] == "long" {
            // a thread taller than the screen, to check the page opens on the newest message; LULL_SEED_CHAT_COUNT=300: as long as the
            // server keeps (its 300 visible messages), to check a full thread stays responsive
            let t = clock()
            var long: [ChatMessageDTO] = []
            let count = Self.longSeedChatCount(ProcessInfo.processInfo.environment["LULL_SEED_CHAT_COUNT"])
            for i in 0..<count {
                let n = i / 2 + 1
                let mine = i % 2 == 0
                let text = mine ? "Question \(n): is the afternoon nap still on track?" : "Answer \(n): yes, the next nap is planned near 3:45, a little after the usual window."
                let at: Date = t.addingTimeInterval(Double(i - count) * 120)
                long.append(ChatMessageDTO(id: "l\(i)", kind: mine ? "parent" : "model", text: text, createdAt: at))
            }
            chat = long
        }
        if chat.isEmpty && ProcessInfo.processInfo.environment["LULL_SEED_CHAT"] == "wide" {
            // long lines, to see how wide a chat line gets on a big screen
            let t = clock()
            let long = String(repeating: "Today he is on track and his next nap is planned near 3:45, a little after his usual window, so there is time for a feed first. ", count: 4)
            chat = [ChatMessageDTO(id: "w1", kind: "parent", text: String(long.prefix(260)), createdAt: t.addingTimeInterval(-3000)),
                    ChatMessageDTO(id: "w2", kind: "model", text: long, createdAt: t.addingTimeInterval(-2990))]
        }
        // LULL_SEED_CHAT=showcase: iPad #3 Ask Lull, the authored App Store exchange
        if chat.isEmpty && ProcessInfo.processInfo.environment["LULL_SEED_CHAT"] == "showcase" { seedScreenshotChat() }
        // LULL_SEED_CHAT=caregivers (with LULL_FAMILY=sam): a thread with your own messages and another caregiver's (LUL-35).
        if chat.isEmpty && ProcessInfo.processInfo.environment["LULL_SEED_CHAT"] == "caregivers" {
            let t = clock(), other = members.first { $0.id != me.id }?.id
            chat = [
                ChatMessageDTO(id: "cg1", kind: "parent", text: "He fell asleep at 1:20 in the car.", createdAt: t.addingTimeInterval(-3000), memberId: me.id),
                ChatMessageDTO(id: "cg2", kind: "model", text: "Got it. I will plan the wake around 2:55 PM.", createdAt: t.addingTimeInterval(-2990)),
                ChatMessageDTO(id: "cg3", kind: "parent", text: "He just finished a 120 ml bottle and seems happy.", createdAt: t.addingTimeInterval(-900), memberId: other),
                ChatMessageDTO(id: "cg4", kind: "model", text: "Thanks. His next nap is still planned near 3:35.", createdAt: t.addingTimeInterval(-890)),
            ]
        }
        #if DEBUG
        if chat.isEmpty && ProcessInfo.processInfo.environment["LULL_SEED_CHAT"] == "question" {
            let t = clock()
            let q = QuestionDTO(
                id: "tq",
                items: [QuestionItem(id: "t1", text: "What signs are you seeing?",
                                     options: ["Drooling", "Chewing hands", "Waking more", "Not yet"],
                                     allowText: true)],
                askedAt: t.addingTimeInterval(-240),
                expiresAt: t.addingTimeInterval(660)
            )
            chat = [
                ChatMessageDTO(id: "sq1", kind: "parent", text: "I think he might be teething today.", createdAt: t.addingTimeInterval(-300)),
                ChatMessageDTO(id: "sq2", kind: "question", text: "What signs are you seeing?", createdAt: t.addingTimeInterval(-240), question: q),
            ]
        }
        #endif
        if chat.isEmpty && ProcessInfo.processInfo.environment["LULL_SEED_CHAT"] == "1" {
            let t = clock()
            chat = [ChatMessageDTO(id: "s1", kind: "work", text: "Lull updated the plan", createdAt: t.addingTimeInterval(-7200)),
                    ChatMessageDTO(id: "s2", kind: "parent", text: "he fell asleep at 1:20", createdAt: t.addingTimeInterval(-3000)),
                    ChatMessageDTO(id: "s3", kind: "receipt", text: "Logged sleep from 1:20 PM", createdAt: t.addingTimeInterval(-2990), undo: UndoOp(op: "delete", eventId: "x", event: nil)),
                    ChatMessageDTO(id: "s4", kind: "model", text: "Got it. I will plan the wake around 2:55 PM.", createdAt: t.addingTimeInterval(-2980)),
                    ChatMessageDTO(id: "s5", kind: "work", text: "Lull updated the plan", createdAt: t.addingTimeInterval(-600)),
                    ChatMessageDTO(id: "s6", kind: "model", text: "Today he is on track. His next nap is planned near 3:45, a little after his usual window.", createdAt: t.addingTimeInterval(-590))]
        }
        return ChatHistoryDTO(messages: chat)
    }

    // MARK: Streaming chat

    /// What streams before the reply: deltas, work lines and resets (empty: the reply is one JSON answer, as an older server gives it).
    var streamScript: [ChatStreamEvent] = []
    enum StreamEnd { case done, dropped, errorEvent, droppedUnsaved }
    /// How the stream ends: with `done`; the connection drops (or an `error` event) while the server finishes and saves the turn;
    /// or it drops and nothing is saved.
    var streamEnd = StreamEnd.done
    /// Called before each event is delivered (and once before the end), with the index.
    var onStreamStep: ((Int) async -> Void)?
    /// Pause between events, in milliseconds (the UI tests watch the text grow).
    var streamDelayMs = 0
    /// How long the dots show before the first event.
    var streamFirstDelayMs = 0
    /// The saved reply's text for a question that is not about a sleep, a cold or teething (the long streamed reply's final message).
    var chatReplyOverride: String?
    /// The suggested follow-ups, one per turn in turn (none: an older server).
    var chatSuggestions = ["When should bedtime be tonight?", "Is he getting enough day sleep?", "What if the next nap is short?",
                           "How can I stretch the morning nap?"]
    private var suggestionTurn = 0
    /// How many times a chat message was sent, and how many times the thread was pulled.
    private(set) var chatSendCount = 0

    func streamChat(_ text: String) -> AsyncThrowingStream<ChatStreamEvent, Error> {
        guard !streamScript.isEmpty || streamEnd != .done else {
            return AsyncThrowingStream { c in
                Task { do { c.yield(.done(try await self.sendChat(text))); c.finish() } catch { c.finish(throwing: error) } }
            }
        }
        return AsyncThrowingStream { c in
            Task {
                do {
                    // the errors before a stream starts, as the server answers them
                    try gate("chat"); try scope(write: true); try missing("chat")
                    if billingStatusValue.isFree {
                        throw APIError.server(402, #"{"error":{"code":"subscription_required","message":"An active Lull subscription is required."}}"#)
                    }
                    if streamFirstDelayMs > 0 { try? await Task.sleep(for: .milliseconds(streamFirstDelayMs)) }
                    for (i, e) in streamScript.enumerated() {
                        if let onStreamStep { await onStreamStep(i) }
                        c.yield(e)
                        // time for the app to take it in (and for the UI test to watch the text grow)
                        try? await Task.sleep(for: .milliseconds(max(streamDelayMs, 5)))
                    }
                    if let onStreamStep { await onStreamStep(streamScript.count) }
                    if streamDelayMs > 0 { try? await Task.sleep(for: .milliseconds(streamDelayMs)) }
                    switch streamEnd {
                    case .done: c.yield(.done(try await sendChat(text))); c.finish()
                    case .dropped: _ = try await sendChat(text); c.finish(throwing: ChatStreamFailure.dropped)
                    case .errorEvent: _ = try await sendChat(text); c.yield(.error(code: "server_error", message: "It broke")); c.finish()
                    case .droppedUnsaved: chatSendCount += 1; c.finish(throwing: ChatStreamFailure.dropped)
                    }
                } catch { c.finish(throwing: error) }
            }
        }
    }

    func sendChat(_ text: String) async throws -> ChatTurn {
        chatSendCount += 1
        if let onSend { await onSend() }
        try gate("chat"); try scope(write: true)
        try missing("chat")
        if billingStatusValue.isFree {
            throw APIError.server(402, #"{"error":{"code":"subscription_required","message":"An active Lull subscription is required."}}"#)
        }
        let now = clock()
        if chatModelFailOnce {
            chatModelFailOnce = false
            let failed = ChatMessageDTO(kind: "model", text: ChatFailureRetry.serverFailed, createdAt: now)
            chat.append(ChatMessageDTO(kind: "parent", text: text, createdAt: now)); chat.append(failed)
            return ChatTurn(messages: [failed], update: update(), events: [], suggestion: nil)
        }
        let lower = text.lowercased()
        var out: [ChatMessageDTO] = [ChatMessageDTO(kind: "work", text: "Lull updated the plan", createdAt: now)]
        if Self.escalates(text) { out.append(doctorLine(now, origin: .chat)) }
        var evs: [EventDTO] = []
        if lower.contains("asleep") || lower.contains("nap") || lower.contains("slept") {
            let start = parseTime(lower) ?? now
            let e = EventDTO(type: EventKind.sleep, start: start, end: nil, payload: ["location": "crib"], source: "chat", updatedAt: now)
            put(e); evs.append(e)
            out.append(ChatMessageDTO(kind: "receipt", text: "Logged sleep from \(Fmt.time(start))", createdAt: now,
                                      undo: UndoOp(op: "delete", eventId: e.id, event: nil)))
            out.append(ChatMessageDTO(kind: "model", text: "Got it. I will plan the wake around \(Fmt.time(start.addingTimeInterval(95 * 60))).", createdAt: now))
        } else if lower.contains("teething") {
            let q = QuestionDTO(id: "tq", items: [QuestionItem(id: "t1", text: "What signs are you seeing?", options: ["Drooling", "Chewing hands", "Waking more", "Not yet"], allowText: true)], askedAt: now, expiresAt: now.addingTimeInterval(900))
            out.append(ChatMessageDTO(kind: "question", text: "A quick question about teething.", createdAt: now, question: q))
        } else if lower.contains("cold") || lower.contains("unwell") {
            let q = QuestionDTO(id: "uq", items: [QuestionItem(id: "u1", text: "Temperature?", options: ["None", "Under 38", "38 or higher", "Not checked"], allowText: true)], askedAt: now, expiresAt: now.addingTimeInterval(900))
            out.append(ChatMessageDTO(kind: "question", text: "A quick question.", createdAt: now, question: q))
        } else {
            out.append(ChatMessageDTO(kind: "model", text: chatReplyOverride ?? "Today he is on track. His next nap is planned near 3:45, a little after his usual window.", createdAt: now))
        }
        var suggestion: String?
        if !chatSuggestions.isEmpty { suggestion = chatSuggestions[suggestionTurn % chatSuggestions.count]; suggestionTurn += 1 }
        // on the turn's model row, as the server keeps it (a turn without one, a question card alone, has none)
        if let i = out.lastIndex(where: { $0.kind == "model" }) { out[i].suggestion = suggestion } else { suggestion = nil }
        chat.append(ChatMessageDTO(kind: "parent", text: text, createdAt: now)); chat += out
        return ChatTurn(messages: out, update: update(), events: evs, suggestion: suggestion)
    }

    private func parseTime(_ s: String) -> Date? {
        guard let m = s.range(of: #"(\d{1,2})(?::(\d{2}))?"#, options: .regularExpression) else { return nil }
        let parts = s[m].split(separator: ":").compactMap { Int($0) }
        guard let h = parts.first else { return nil }
        let min = parts.count > 1 ? parts[1] : 0
        let now = clock()
        for hh in [h + 12, h].filter({ $0 < 24 }) {
            if let d = calendar.date(bySettingHour: hh, minute: min, second: 0, of: now), d <= now { return d }
        }
        return nil
    }

    /// How many times the answers route was called.
    private(set) var answerCalls = 0
    /// The `X-Lull-Surface` of the last answer.
    private(set) var lastAnswerSurface: DoctorLineOrigin?
    func answerQuestion(id: String, answers: [QuestionAnswer], surface: DoctorLineOrigin?) async throws -> ChatTurn {
        answerCalls += 1
        lastAnswerSurface = surface
        try gate("answer"); try scope(write: true)
        try missing("questions")
        if let onAnswer { await onAnswer() }
        let now = clock()
        let escalates = answers.contains { Self.escalates($0.option ?? $0.text ?? "") }
        if id == Self.onboardingSetID {
            lastAnswers = answers
            return ChatTurn(messages: escalates ? [doctorLine(now, origin: .onboarding)] : [], update: servesPlan ? update() : nil, events: nil)
        }
        // as the server: an answer that does not say where is Home's
        let origin: DoctorLineOrigin = surface == .chat ? .chat : .home
        if id == "q1" {
            // Items left out stay open; the answer to this request still carries the doctor line.
            answeredItemIDs.formUnion(answers.map(\.itemId))
            if answeredItemIDs.count < 2 {
                return ChatTurn(messages: escalates ? [doctorLine(now, origin: origin)] : [], update: update(), events: nil)
            }
            answeredItemIDs = []
        }
        hasQuestion = false
        questionPreset = nil
        var msgs = [ChatMessageDTO(kind: "work", text: "Lull updated the plan", createdAt: now)]
        if escalates { msgs.append(doctorLine(now, origin: origin)) }
        if id == "tq" || id == "uq" {
            let kind = id == "tq" ? "teething" : "unwell"
            statuses.append(kind)
            let e = EventDTO(type: EventKind.status, start: now, payload: ["kind": .string(kind == "unwell" ? "sick" : kind)], source: "chat", updatedAt: now)
            put(e)
            msgs.append(ChatMessageDTO(kind: "receipt", text: "Logged \(kind) status", createdAt: now, undo: UndoOp(op: "delete", eventId: e.id, event: nil)))
            msgs.append(ChatMessageDTO(kind: "model", text: "Thanks. Naps may run short today, so I loosened the plan.", createdAt: now))
            chat += msgs
            return ChatTurn(messages: msgs, update: update(), events: [e])
        }
        msgs.append(ChatMessageDTO(kind: "model", text: "Thanks, that helps.", createdAt: now))
        return ChatTurn(messages: msgs, update: update(), events: nil)
    }

    // MARK: Baby, onboarding questions and the first plan

    /// The server's rules for `PATCH /api/baby` (server/lib/account.ts), ported.
    func updateBaby(_ f: BabyFields) async throws -> BabyDTO {
        try gate("baby"); try scope(write: true)
        var baby = scopedBaby; defer { scopedBaby = baby }
        func refuse(_ m: String) -> APIError { .server(400, #"{"error":{"code":"invalid_request","message":"\#(m)"}}"#) }
        let name = f.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...100).contains(name.count) else { throw refuse("name: must be 1 to 100 characters") }
        let day = #"^\d{4}-\d{2}-\d{2}$"#
        guard f.birthDate.range(of: day, options: .regularExpression) != nil else { throw refuse("birthDate: must be a date as YYYY-MM-DD") }
        if let d = f.dueDate, d.range(of: day, options: .regularExpression) == nil { throw refuse("dueDate: must be a date as YYYY-MM-DD") }
        guard Set(f.feedingTypes).isSubset(of: ["breast", "pumped", "formula", "solids"]) else { throw refuse("feedingTypes: unknown type") }
        let tomorrow = Self.ymd(clock().addingTimeInterval(86_400))
        if f.birthDate > tomorrow { throw refuse("birthDate: must not be after today") }
        baby.name = name; baby.birthDate = f.birthDate; baby.dueDate = f.dueDate; baby.feedingTypes = Array(Set(f.feedingTypes)).sorted()
        if let p = f.pronoun { baby.pronoun = p.rawValue }
        if let d = f.dreamFeed { baby.dreamFeed = d }
        return baby
    }

    private(set) var patchBabyCalls = 0
    var onPatchBaby: (() async -> Void)?
    func patchBaby(_ patch: BabyPatch) async throws -> BabyDTO {
        try gate("baby"); try scope(write: true)
        patchBabyCalls += 1
        if let onPatchBaby { await onPatchBaby() }
        var baby = scopedBaby
        baby.pronoun = patch.pronoun.rawValue
        scopedBaby = baby
        return baby
    }

    private static func ymd(_ d: Date) -> String {
        var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!
        let p = c.dateComponents([.year, .month, .day], from: d)
        return String(format: "%04d-%02d-%02d", p.year!, p.month!, p.day!)
    }

    static let onboardingSetID = "oq-1"

    func onboardingQuestions() async throws -> QuestionDTO {
        try gate("onboardingQuestions"); try missing("onboarding"); try scope(write: true)
        if billingStatusValue.isFree {
            throw APIError.server(402, #"{"error":{"code":"subscription_required","message":"An active Lull subscription is required."}}"#)
        }
        // The server gives the model only the tools the device lists.
        guard lastDevice?.toolManifest.contains("ask_question@1") == true else {
            throw APIError.server(409, #"{"error":{"code":"tools_missing","message":"The app does not list ask_question@1."}}"#)
        }
        if !billingStatusValue.isManaged {
            guard key != nil else { throw APIError.server(409, #"{"error":{"code":"no_key","message":"Add an OpenRouter key first."}}"#) }
        }
        if let onQuestions { await onQuestions() }
        let t = clock()
        return QuestionDTO(id: Self.onboardingSetID, items: [
            QuestionItem(id: "oq-1a", text: "What time does he usually wake up?", options: ["Before 6:30", "6:30 to 7:30", "After 7:30"], allowText: true),
            QuestionItem(id: "oq-1b", text: "How many naps does he take?", options: ["2", "3", "4 or more"]),
            QuestionItem(id: "oq-1c", text: "Does he have a dream feed?", options: ["Yes", "No"]),
            QuestionItem(id: "oq-1d", text: "Where does he settle best for naps?", options: ["Crib", "In arms", "Stroller"], allowText: true),
        ], askedAt: t, expiresAt: t.addingTimeInterval(900))
    }

    func requestPlan(reason: String) async throws -> PlanUpdate {
        try gate("plan"); try missing("plan"); try scope(write: true)
        if billingStatusValue.isFree {
            throw APIError.server(402, #"{"error":{"code":"subscription_required","message":"An active Lull subscription is required."}}"#)
        }
        guard lastDevice?.toolManifest.contains("update_plan@1") == true else {
            throw APIError.server(409, #"{"error":{"code":"tools_missing","message":"The app does not list update_plan@1."}}"#)
        }
        planReasons.append(reason)
        if let onPlan { await onPlan() }
        let t = clock()
        let nap = t.addingTimeInterval(100 * 60)
        let bed = max(at(19, 10), t.addingTimeInterval(5 * 3600))
        let open = plan.nightKnown && plan.night?.endedAt == nil ? plan.night : nil
        // LUL-121: a night that onboarding just opened (an open sleep that began in the evening or before 5:00). The server's plan then holds
        // a bedtime row that IS this night (sleepEventId set, likely = the start, the morning wake in its gradient).
        // The server also holds the night open while the baby is awake in it (an ended sleep and no day start after it).
        let evs = stored.values.map(\.event).filter { !$0.deleted }
        let nightSleep = evs.filter({ $0.type == EventKind.sleep && $0.end == nil }).max(by: { $0.start < $1.start })
            ?? evs.filter({ e in (calendar.component(.hour, from: t) >= 18 || calendar.component(.hour, from: t) < 6) && e.type == EventKind.sleep && e.end != nil && !evs.contains(where: { $0.type == EventKind.dayStart && $0.start >= (e.end ?? e.start) }) }).max(by: { $0.start < $1.start })
        if reason == "onboarding", let o = nightSleep,
           calendar.component(.hour, from: o.start) >= 18 || calendar.component(.hour, from: o.start) < 5 {
            let h = calendar.component(.hour, from: o.start)
            let morning = calendar.date(byAdding: .day, value: h < 5 ? 0 : 1, to: calendar.startOfDay(for: o.start)) ?? o.start
            func m(_ hh: Int, _ mm: Int) -> Date { calendar.date(bySettingHour: hh, minute: mm, second: 0, of: morning) ?? morning }
            var night = PlanRow(id: "p-night", kind: PlanKind.bedtime, earliest: o.start, likely: o.start, latest: o.start,
                                gradient: Gradient(canWakeFrom: m(6, 0), shouldWakeBy: m(6, 45), mustWakeBy: m(7, 15)), sleepEventId: o.id)
            night.why = "The night in progress."
            plan = PlanDTO(rows: [night, napRow(id: "p-n1", likely: m(9, 30)),
                                  napRow(id: "p-bed", likely: calendar.date(byAdding: .hour, value: 10, to: m(9, 30)) ?? m(19, 30), kind: PlanKind.bedtime)],
                           dayStart: o.start, createdAt: t)
            plan.night = NightDTO(sleepEventId: o.id, startedAt: o.start); plan.nightKnown = true
            return update(line: "Asleep since \(Fmt.time(o.start, calendar: calendar)). Morning from \(Fmt.time(m(6, 0), calendar: calendar)).")
        }
        plan = PlanDTO(rows: [napRow(id: "p-n1", likely: nap), napRow(id: "p-bed", likely: bed, kind: PlanKind.bedtime)],
                       dayStart: t.addingTimeInterval(-7 * 3600), createdAt: t)
        // the night still open stays open in the new plan, as on the server (LULL_EVENING, LULL_PLAN_NIGHT=open)
        if ProcessInfo.processInfo.environment["LULL_EVENING"] == "1", let open { plan.night = open; plan.nightKnown = true }
        return update(line: "First plan for today.")
    }

    func registerDevice(_ device: DeviceInfo) async throws {
        registerCount += 1
        try gate("registerDevice")
        lastDevice = device; apnsToken = device.apnsToken
        devices.append(device)
    }
    /// Every `PATCH /device` body, in order.
    private(set) var devices: [DeviceInfo] = []

    func upsertLiveActivity(_ registration: LiveActivityRegistration) async throws {
        try gate("liveActivity")
        guard allBabies.contains(where: { $0.id == registration.babyId }) else {
            throw APIError.server(404, #"{"error":{"code":"baby_not_found","message":"There is no such baby."}}"#)
        }
        liveActivities = liveActivities.filter { $0.value.babyId != registration.babyId }
        liveActivities[registration.activityId] = registration
    }
    func deleteLiveActivity(activityId: String) async throws {
        try gate("liveActivity")
        deletedLiveActivities.append(activityId)
        liveActivities[activityId] = nil
    }

    func billingStatus() async throws -> BillingStatusDTO {
        try gate("billingStatus"); try missing("billing")
        return billingStatusValue
    }
    /// The mock server keeps no events.
    func sendTelemetry(_ payload: TelemetryPayload) async throws {}
    func syncBilling(signedTransactionInfo: String, signedRenewalInfo: String) async throws -> BillingStatusDTO {
        try gate("billingSync"); try missing("billing"); try ownerOnly()
        syncBillingCalls.append(BillingSyncRequest(signedTransactionInfo: signedTransactionInfo, signedRenewalInfo: signedRenewalInfo))
        let productID = signedTransactionInfo.hasPrefix("mock-tx-") ? String(signedTransactionInfo.dropFirst("mock-tx-".count)) : BillingProductID.standardMonthly
        let tier = BillingProductID.tier(for: productID) ?? .standard
        let cadence = BillingProductID.cadence(for: productID) ?? .monthly
        let statusKind: BillingStatusKind = BillingProductID.hasFreeTrial(tier: tier) ? .trial : .active
        billingStatusValue = BillingStatusDTO.sample(tier: tier, cadence: cadence, status: statusKind, isPayer: true, payerName: me.displayName, appAccountToken: billingStatusValue.appAccountToken)
        return billingStatusValue
    }

    private func settingsDTO() -> SettingsDTO {
        if billingStatusValue.isManaged && !billingStatusValue.preferByok {
            return SettingsDTO(keyMasked: nil, hasOpenRouterKey: key != nil, creditLeftUsd: nil, model: nil, reasoning: nil,
                               todayCostUsd: nil, toolSupport: nil, shortlist: [], modelListed: nil, preferByok: false, volumeUnit: volumeUnit)
        }
        // no key, no credit to show (the real server leaves creditLeftUsd out)
        return SettingsDTO(keyMasked: key.map { "sk-or-…" + $0.suffix(4) }, hasOpenRouterKey: key != nil, creditLeftUsd: key == nil ? nil : 4.37, model: model, reasoning: reasoning,
                           todayCostUsd: 0.083, toolSupport: !model.contains("no-tools"),
                           shortlist: [ModelChoice(id: "anthropic/claude-sonnet-5.5", name: "Claude Sonnet 5.5"),
                                       ModelChoice(id: "google/gemini-3-flash", name: "Gemini 3 Flash"),
                                       ModelChoice(id: "openai/gpt-5-mini", name: "GPT-5 mini")],
                           preferByok: billingStatusValue.isManaged && billingStatusValue.preferByok, volumeUnit: volumeUnit)
    }
    /// Keeps the billing answer in step with the key and the opt-in, as the real server derives it.
    private func syncByokBilling() {
        let byokExecution = billingStatusValue.tier == .byok || (billingStatusValue.isManaged && billingStatusValue.preferByok)
        billingStatusValue.byokKeyNeeded = byokExecution && key == nil
        if billingStatusValue.isManaged && billingStatusValue.preferByok { billingStatusValue.steppedDown = false }
    }
    func setPreferByok(_ on: Bool) async throws -> SettingsDTO {
        try check(); try gate("settings"); try missing("settings"); try ownerOnly()
        guard billingStatusValue.isActive else { throw Self.familyError(403, "subscription_required") }
        guard billingStatusValue.isManaged else { throw Self.familyError(400, "invalid_setting") }
        lastPreferByok = on
        billingStatusValue.preferByok = on
        let pendingDowngrade = BillingProductID.tier(for: billingStatusValue.autoRenewProductId ?? "") == .byok
        if !on && !pendingDowngrade { key = nil }
        syncByokBilling()
        return settingsDTO()
    }
    func deleteKey() async throws -> SettingsDTO {
        try check(); try gate("key"); try missing("settings"); try ownerOnly()
        deleteKeyCalls += 1
        key = nil
        billingStatusValue.preferByok = false
        syncByokBilling()
        return settingsDTO()
    }
    func settings() async throws -> SettingsDTO { try gate("settings"); try missing("settings"); return settingsDTO() }
    private(set) var modelRequests = 0
    /// Tests: how long a models request takes.
    var modelsDelay: Duration?
    func models(query: String?) async throws -> [ModelInfo] {
        try check(); try gate("models"); try missing("models")
        modelRequests += 1
        if let d = modelsDelay { try await Task.sleep(for: d) }
        func m(_ id: String, _ name: String, _ p: String, _ a: Double?, _ b: Double?, rec: Bool = false) -> ModelInfo {
            ModelInfo(id: id, name: name, provider: p, contextLength: 200_000, promptUsdPerMillion: a, completionUsdPerMillion: b, recommended: rec)
        }
        let all = [m("anthropic/claude-sonnet-5.5", "Claude Sonnet 5.5", "Anthropic", 3, 15, rec: true),
                   m("google/gemini-3-flash", "Gemini 3 Flash", "Google", 0.15, 0.6, rec: true),
                   m("openai/gpt-5-mini", "GPT-5 mini", "OpenAI", 0.25, 2, rec: true),
                   m("anthropic/claude-haiku-5", "Claude Haiku 5", "Anthropic", 0.8, 4),
                   m("meta-llama/llama-4-70b", "Llama 4 70B", "Meta", 0.6, 0.6),
                   m("mistralai/mistral-large", "Mistral Large", "Mistral", 2, 6),
                   m("deepseek/deepseek-v4", "DeepSeek V4", "DeepSeek", 0.3, 1.1),
                   m("x/free-model", "Free Model", "X", 0, 0)]
        let words = (query ?? "").lowercased().split(separator: " ").map(String.init)
        return all.filter { i in words.allSatisfy { (i.id + " " + i.name + " " + i.provider).lowercased().contains($0) } }
    }
    func updateSettings(model: String?, reasoning: String?) async throws -> SettingsDTO {
        if let onSettings { await onSettings() }
        try gate("settings"); try gate("settingsUpdate"); try missing("settings"); try ownerOnly()
        lastSettingsUpdate = (model, reasoning)
        if let model { self.model = model }
        if let reasoning { self.reasoning = reasoning }
        return settingsDTO()
    }
    func setKey(_ key: String) async throws -> SettingsDTO {
        try check(); try gate("key"); try missing("settings"); try ownerOnly()
        // A real server checks the key with OpenRouter; the mock accepts what looks like one.
        guard key.hasPrefix("sk-or-") else { throw APIError.server(400, #"{"error":{"code":"invalid_key","message":"OpenRouter did not accept the key."}}"#) }
        keyReceived = key; self.key = key
        syncByokBilling()
        if undecodableKeyOnce { undecodableKeyOnce = false; throw APIError.undecodable }
        return settingsDTO()
    }
    func debugCalls() async throws -> [DebugCall] {
        try gate("settings"); try missing("debug")
        // today, then yesterday evening, then three days ago; a call that timed out idle and one that hit the turn's cap
        let ago: [TimeInterval] = [0, 600, 1200, 1800, 26 * 3600, 74 * 3600]
        return (0..<6).map { i in
            DebugCall(id: "c\(i)", createdAt: clock().addingTimeInterval(-ago[i]), purpose: i % 3 == 0 ? "chat" : "plan",
                      model: model, totalTokens: 2400 + i * 130, costUsd: 0.004 + Double(i) * 0.0007, latencyMs: 3100 + i * 210,
                      outcome: i == 4 ? "repaired" : (i == 1 || i == 5 ? "timeout" : "ok"), tools: ["update_plan", "set_sleep_gradient"],
                      validation: i == 1 ? "idle_timeout" : (i == 5 ? "total_timeout" : nil),
                      // the newest calls hit the prompt cache (one also wrote to it); the oldest are from before the server sent it
                      cachedTokens: i < 4 ? 1800 + i * 100 : nil, cacheWriteTokens: i < 4 ? (i == 2 ? 600 : 0) : nil)
        }
    }
    /// LUL-68: the grouped Debug list, newest first. A chat turn (the same numbers as the newest flat call), a plan that timed out idle,
    /// a plan that needed a bounds correction (two calls), and yesterday's redacted managed turn (no cost, no model).
    /// `LULL_DEBUG_TURNS=off`, `missingRoutes` "debugTurns" or "debug": a 404, as from an older server.
    func debugTurns() async throws -> [DebugTurn] {
        try gate("settings"); try gate("debugTurns"); try missing("debug"); try missing("debugTurns")
        if ProcessInfo.processInfo.environment["LULL_DEBUG_TURNS"] == "off" { throw APIError.server(404, "not found") }
        let t0 = clock()
        let tools = ["update_plan", "set_sleep_gradient"]
        let chat = DebugCall(id: "tc0", createdAt: t0, purpose: "chat", model: model, totalTokens: 2400, costUsd: 0.004, latencyMs: 3100,
                             outcome: "ok", tools: tools, validation: nil, cachedTokens: 1800, cacheWriteTokens: 0, turnId: "turn0", step: 1)
        let timeout = DebugCall(id: "tc1", createdAt: t0.addingTimeInterval(-600), purpose: "plan", model: model, totalTokens: 2530,
                                costUsd: 0.0047, latencyMs: 20012, outcome: "timeout", tools: [], validation: "idle_timeout", cachedTokens: 1900,
                                cacheWriteTokens: 0, turnId: "turn1", step: 1)
        let first = DebugCall(id: "tc2", createdAt: t0.addingTimeInterval(-1240), purpose: "plan", model: model, totalTokens: 13900,
                              costUsd: 0.07, latencyMs: 20000, outcome: "ok", tools: tools, validation: "bounds: feed_inside_nap",
                              cachedTokens: 11000, cacheWriteTokens: 600, turnId: "turn2", step: 1)
        let fix = DebugCall(id: "tc3", createdAt: t0.addingTimeInterval(-1200), purpose: "plan", model: model, totalTokens: 13985,
                            costUsd: 0.07, latencyMs: 21000, outcome: "ok", tools: tools, validation: nil, cachedTokens: 11518,
                            cacheWriteTokens: 0, turnId: "turn2", step: 2, retryReason: "bounds")
        let managed = DebugCall(id: "tc4", createdAt: t0.addingTimeInterval(-26 * 3600), purpose: "plan", model: nil, totalTokens: 2920,
                                costUsd: nil, latencyMs: 3940, outcome: "ok", tools: tools, validation: nil, cachedTokens: 2000,
                                cacheWriteTokens: 0, billingMode: "managed", turnId: "turn3", step: 1)
        return [
            DebugTurn(turnId: "turn0", createdAt: chat.createdAt, purpose: "chat", label: "Chat", callCount: 1, retryReasons: [],
                      totalTokens: 2400, cachedTokens: 1800, cacheWriteTokens: 0, costUsd: 0.004, estimated: false, latencyMs: 3100,
                      outcome: "ok", calls: [chat]),
            DebugTurn(turnId: "turn1", createdAt: timeout.createdAt, purpose: "plan", label: "Plan", callCount: 1, retryReasons: [],
                      totalTokens: 2530, cachedTokens: 1900, cacheWriteTokens: 0, costUsd: 0.0047, estimated: false, latencyMs: 20012,
                      outcome: "timeout", calls: [timeout]),
            DebugTurn(turnId: "turn2", createdAt: first.createdAt, purpose: "plan", label: "Plan · 2 model calls (correction: feed inside nap)",
                      callCount: 2, retryReasons: ["bounds"], totalTokens: 27885, cachedTokens: 22518, cacheWriteTokens: 600, costUsd: 0.14,
                      estimated: false, latencyMs: 41000, outcome: "ok", calls: [first, fix]),
            DebugTurn(turnId: "turn3", createdAt: managed.createdAt, purpose: "plan", label: "Plan", callCount: 1, retryReasons: [],
                      totalTokens: 2920, cachedTokens: 2000, cacheWriteTokens: 0, costUsd: nil, estimated: nil, latencyMs: 3940,
                      outcome: "ok", calls: [managed]),
        ]
    }
    func signOut() async throws { try gate("signOut"); signedOut = true }
    func deleteAccount() async throws { try gate("deleteAccount"); deleted = true }
    /// The Watch tokens this mock has minted (the last one is the live one) and how many were revoked.
    private(set) var watchMints = 0
    private(set) var lastWatchToken: String?
    private(set) var watchRevokes = 0
    /// The `watchKey` of every mint and of every revoke (nil: a legacy mint, or a blanket revoke).
    private(set) var watchMintKeys: [String?] = []
    private(set) var watchRevokeKeys: [String?] = []
    func mintWatchToken(appBuild: String?, watchKey: String?) async throws -> String {
        try gate("mintWatchToken")
        watchMintKeys.append(watchKey)
        watchMints += 1
        let token = "lull_dt_mockwatch\(watchMints)"
        lastWatchToken = token
        return token
    }
    func revokeWatchToken(watchKey: String?) async throws {
        try gate("revokeWatchToken"); watchRevokeKeys.append(watchKey); watchRevokes += 1; lastWatchToken = nil
    }

    /// The sleep a 409 names is on the server: a refresh brings it in.
    private func seedConflictSleep(_ o: OpenSleepInfo) {
        guard stored[o.id] == nil else { return }
        var e = EventDTO(id: o.id, type: EventKind.sleep, start: o.start, payload: ["location": "crib"], source: "tap", updatedAt: o.start, memberId: o.startedBy?.memberId)
        e.deletedAt = nil
        put(e)
    }

    /// LUL-112: a sleep the server has (another phone started it).
    func seedServerEvent(_ e: EventDTO) { put(e) }

    /// LUL-112's switches (see AppEnvironment).
    func applyOpenSleepSwitches(_ env: [String: String]) {
        if env["LULL_OPEN_SLEEP_BY"] == "sam" {
            addPartner()
            for id in [Self.seedOpenNapID, Self.seedNightID] { if var e = stored[id]?.event, e.end == nil { e.memberId = "m-sam"; put(e) } }
        }
        if env["LULL_OPEN_SLEEP_RACE"] == "1" {
            // LULL_OPEN_SLEEP_AGE=<seconds>: how long ago the other phone started it (default 30 minutes)
            let age = TimeInterval(env["LULL_OPEN_SLEEP_AGE"] ?? "") ?? 30 * 60
            let t = clock().addingTimeInterval(-age)
            openSleepConflict = OpenSleepInfo(id: "7a7a7a7a-0000-4000-8000-0000000000a1", start: t,
                                              isNight: EventDTO.opensNightByClock(start: t, rows: plan.rows, calendar: calendar), expectedWakeAt: nil,
                                              startedBy: .init(memberId: "m-sam", name: "Sam"))
        }
        if env["LULL_OPEN_SLEEP_OLD"] == "1" {
            // Only a sleep forgotten open since the evening before last: the days between are empty, so History's + is offered there
            stored.removeAll()
            let t = clock().addingTimeInterval(-44 * 3600)
            put(EventDTO(id: "7a7a7a7a-0000-4000-8000-0000000000b1", type: EventKind.sleep, start: t, payload: ["location": "crib"], source: "tap", updatedAt: t))
        }
        if env["LULL_AUTO_ENDED"] == "1",
           var e = stored.values.map(\.event).filter({ $0.type == EventKind.sleep && $0.end != nil && !$0.deleted }).max(by: { $0.start < $1.start }) {
            e.endedBy = "auto"; put(e)
        }
    }

    // MARK: Family (members, invites, roles)

    /// Who the server says wrote an event this phone sends: the signed-in member.
    var memberForWrites: String? = "m-me"
    /// LULL_PARTNER=1: Sam is a caregiver in the family and logged the 10:58 bottle (with a note); the diaper after it is yours.
    func addPartner() {
        let sam = MemberDTO(id: "m-sam", displayName: "Sam", role: .caregiver)
        if !members.contains(where: { $0.id == sam.id }) { members.append(sam) }
        for (id, member, note) in [("seed-feed-c", sam.id, "Took it slowly, burped twice"), ("seed-diaper-d", myID, nil as String?)] {
            guard var e = stored[id]?.event else { continue }
            e.memberId = member
            if let note { e.payload["note"] = .string(note) }
            put(e)
        }
    }


    /// LULL_BOTTLE_HISTORY=n: seeds n finished 120 ml bottles (>= 36 h before now) for LUL-137's >=3-bottles-in-7d rule.
    func seedBottleHistory(count: Int) {
        guard count > 0 else { return }
        let now = clock()
        for i in 0..<count {
            let a = now.addingTimeInterval(-Double(36 + i * 4) * 3600)
            put(EventDTO(id: "seed-bottle-hist-\(i)", type: EventKind.bottle, start: a, end: a,
                         payload: ["milk": "formula", "offeredMl": 120, "takenMl": 120], updatedAt: a))
        }
    }

    /// LULL_DEMO=day|replan: the App Store screenshot demo family (`ScreenshotDemo`): Arden's day at 3:30 PM, logged by Alex (this phone)
    /// and Sam, with the authored re-plan made after his short morning nap. `replan`: Home also shows the planner's re-plan line.
    /// Replaces the seeded day (history from LULL_STATS_HISTORY and LULL_BOTTLE_HISTORY stays); the plan rows still to come are served exactly as authored.
    func useScreenshotDemo(replan: Bool) {
        let now = clock()
        guard let demo = try? ScreenshotDemo.replan() else { return }
        baby = BabyDTO(id: baby.id, name: ScreenshotDemo.babyName, birthDate: "2026-05-12", dueDate: nil, feedingTypes: ["breast", "formula"],
                       pronoun: "he", colorIndex: baby.colorIndex ?? 0)
        if let i = members.firstIndex(where: { $0.id == myID }) { members[i].displayName = ScreenshotDemo.ownerName }
        members.removeAll { $0.id != myID }
        members.append(MemberDTO(id: "m-sam", displayName: ScreenshotDemo.caregiverName, role: .caregiver))
        // the seeded day goes (its ids are "seed-…" and the seeded night's and open nap's UUIDs); bottle history stays (LUL-137 / LUL-150)
        for id in stored.keys where (id.hasPrefix("seed-") && !id.hasPrefix("seed-bottle-hist-")) || id == Self.seedNightID || id == Self.seedOpenNapID {
            stored.removeValue(forKey: id)
        }
        func e(_ id: String, _ type: String, _ start: Date, _ end: Date?, _ p: [String: JSONValue], by member: String = "m-me",
               source: String = "tap", planned: PlanRow? = nil) {
            // a bottle was last written when it was logged, not now (BottleFollowUp reads a recent write as a late log, LUL-81)
            let written = type == EventKind.bottle ? min(now, end ?? start) : now
            var ev = EventDTO(id: id, type: type, start: start, end: end, payload: p, source: source, updatedAt: written, memberId: member)
            ev.plannedRow = planned
            if start < now { put(ev) }
        }
        let rebased = (before: demo.before.plan.map { ScreenshotDemo.rebase($0, onto: now, calendar: calendar) },
                       after: demo.after.plan.map { ScreenshotDemo.rebase($0, onto: now, calendar: calendar) })
        e("seed-last-night", EventKind.sleep, at(19, 30, dayOffset: -1), at(6, 50), ["location": "crib"])
        e("seed-breast-am", EventKind.breast, at(7, 0), at(7, 16), ["sides": ["left", "right"], "sideSeconds": ["left": 540, "right": 420]])
        e("seed-diaper-am", EventKind.diaper, at(7, 20), at(7, 20), ["kind": "wet"])
        e("seed-nap0", EventKind.sleep, at(9, 10), at(9, 55), ["location": "crib"], planned: rebased.before?.rows.first { $0.id == "nap-1" })
        e("seed-bottle-am", EventKind.bottle, at(10, 30), at(10, 30), ["milk": "formula", "offeredMl": 120, "takenMl": 110, "note": "Took it slowly, burped twice"],
          by: "m-sam")
        e("seed-diaper-mid", EventKind.diaper, at(11, 5), at(11, 5), ["kind": "both"], by: "m-sam")
        e("seed-nap1", EventKind.sleep, at(12, 5), at(13, 25), ["location": "crib"], planned: rebased.after?.rows.first { $0.id == "nap-2" })
        e("seed-bottle", EventKind.bottle, at(13, 40), at(13, 40), ["milk": "formula", "offeredMl": 120, "takenMl": 120], by: "m-sam")
        e("seed-diaper-pm", EventKind.diaper, at(14, 50), at(14, 50), ["kind": "wet"])
        if var p = rebased.after {
            p.rows = p.rows.filter { $0.latest > now }
            plan = p
        }
        demoStatusLine = replan ? demo.after.statusLine : nil
        demoActive = true
    }
    /// The screenshot demo is on: every plan update carries `demoStatusLine` (nil: no line), never the mock's own lines.
    private var demoActive = false
    private var demoStatusLine: String?
    /// iPad #3 Ask Lull: the authored exchange (`ScreenshotDemo.askLullChat`).
    func seedScreenshotChat() { chat = ScreenshotDemo.chat(now: clock()) }

    private(set) var members: [MemberDTO] = [MemberDTO(id: "m-me", displayName: "Clement", role: .owner)]
    private let myID = "m-me"
    /// LUL-187: per-caregiver feed prep preferences on the mock server (caller's own `member` row).
    var feedPrepEnabled: Bool? = nil
    var feedPrepLeadMin: Int = PrepareReminders.defaultLead
    /// LUL-187: server kill switch (`LULL_FEED_PREP_SERVER_ENABLED=0` sets false).
    var feedPrepServerEnabled: Bool = true
    /// Every `PATCH /api/account` feed prep call, in order, for unit test assertions.
    private(set) var feedPrepPatches: [(enabled: Bool?, leadMin: Int?)] = []
    private var invites: [String: (invite: InviteDTO, used: Bool)] = [:]
    private var foreignInvites: [String: (inviter: String, babies: [String], expiresAt: Date, used: Bool)] = [:]
    private(set) var leftFamily = false
    /// A family has data when this phone has babies; joining another family then asks first.
    var hasFamilyData = true
    private var me: MemberDTO { members.first { $0.id == myID }! }
    private var selfMember: MemberDTO {
        var m = me
        m.feedPrepEnabled = feedPrepEnabled
        m.feedPrepLeadMin = feedPrepLeadMin
        return m
    }
    private func accountDTO() -> AccountDTO {
        AccountDTO(member: selfMember, members: members, feedPrepServerEnabled: feedPrepServerEnabled)
    }
    private func requireOwner() throws { if me.role != .owner { throw Self.familyError(403, "owner_required") } }
    /// The server refuses a caregiver the key, the model and reasoning, adding and removing a baby (#190).
    private func ownerOnly() throws {
        guard me.role == .owner else { throw Self.familyError(403, OwnerOnly.code) }
    }
    static func familyError(_ status: Int, _ code: String, _ extra: String = "") -> APIError {
        .server(status, #"{"error":{"code":"\#(code)","message":"\#(code)"\#(extra)}}"#)
    }
    /// The test clock moves on (invites expire).
    private var clockSkew: TimeInterval = 0
    func advance(by s: TimeInterval) { clockSkew += s }
    private var now: Date { clock().addingTimeInterval(clockSkew) }

    /// This phone is a caregiver in someone else's family (a joined account).
    func becomeCaregiver(owner: String = "Jordan") {
        members = [MemberDTO(id: "m-owner", displayName: owner, role: .owner), MemberDTO(id: myID, displayName: "Clement", role: .caregiver)]
    }
    /// Another person scans my newest invite and joins (a caregiver, named).
    func simulateJoin(name: String?) {
        if let key = invites.keys.sorted(by: { invites[$0]!.invite.expiresAt < invites[$1]!.invite.expiresAt }).last { invites[key]?.used = true }
        members.append(MemberDTO(id: "m-" + UUID().uuidString.prefix(8).lowercased(), displayName: name, role: .caregiver))
    }
    /// An invite from another family, for this phone to accept.
    func prepareInvite(token: String, inviter: String, babies: [String]) {
        foreignInvites[token] = (inviter, babies, now.addingTimeInterval(86_400), false)
    }
    func expireForeignInvite(token: String) { foreignInvites[token]?.expiresAt = now.addingTimeInterval(-1) }

    func account() async throws -> AccountDTO { try gate("account"); return accountDTO() }
    func setDisplayName(_ name: String) async throws -> AccountDTO {
        try gate("setDisplayName")
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...40).contains(n.count) else { throw Self.familyError(400, "invalid_name") }
        if let i = members.firstIndex(where: { $0.id == myID }) { members[i].displayName = n }
        return accountDTO()
    }
    func setFeedPrepPrefs(enabled: Bool?, leadMin: Int?) async throws -> AccountDTO {
        try gate("setFeedPrepPrefs")
        guard enabled != nil || leadMin != nil else { throw Self.familyError(400, "invalid_request") }
        if let leadMin, !PrepareReminders.leadOptions.contains(leadMin) { throw Self.familyError(400, "invalid_request") }
        feedPrepPatches.append((enabled, leadMin))
        if let enabled { feedPrepEnabled = enabled }
        if let leadMin { feedPrepLeadMin = leadMin }
        return accountDTO()
    }
    func createInvite() async throws -> InviteDTO {
        try gate("createInvite"); try requireOwner()
        guard members.count < 7 else { throw Self.familyError(409, "family_full") }
        let token = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        let inv = InviteDTO(id: "inv-" + token.prefix(6), token: token, url: URL(string: "https://lull.family/join/" + token)!, expiresAt: now.addingTimeInterval(86_400))
        invites[inv.id] = (inv, false)
        return inv
    }
    func cancelInvite(id: String) async throws {
        try gate("cancelInvite"); try requireOwner()
        guard let i = invites[id] else { throw Self.familyError(404, "not_found") }
        if i.used { throw Self.familyError(409, "invite_used") }
        invites[id] = nil
    }
    func previewInvite(token: String) async throws -> InvitePreviewDTO {
        try gate("previewInvite")
        if let f = foreignInvites[token] {
            if f.used { throw Self.familyError(410, "invite_used") }
            if f.expiresAt < now { throw Self.familyError(410, "invite_expired") }
            return InvitePreviewDTO(inviterName: f.inviter, babyNames: f.babies)
        }
        guard let i = invites.values.first(where: { $0.invite.token == token }) else { throw Self.familyError(404, "invite_not_found") }
        if i.used { throw Self.familyError(410, "invite_used") }
        if i.invite.expiresAt < now { throw Self.familyError(410, "invite_expired") }
        return InvitePreviewDTO(inviterName: me.displayName, babyNames: allBabies.map { $0.name ?? "Baby" })
    }
    func acceptInvite(token: String, leaveAndDelete: Bool) async throws -> AcceptInviteResponse {
        try gate("acceptInvite")
        guard let f = foreignInvites[token] else { throw Self.familyError(404, "invite_not_found") }
        if f.used { throw Self.familyError(410, "invite_used") }
        if f.expiresAt < now { throw Self.familyError(410, "invite_expired") }
        if hasFamilyData && !leaveAndDelete { throw Self.familyError(409, "leave_confirmation_required", #","willDeleteOldFamily":true"#) }
        foreignInvites[token]?.used = true
        let babies = f.babies.enumerated().map { BabyDTO(id: "joined-baby-\($0.offset)", name: $0.element, birthDate: nil, dueDate: nil, feedingTypes: []) }
        members = [MemberDTO(id: "m-owner", displayName: f.inviter, role: .owner), MemberDTO(id: myID, displayName: me.displayName ?? "Clement", role: .caregiver)]
        // the family's babies are this account's now
        if let first = babies.first { baby = first; otherBabies = Array(babies.dropFirst()) }
        hasFamilyData = false
        return AcceptInviteResponse(member: selfMember, members: members, babies: babies,
                                    duplicateSubscriptionWarning: duplicateSubscriptionOnAccept ? true : nil)
    }
    func makeOwner(memberID: String) async throws -> AccountDTO {
        try gate("makeOwner"); try requireOwner()
        guard let i = members.firstIndex(where: { $0.id == memberID }) else { throw Self.familyError(404, "not_found") }
        members[i].role = .owner
        return accountDTO()
    }
    func removeMember(id: String) async throws {
        try gate("removeMember"); try requireOwner()
        if id == myID { throw Self.familyError(409, "cannot_remove_self") }
        guard members.contains(where: { $0.id == id }) else { throw Self.familyError(404, "not_found") }
        members.removeAll { $0.id == id }
    }
    func leaveFamily() async throws {
        try gate("leaveFamily")
        let others = members.filter { $0.id != myID }
        if me.role == .owner, !others.isEmpty, !others.contains(where: { $0.role == .owner }) { throw Self.familyError(409, "owner_must_transfer") }
        members = [MemberDTO(id: myID, displayName: me.displayName, role: .owner)]
        leftFamily = true
    }

    // MARK: Babies (server/lib/account.ts, ported)

    /// One baby's data on the server. The baby whose data is in the fields above is `active`; the others wait here.
    private struct Box {
        var stored: [String: (rev: Int, event: EventDTO)] = [:]
        var revision = 0
        var chat: [ChatMessageDTO] = []
        var plan = PlanDTO(rows: [])
        var statuses: [String] = []
        var hasDecision = false
        var hasQuestion = false
        var questionPreset: QuestionPreset?
    }
    private var boxes: [String: Box] = [:]
    static let secondBabyID = "9b1d2c3e-0000-4000-8000-0000000000b2"
    private var activeID: String?
    /// The family's other babies, after `baby` (the oldest).
    var otherBabies: [BabyDTO] = []
    var allBabies: [BabyDTO] { [baby] + otherBabies }
    /// `X-Lull-Baby` of every baby-scoped call, in order (nil: no header).
    private(set) var babyHeaders: [String?] = []
    /// The ids of every push with the header it carried.
    private(set) var pushHeaders: [(ids: [String], baby: String?)] = []
    /// `X-Lull-Widget-Action` of each event write: "put", "patch" or "delete", the events, and the header (nil: none).
    private(set) var widgetActions: [(kind: String, ids: [String], action: String?)] = []
    /// Live Activity push tokens this device registered (`PUT /api/live-activities`), by activity id.
    private(set) var liveActivities: [String: LiveActivityRegistration] = [:]
    private(set) var deletedLiveActivities: [String] = []
    private(set) var deletedBabies: [String] = []
    /// The next POST /babies is stored, then the answer is lost with this error.
    var createStoredThenFail: APIError?

    /// Puts the data of baby `id` in the fields.
    private func activate(_ id: String) {
        let current = activeID ?? baby.id
        guard id != current else { activeID = current; return }
        boxes[current] = Box(stored: stored, revision: revision, chat: chat, plan: plan, statuses: statuses, hasDecision: hasDecision, hasQuestion: hasQuestion, questionPreset: questionPreset)
        let b = boxes.removeValue(forKey: id) ?? Box()
        stored = b.stored; revision = b.revision; chat = b.chat; plan = b.plan; statuses = b.statuses; hasDecision = b.hasDecision; hasQuestion = b.hasQuestion; questionPreset = b.questionPreset
        activeID = id
    }

    /// The server's `X-Lull-Baby` rules: an unknown baby is 404 `baby_not_found`; a write without the header is 409
    /// `app_update_required` once the family has 2 or more babies; a read without it is about the oldest baby.
    private func scope(write: Bool) throws {
        let header = BabyScope.current
        babyHeaders.append(header)
        if let header {
            guard allBabies.contains(where: { $0.id == header }) else {
                throw APIError.server(404, #"{"error":{"code":"baby_not_found","message":"There is no such baby."}}"#)
            }
            activate(header)
        } else {
            if write && allBabies.count > 1 {
                throw APIError.server(409, #"{"error":{"code":"app_update_required","message":"Update Lull to use more than one baby."}}"#)
            }
            activate(baby.id)
        }
    }

    /// The profile of the baby the request is about.
    private var scopedBaby: BabyDTO {
        get { allBabies.first { $0.id == (activeID ?? baby.id) } ?? baby }
        set {
            if newValue.id == baby.id { baby = newValue }
            else if let i = otherBabies.firstIndex(where: { $0.id == newValue.id }) { otherBabies[i] = newValue }
        }
    }

    /// Tests and the mock build: another baby, with its own day. `awakeDay` seeds a day where the baby is awake.
    /// The lowest colour slot no baby has, as the server picks it.
    private var freeColorIndex: Int { (0..<8).first { i in !allBabies.contains { $0.colorIndex == i } } ?? 0 }

    func addBaby(_ b: BabyDTO, awakeDay: Bool = false) {
        var b = b
        if b.colorIndex == nil { b.colorIndex = freeColorIndex }
        otherBabies.append(b)
        guard awakeDay else { return }
        let back = activeID ?? baby.id
        activate(b.id)
        let now = clock()
        put(EventDTO(id: "\(b.id.prefix(8))-nap", type: EventKind.sleep, start: now.addingTimeInterval(-150 * 60), end: now.addingTimeInterval(-42 * 60),
                     payload: ["location": "crib"], updatedAt: now))
        plan = PlanDTO(rows: [napRow(id: "m-n2", likely: now.addingTimeInterval(55 * 60)), napRow(id: "m-bed", likely: at(19, 0), kind: PlanKind.bedtime)],
                       dayStart: at(6, 40), createdAt: now)
        activate(back)
    }

    /// The other phone writes an event for baby `id`.
    func serverUpsert(_ e: EventDTO, baby id: String) {
        let back = activeID ?? baby.id
        activate(id); put(e); activate(back)
    }

    /// Tests: the plan the next pull of baby `id` returns.
    func usePlan(_ p: PlanDTO, baby id: String) {
        let back = activeID ?? baby.id
        activate(id); plan = p; activate(back)
    }

    /// The events of baby `id` on the server.
    func events(of id: String) -> [EventDTO] {
        let back = activeID ?? baby.id
        activate(id); defer { activate(back) }
        return Array(events.values)
    }

    /// Another phone removes a baby.
    func serverRemoveBaby(_ id: String) {
        otherBabies.removeAll { $0.id == id }
        if baby.id == id, let next = otherBabies.first { baby = next; otherBabies.removeFirst() }
        boxes[id] = nil
        if activeID == id { activeID = nil; stored = [:]; revision = 0; chat = []; plan = PlanDTO(rows: []) }
    }

    /// The limit the server sends with the list (4, as the server does; nil: an older server, which says nothing and refuses past 8).
    var serverMaxBabies: Int? = 4
    func babies() async throws -> BabyList {
        try gate("babies")
        return BabyList(babies: allBabies, maxBabies: serverMaxBabies)
    }

    func createBaby(_ n: NewBaby) async throws -> BabyDTO {
        try gate("createBaby"); try ownerOnly()
        if let b = allBabies.first(where: { $0.id == n.id }) { return b }   // a retry: the stored baby
        let limit = serverMaxBabies ?? BabiesModel.defaultLimit
        guard allBabies.count < limit else { throw APIError.server(409, #"{"error":{"code":"baby_limit","message":"A family can have at most \#(limit) babies."}}"#) }
        let b = BabyDTO(id: n.id, name: n.name, birthDate: n.birthDate, dueDate: n.dueDate, feedingTypes: n.feedingTypes, pronoun: n.pronoun.rawValue,
                        colorIndex: freeColorIndex, dreamFeed: n.dreamFeed)
        otherBabies.append(b)
        if let e = createStoredThenFail { createStoredThenFail = nil; throw e }
        return b
    }

    /// Seconds after a Dream feed switch change that the server's re-plan is ready (`replanAt`); nil: an older server, which sends none.
    var dreamFeedReplanIn: TimeInterval?
    func updateBaby(id: String, _ f: BabyFields) async throws -> BabySaved {
        try gate("baby")
        guard var b = allBabies.first(where: { $0.id == id }) else {
            throw APIError.server(404, #"{"error":{"code":"baby_not_found","message":"There is no such baby."}}"#)
        }
        let switchChanged = f.dreamFeed != nil && f.dreamFeed != b.dreamFeed
        b.name = f.name; b.birthDate = f.birthDate; b.dueDate = f.dueDate; b.feedingTypes = f.feedingTypes
        if let p = f.pronoun { b.pronoun = p.rawValue }
        if let d = f.dreamFeed { b.dreamFeed = d }
        if b.id == baby.id { baby = b } else if let i = otherBabies.firstIndex(where: { $0.id == id }) { otherBabies[i] = b }
        return BabySaved(baby: b, replanAt: switchChanged ? dreamFeedReplanIn.map { clock().addingTimeInterval($0) } : nil)
    }

    func deleteBaby(id: String) async throws {
        try gate("deleteBaby"); try ownerOnly()
        guard allBabies.contains(where: { $0.id == id }) else { return }   // idempotent
        guard allBabies.count > 1 else { throw APIError.server(409, #"{"error":{"code":"last_baby","message":"You cannot remove the only baby in the family."}}"#) }
        deletedBabies.append(id)
        serverRemoveBaby(id)
    }
}
