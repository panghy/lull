import Foundation
import Observation
import SwiftData

@Observable
final class AppStore {
    let api: APIClient
    let context: ModelContext
    let session: SessionStore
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
    /// Bumped when a question answer could not be sent, so the question views reset and can be answered again.
    private(set) var answerAttempt = 0
    /// A problem the parent should see (a dropped change, an answer that was not sent). Cleared by the view.
    var lastError: String?
    var sessionExpired = false
    /// Said on the sign-in screen after a 401 dropped writes that were never sent.
    var expiryNotice: String?
    var onSyncFailed: ((PlanDTO?, [EventDTO]) -> Void)?
    var onSyncOK: (() -> Void)?
    /// Called after a 401 has signed the app out and wiped the cache.
    var onSessionExpired: (() -> Void)?

    /// The last plan from the server. Local shifts are always computed from it, so they do not add up.
    private var basePlan: PlanDTO?
    /// Decisions answered on this phone. A response that still carries one of them does not bring the banner back.
    private var answered: [String] = []
    /// Bumped by `wipeLocal()`. A request that started under an older epoch drops its result.
    private var epoch = 0
    /// For callers outside the store: pass it back to `handleUnauthorized(epoch:)`.
    var currentEpoch: Int { epoch }
    /// Bumped on every local write and every accepted write, so a slower snapshot does not put an older plan back.
    private var writeSeq = 0
    /// The `writeSeq` of the last local write to each event. A pull skips events written after it began.
    private var touchedSeq: [String: Int] = [:]
    private var flushTask: Task<Void, Never>?
    private var flushToken: UUID?
    private var refreshTask: Task<Void, Never>?
    private var refreshToken: UUID?
    /// The op on the wire right now, and its event.
    private var inFlightOpID: UUID?
    private var inFlightEventID: String?

    init(api: APIClient, context: ModelContext, session: SessionStore = SessionStore(useKeychain: false),
         clock: @escaping () -> Date = { Date() }, calendar: Calendar = .current) {
        self.api = api; self.context = context; self.session = session; self.clock = clock; self.calendar = calendar
        loadCache()
    }

    var now: Date { clock() }
    var home: HomeModel { HomeModel.make(events: events, plan: plan, now: now, calendar: calendar) }
    private var signedIn: Bool { session.token != nil }

    // MARK: Cache

    private func loadCache() {
        reloadEvents()
        plan = blob("plan", PlanDTO.self)
        basePlan = blob("basePlan", PlanDTO.self) ?? plan
        answered = blob("answered", [String].self) ?? []
        let extra = blob("extra", PlanUpdate.self)
        statusLine = extra?.statusLine; decision = notAnswered(extra?.decision); question = extra?.question
        activeStatuses = extra?.activeStatuses ?? []
        chat = blob("chat", [ChatMessageDTO].self) ?? []
        planNotRefreshed = blob("stale", Bool.self) ?? false
        refreshPendingCount()
    }

    private func reloadEvents() {
        let live = FetchDescriptor<CachedEvent>(predicate: #Predicate { !$0.tombstone }, sortBy: [SortDescriptor(\.start)])
        events = ((try? context.fetch(live)) ?? []).map(\.dto)
    }

    private func blobRow(_ key: String) -> CacheBlob? {
        var d = FetchDescriptor<CacheBlob>(predicate: #Predicate { $0.key == key }); d.fetchLimit = 1
        return (try? context.fetch(d))?.first
    }

    private func blob<T: Decodable>(_ key: String, _ type: T.Type) -> T? {
        blobRow(key).flatMap { try? LullJSON.decoder.decode(T.self, from: $0.data) }
    }

    private func saveBlob<T: Encodable>(_ key: String, _ value: T?) {
        let existing = blobRow(key)
        guard let value, let data = try? LullJSON.encoder.encode(value) else {
            if let existing { context.delete(existing) }
            try? context.save(); return
        }
        if let existing { existing.data = data; existing.updatedAt = now }
        else { context.insert(CacheBlob(key: key, data: data, updatedAt: now)) }
        try? context.save()
    }

    private func saveExtra() {
        saveBlob("extra", PlanUpdate(plan: nil, statusLine: statusLine, decision: decision, question: question, activeStatuses: activeStatuses))
    }

    private func setStale(_ v: Bool) {
        planNotRefreshed = v
        saveBlob("stale", v)
    }

    private func notAnswered(_ d: DecisionDTO?) -> DecisionDTO? {
        guard let d, !answered.contains(d.id) else { return nil }
        return d
    }

    private func markAnswered(_ id: String?) {
        guard let id, !answered.contains(id) else { return }
        answered = Array((answered + [id]).suffix(30))
        saveBlob("answered", answered)
    }

    private func apply(_ u: PlanUpdate) {
        if let p = u.plan { plan = p; basePlan = p; saveBlob("plan", p); saveBlob("basePlan", p) }
        statusLine = u.statusLine ?? statusLine
        // a response without a decision/question clears them: the server owns that state
        decision = notAnswered(u.decision)
        question = u.question
        if let s = u.activeStatuses { activeStatuses = s }
        saveExtra()
        updating = false
    }

    /// The decision banner to show: none once its deadline has passed.
    func visibleDecision(_ d: DecisionDTO?, now: Date) -> DecisionDTO? {
        guard let d else { return nil }
        if let deadline = d.deadline, deadline <= now { return nil }
        return d
    }

    // MARK: Events

    @discardableResult
    func log(_ type: String, start: Date? = nil, end: Date? = nil, payload: [String: String] = [:], source: String = "tap") -> EventDTO {
        let e = EventDTO(type: type, start: start ?? now, end: end, payload: payload, source: source, updatedAt: now)
        context.insert(CachedEvent(e, localOnly: true))
        enqueue("put", e.id)
        localShift(for: e)
        reloadEvents()
        flushSoon()
        return e
    }

    func update(_ e: EventDTO) {
        var e = e; e.updatedAt = now
        if let c = cached(e.id) { c.apply(e) } else { context.insert(CachedEvent(e, localOnly: true)) }
        enqueue("put", e.id)
        updating = true
        reloadEvents(); flushSoon()
    }

    /// Deletes an event. Returns false when there was nothing to delete.
    @discardableResult
    func delete(id: String) -> Bool {
        if let c = cached(id) {
            if c.tombstone { return false }
            if c.localOnly && !c.maybeOnServer && inFlightEventID != id {
                // No PUT for it was ever sent: drop it and its queued writes, send nothing.
                writeSeq += 1; touchedSeq[id] = writeSeq
                for op in ops(for: id) { context.delete(op) }
                context.delete(c)
                try? context.save()
                refreshPendingCount(); reloadEvents()
                return true
            }
            c.tombstone = true; c.updatedAt = now
        } else {
            // On the server but not in this cache (for example a chat turn whose answer never arrived).
            context.insert(CachedEvent(EventDTO(id: id, type: "unknown", start: now, updatedAt: now, deleted: true)))
        }
        enqueue("delete", id)
        updating = true
        reloadEvents(); flushSoon()
        return true
    }

    func event(id: String) -> EventDTO? { events.first { $0.id == id } }

    private func cached(_ id: String) -> CachedEvent? {
        var d = FetchDescriptor<CachedEvent>(predicate: #Predicate { $0.id == id }); d.fetchLimit = 1
        return (try? context.fetch(d))?.first
    }

    private func allOps() -> [PendingOp] {
        (try? context.fetch(FetchDescriptor<PendingOp>(sortBy: [SortDescriptor(\.createdAt)]))) ?? []
    }

    private func ops(for eventID: String) -> [PendingOp] {
        (try? context.fetch(FetchDescriptor<PendingOp>(predicate: #Predicate { $0.eventID == eventID }))) ?? []
    }

    private func op(withID id: UUID) -> PendingOp? {
        var d = FetchDescriptor<PendingOp>(predicate: #Predicate { $0.id == id }); d.fetchLimit = 1
        return (try? context.fetch(d))?.first
    }

    private func refreshPendingCount() {
        pendingCount = (try? context.fetchCount(FetchDescriptor<PendingOp>())) ?? 0
    }

    private func enqueue(_ kind: String, _ id: String) {
        writeSeq += 1; touchedSeq[id] = writeSeq
        // An op reads the latest cached copy when it is sent, so one waiting op per event and kind is enough.
        // The op on the wire right now does not count: it may carry an older copy.
        let waiting = ops(for: id).contains { $0.kind == kind && $0.id != inFlightOpID }
        if !waiting { context.insert(PendingOp(kind: kind, eventID: id, createdAt: now)) }
        try? context.save()
        refreshPendingCount()
    }

    private func localShift(for e: EventDTO) {
        updating = true
        guard e.type == EventKind.sleep, let base = basePlan else { return }
        let shifted = e.end.map { PlanShift.sleepEnded(plan: base, sleepStart: e.start, at: $0) }
            ?? PlanShift.sleepStarted(plan: base, at: e.start)
        if shifted != plan { plan = shifted; saveBlob("plan", shifted) }
    }

    /// Ends the open sleep or feed, e.g. the "Awake" and "Done" buttons.
    func endOpen(_ e: EventDTO, at t: Date? = nil) {
        var e = e; e.end = t ?? now
        localShift(for: e)
        update(e)
    }

    // MARK: Sync

    private func flushSoon() { Task { await flush() } }

    /// Sends the queued writes in order. A caller that finds a flush running waits for it.
    func flush() async {
        if let t = flushTask { await t.value; return }
        let token = UUID()
        flushToken = token
        let t = Task { [weak self] in
            guard let self else { return }
            await self.runFlush()
            if self.flushToken == token { self.flushTask = nil; self.flushToken = nil }
        }
        flushTask = t
        await t.value
    }

    private enum Outbound { case put(EventDTO), delete, skip }

    private func runFlush() async {
        let myEpoch = epoch
        // Events whose write failed with a 5xx (or similar) in this pass: later writes go on without them.
        // Every new flush tries them again, and nothing retries in a loop, so no clock-based backoff is needed.
        var skipped: Set<String> = []
        var failure: Error?
        // An op finished without a plan in its answer (dropped, 404, undecodable): a pull fetches the plan.
        var needsPlan = false
        while signedIn, epoch == myEpoch {
            guard let op = allOps().first(where: { !skipped.contains($0.eventID) }) else { break }
            let opID = op.id, kind = op.kind, eventID = op.eventID
            let c = cached(eventID)
            let out: Outbound
            if kind == "delete" { out = .delete }
            else if let c, !c.tombstone { out = .put(c.dto) }
            else { out = .skip } // deleted since: the delete op that follows does the work
            var update: PlanUpdate?
            inFlightOpID = opID; inFlightEventID = eventID
            do {
                switch out {
                case .put(let e):
                    // Set before the request: from here on the server may have it, whatever the answer.
                    if let c { c.maybeOnServer = true; try? context.save() }
                    update = try await api.putEvent(e)
                case .delete: update = try await api.deleteEvent(id: eventID)
                case .skip: break
                }
            } catch let e as APIError where e == .undecodable {
                needsPlan = true // 2xx: the server has the write; only the body was odd.
            } catch let e as APIError where kind == "delete" && Self.isNotFound(e) {
                needsPlan = true // Already gone on the server.
            } catch let e as APIError where Self.isPermanent(e) {
                inFlightOpID = nil; inFlightEventID = nil
                guard epoch == myEpoch else { return }
                dropRejected(opID: opID, eventID: eventID, kind: kind)
                needsPlan = true
                continue
            } catch {
                inFlightOpID = nil; inFlightEventID = nil
                guard epoch == myEpoch else { return }
                if let e = error as? APIError, e == .offline || e == .unauthorized { handleFailure(error); return }
                skipped.insert(eventID); failure = error
                continue
            }
            inFlightOpID = nil; inFlightEventID = nil
            guard epoch == myEpoch else { return }
            if case .put = out { cached(eventID)?.localOnly = false }
            if let o = self.op(withID: opID) { context.delete(o) }
            try? context.save()
            refreshPendingCount()
            writeSeq += 1
            if let update { apply(update); needsPlan = false }
            markSynced()
        }
        guard epoch == myEpoch else { return }
        reloadEvents()
        if let failure { handleFailure(failure) }
        else if pendingCount == 0 {
            updating = false
            if needsPlan { Task { [weak self] in await self?.refresh() } }
        }
    }

    /// A write the server will never accept: drop it so it does not block the queue, and say so.
    private func dropRejected(opID: UUID, eventID: String, kind: String) {
        if let o = op(withID: opID) { context.delete(o) }
        if kind == "put", let c = cached(eventID), c.localOnly {
            // The server never had it: drop the local copy too, so the cache matches the server.
            for o in ops(for: eventID) { context.delete(o) }
            context.delete(c)
        }
        try? context.save()
        refreshPendingCount(); reloadEvents()
        lastError = "Lull could not save a change: the server rejected it."
    }

    static func isNotFound(_ e: APIError) -> Bool {
        if case .server(let code, _) = e { return code == 404 || code == 410 }
        return false
    }

    /// 4xx other than timeout and rate limit: retrying the same request will not help.
    static func isPermanent(_ e: APIError) -> Bool {
        if case .server(let code, _) = e { return (400..<500).contains(code) && ![408, 425, 429].contains(code) }
        return false
    }

    private func markSynced() {
        if planNotRefreshed { setStale(false) }
        onSyncOK?()
    }

    private func handleFailure(_ error: Error) {
        updating = false
        if let e = error as? APIError, e == .unauthorized { expireSession(); return }
        setStale(true)
        onSyncFailed?(plan, events)
    }

    /// A 401: the token is no longer valid. Sign out and wipe, so nothing leaks into the next account.
    func expireSession() {
        let dropped = pendingCount
        session.token = nil
        wipeLocal()
        sessionExpired = true
        expiryNotice = dropped > 0
            ? "You were signed out. \(dropped) change\(dropped == 1 ? "" : "s") that had not been sent \(dropped == 1 ? "was" : "were") lost."
            : "You were signed out. Sign in again."
        onSessionExpired?()
    }

    /// A 401 seen by a request that started under `epoch`. A request from an old session is ignored.
    func handleUnauthorized(epoch: Int) {
        guard epoch == self.epoch else { return }
        expireSession()
    }

    /// Pull the server state. Events with a queued change keep their local version; otherwise the server wins.
    /// Concurrent callers share one pull.
    func refresh() async {
        if let t = refreshTask { await t.value; return }
        let token = UUID()
        refreshToken = token
        let t = Task { [weak self] in
            guard let self else { return }
            await self.runRefresh()
            if self.refreshToken == token { self.refreshTask = nil; self.refreshToken = nil }
        }
        refreshTask = t
        await t.value
    }

    private func runRefresh() async {
        let myEpoch = epoch
        await flush()
        // A write that keeps failing does not stop the pull: events with a queued write keep their local copy.
        guard signedIn, epoch == myEpoch else { return }
        let seq = writeSeq
        do {
            let snap = try await api.snapshot()
            guard epoch == myEpoch else { return }
            // Re-read the queue: the parent may have changed something while the request was out.
            let pending = Set(allOps().map(\.eventID))
            // An event written on this phone after the pull began is newer than the snapshot, accepted or not.
            for e in snap.events where !pending.contains(e.id) && (touchedSeq[e.id] ?? 0) <= seq {
                if let c = cached(e.id) {
                    if c.dto != e { c.apply(e) }
                    c.localOnly = false
                } else { context.insert(CachedEvent(e)) }
            }
            try? context.save()
            reloadEvents()
            touchedSeq = touchedSeq.filter { $0.value > seq }
            // A write accepted during the pull carried a newer plan than this snapshot, and a write still
            // queued is not in it: keep the local plan, and do not call the sync clean.
            if writeSeq == seq && pending.isEmpty { apply(snap.update); markSynced() }
            await refreshChat()
        } catch {
            guard epoch == myEpoch else { return }
            handleFailure(error)
        }
    }

    /// `refresh()`, but stop waiting after `seconds`. The pull carries on in the background.
    func refresh(timeout seconds: Double) async {
        await withCheckedContinuation { (k: CheckedContinuation<Void, Never>) in
            let once = Once(k)
            Task { await self.refresh(); once.fire() }
            Task { try? await Task.sleep(for: .seconds(seconds)); once.fire() }
        }
    }

    func refreshChat() async {
        let myEpoch = epoch
        var h: [ChatMessageDTO]
        do { h = try await api.chatHistory() }
        catch let e as APIError where e == .unauthorized { handleUnauthorized(epoch: myEpoch); return }
        catch { return }
        guard epoch == myEpoch else { return }
        let undone = Set(chat.filter(\.undone).map(\.id))
        for i in h.indices where undone.contains(h[i].id) { h[i].undone = true }
        // keep local-only messages (a parent message not yet on the server) after the server list
        let known = Set(h.map(\.id))
        h += chat.filter { !known.contains($0.id) && $0.createdAt > (h.last?.createdAt ?? .distantPast) }
        chat = h; saveBlob("chat", h)
    }

    // MARK: Decisions, cues, notification actions

    func choose(_ action: DecisionAction) {
        let d = decision
        markAnswered(d?.id)
        applyDecision(choice: action.choice, context: d.map { ["decisionId": $0.id] } ?? [:])
        decision = nil
        saveExtra()
    }

    /// Logs the decision event and, for the actions that are also state changes, the sleep or feed.
    /// `context` (decision id, sleep id, category) is copied into the decision event's payload.
    func applyDecision(choice: String, context info: [String: String] = [:]) {
        let h = home
        switch choice {
        case "waking_now":
            // A nudge about a specific sleep only ends that sleep, never whatever happens to be open now.
            if let s = h.openSleep, info["sleepId"] == nil || info["sleepId"] == s.id { endOpen(s) }
        case "putting_down": if h.openSleep == nil { log(EventKind.sleep, payload: ["location": "crib"]) }
        case "feeding": if h.openFeed == nil { log(EventKind.breast) }
        default: break
        }
        log(EventKind.decision, payload: info.merging(["choice": choice]) { _, new in new })
    }

    static let actionChoices = ["WAKING_NOW": "waking_now", "TEN_MORE": "ten_more", "LET_SLEEP": "let_sleep",
                                "PUTTING_DOWN": "putting_down", "NOT_TIRED": "not_tired", "FEEDING": "feeding", "SKIP": "skip"]

    /// Entry point for notification buttons. Works from a cold start in the background.
    /// Pulls first (briefly) so it acts on what the other phone logged, not on an old cache.
    func handleNotificationAction(_ identifier: String, category: String? = nil, userInfo: [AnyHashable: Any] = [:]) async {
        guard signedIn, let choice = Self.actionChoices[identifier] else { return }
        await refresh(timeout: 5)
        guard signedIn else { return }
        var info: [String: String] = [:]
        if let category { info["category"] = category }
        for k in ["decisionId", "sleepId"] { if let v = userInfo[k] as? String { info[k] = v } }
        // Without an id, only the decision on screen can be meant, and only if the tapped choice is one of its own.
        let own = decision.flatMap { d in d.actions.contains { $0.choice == choice } ? d.id : nil }
        markAnswered(info["decisionId"] ?? own)
        applyDecision(choice: choice, context: info)
        decision = notAnswered(decision)
        saveExtra()
    }

    func cue(_ kind: String) { log(EventKind.cue, payload: ["kind": kind]) }

    // MARK: Chat

    func send(_ text: String) async {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        appendChat(ChatMessageDTO(kind: "parent", text: t, createdAt: now))
        chatBusy = true
        defer { chatBusy = false }
        let myEpoch = epoch
        do {
            let turn = try await api.sendChat(t)
            guard epoch == myEpoch else { return } // signed out meanwhile: this reply is for the old account
            apply(turn: turn)
        }
        catch let e as APIError where e == .unauthorized { handleUnauthorized(epoch: myEpoch) }
        catch {
            guard epoch == myEpoch else { return }
            appendChat(ChatMessageDTO(kind: "model", text: "I could not reach the server. Try again when you are online.", createdAt: now))
        }
    }

    func answer(_ q: QuestionDTO, answers: [QuestionAnswer]) async {
        let summary = answers.map { $0.skipped ? "Skipped" : ($0.option ?? $0.text ?? "") }.joined(separator: ", ")
        let line = ChatMessageDTO(kind: "parent", text: summary, createdAt: now)
        appendChat(line)
        let shown = question
        if question?.id == q.id { question = nil }
        chatBusy = true
        defer { chatBusy = false }
        let myEpoch = epoch
        do {
            let turn = try await api.answerQuestion(id: q.id, answers: answers)
            guard epoch == myEpoch else { return }
            apply(turn: turn); saveExtra()
        }
        catch let e as APIError where e == .unauthorized { handleUnauthorized(epoch: myEpoch) }
        catch {
            guard epoch == myEpoch else { return }
            // Not sent: put the question back so it can be answered again.
            chat.removeAll { $0.id == line.id }
            appendChat(ChatMessageDTO(kind: "model", text: "I could not send that answer. Try again when you are online.", createdAt: now))
            if shown?.id == q.id, question == nil { question = shown }
            answerAttempt += 1
            lastError = "Your answer was not sent. Try again when you are online."
        }
    }

    private func apply(turn: ChatTurn) {
        for e in turn.events ?? [] {
            if let c = cached(e.id) { c.apply(e); c.localOnly = false } else { context.insert(CachedEvent(e)) }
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
        var done = false
        switch u.op {
        case "delete": if let id = u.eventId { done = delete(id: id) }
        case "restore": if let e = u.event { var r = e; r.deleted = false; update(r); done = true }
        default: break
        }
        guard done else { return }
        chat[i].undone = true
        saveBlob("chat", chat)
    }

    /// Chat check-in chips are hidden while that status is active.
    func statusActive(_ s: String) -> Bool { activeStatuses.contains(s) }

    // MARK: Session

    enum EndSessionResult: Equatable { case done, failed(String), unsyncedWrites(Int) }

    /// Sign out or delete the account. Local data is wiped only once that is safe:
    /// a failed deletion keeps everything, and a sign-out with unsent writes asks first (unless `force`).
    func endSession(deleteAccount: Bool, force: Bool = false) async -> EndSessionResult {
        if deleteAccount {
            do { try await api.deleteAccount() }
            catch let e as APIError where e == .unauthorized { return .failed("Your session has expired. Sign in again, then delete the account.") }
            catch { return .failed("The account was not deleted. Check your connection and try again.") }
        } else {
            await flush()
            if pendingCount > 0 && !force { return .unsyncedWrites(pendingCount) }
            try? await api.signOut()
        }
        session.token = nil
        wipeLocal()
        return .done
    }

    func wipeLocal() {
        epoch += 1
        flushTask = nil; flushToken = nil; refreshTask = nil; refreshToken = nil
        inFlightOpID = nil; inFlightEventID = nil
        try? context.delete(model: CachedEvent.self)
        try? context.delete(model: PendingOp.self)
        try? context.delete(model: CacheBlob.self)
        try? context.save()
        events = []; plan = nil; basePlan = nil; statusLine = nil; decision = nil; question = nil; chat = []; pendingCount = 0
        activeStatuses = []; planNotRefreshed = false; answered = []; updating = false; lastError = nil
        touchedSeq = [:]; expiryNotice = nil
    }
}

/// Resumes a continuation once, whichever caller comes first.
private final class Once {
    private var k: CheckedContinuation<Void, Never>?
    init(_ k: CheckedContinuation<Void, Never>) { self.k = k }
    func fire() { k?.resume(); k = nil }
}
