import Foundation
import Observation
import SwiftData

@Observable
final class AppStore {
    let api: APIClient
    let context: ModelContext
    let clock: () -> Date
    let calendar: Calendar

    private(set) var events: [EventDTO] = []
    private(set) var plan: PlanDTO?
    private(set) var statusLine: String?
    private(set) var decision: DecisionDTO?
    private(set) var question: QuestionDTO?
    private(set) var activeStatuses: [String] = []
    private(set) var chat: [ChatMessageDTO] = []
    private(set) var pendingCount = 0
    /// True while a model plan is on its way (the local shift is showing).
    private(set) var updating = false
    /// True when the last sync failed: the plan on screen may be old.
    private(set) var planNotRefreshed = false
    private(set) var chatBusy = false
    var lastError: String?
    var sessionExpired = false
    var onSyncFailed: ((PlanDTO?) -> Void)?
    var onSyncOK: (() -> Void)?
    private var flushing = false

    init(api: APIClient, context: ModelContext, clock: @escaping () -> Date = { Date() }, calendar: Calendar = .current) {
        self.api = api; self.context = context; self.clock = clock; self.calendar = calendar
        loadCache()
    }

    var now: Date { clock() }
    var home: HomeModel { HomeModel.make(events: events, plan: plan, now: now, calendar: calendar) }

    // MARK: Cache

    private func loadCache() {
        reloadEvents()
        plan = blob("plan", PlanDTO.self)
        let extra = blob("extra", PlanUpdate.self)
        statusLine = extra?.statusLine; decision = extra?.decision; question = extra?.question
        activeStatuses = extra?.activeStatuses ?? []
        chat = blob("chat", [ChatMessageDTO].self) ?? []
        planNotRefreshed = blob("stale", Bool.self) ?? false
        pendingCount = (try? context.fetchCount(FetchDescriptor<PendingOp>())) ?? 0
    }

    private func reloadEvents() {
        let all = (try? context.fetch(FetchDescriptor<CachedEvent>(sortBy: [SortDescriptor(\.start)]))) ?? []
        events = all.filter { !$0.tombstone }.map(\.dto)
    }

    private func blob<T: Decodable>(_ key: String, _ type: T.Type) -> T? {
        let d = (try? context.fetch(FetchDescriptor<CacheBlob>()))?.first(where: { $0.key == key })
        return d.flatMap { try? LullJSON.decoder.decode(T.self, from: $0.data) }
    }

    private func saveBlob<T: Encodable>(_ key: String, _ value: T?) {
        let existing = (try? context.fetch(FetchDescriptor<CacheBlob>()))?.first(where: { $0.key == key })
        guard let value, let data = try? LullJSON.encoder.encode(value) else {
            if let existing { context.delete(existing) }
            try? context.save(); return
        }
        if let existing { existing.data = data; existing.updatedAt = now }
        else { context.insert(CacheBlob(key: key, data: data, updatedAt: now)) }
        try? context.save()
    }

    private func setStale(_ v: Bool) {
        planNotRefreshed = v
        saveBlob("stale", v)
    }

    private func apply(_ u: PlanUpdate) {
        if let p = u.plan { plan = p; saveBlob("plan", p) }
        statusLine = u.statusLine ?? statusLine
        // a response without a decision/question clears them: the server owns that state
        decision = u.decision
        question = u.question
        if let s = u.activeStatuses { activeStatuses = s }
        saveBlob("extra", PlanUpdate(plan: nil, statusLine: statusLine, decision: decision, question: question, activeStatuses: activeStatuses))
        updating = false
    }

    // MARK: Events

    @discardableResult
    func log(_ type: String, start: Date? = nil, end: Date? = nil, payload: [String: String] = [:], source: String = "tap") -> EventDTO {
        let e = EventDTO(type: type, start: start ?? now, end: end, payload: payload, source: source, updatedAt: now)
        context.insert(CachedEvent(e))
        enqueue("put", e.id)
        localShift(for: e)
        reloadEvents()
        flushSoon()
        return e
    }

    func update(_ e: EventDTO) {
        var e = e; e.updatedAt = now
        if let c = cached(e.id) { c.apply(e) } else { context.insert(CachedEvent(e)) }
        enqueue("put", e.id)
        updating = true
        reloadEvents(); flushSoon()
    }

    func delete(id: String) {
        guard let c = cached(id) else { return }
        c.tombstone = true; c.updatedAt = now
        enqueue("delete", id)
        updating = true
        reloadEvents(); flushSoon()
    }

    func event(id: String) -> EventDTO? { events.first { $0.id == id } }

    private func cached(_ id: String) -> CachedEvent? {
        (try? context.fetch(FetchDescriptor<CachedEvent>()))?.first(where: { $0.id == id })
    }

    private func enqueue(_ kind: String, _ id: String) {
        context.insert(PendingOp(kind: kind, eventID: id, createdAt: now))
        try? context.save()
        pendingCount += 1
    }

    private func localShift(for e: EventDTO) {
        updating = true
        guard let p = plan else { return }
        var shifted = p
        if e.type == EventKind.sleep {
            if let end = e.end { shifted = PlanShift.sleepEnded(plan: p, sleepStart: e.start, at: end) }
            else { shifted = PlanShift.sleepStarted(plan: p, at: e.start) }
        }
        if shifted != p { plan = shifted; saveBlob("plan", shifted) }
    }

    /// Ends the open sleep or feed, e.g. the "Awake" and "Done" buttons.
    func endOpen(_ e: EventDTO, at t: Date? = nil) {
        var e = e; e.end = t ?? now
        if e.type == EventKind.sleep, let p = plan {
            let shifted = PlanShift.sleepEnded(plan: p, sleepStart: e.start, at: e.end!)
            if shifted != p { plan = shifted; saveBlob("plan", shifted) }
        }
        update(e)
    }

    // MARK: Sync

    private func flushSoon() { Task { await flush() } }

    func flush() async {
        guard !flushing else { return }
        flushing = true
        defer { flushing = false }
        while true {
            let ops = (try? context.fetch(FetchDescriptor<PendingOp>(sortBy: [SortDescriptor(\.createdAt)]))) ?? []
            guard let op = ops.first else { break }
            do {
                let update: PlanUpdate
                if op.kind == "delete" { update = try await api.deleteEvent(id: op.eventID) }
                else if let c = cached(op.eventID), !c.tombstone { update = try await api.putEvent(c.dto) }
                else { update = try await api.deleteEvent(id: op.eventID) }
                context.delete(op); try? context.save()
                pendingCount = max(0, pendingCount - 1)
                apply(update)
                markSynced()
            } catch {
                handleFailure(error); return
            }
        }
        reloadEvents()
    }

    private func markSynced() {
        if planNotRefreshed { setStale(false) }
        onSyncOK?()
    }

    private func handleFailure(_ error: Error) {
        updating = false
        if let e = error as? APIError, e == .unauthorized { sessionExpired = true; return }
        if !(error is APIError) || (error as? APIError) == .offline { lastError = nil }
        else { lastError = "Sync problem. Will retry." }
        setStale(true)
        onSyncFailed?(plan)
    }

    /// Pull the server state. Events with a queued change keep their local version.
    func refresh() async {
        await flush()
        guard pendingCount == 0 else { return }
        do {
            let snap = try await api.snapshot()
            for e in snap.events {
                if let c = cached(e.id) { if e.updatedAt > c.updatedAt || c.tombstone != e.deleted { c.apply(e) } }
                else { context.insert(CachedEvent(e)) }
            }
            try? context.save()
            reloadEvents()
            apply(snap.update)
            markSynced()
            await refreshChat()
        } catch { handleFailure(error) }
    }

    func refreshChat() async {
        if var h = try? await api.chatHistory() {
            let undone = Set(chat.filter(\.undone).map(\.id))
            for i in h.indices where undone.contains(h[i].id) { h[i].undone = true }
            // keep local-only messages (a parent message not yet on the server) after the server list
            let known = Set(h.map(\.id))
            h += chat.filter { !known.contains($0.id) && $0.createdAt > (h.last?.createdAt ?? .distantPast) }
            chat = h; saveBlob("chat", h)
        }
    }

    // MARK: Decisions, cues, notification actions

    func choose(_ action: DecisionAction) {
        applyDecision(choice: action.choice)
        decision = nil
        saveBlob("extra", PlanUpdate(plan: nil, statusLine: statusLine, decision: nil, question: question, activeStatuses: activeStatuses))
    }

    /// Logs the decision event and, for the actions that are also state changes, the sleep or feed.
    func applyDecision(choice: String) {
        let h = home
        switch choice {
        case "waking_now": if let s = h.openSleep { endOpen(s) }
        case "putting_down": if h.openSleep == nil { log(EventKind.sleep, payload: ["location": "crib"]) }
        case "feeding": if h.openFeed == nil { log(EventKind.breast) }
        default: break
        }
        log(EventKind.decision, payload: ["choice": choice])
    }

    /// Entry point for notification buttons. Works from a cold start in the background.
    func handleNotificationAction(_ identifier: String) {
        let map = ["WAKING_NOW": "waking_now", "TEN_MORE": "ten_more", "LET_SLEEP": "let_sleep",
                   "PUTTING_DOWN": "putting_down", "NOT_TIRED": "not_tired", "FEEDING": "feeding", "SKIP": "skip"]
        guard let choice = map[identifier] else { return }
        applyDecision(choice: choice)
        decision = nil
    }

    func cue(_ kind: String) { log(EventKind.cue, payload: ["kind": kind]) }

    // MARK: Chat

    func send(_ text: String) async {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        appendChat(ChatMessageDTO(kind: "parent", text: t, createdAt: now))
        chatBusy = true
        defer { chatBusy = false }
        do { await apply(turn: try await api.sendChat(t)) }
        catch {
            appendChat(ChatMessageDTO(kind: "model", text: "I could not reach the server. Try again when you are online.", createdAt: now))
        }
    }

    func answer(_ q: QuestionDTO, answers: [QuestionAnswer]) async {
        let summary = answers.map { $0.skipped ? "Skipped" : ($0.option ?? $0.text ?? "") }.joined(separator: ", ")
        appendChat(ChatMessageDTO(kind: "parent", text: summary, createdAt: now))
        if question?.id == q.id { question = nil }
        chatBusy = true
        defer { chatBusy = false }
        if let turn = try? await api.answerQuestion(id: q.id, answers: answers) { apply(turn: turn) }
    }

    private func apply(turn: ChatTurn) {
        for e in turn.events ?? [] {
            if let c = cached(e.id) { c.apply(e) } else { context.insert(CachedEvent(e)) }
        }
        try? context.save()
        reloadEvents()
        for m in turn.messages where !chat.contains(where: { $0.id == m.id }) { chat.append(m) }
        saveBlob("chat", chat)
        if let u = turn.update { apply(u) }
    }

    private func appendChat(_ m: ChatMessageDTO) { chat.append(m); saveBlob("chat", chat) }

    func undo(_ m: ChatMessageDTO) {
        guard let u = m.undo, let i = chat.firstIndex(where: { $0.id == m.id }), !chat[i].undone else { return }
        switch u.op {
        case "delete": if let id = u.eventId { delete(id: id) }
        case "restore": if let e = u.event { var r = e; r.deleted = false; update(r) }
        default: break
        }
        chat[i].undone = true
        saveBlob("chat", chat)
    }

    /// Chat check-in chips are hidden while that status is active.
    func statusActive(_ s: String) -> Bool { activeStatuses.contains(s) }

    // MARK: Session

    func wipeLocal() {
        try? context.delete(model: CachedEvent.self)
        try? context.delete(model: PendingOp.self)
        try? context.delete(model: CacheBlob.self)
        try? context.save()
        events = []; plan = nil; statusLine = nil; decision = nil; question = nil; chat = []; pendingCount = 0
        activeStatuses = []; planNotRefreshed = false
    }
}
