import Foundation

/// A scripted stand-in for the server, for UI tests, previews and development.
/// Turn it on with the `LULL_MOCK=1` environment variable (see `AppEnvironment`).
final class MockAPIClient: APIClient {
    var clock: () -> Date
    var calendar: Calendar = .current
    var offline = false
    private(set) var events: [String: EventDTO] = [:]
    private(set) var chat: [ChatMessageDTO] = []
    private(set) var plan: PlanDTO
    private var statuses: [String] = []
    private var model = "anthropic/claude-sonnet-5.5"
    private var reasoning = "medium"
    private var key: String? = "sk-or-v1-9f3a1c7e2b"
    private var hasDecision = false
    private var hasQuestion = false
    private(set) var apnsToken: String?
    private(set) var deleted = false
    private(set) var signedOut = false

    // Test knobs: make the scripted server behave like a real one that can fail or disagree.
    /// Errors thrown once by the named call ("put", "delete", "snapshot", "answer", "registerDevice", "deleteAccount", "signOut").
    var failOnce: [String: APIError] = [:]
    /// Errors thrown every time by the named call.
    var failAlways: [String: APIError] = [:]
    /// Rejects a PUT, like a 400/422 from the server.
    var rejectPut: (EventDTO) -> APIError? = { _ in nil }
    /// A DELETE for an id the server never saw answers 404.
    var strictDelete = false
    /// The PUT is stored but the 2xx body does not decode.
    var undecodablePut = false
    /// Runs inside the call, before it answers: lets a test change the app while a request is in flight.
    var onPut: (() async -> Void)?
    var onSnapshot: (() async -> Void)?
    var onSend: (() async -> Void)?
    var onSettings: (() async -> Void)?
    /// The next PUT is stored by the server, then fails with this error (the response was lost).
    var putStoredThenFail: APIError?
    private(set) var putCount = 0
    private(set) var deleteCalls: [String] = []
    private(set) var snapshotCount = 0
    private(set) var registerCount = 0

    var liveEvents: [EventDTO] { events.values.filter { !$0.deleted } }
    /// A write made by the other phone.
    func serverUpsert(_ e: EventDTO) { events[e.id] = e }
    /// The server loses an event entirely (as if it was never there).
    func forget(_ id: String) { events.removeValue(forKey: id) }
    func seedChat(_ msgs: [ChatMessageDTO]) { chat += msgs }
    func setDecision(_ on: Bool) { hasDecision = on }
    private func gate(_ name: String) throws {
        if offline { throw APIError.offline }
        if let e = failOnce.removeValue(forKey: name) { throw e }
        if let e = failAlways[name] { throw e }
    }

    init(clock: @escaping () -> Date, seed: Bool = true, decision: Bool = false, question: Bool = false, offline: Bool = false) {
        self.clock = clock
        self.offline = offline
        self.plan = PlanDTO(rows: [])
        hasDecision = decision; hasQuestion = question
        if seed { seedDay() }
    }

    private func at(_ h: Int, _ m: Int, dayOffset: Int = 0) -> Date {
        let base = calendar.startOfDay(for: clock())
        let d = calendar.date(byAdding: .day, value: dayOffset, to: base)!
        return calendar.date(bySettingHour: h, minute: m, second: 0, of: d)!
    }

    static let ladder: [LadderStep] = [
        LadderStep(fromMin: 0, toMin: 29, effort: "minimal", steps: ["pause"], limitMin: 2, then: "Wait 1 to 2 min before doing anything."),
        LadderStep(fromMin: 30, toMin: 50, effort: "real", steps: ["pause", "pacifier", "hand on chest", "shush"], limitMin: 15, then: "Get him up. Next wake window about 60 to 75 min."),
        LadderStep(fromMin: 51, toMin: 80, effort: "light", steps: ["pacifier", "hand", "shush"], limitMin: 10, then: "Accept it. Next wake window about 75 min."),
        LadderStep(fromMin: 81, toMin: nil, effort: "none", steps: [], limitMin: nil, then: "Nothing to fix. Full nap."),
    ]

    func napRow(id: String, likely: Date, kind: String = PlanKind.nap) -> PlanRow {
        let m: (Int) -> Date = { likely.addingTimeInterval(Double($0) * 60) }
        return PlanRow(id: id, kind: kind, earliest: m(-20), likely: likely, latest: m(20), hardLimit: m(15),
                       why: "Wake window about 2 h 15 for this age.",
                       gradient: Gradient(cueFrom: m(-25), idealDown: m(-10), mustDownBy: m(15), canWakeFrom: m(40),
                                          shouldWakeBy: m(95), mustWakeBy: m(110), ladder: Self.ladder))
    }

    private func seedDay() {
        let now = clock()
        if calendar.component(.hour, from: now) < 6 {
            let s = EventDTO(id: "seed-night", type: EventKind.sleep, start: at(19, 45, dayOffset: -1), end: at(0, 10), payload: ["location": "crib"], source: "tap", updatedAt: now)
            events[s.id] = s
            plan = PlanDTO(rows: [PlanRow(id: "p-df", kind: PlanKind.dreamFeed, earliest: at(3, 0), likely: at(3, 30), latest: at(4, 0), hardLimit: nil, why: nil, gradient: nil),
                                  napRow(id: "p-n1", likely: at(9, 20)), napRow(id: "p-bed", likely: at(19, 10), kind: PlanKind.bedtime)],
                            dayStart: at(0, 10), createdAt: now)
            return
        }
        for (i, (a, b)) in [((9, 10), (10, 20)), ((12, 5), (13, 25))].enumerated() {
            let e = EventDTO(id: "seed-nap\(i)", type: EventKind.sleep, start: at(a.0, a.1), end: at(b.0, b.1), payload: ["location": "crib"], updatedAt: now)
            if e.start < now { events[e.id] = e }
        }
        events["seed-bottle"] = EventDTO(id: "seed-bottle", type: EventKind.bottle, start: at(13, 40), end: at(13, 40), payload: ["ml": "120", "milk": "formula", "instant": "1"], updatedAt: now)
        plan = PlanDTO(rows: [napRow(id: "p-n3", likely: at(15, 45)), napRow(id: "p-bed", likely: at(19, 10), kind: PlanKind.bedtime)],
                       dayStart: at(6, 50), createdAt: now)
    }

    private var decisionDTO: DecisionDTO? {
        hasDecision ? DecisionDTO(id: "d1", text: "Wake him by 4:00 to protect bedtime.", actions: [
            DecisionAction(id: "a1", label: "Waking now", choice: "waking_now"),
            DecisionAction(id: "a2", label: "10 more min", choice: "ten_more"),
            DecisionAction(id: "a3", label: "Let him sleep", choice: "let_sleep")], deadline: nil) : nil
    }
    private var questionDTO: QuestionDTO? {
        hasQuestion ? QuestionDTO(id: "q1", items: [
            QuestionItem(id: "i1", text: "Is he still hungry?", options: ["Yes", "A little", "No"]),
            QuestionItem(id: "i2", text: "Did he take the full bottle?", options: ["Full", "Half", "Less"])],
                                  askedAt: clock(), expiresAt: clock().addingTimeInterval(600)) : nil
    }
    private func update(line: String? = nil) -> PlanUpdate {
        PlanUpdate(plan: plan, statusLine: line, decision: decisionDTO, question: questionDTO, activeStatuses: statuses)
    }
    private func check() throws { if offline { throw APIError.offline } }

    /// What the last sign-in sent, so tests can check the nonce and the code.
    private(set) var lastSignIn: SignInBody?
    func signIn(identityToken: String, nonce: String?, authorizationCode: String?) async throws -> SessionDTO {
        try check()
        lastSignIn = SignInBody(identityToken: identityToken, nonce: nonce, authorizationCode: authorizationCode)
        return SessionDTO(token: "mock-token", memberId: "m1")
    }

    func snapshot() async throws -> SnapshotDTO {
        try gate("snapshot")
        snapshotCount += 1
        let evs = Array(events.values), upd = update(line: "Mostly on track. Nap near 3:45.")
        if let onSnapshot { await onSnapshot() }
        return SnapshotDTO(events: evs, update: upd, serverTime: clock())
    }

    func putEvent(_ e: EventDTO) async throws -> PlanUpdate {
        try gate("put")
        putCount += 1
        if let err = rejectPut(e) { throw err }
        if let onPut { await onPut() }
        events[e.id] = e
        if let err = putStoredThenFail { putStoredThenFail = nil; throw err }
        if undecodablePut { throw APIError.undecodable }
        plan.status = "fresh"
        var line: String?
        if e.type == EventKind.cue, e.payload["kind"] == "yawning" { line = "Yawning is a sleepy cue. I moved his nap up to around 1:40." }
        if e.type == EventKind.decision { hasDecision = false }
        return update(line: line)
    }

    func deleteEvent(id: String) async throws -> PlanUpdate {
        try gate("delete")
        deleteCalls.append(id)
        guard var e = events[id] else {
            if strictDelete { throw APIError.server(404, "not found") }
            return update()
        }
        // Soft delete, like the server: the tombstone is sent on the next pull.
        e.deleted = true; e.updatedAt = clock(); events[id] = e
        return update()
    }

    func chatHistory() async throws -> [ChatMessageDTO] {
        try check()
        if chat.isEmpty && ProcessInfo.processInfo.environment["LULL_SEED_CHAT"] == "1" {
            let t = clock()
            chat = [ChatMessageDTO(id: "s1", kind: "work", text: "Lull updated the plan", createdAt: t.addingTimeInterval(-7200)),
                    ChatMessageDTO(id: "s2", kind: "parent", text: "he fell asleep at 1:20", createdAt: t.addingTimeInterval(-3000)),
                    ChatMessageDTO(id: "s3", kind: "receipt", text: "Logged sleep from 1:20", createdAt: t.addingTimeInterval(-2990), undo: UndoOp(op: "delete", eventId: "x", event: nil)),
                    ChatMessageDTO(id: "s4", kind: "model", text: "Got it. I will plan the wake around 2:55.", createdAt: t.addingTimeInterval(-2980)),
                    ChatMessageDTO(id: "s5", kind: "work", text: "Lull updated the plan", createdAt: t.addingTimeInterval(-600)),
                    ChatMessageDTO(id: "s6", kind: "model", text: "Today he is on track. His next nap is planned near 3:45, a little after his usual window.", createdAt: t.addingTimeInterval(-590))]
        }
        return chat
    }

    func sendChat(_ text: String) async throws -> ChatTurn {
        if let onSend { await onSend() }
        try gate("chat")
        let now = clock()
        let lower = text.lowercased()
        var out: [ChatMessageDTO] = [ChatMessageDTO(kind: "work", text: "Lull updated the plan", createdAt: now)]
        var evs: [EventDTO] = []
        if lower.contains("asleep") || lower.contains("nap") || lower.contains("slept") {
            let start = parseTime(lower) ?? now
            let e = EventDTO(type: EventKind.sleep, start: start, end: nil, payload: ["location": "crib"], source: "chat", updatedAt: now)
            events[e.id] = e; evs.append(e)
            out.append(ChatMessageDTO(kind: "receipt", text: "Logged sleep from \(Fmt.clock(start))", createdAt: now,
                                      undo: UndoOp(op: "delete", eventId: e.id, event: nil)))
            out.append(ChatMessageDTO(kind: "model", text: "Got it. I will plan the wake around \(Fmt.clock(start.addingTimeInterval(95 * 60))).", createdAt: now))
        } else if lower.contains("teething") {
            let q = QuestionDTO(id: "tq", items: [QuestionItem(id: "t1", text: "What signs are you seeing?", options: ["Drooling", "Chewing hands", "Waking more", "Not yet"], allowText: true)], askedAt: now, expiresAt: now.addingTimeInterval(900))
            out.append(ChatMessageDTO(kind: "question", text: "A quick question about teething.", createdAt: now, question: q))
        } else if lower.contains("cold") || lower.contains("unwell") {
            let q = QuestionDTO(id: "uq", items: [QuestionItem(id: "u1", text: "Temperature?", options: ["None", "Under 38", "38 or higher", "Not checked"], allowText: true)], askedAt: now, expiresAt: now.addingTimeInterval(900))
            out.append(ChatMessageDTO(kind: "question", text: "A quick question.", createdAt: now, question: q))
        } else {
            out.append(ChatMessageDTO(kind: "model", text: "Today he is on track. His next nap is planned near 3:45, a little after his usual window.", createdAt: now))
        }
        chat.append(ChatMessageDTO(kind: "parent", text: text, createdAt: now)); chat += out
        return ChatTurn(messages: out, update: update(), events: evs)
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

    func answerQuestion(id: String, answers: [QuestionAnswer]) async throws -> ChatTurn {
        try gate("answer")
        let now = clock()
        hasQuestion = false
        var msgs = [ChatMessageDTO(kind: "work", text: "Lull updated the plan", createdAt: now)]
        if id == "tq" || id == "uq" {
            let kind = id == "tq" ? "teething" : "unwell"
            statuses.append(kind)
            let e = EventDTO(type: EventKind.status, start: now, payload: ["status": kind], source: "chat", updatedAt: now)
            events[e.id] = e
            msgs.append(ChatMessageDTO(kind: "receipt", text: "Logged \(kind) status", createdAt: now, undo: UndoOp(op: "delete", eventId: e.id, event: nil)))
            msgs.append(ChatMessageDTO(kind: "model", text: "Thanks. Naps may run short today, so I loosened the plan.", createdAt: now))
            chat += msgs
            return ChatTurn(messages: msgs, update: update(), events: [e])
        }
        msgs.append(ChatMessageDTO(kind: "model", text: "Thanks, that helps.", createdAt: now))
        return ChatTurn(messages: msgs, update: update(), events: nil)
    }

    func registerDevice(apnsToken: String, build: String) async throws {
        registerCount += 1
        try gate("registerDevice"); self.apnsToken = apnsToken
    }

    private func settingsDTO() -> SettingsDTO {
        SettingsDTO(keyMasked: key.map { "sk-or-…" + $0.suffix(4) }, creditLeftUsd: 4.37, model: model, reasoning: reasoning,
                    todayCostUsd: 0.083, toolSupport: !model.contains("no-tools"),
                    shortlist: [ModelChoice(id: "anthropic/claude-sonnet-5.5", name: "Claude Sonnet 5.5"),
                                ModelChoice(id: "google/gemini-3-flash", name: "Gemini 3 Flash"),
                                ModelChoice(id: "openai/gpt-5-mini", name: "GPT-5 mini")])
    }
    func settings() async throws -> SettingsDTO { try gate("settings"); return settingsDTO() }
    func updateSettings(model: String?, reasoning: String?) async throws -> SettingsDTO {
        if let onSettings { await onSettings() }
        try gate("settings")
        if let model { self.model = model }
        if let reasoning { self.reasoning = reasoning }
        return settingsDTO()
    }
    func setKey(_ key: String) async throws -> SettingsDTO { try check(); self.key = key; return settingsDTO() }
    func debugCalls() async throws -> [DebugCall] {
        try gate("settings")
        return (0..<6).map { i in
            DebugCall(id: "c\(i)", createdAt: clock().addingTimeInterval(Double(-i) * 600), purpose: i % 3 == 0 ? "chat" : "plan",
                      model: model, totalTokens: 2400 + i * 130, costUsd: 0.004 + Double(i) * 0.0007, latencyMs: 3100 + i * 210,
                      outcome: i == 4 ? "repaired" : "ok", tools: ["update_plan", "set_sleep_gradient"])
        }
    }
    func signOut() async throws { try gate("signOut"); signedOut = true }
    func deleteAccount() async throws { try gate("deleteAccount"); deleted = true }
}
