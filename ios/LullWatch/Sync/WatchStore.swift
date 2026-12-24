import Foundation
import Observation

/// The values the iPhone sends along with the token, and later in `applicationContext`: never a secret.
nonisolated struct WatchHints: Equatable, Sendable {
    var activeBabyId: String?
    var lastMl: Int?
    var lastMilk: String?
    var lastLocation: String?
    var signedIn: Bool?
    /// LUL-34: the family's unit, parsed strictly (an unknown value is nil: nothing changes).
    var volumeUnit: VolumeUnit?
    /// Debug builds only: a development server (`WatchAPIClient.resolveBase` ignores it in Release).
    var apiBaseURL: String?

    init(activeBabyId: String? = nil, lastMl: Int? = nil, lastMilk: String? = nil, lastLocation: String? = nil, signedIn: Bool? = nil, apiBaseURL: String? = nil, volumeUnit: VolumeUnit? = nil) {
        self.activeBabyId = activeBabyId; self.lastMl = lastMl; self.lastMilk = lastMilk; self.lastLocation = lastLocation
        self.signedIn = signedIn; self.apiBaseURL = apiBaseURL; self.volumeUnit = volumeUnit
    }

    init(_ d: [String: Any]) {
        self.init(activeBabyId: (d["activeBabyId"] as? String)?.lowercased(), lastMl: d["lastMl"] as? Int, lastMilk: d["lastMilk"] as? String,
                  lastLocation: d["lastLocation"] as? String, signedIn: d["signedIn"] as? Bool, apiBaseURL: d["apiBaseURL"] as? String,
                  volumeUnit: VolumeUnit.parse(d["volumeUnit"] as? String))
    }
}

/// The Watch's brain: the cached log and plan, the Undo pill, the write queue and the direct sync with the server. Everything the screens
/// show comes from here, so Now draws from the cache before the first network call returns.
@MainActor @Observable
final class WatchStore {
    /// The waits between flush attempts while the server cannot be reached.
    static let backoff: [TimeInterval] = [2, 5, 15, 60]
    /// The waits before the pulls that follow a write the server is still re-planning for (one pull after each, until the plan is new; 26 s in all, past the server's 20 s debounce).
    static let followUpDelays: [TimeInterval] = [4, 10, 12]

    private(set) var snapshot: WatchSnapshot
    private(set) var undoPill: WatchUndoPill?
    /// LUL-112: set when Asleep was tapped with a sleep open; the Now pane shows it with Done.
    var alreadyAsleepNotice: String?
    private(set) var pendingCount = 0
    private(set) var isSignedIn: Bool
    /// The screen the Watch is on (a deep link lands on Now).
    var page: Page = .now
    enum Page: Hashable { case now, history }

    @ObservationIgnored let auth: WatchAuthStore
    @ObservationIgnored let queue: WatchPendingOpQueue
    @ObservationIgnored let snapshotStore: WatchSnapshotStore
    @ObservationIgnored let complication: ComplicationStore
    @ObservationIgnored private(set) var api: WatchAPIClient
    @ObservationIgnored private let makeAPI: @Sendable (URL) -> WatchAPIClient
    @ObservationIgnored let clock: () -> Date
    @ObservationIgnored var haptic: (WatchHaptic) -> Void = { _ in }
    @ObservationIgnored var reloadComplications: () -> Void = {}
    /// The face editor's "Baby" choices changed (a baby added, renamed or removed, a sign-out): WidgetKit asks the query again.
    @ObservationIgnored var invalidateRecommendations: () -> Void = {}
    /// Asks the iPhone for a token: `["type": "requestAuth"]`.
    @ObservationIgnored var requestAuth: () -> Void = {}
    /// Tells the iPhone the token is stored: `["type": "authAck"]`.
    @ObservationIgnored var acknowledgeAuth: () -> Void = {}
    @ObservationIgnored var sleep: (TimeInterval) async -> Void = { try? await Task.sleep(for: .seconds($0)) }
    @ObservationIgnored private var flushTask: Task<Void, Never>?
    @ObservationIgnored private var undoTask: Task<Void, Never>?
    @ObservationIgnored private var followUpTasks: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var lastPublished: ComplicationPayload?

    init(auth: WatchAuthStore = WatchAuthStore(), directory: URL = WatchSnapshotStore.defaultDirectory(), complication: ComplicationStore = ComplicationStore(),
         makeAPI: (@Sendable (URL) -> WatchAPIClient)? = nil, clock: @escaping () -> Date = { Date() }) {
        self.auth = auth
        self.snapshotStore = WatchSnapshotStore(directory: directory)
        self.queue = WatchPendingOpQueue(directory: directory)
        self.complication = complication
        self.clock = clock
        let build: @Sendable (URL) -> WatchAPIClient = makeAPI ?? { base in WatchAPIClient(base: base, tokenProvider: { [auth] in auth.token }) }
        self.makeAPI = build
        self.api = build(WatchAPIClient.productionBase)
        self.snapshot = snapshotStore.load() ?? WatchSnapshot()
        self.isSignedIn = auth.hasToken
        self.pendingCount = queue.count
    }

    #if DEBUG
    /// Tests only: a snapshot for a store that was wiped and re-authorised.
    func seedForTests(_ s: WatchSnapshot) { snapshot = s }
    #endif

    // MARK: Reading

    var activeBabyId: String? { snapshot.activeBaby?.id }
    var babies: [BabyDTO] { snapshot.babies }
    var hasSeveralBabies: Bool { snapshot.babies.count > 1 }
    var needsReconnect: Bool { !isSignedIn }

    private var snapshotCalendar: Calendar {
        guard let tz = snapshot.timeZone.flatMap(TimeZone.init(identifier:)) else { return .current }
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = tz
        return cal
    }

    func nowState(for babyId: String?, at date: Date) -> WatchNowState {
        guard let babyId else { return WatchNowState.compute(events: [], plan: nil, now: date) }
        let baby = snapshot.babies.first { $0.id == babyId }
        return WatchNowState.compute(events: snapshot.events[babyId] ?? [], plan: snapshot.plans[babyId]?.plan, now: date,
                                    dreamFeedOn: baby?.dreamFeed == .open, unit: snapshot.unit, feedingTypes: baby?.feedingTypes ?? [],
                                    birthDate: baby?.birthDate, dueDate: baby?.dueDate, calendar: snapshotCalendar)
    }
    func nowState(at date: Date) -> WatchNowState { nowState(for: activeBabyId, at: date) }

    /// The newest events of the active baby that History shows.
    func historyEvents(limit: Int = 12) -> [EventDTO] {
        guard let id = activeBabyId else { return [] }
        return Array(snapshot.liveEvents(for: id).filter { WatchEventText.isShown($0) }.sorted { $0.startAt > $1.startAt }.prefix(limit))
    }

    // MARK: Writing

    /// One tap: the write is queued and applied to the cache at once, then Undo is offered for 10 seconds.
    @discardableResult
    func perform(_ action: WatchQuickAction) -> WatchUndoPill? {
        guard isSignedIn, let babyId = activeBabyId else { return nil }
        let now = clock()
        guard let planned = WatchQuickLog.plan(action, now: now, state: nowState(for: babyId, at: now), snapshot: snapshot) else { return nil }
        if let notice = planned.notice {
            alreadyAsleepNotice = notice; haptic(.directionDown)
            Task { [weak self] in await self?.refresh() }   // the Watch may be behind: bring the server's sleep in
            return nil
        }
        for op in planned.ops {
            queue.enqueue(op, babyId: babyId)
            snapshot.apply(op, babyId: babyId)
        }
        if case .bottle = action, case .upsert(let e) = planned.ops[0], let ml = e.payload["takenMl"]?.doubleValue { snapshot.lastMl = Int(ml) }
        if case .bottleCustom = action, case .upsert(let e) = planned.ops[0], let ml = e.payload["takenMl"]?.doubleValue {
            snapshot.lastMl = Int(ml)
            if let milk = e.payload["milk"]?.stringValue { snapshot.lastMilk = milk }
        }
        guard let undo = planned.undo else {
            changed(); haptic(.success); flush()
            return nil
        }
        let pill = WatchUndoPill(title: planned.title, detail: planned.detail, undo: undo, babyId: babyId, expiresAt: now.addingTimeInterval(WatchQuickLog.undoWindow))
        undoPill = pill
        scheduleUndoExpiry(pill)
        changed()
        haptic(.success)
        flush()
        return pill
    }

    /// Undo of the pill on screen: a local drop while the write never left the Watch, else the opposite write for the server.
    func undo() {
        guard let pill = undoPill, pill.isActive(at: clock()) else { undoPill = nil; return }
        let now = clock()
        switch pill.undo {
        case .created(let id): applyUndo(queue.undoCreated(eventId: id, babyId: pill.babyId, now: now), eventId: id, babyId: pill.babyId, now: now, created: true)
        case .ended(let id): applyUndo(queue.undoEnded(eventId: id, babyId: pill.babyId, now: now), eventId: id, babyId: pill.babyId, now: now, created: false)
        }
        undoTask?.cancel(); undoPill = nil
        changed()
        haptic(.directionDown)
        flush()
    }

    /// Delete in History: the same rule as Undo.
    func delete(eventId: String) {
        guard let babyId = activeBabyId else { return }
        let now = clock()
        applyUndo(queue.undoCreated(eventId: eventId, babyId: babyId, now: now), eventId: eventId, babyId: babyId, now: now, created: true)
        if case .created(let id)? = undoPill?.undo, id == eventId { undoPill = nil }
        changed()
        flush()
    }

    private func applyUndo(_ outcome: WatchUndoOutcome, eventId: String, babyId: String, now: Date, created: Bool) {
        switch outcome {
        case .removedLocally:
            if created { snapshot.remove(eventId: eventId, babyId: babyId) } else { snapshot.apply(.reopenEnd(eventId: eventId, updatedAt: now), babyId: babyId) }
        case .enqueued(let op): snapshot.apply(op, babyId: babyId)
        }
    }

    /// Clears the pill when its 10 seconds are up. The view and the timer both call it.
    func expireUndo(at date: Date) {
        if let pill = undoPill, !pill.isActive(at: date) { undoPill = nil }
    }

    private func scheduleUndoExpiry(_ pill: WatchUndoPill) {
        undoTask?.cancel()
        undoTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(WatchQuickLog.undoWindow))
            guard !Task.isCancelled else { return }
            self?.expireUndo(at: pill.expiresAt)
        }
    }

    // MARK: Babies and links

    func selectBaby(_ id: String) {
        guard snapshot.babies.contains(where: { $0.id == id.lowercased() }) else { return }
        snapshot.activeBabyId = id.lowercased()
        changed()
    }

    /// `lull://baby/<id>`: that baby's Now; an unknown id falls back to the first baby.
    func open(_ url: URL) {
        // signed out (a complication tap after a wipe): nothing to open, and the reconnect screen stays
        guard isSignedIn else { return }
        // the complication's tap (`lull://watch/now`): Now, on the baby already chosen
        if url.scheme?.lowercased() == LullDeepLink.scheme, url.host?.lowercased() == "watch" {
            page = .now
            return
        }
        guard let link = LullDeepLink(url: url) else { return }
        if snapshot.babies.contains(where: { $0.id == link.babyId }) { snapshot.activeBabyId = link.babyId }
        else if let first = snapshot.babies.first { snapshot.activeBabyId = first.id }
        page = .now
        changed()
    }

    // MARK: Auth

    /// The iPhone's one-time handoff: store the token, take the hints, confirm, then pull.
    func applyAuth(token: String, hints: WatchHints) {
        let base = WatchAPIClient.resolveBase(override: hints.apiBaseURL)
        api = makeAPI(base)
        auth.store(token)
        isSignedIn = true
        applyHints(hints)
        acknowledgeAuth()
        Task { await refresh() }
    }

    /// Non-secret hints (`applicationContext`): the active baby and the quick-log defaults.
    ///
    /// Saved only: the Watch face is never rebuilt here. The context rides with the iPhone's own complication payload, which is newer than
    /// this Watch's cached events; rebuilding from the cache would overwrite that fresher face with a stale one.
    func applyHints(_ h: WatchHints) {
        if h.signedIn == false { wipeEverything(); return }
        if let id = h.activeBabyId, snapshot.activeBabyId == nil || snapshot.babies.contains(where: { $0.id == id }) { snapshot.activeBabyId = id }
        if let ml = h.lastMl, ml > 0 { snapshot.lastMl = ml }
        if let milk = h.lastMilk, !milk.isEmpty { snapshot.lastMilk = milk }
        if let place = h.lastLocation, !place.isEmpty { snapshot.lastLocation = place }
        if let unit = h.volumeUnit { snapshot.volumeUnit = unit }
        pendingCount = queue.count
        persist()
    }

    /// Sign-out, or a 401: the token, the queue, the cache, the complication and the Watch face go, and the reconnect screen shows.
    func wipeEverything() {
        flushTask?.cancel(); flushTask = nil; undoTask?.cancel(); cancelFollowUp()
        auth.wipe(); queue.wipe(); snapshotStore.wipe(); complication.wipe()
        snapshot = WatchSnapshot()   // the unit goes back to ml with it
        undoPill = nil; pendingCount = 0; isSignedIn = false; lastPublished = nil
        reloadComplications()
        invalidateRecommendations()
    }

    /// Reads the Keychain again (a launch before first unlock found no token): a token found there signs the store in. Never wipes.
    func reloadAuthIfNeeded() {
        auth.reloadIfNeeded()
        if !isSignedIn, auth.hasToken { isSignedIn = true }
    }

    // MARK: Sync

    /// Pulls the babies and each baby's events (incrementally), then flushes what is waiting.
    func refresh() async {
        guard isSignedIn else { requestAuth(); return }
        do {
            let list = try await api.babies()
            snapshot.babies = list.babies
            // the family has no baby any more (the last one removed while the iPhone was away): the face goes too
            if list.babies.isEmpty { wipeComplicationIfPresent() }
            if snapshot.activeBabyId == nil || !list.babies.contains(where: { $0.id == snapshot.activeBabyId }) { snapshot.activeBabyId = list.babies.first?.id }
            for baby in list.babies { try await pull(baby.id) }
            snapshot.updatedAt = clock()
            changed()
        } catch let e as WatchAPIError {
            handle(e)
        } catch {}
        flush()
    }

    private func pull(_ babyId: String) async throws {
        var since = snapshot.cursors[babyId]
        for _ in 0..<20 {
            let page = try await api.sync(babyId: babyId, since: since)
            // a wipe or another family's sign-in while the request was out: its answer is not this Watch's
            guard !Task.isCancelled, owns(babyId) else { throw CancellationError() }
            snapshot.merge(page.events, babyId: babyId)
            since = page.cursor
            snapshot.cursors[babyId] = page.cursor
            if let tz = page.family?.timeZone { snapshot.timeZone = tz }
            if let unit = VolumeUnit.parse(page.family?.volumeUnit) { snapshot.volumeUnit = unit }
            if !page.hasMore {
                if let u = page.update { snapshot.plans[babyId] = u }
                break
            }
        }
    }

    /// Sends the queue strictly in order. Offline (or a server error) waits and tries again after 2, 5, 15, then 60 seconds; a 401 wipes the Watch.
    func flush() {
        guard isSignedIn, flushTask == nil, queue.count > 0 else { return }
        flushTask = Task { [weak self] in
            await self?.drain()
            // a task that a wipe cancelled must not clear the reference of the flush a new token started
            if !Task.isCancelled { self?.flushTask = nil }
        }
    }

    private func drain() async {
        var failures = 0
        while isSignedIn, let head = queue.head, !Task.isCancelled {
            queue.markSent(head.id)
            do {
                try await send(head)
                queue.complete(head.id)
                failures = 0
                pendingCount = queue.count
            } catch let e as WatchAPIError {
                switch e {
                case .unauthorized: handle(e); return
                case .undecodable:
                    // the server answered 2xx: the write is stored
                    queue.complete(head.id); pendingCount = queue.count
                case .offline:
                    pendingCount = queue.count
                    await sleep(Self.backoff[min(failures, Self.backoff.count - 1)])
                    failures += 1
                case .server(let code, let body):
                    // LUL-112: another device has a sleep open: this one was not saved. It leaves the snapshot, the pull brings the server's sleep in, and the
                    // Watch says "Asleep since …". (A queued Woke up for it is then a 404 and is dropped too: that nap is lost.)
                    if code == 409, body.contains("open_sleep") {
                        queue.complete(head.id); pendingCount = queue.count
                        await refuseOpenSleep(head)
                        continue
                    }
                    if code >= 500 || code == 408 || code == 429 {
                        pendingCount = queue.count
                        await sleep(Self.backoff[min(failures, Self.backoff.count - 1)])
                        failures += 1
                    } else {
                        queue.complete(head.id)   // refused for good (stale, gone): it would block everything behind it
                        pendingCount = queue.count
                    }
                }
            } catch { return }
        }
        pendingCount = queue.count
        persist()
    }

    /// The server has another sleep open: this write was not saved. A sleep that was created here leaves the cache; a re-open gives the
    /// server's copy back (the cursor restarts, so the pull returns it, and it overwrites the local one even if that is newer).
    private func refuseOpenSleep(_ p: PendingOp) async {
        switch p.op {
        case .upsert(let e): snapshot.remove(eventId: e.id, babyId: p.babyId)
        case .reopenEnd(let id, _), .patchEnd(let id, _, _): snapshot.remove(eventId: id, babyId: p.babyId)
        case .delete: break
        }
        snapshot.cursors[p.babyId] = nil
        try? await pull(p.babyId)
        if let open = snapshot.liveEvents(for: p.babyId).first(where: { $0.type == EventKind.sleep && $0.endAt == nil }) {
            alreadyAsleepNotice = "Asleep since \(WatchFmt.short(open.startAt))"
        } else { alreadyAsleepNotice = "Already asleep" }
        changed()
    }

    private func send(_ p: PendingOp) async throws {
        switch p.op {
        case .upsert(let e):
            let r = try await api.pushEvents([e], babyId: p.babyId)
            applyMutation(update: r.update, replanPending: r.replanPending, babyId: p.babyId)
        case .patchEnd(let id, let end, let at):
            let r = try await api.patchEnd(eventId: id, endAt: end, updatedAt: at, babyId: p.babyId)
            applyMutation(update: r.update, replanPending: r.replanPending, babyId: p.babyId)
        case .reopenEnd(let id, let at):
            let r = try await api.patchEnd(eventId: id, endAt: nil, updatedAt: at, babyId: p.babyId)
            applyMutation(update: r.update, replanPending: r.replanPending, babyId: p.babyId)
        case .delete(let id, let at):
            let r = try await api.deleteEvent(eventId: id, updatedAt: at, babyId: p.babyId)
            applyMutation(update: r.update, replanPending: r.replanPending, babyId: p.babyId)
        }
    }

    /// The server's answer to a write: the plan it made (Now and the complication draw it at once), and a follow-up pull when a re-plan is
    /// still on its way.
    private func applyMutation(update: PlanUpdate?, replanPending: Bool?, babyId: String) {
        guard !Task.isCancelled, owns(babyId) else { return }
        if let u = update, u.plan != nil {
            snapshot.plans[babyId] = u
            persist()
            publishComplication()
        }
        if replanPending == true || update?.replanAt != nil { scheduleFollowUpPull(babyId) }
    }

    /// One bounded follow-up per Watch (writes in a row share it): pull after 4 s, then after 10 s, stopping as soon as the plan is a new one,
    /// when the Watch is signed out, or on `cancelFollowUp()` (the app went to the background).
    func scheduleFollowUpPull(_ babyId: String) {
        guard isSignedIn, followUpTasks[babyId] == nil else { return }
        let baseline = snapshot.plans[babyId]?.plan?.createdAt
        followUpTasks[babyId] = Task { [weak self] in
            for delay in Self.followUpDelays {
                guard let self else { return }
                await self.sleep(delay)
                guard !Task.isCancelled, self.isSignedIn else { break }
                do { try await self.pull(babyId) } catch let e as WatchAPIError { self.handle(e); break } catch { break }
                guard !Task.isCancelled, self.isSignedIn else { break }
                self.changed()
                if self.snapshot.plans[babyId]?.plan?.createdAt != baseline { break }
            }
            if !Task.isCancelled { self?.followUpTasks[babyId] = nil }
        }
    }

    /// The app left the foreground: no more follow-up pulls (the next refresh gets the plan).
    func cancelFollowUp() { followUpTasks.values.forEach { $0.cancel() }; followUpTasks = [:] }

    /// The baby belongs to the signed-in Watch (before the first babies pull there is nothing to compare with).
    private func owns(_ babyId: String) -> Bool { isSignedIn && (snapshot.babies.isEmpty || snapshot.babies.contains { $0.id == babyId }) }

    private func handle(_ e: WatchAPIError) {
        if e == .unauthorized { wipeEverything(); requestAuth() }
    }

    // MARK: Persistence

    private func changed() {
        pendingCount = queue.count
        persist()
        publishComplication()
    }

    private func persist() { if isSignedIn { snapshotStore.save(snapshot) } }

    /// The Watch face file: every baby's generic phase (an icon, a time and a word) and, for the face editor's picker only, its id and name.
    /// Written and reloaded only when something the face or the picker shows changed.
    func publishComplication() {
        guard isSignedIn, !snapshot.babies.isEmpty else { return }
        let now = clock()
        let babies = snapshot.babies.map { b in
            ComplicationPayloadBuilder.Baby(id: b.id, name: Self.pickerName(b.name), events: snapshot.events[b.id] ?? [], plan: snapshot.plans[b.id]?.plan,
                                            dreamFeedOn: b.dreamFeed == .open, colorIndex: b.colorIndex)
        }
        let payload = ComplicationPayloadBuilder.payload(babies: babies, activeBabyId: activeBabyId, now: now, isFree: false)
        let previous = lastPublished ?? complication.loadPayload()
        guard payload.differsInContent(from: previous) else { lastPublished = previous; return }
        guard complication.savePayload(payload) else { return }
        lastPublished = payload
        reloadComplications()
        if payload.rosterDiffers(from: previous) { invalidateRecommendations() }
    }

    /// Removes the face file (and tells WidgetKit) when there is one: no baby left to show.
    private func wipeComplicationIfPresent() {
        guard lastPublished != nil || complication.loadPayload() != nil else { return }
        complication.wipe()
        lastPublished = nil
        reloadComplications()
        invalidateRecommendations()
    }

    /// The name the face editor's picker shows: "Baby" for none or a blank one, as the iPhone's `BabyLook.label` writes it, so the two
    /// payloads never differ on a name alone.
    nonisolated static func pickerName(_ raw: String?) -> String {
        let n = raw?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return n.isEmpty ? "Baby" : n
    }

    enum ComplicationReceipt: Equatable { case droppedSignedOut, invalid, stale, wiped, saved, unchanged }

    /// A payload the iPhone pushed (`transferCurrentComplicationUserInfo` or `applicationContext`), already decoded through the allowlist.
    /// Dropped when signed out; an older one than the file is discarded; no baby wipes the face; else it is written, and the face reloads
    /// only when its content changed.
    @discardableResult
    func receiveComplication(_ payload: ComplicationPayload) -> ComplicationReceipt {
        guard isSignedIn else { return .droppedSignedOut }
        guard payload.isValid else { return .invalid }
        let existing = complication.loadPayload()
        if let existing, payload.updatedAt < existing.updatedAt { return .stale }
        if payload.babies.isEmpty {
            complication.wipe()
            lastPublished = nil
            reloadComplications()
            invalidateRecommendations()
            return .wiped
        }
        let changed = payload.differsInContent(from: existing)
        guard complication.savePayload(payload) else { return .invalid }
        lastPublished = payload
        guard changed else { return .unchanged }
        reloadComplications()
        if payload.rosterDiffers(from: existing) { invalidateRecommendations() }
        return .saved
    }
}

nonisolated enum WatchHaptic: Sendable { case success, directionDown }
