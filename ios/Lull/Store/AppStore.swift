import Foundation
import Observation
import UIKit
import SwiftData
@preconcurrency import UserNotifications

@Observable
final class AppStore {
    let api: APIClient
    let context: ModelContext
    let session: SessionStore
    let clock: () -> Date
    let calendar: Calendar
    @ObservationIgnored var telemetry: Telemetry = .shared
    /// The calm App Store rating prompt (LUL-8): told of put-downs, morning wakes, Undo and errors. Owned by `AppEnvironment`.
    @ObservationIgnored weak var ratingPrompt: RatingPromptCoordinator?

    private(set) var events: [EventDTO] = [] { didSet { eventsRevision &+= 1; onFeedsChanged?() } }
    /// Goes up with every change to `events` (Stats caches its sums by it).
    private(set) var eventsRevision = 0
    /// Predicted feeds Log it was pressed on (this session), with the event it logged: the ghost is covered while that event exists, so
    /// Undo (or a delete) puts it back.
    /// Log it presses on predicted feeds: `FeedPrediction.loggedKey` to the event logged. Cleared on a baby switch and a wipe.
    var loggedPredictions: [String: String] = [:]
    /// The revision each answered write of this phone produced, by event id: what a plan's `logRev` has seen (`FeedKnowledge`).
    private(set) var writeRevs: [String: Int] = [:]
    /// What the plan in force saw of this phone's feeds: its queued and in-flight writes, and its answered writes' revisions.
    var feedKnowledge: FeedKnowledge {
        _ = pendingCount   // observed: a write queued or sent changes it
        return FeedKnowledge(unsynced: Set(allOps().map(\.eventID)).union(inFlightEventIDs), writeRevs: writeRevs)
    }
    /// A message for Chat's field, started from Home ("Ask about this nap"); Chat takes it once and clears it. Not kept.
    var chatDraft: String?
    /// What is typed in the Ask field: here, not in the page, so building the page again (folding or unfolding the phone) keeps it.
    var chatInput = ""
    private(set) var plan: PlanDTO? { didSet { onFeedsChanged?(); bottlePlanChanged() } }
    /// The plan or the log changed: the predicted feeds may have (the prepare-bottle alerts follow them).
    @ObservationIgnored var onFeedsChanged: (() -> Void)?
    private(set) var statusLine: String?
    /// The signed-in member and the family's members, for who logged an entry: the family model's (set by the app). Nil until they are known.
    @ObservationIgnored var familyAccount: () -> AccountDTO? = { nil }
    /// This phone's member owns the family (the key, the model, adding and removing a baby are the owner's; `OwnerOnly`).
    var isFamilyOwner: Bool { OwnerOnly.isOwner(familyAccount()) }
    var familyOwnerName: String? { OwnerOnly.ownerName(familyAccount()) }
    private(set) var decision: DecisionDTO?
    /// The choice on the banner that opened a sheet: logged (with the sheet's time) when the sheet is confirmed, dropped when it is cancelled.
    var pendingDecision: DecisionPick?
    private(set) var question: QuestionDTO?
    private(set) var activeStatuses: [String] = []
    private(set) var chat: [ChatMessageDTO] = []
    private(set) var pendingCount = 0
    /// The highest event-log revision that one of this phone's writes produced. A plan whose `logRev` is below it was made without seeing
    /// that write, so it is not shown (an Undo, an edit or a new entry is never answered by a plan that does not know about it).
    /// Per baby (the key is the baby's id, "" before it is known): writes for a baby that is not on screen only touch that baby's barrier.
    struct Barrier: Equatable { var minRev = 0; var awaited = false }
    private var barriers: [String: Barrier] = [:]
    func barrier(forBaby id: String) -> Barrier { barriers[id] ?? Barrier() }
    private func setBarrier(_ id: String, _ f: (inout Barrier) -> Void) { var b = barriers[id] ?? Barrier(); f(&b); barriers[id] = b }
    func forgetBarrier(forBaby id: String) { barriers[id] = nil }
    #if DEBUG
    var currentBabyKeyForTesting: String { currentKey }
    func markAwaitedForTesting(baby: String) { setBarrier(baby) { $0.awaited = true } }
    func adoptForTesting(_ id: String) { adopt(id) }
    func noteWriteForTesting(eventID: String, rev: Int) { writeRevs[eventID.lowercased()] = rev }
    #endif
    /// This baby's barrier (the one on screen).
    var minLogRev: Int { barrier(forBaby: currentKey).minRev }
    /// A write of this phone is waiting for the plan that knows it: the old plan's status and decision are hidden and the planning light shows.
    var planAwaited: Bool { barrier(forBaby: currentKey).awaited }
    /// True once the server has sent a `logRev` (an older server never does, and nothing is held back then).
    private var logRevKnown = false
    /// True while a model plan is on its way (the local shift is showing).
    private(set) var updating = false
    /// A plan is on its way and the screen can say so: not when the last sync failed (the stale card says that instead).
    var isPlanning: Bool { foregroundPull || planAwaited || planNotRefreshed || updating || replanning }
    /// A pull started by the launch or by coming back to the app is running: it shows the planning light, and the old plan is not called stale
    /// until that pull fails. A push-driven pull is silent and does not set this.
    private(set) var foregroundPull = false
    /// The pull that launching or coming back to the app starts has ended without failing (the reminders hint trusts the plan only then).
    private(set) var pulledThisForeground = false
    /// "Plan not refreshed": the last pull failed and none is running now.
    var planStaleShown: Bool { planNotRefreshed && !foregroundPull }   // dims and says 'about'; there is no message any more
    /// True when the last sync failed: the plan on screen may be old.
    private(set) var planNotRefreshed = false
    private(set) var chatBusy = false
    /// The follow-up the server suggested with the latest reply (nil: none, the chip shows its default).
    private(set) var chatSuggestion: String?
    /// Bumped when a question answer could not be sent, so the question views reset and can be answered again.
    private(set) var answerAttempt = 0
    /// A problem the parent should see (a dropped change, an answer that was not sent). Cleared by the view.
    /// LUL-112: the open sleep a new one ran into, while the sheet asks what to do.
    var openSleepAsk: OpenSleepAsk?
    /// LUL-112: one line on Home when a double tap was dropped and another caregiver had started the open sleep.
    var openSleepNotice: String?
    /// The id of the ask whose sheet is on screen (set by the sheet; the root checks it before presenting again).
    var openSleepShownID: String?
    /// The sheet instance that is on screen (a late onDisappear of an older one must not touch it).
    var openSleepShownToken: UUID?
    /// True while the root's retry closes and re-presents the ask's sheet: that dismissal is the app's own, so it keeps the ask and the
    /// pending decision.
    /// How many retries are closing and re-presenting an ask's sheet right now (a counter: a second ask's retry is not cleared by the first's end).
    var openSleepRepresentingCount = 0
    @ObservationIgnored var openSleepAnnounceDelay: Duration = .milliseconds(600)
    @ObservationIgnored var voiceOverRunning: () -> Bool = { UIAccessibility.isVoiceOverRunning }
    @ObservationIgnored var openSleepNoticeLifetime: Duration = .seconds(8)
    var lastError: String? { didSet { if lastError != nil { ratingPrompt?.errorOccurred() } } }
    var sessionExpired = false
    /// True from the first sign-in of a new account until onboarding is finished. A phone that signs in to a family
    /// that already has a baby profile, and an install from before onboarding existed, never have it.
    private(set) var onboardingPending = false
    /// Today's back-fill was written (or the account already had today): it is never written twice, also after a restart.
    private(set) var onboardingBackfillDone = false
    /// The parent was asked about notifications (in onboarding, or on Home once): nobody asks again.
    private(set) var notificationPromptDone = false
    /// Said on the sign-in screen after a 401 dropped writes that were never sent.
    var expiryNotice: String?
    var onSyncFailed: ((PlanDTO?, [EventDTO]) -> Void)?
    var onSyncOK: (() -> Void)?
    /// Called after a 401 has signed the app out and wiped the cache.
    var onSessionExpired: (() -> Void)?
    /// A baby was removed from this phone's list (here or on another phone): the widgets' snapshot is rewritten without it at once.
    var onBabyRemoved: (() -> Void)?

    /// The last plan from the server. Local shifts are always computed from it, so they do not add up.
    private var basePlan: PlanDTO?
    /// Decisions answered on this phone. A response that still carries one of them does not bring the banner back.
    private var answered: [String] = []
    /// Bumped by `wipeLocal()` and by a switch to another baby. A request that started under an older epoch drops its result.
    private var epoch = 0
    /// Bumped by `wipeLocal()` only: the queue keeps sending across a baby switch (each write with its own baby).
    private var sessionEpoch = 0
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
    private var inFlightOpIDs: Set<UUID> = []
    private var inFlightEventIDs: Set<String> = []
    /// Where the next pull starts (`cursor` of the last page, opaque text from the server).
    private var cursor: String?
    /// The newest `createdAt` given to a queued op, so ops keep their order even when the clock does not move.
    private var lastOpAt = Date.distantPast
    /// Events of one push, at most (server limit).
    static let maxBatch = 500
    /// `updatedAt` of a tombstone for an event that was never in this cache: the app has no clock for it.
    static let unknownClock = Date(timeIntervalSince1970: 0)

    init(api: APIClient, context: ModelContext, session: SessionStore = SessionStore(useKeychain: false),
         clock: @escaping () -> Date = { Date() }, calendar: Calendar = .current) {
        self.api = api; self.context = context; self.session = session; self.clock = clock; self.calendar = calendar
        loadCache()
    }

    /// "commit" or "undo" while a Lock Screen action (or its Undo) writes: the ops it queues carry it (`X-Lull-Widget-Action`).
    @ObservationIgnored private var widgetActionInScope: String?
    /// Runs `body` with its queued writes marked as a Lock Screen action's (`commit`) or its Undo's (`undo`).
    func withWidgetAction<T>(_ action: String?, _ body: () throws -> T) rethrows -> T {
        let before = widgetActionInScope
        widgetActionInScope = action ?? before
        defer { widgetActionInScope = before }
        return try body()
    }

    /// Pause state of running breast feeds (local only: the server has no pause), by event id.
    var feedPauses: [String: FeedPause] = [:]
    /// What the Log sheet remembers (last kind, amount, place, tile order).
    var prefs = LogPrefs()
    /// LUL-34: the family's volume unit, as the server last said (sign-in, sync, Settings). Only how a volume is shown and stepped:
    /// events stay whole millilitres. `ml` until the server says otherwise.
    private(set) var volumeUnit: VolumeUnit = .ml
    /// The unit changed (Settings here, or the owner on another phone): widgets, Live Activities and the Watch follow.
    var onVolumeUnitChanged: (() -> Void)?

    /// Takes the family's unit from a server answer (nil: the answer had none, nothing changes). Returns true when it changed.
    @discardableResult
    func applyVolumeUnit(_ unit: VolumeUnit?) -> Bool {
        guard let unit, unit != volumeUnit else { return false }
        volumeUnit = unit
        saveBlob("volumeUnit", unit)
        onVolumeUnitChanged?()
        return true
    }
    /// "Diaper saved · Undo": the last quick entry, for a few seconds.
    var lastSaved: SavedLine?
    /// LUL-81: the bottle follow-up answered on this phone (its Noted / Updating / new time line), and a tick that redraws the card when
    /// that line runs out.
    var bottleAnswer: BottleAnswer?
    var bottleTick = 0
    /// When the asking card's 20 minutes run out and a redraw is already scheduled for it (not observed: set while Home draws).
    @ObservationIgnored var bottleRedrawFor: Date?

    var now: Date { clock() }
    var home: HomeModel { HomeModel.make(events: events, plan: plan, now: now, calendar: calendar, baby: baby) }
    var signedIn: Bool { session.token != nil }

    // MARK: Onboarding

    /// Call with the baby of the sign-in answer, before the token is set: an empty profile starts onboarding.
    func afterSignIn(baby: BabyDTO?, joining: Bool = false, volumeUnit: VolumeUnit? = nil) {
        applyVolumeUnit(volumeUnit)
        // Someone who signed in to join a family has no baby to set up: onboarding is for the family they start.
        setOnboardingPending(!joining && baby != nil && baby?.name == nil)
        if let baby { setBaby(baby) }
    }

    // MARK: The baby and the pronoun

    /// The profile of the baby on screen as the server last said (sign-in, sync, a change here). Kept on the phone.
    private(set) var baby: BabyDTO?

    // MARK: Several babies

    /// The baby shown on this phone (chosen per phone). Nil until the app knows a baby's id: then nothing is scoped
    /// and requests carry no `X-Lull-Baby`, as before there were several babies.
    private(set) var currentBabyID: String?
    /// Every baby in the family, oldest first, as `GET /api/babies` last said.
    private(set) var babies: [BabyDTO] = []
    /// How many babies the family may have, as the server last said (nil: it never did; `BabiesModel.limit` falls back to 8, the limit before the server sent one).
    private(set) var maxBabies: Int?
    /// A short notice after the baby on screen was removed on another phone. Cleared by the view.
    var babyNotice: String?
    /// Called when the baby on screen changes (a switch, a removal): alerts and buttons follow.
    var onBabyChanged: (() -> Void)?
    /// A baby was edited or added (a new name or colour): the widgets' snapshot follows.
    var onBabyEdited: (() -> Void)?

    /// The blobs that belong to one baby: kept under `key@babyId`. The others (the current baby, the list, onboarding
    /// and notification flags) belong to the phone and the account.
    static let perBabyKeys: Set<String> = ["cursor", "plan", "basePlan", "extra", "chat", "answered", "doctorDismissed", "stale",
                                           "feedPauses", "baby", "pronounCardDone"]

    private func scopedKey(_ key: String, baby id: String?) -> String {
        guard let id, Self.perBabyKeys.contains(key) else { return key }
        return "\(key)@\(id)"
    }

    /// Runs a baby-scoped request for the baby on screen: it carries `X-Lull-Baby`.
    func scoped<T>(_ op: () async throws -> T) async rethrows -> T {
        try await BabyScope.$current.withValue(currentBabyID) { try await op() }
    }

    /// The first time the app learns a baby's id (an account from before there were several babies, a sign-in, the first
    /// pull), the cache it already has is that baby's: its blobs and rows are given the id.
    private func adopt(_ id: String) {
        guard currentBabyID == nil else { return }
        let id = id.lowercased()
        for key in Self.perBabyKeys {
            guard let row = blobRow(key) else { continue }
            if let target = blobRow("\(key)@\(id)") { context.delete(target) }
            row.key = "\(key)@\(id)"
        }
        for c in (try? context.fetch(FetchDescriptor<CachedEvent>(predicate: #Predicate { $0.babyId == "" }))) ?? [] { c.babyId = id }
        for o in (try? context.fetch(FetchDescriptor<PendingOp>(predicate: #Predicate { $0.babyId == "" }))) ?? [] { o.babyId = id }
        try? context.save()
        // a barrier kept before the baby was known now belongs to it
        if let early = barriers[""] { barriers[""] = nil; setBarrier(id) { $0.minRev = max($0.minRev, early.minRev); $0.awaited = $0.awaited || early.awaited } }
        currentBabyID = id
        saveBlob("currentBaby", id)
    }

    /// When the list was last read. A pull reads it again after `babiesMaxAge`; a push that says the babies changed reads it at once.
    private var babiesFetchedAt: Date?
    static let babiesMaxAge: TimeInterval = 600

    /// The baby list from the server. A list without the baby on screen means it was removed elsewhere.
    /// False when the list could not be fetched.
    @discardableResult
    func refreshBabies(force: Bool = true) async -> Bool {
        if !force, let t = babiesFetchedAt, now.timeIntervalSince(t) < Self.babiesMaxAge { return true }
        let myEpoch = sessionEpoch
        guard signedIn, let answer = try? await api.babies(), sessionEpoch == myEpoch else { return false }
        let list = answer.babies
        setMaxBabies(answer.maxBabies)
        babiesFetchedAt = now
        applyBabies(list)
        return true
    }

    /// The server's limit as the list says it, kept on the phone for the next launch; none (an older server) falls back to 8.
    private func setMaxBabies(_ n: Int?) {
        let n = n.flatMap { $0 > 0 ? $0 : nil }
        guard n != maxBabies else { return }
        maxBabies = n; saveBlob("maxBabies", n)
    }

    func applyBabies(_ list: [BabyDTO]) {
        let list = list.map { var b = $0; b.id = b.id.lowercased(); return b }
        if currentBabyID == nil, let first = list.first { adopt(first.id) }
        let gone = babies.filter { b in !list.contains { $0.id == b.id } }
        babies = list
        saveBlob("babies", list)
        if let current = currentBabyID, let mine = list.first(where: { $0.id == current }) { setBaby(mine) }
        for b in gone { forgetBaby(b.id, name: b.name) }
        // The baby on screen is not in the list (removed on another phone, or a phone that missed it).
        if let current = currentBabyID, !list.isEmpty, !list.contains(where: { $0.id == current }) { forgetBaby(current, name: baby?.name) }
    }

    /// The babies shown on this phone, the most recent first: Settings lists the others in this order.
    private(set) var recentBabies: [String] = []

    /// A baby changed in its card (`PATCH /babies/:id`). The baby on screen also changes how the app says it.
    func babyEdited(_ b: BabyDTO) {
        var b = b; b.id = b.id.lowercased()
        if let i = babies.firstIndex(where: { $0.id == b.id }) { babies[i] = b } else { babies.append(b) }
        saveBlob("babies", babies)
        if b.id == currentBabyID { setBabyFromEdit(b) }
        onBabyEdited?()
    }

    /// A baby added on this phone (`POST /babies`). It is not shown until the parent says so.
    func babyAdded(_ b: BabyDTO) { babyEdited(b) }

    /// Logs an event for baby `id`, shown or not (the add flow writes the new baby's day, a Lock Screen button any baby's). It goes out
    /// with that baby's header, and with `X-Lull-Widget-Action` when `widgetAction` is set.
    @discardableResult
    func log(_ type: String, start: Date? = nil, end: Date? = nil, payload: [String: JSONValue] = [:], source: String = "tap", forBaby id: String,
             widgetAction: String? = nil) -> EventDTO {
        if id.lowercased() == currentBabyID {
            return withWidgetAction(widgetAction) { log(type, start: start, end: end, payload: payload, source: source) }
        }
        let e = EventDTO(type: type, start: start ?? now, end: end, payload: payload, source: source, updatedAt: now)
        telemetry.trackFirstEvent(type: type, source: source, onboarding: onboardingPending)
        ratingPrompt?.noteActivity()
        context.insert(Self.loggedHere(CachedEvent(e, localOnly: true, babyId: id.lowercased()), at: now))
        withWidgetAction(widgetAction) { enqueue("put", e.id) }
        flushSoon()
        return e
    }

    /// A plan for a baby that is not on screen (the add flow's first plan): kept in its cache, shown when it is.
    func savePlan(_ u: PlanUpdate, forBaby id: String) {
        let id = id.lowercased()
        if id == currentBabyID { applyPlanUpdate(u); return }
        if let p = u.plan { saveBlob("plan", p, baby: id); saveBlob("basePlan", p, baby: id) }
    }

    /// The events of baby `id` in this phone's cache (the switcher shows each baby's state from them).
    func events(ofBaby id: String) -> [EventDTO] {
        let id = id.lowercased()
        if id == currentBabyID { return events }
        let d = FetchDescriptor<CachedEvent>(predicate: #Predicate { !$0.tombstone && $0.babyId == id }, sortBy: [SortDescriptor(\.start)])
        return ((try? context.fetch(d)) ?? []).map(\.dto)
    }

    /// Baby `id`'s state from its cache. Nil for a baby this phone has never pulled.
    func homeModel(forBaby id: String) -> HomeModel? {
        let id = id.lowercased()
        if id == currentBabyID { return home }
        let evs = events(ofBaby: id)
        let p = blob("plan", PlanDTO.self, baby: id)
        if evs.isEmpty && p == nil && blob("cursor", String.self, baby: id) == nil { return nil }
        return HomeModel.make(events: evs, plan: p, now: now, calendar: calendar)
    }

    /// Pulls a baby that is not on screen into its own cache (a sync push named it, or the switcher opened).
    /// False when this baby's cache could not be brought up to date (no connection, a server error); true also when the server says
    /// the baby is gone (it is forgotten here).
    @discardableResult
    func pullOther(_ id: String) async -> Bool {
        let id = id.lowercased()
        guard signedIn, id != currentBabyID, babies.contains(where: { $0.id == id }) else { return false }
        let myEpoch = sessionEpoch
        var since = blob("cursor", String.self, baby: id)
        do {
            while true {
                let from = since
                let page = try await BabyScope.$current.withValue(id) { try await api.sync(since: from, limit: Self.maxBatch) }
                guard sessionEpoch == myEpoch, id != currentBabyID else { return false }
                let pending = Set(allOps().map(\.eventID))
                for e in page.events where !pending.contains(e.id) {
                    if let c = cached(e.id) { if c.dto != e { c.apply(e) }; c.localOnly = false }
                    else { context.insert(CachedEvent(e, babyId: id)) }
                }
                try? context.save()
                since = page.cursor
                saveBlob("cursor", page.cursor, baby: id)
                if !isFreeMode(), let p = page.update?.plan { saveBlob("plan", p, baby: id); saveBlob("basePlan", p, baby: id) }
                if let b = page.baby, let i = babies.firstIndex(where: { $0.id == id }), babies[i] != b { babies[i] = b; saveBlob("babies", babies) }
                applyVolumeUnit(page.family?.volumeUnit)
                if !page.hasMore || page.cursor == from { break }
            }
            return true
        } catch {
            guard sessionEpoch == myEpoch else { return false }
            if let e = error as? APIError, e.isBabyNotFound { await babyNotFound(id); return true }
            return false
        }
    }

    /// A tap on an alert: show the baby it is about (`babyId`). A baby this phone does not know yet is looked up first.
    func openBaby(fromAlert userInfo: [AnyHashable: Any]) async {
        guard let raw = userInfo["babyId"] as? String else { return }
        let id = raw.lowercased()
        if !babies.contains(where: { $0.id == id }) { await refreshBabies() }
        guard babies.contains(where: { $0.id == id }) else { return }
        switchBaby(to: id)
    }

    /// The baby to show instead of `id` (removing the one on screen): the one shown most recently, else the next in the list (wrapping),
    /// nil when it is the only one.
    func nextBaby(after id: String) -> BabyDTO? {
        let id = id.lowercased()
        let others = babies.filter { $0.id != id }
        if let r = recentBabies.first(where: { r in others.contains { $0.id == r } }) { return others.first { $0.id == r } }
        guard let i = babies.firstIndex(where: { $0.id == id }) else { return others.first }
        return (babies[(i + 1)...] + babies[..<i]).first
    }

    /// Shows another baby on this phone. Its cache shows at once; a pull follows.
    func switchBaby(to id: String) {
        let id = id.lowercased()
        guard id != currentBabyID else { return }
        recentBabies = ([id] + [currentBabyID].compactMap { $0 } + recentBabies.filter { $0 != id && $0 != currentBabyID })
        saveBlob("recentBabies", recentBabies)
        epoch += 1
        pulledThisForeground = false   // the other baby's cached plan is not this foreground's fresh one
        refreshTask = nil; refreshToken = nil
        replanTask?.cancel(); replanTask = nil; replanPulls = 0; pullInFlight = false; replanStamp = .distantPast
        updating = false; lastSaved = nil; pendingDecision = nil; chatBusy = false; chatStream = nil
        loggedPredictions = [:]; writeRevs = [:]   // the other baby's Log it presses and writes
        currentBabyID = id
        saveBlob("currentBaby", id)
        loadBabyState()
        if let b = babies.first(where: { $0.id == id }) { setBaby(b) }
        onBabyChanged?()
        Task { [weak self] in await self?.refresh() }
    }

    /// A baby that no longer exists (removed here or on another phone, or `404 baby_not_found`): its cache, queued
    /// writes and sync cursor go. If it was on screen, the first remaining baby shows, with a short notice.
    func forgetBaby(_ id: String, name: String?) {
        let id = id.lowercased()
        defer { onBabyRemoved?() }
        forgetBarrier(forBaby: id)
        for c in (try? context.fetch(FetchDescriptor<CachedEvent>(predicate: #Predicate { $0.babyId == id }))) ?? [] { context.delete(c) }
        for o in (try? context.fetch(FetchDescriptor<PendingOp>(predicate: #Predicate { $0.babyId == id }))) ?? [] { context.delete(o) }
        let suffix = "@\(id)"
        for row in (try? context.fetch(FetchDescriptor<CacheBlob>())) ?? [] where row.key.hasSuffix(suffix) { context.delete(row) }
        try? context.save()
        refreshPendingCount()
        if babies.contains(where: { $0.id == id }) { babies.removeAll { $0.id == id }; saveBlob("babies", babies) }
        if recentBabies.contains(id) { recentBabies.removeAll { $0 == id }; saveBlob("recentBabies", recentBabies) }
        guard id == currentBabyID else { return }
        guard let next = babies.first else {
            // nothing left to show: the next list decides
            currentBabyID = nil; saveBlob("currentBaby", String?.none)
            baby = nil; events = []; plan = nil   // the removed baby must not linger anywhere a widget could read it
            return
        }
        babyNotice = AddBabyText.removedElsewhere(name: name, next: next.name)
        currentBabyID = nil
        switchBaby(to: next.id)
    }

    /// `404 baby_not_found` for the baby `id`: fetch the list again and drop that baby.
    private func babyNotFound(_ id: String?) async {
        let gone = id ?? currentBabyID
        let name = babies.first { $0.id == gone }?.name ?? (gone == currentBabyID ? baby?.name : nil)
        if let answer = try? await api.babies() { setMaxBabies(answer.maxBabies); applyBabies(answer.babies) }
        if let gone, babies.contains(where: { $0.id == gone }) == false { forgetBaby(gone, name: name) }
    }

    /// The baby an op or a cached row belongs to, as the header value: nil for a row from before the baby was known.
    private static func header(_ babyId: String) -> String? { babyId.isEmpty ? nil : babyId }
    private var currentKey: String { currentBabyID ?? "" }
    private var pronounCardDone = false
    /// How text refers to the baby: the pronoun (they, until chosen) and the name.
    var ref: BabyRef { BabyRef(baby: baby) }

    /// Counts the changes made here. A pull that started before one must not put the old baby back.
    private var babyEdits = 0
    /// A change made on this phone: counted, so a pull already on its way cannot undo it.
    func setBabyFromEdit(_ b: BabyDTO) { babyEdits += 1; setBaby(b) }
    func setBaby(_ b: BabyDTO) {
        if currentBabyID == nil { adopt(b.id) }
        if let i = babies.firstIndex(where: { $0.id == b.id.lowercased() }), babies[i] != b { babies[i] = b; saveBlob("babies", babies) }
        guard b != baby else { return }
        let pronounChanged = b.pronoun != baby?.pronoun, dreamFeedChanged = b.dreamFeed != baby?.dreamFeed
        baby = b
        saveBlob("baby", b)
        if pronounChanged { onPronounChanged?() }
        if dreamFeedChanged { onFeedsChanged?() }   // the Dream feed switch: its ghost, alerts and nudge follow at once
    }
    /// Set by the app: the notification buttons and the backup alerts say him, her or them.
    var onPronounChanged: (() -> Void)?

    /// A one-time card on Home for an account that has a baby but no pronoun (it came from before the choice existed).
    var shouldAskPronoun: Bool { baby?.name != nil && baby?.pronoun == nil && !pronounCardDone }
    func dismissPronounCard() { pronounCardDone = true; saveBlob("pronounCardDone", true) }

    /// Saves the choice on the server; the card goes. A failure keeps the card and says so.
    private(set) var savingPronoun = false
    func choosePronoun(_ p: Pronoun) async {
        guard !savingPronoun else { return }
        savingPronoun = true; defer { savingPronoun = false }
        let epoch = self.epoch
        do {
            let b = try await scoped { try await api.patchBaby(BabyPatch(pronoun: p)) }
            guard epoch == self.epoch else { return }
            setBabyFromEdit(b)
            dismissPronounCard()
        } catch let e as APIError where e == .unauthorized { handleUnauthorized(epoch: epoch) }
        catch { lastError = "Could not save that. Try again." }
    }

    func finishOnboarding() { onboardedThisLaunch = true; setOnboardingPending(false) }

    /// Onboarding ended in this run of the app: the reminders hint waits for the next open (LUL-108).
    private(set) var onboardedThisLaunch = false
    /// Home's own notification prompt ran in this run of the app (the reminders hint waits for the next open).
    private(set) var promptedThisLaunch = false

    private func setOnboardingPending(_ v: Bool) {
        onboardingPending = v
        saveBlob("onboardingPending", v)
        if v { onboardingBackfillDone = false; saveBlob("onboardingBackfillDone", false) }
    }

    #if DEBUG
    /// Tests: the flag is gone (a restart before it was saved), so the step's own guards are what stop a second write.
    func clearBackfillDoneForTests() { onboardingBackfillDone = false; saveBlob("onboardingBackfillDone", false) }
    #endif

    func markBackfillDone() { onboardingBackfillDone = true; saveBlob("onboardingBackfillDone", true) }

    func markNotificationPromptDone() { notificationPromptDone = true; promptedThisLaunch = true; saveBlob("notificationPromptDone", true) }

    /// Home asks once, for an account that did not go through onboarding (a reinstall, a second phone).
    func shouldAskForNotifications(status: UNAuthorizationStatus) -> Bool { !notificationPromptDone && status == .notDetermined }

    /// A plan (and status line, decision, question) that arrived outside a pull or a write, for example the first plan.
    func applyPlanUpdate(_ u: PlanUpdate) {
        apply(u)
        if planNotRefreshed { setStale(false) }
    }

    // MARK: Cache

    private func loadCache() {
        migrateLegacyCache()
        onboardingPending = blob("onboardingPending", Bool.self) ?? false
        onboardingBackfillDone = blob("onboardingBackfillDone", Bool.self) ?? false
        notificationPromptDone = blob("notificationPromptDone", Bool.self) ?? false
        babies = blob("babies", [BabyDTO].self) ?? []
        maxBabies = blob("maxBabies", Int.self)
        recentBabies = blob("recentBabies", [String].self) ?? []
        volumeUnit = blob("volumeUnit", VolumeUnit.self) ?? .ml
        currentBabyID = blob("currentBaby", String.self)
        // A cache from before there were several babies: it is its baby's.
        if currentBabyID == nil, let legacy = blob("baby", BabyDTO.self) { adopt(legacy.id) }
        loadBabyState()
        refreshPendingCount()
    }

    /// The state of the baby on screen, from its cache.
    private func loadBabyState() {
        reloadEvents()
        cursor = blob("cursor", String.self)
        feedPauses = blob("feedPauses", [String: FeedPause].self) ?? [:]
        baby = blob("baby", BabyDTO.self) ?? babies.first { $0.id == currentBabyID }
        pronounCardDone = blob("pronounCardDone", Bool.self) ?? false
        if isFreeMode() {
            plan = nil; basePlan = nil; statusLine = nil; decision = nil; question = nil; activeStatuses = []; planNotRefreshed = false
        } else {
            plan = blob("plan", PlanDTO.self)
            basePlan = blob("basePlan", PlanDTO.self) ?? plan
            answered = blob("answered", [String].self) ?? []
            let extra = blob("extra", PlanUpdate.self)
            statusLine = extra?.statusLine; decision = notAnswered(extra?.decision); question = extra?.question
            activeStatuses = extra?.activeStatuses ?? []
            planNotRefreshed = blob("stale", Bool.self) ?? false
        }
        chat = blob("chat", [ChatMessageDTO].self) ?? []
        chatSuggestion = ChatHistoryDTO.latest(in: chat)
        dismissedDoctorIDs = blob("doctorDismissed", [String].self) ?? []
    }

    /// Events cached by an older build have upper-case ids, `breast`/`bottle` types and string-only payloads.
    /// Bring them to the server's shape, and their queued writes with them.
    private func migrateLegacyCache() {
        // Once: a cache written by this build is already in the new shape.
        if blob("legacyMigrated", Bool.self) == true { return }
        defer { saveBlob("legacyMigrated", true) }
        var changed = false
        let all = (try? context.fetch(FetchDescriptor<CachedEvent>())) ?? []
        let ids = Set(all.map(\.id))
        for c in all {
            let before = c.dto
            let m = before.migratedFromLegacy()
            if c.id != m.id, ids.contains(m.id) { context.delete(c); changed = true; continue }
            if c.id != m.id || m != before || c.type != m.type {
                c.id = m.id; c.apply(m); changed = true
            }
        }
        for op in allOps() where op.eventID != op.eventID.lowercased() { op.eventID = op.eventID.lowercased(); changed = true }
        if changed { try? context.save() }
    }

    private func reloadEvents() {
        let b = currentKey
        let live = FetchDescriptor<CachedEvent>(predicate: #Predicate { !$0.tombstone && $0.babyId == b }, sortBy: [SortDescriptor(\.start)])
        events = ((try? context.fetch(live)) ?? []).map(\.dto)
        prunePauses()
    }

    private func blobRow(_ key: String) -> CacheBlob? {
        var d = FetchDescriptor<CacheBlob>(predicate: #Predicate { $0.key == key }); d.fetchLimit = 1
        return (try? context.fetch(d))?.first
    }

    /// A blob of the baby on screen (for a per-baby key), or of baby `id`.
    func blob<T: Decodable>(_ key: String, _ type: T.Type, baby id: String? = nil) -> T? {
        blobRow(scopedKey(key, baby: id ?? currentBabyID)).flatMap { try? LullJSON.decoder.decode(T.self, from: $0.data) }
    }

    func saveBlob<T: Encodable>(_ key: String, _ value: T?, baby id: String? = nil) {
        let key = scopedKey(key, baby: id ?? currentBabyID)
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
        if !v { replanNote = nil }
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

    /// An update from any answer (a write, a pull, a chat turn, the plan route).
    ///
    /// `replanAt` means one more model call is waiting or running, so this plan is not the last one: it does not
    /// replace the plan the phone shifted itself, or one that is newer, and "updating" stays on until the pull
    /// brings the real answer. An answer without `replanAt` ends the wait only if it is newer than the plan that
    /// started it: an unrelated or older answer leaves the pending pull alone.
    private func apply(_ u: PlanUpdate, fromReplanPull: Bool = false) {
        if isFreeMode() { clearPlanForFreeMode(); return }
        if let rev = u.plan?.logRev {
            logRevKnown = true
            // a plan that did not see all of this phone's writes is dropped: it is not shown and not kept as the plan
            if rev < minLogRev {
                // dropped. If no pull can be scheduled (the chain gave up), there is nothing more to wait for: the last plan shows again.
                let waiting = u.replanAt != nil ? handleReplan(u, fromReplanPull: fromReplanPull)
                    : (replanTask != nil || scheduleReplanPull(now.addingTimeInterval(replanPullDelay), chained: fromReplanPull))
                if !waiting { let queued = pendingCount(forBaby: currentKey) > 0; setBarrier(currentKey) { $0.awaited = queued } }   // a queued write has its own plan coming
                return
            }
            if pendingCount(forBaby: currentKey) == 0 { setBarrier(currentKey) { $0.awaited = false } }
        } else if u.plan != nil, pendingCount(forBaby: currentKey) == 0 { setBarrier(currentKey) { $0.awaited = false } }
        let interim = u.replanAt != nil
        if let p = u.plan {
            let local = plan != basePlan || (plan.map { p.createdAt < $0.createdAt } ?? false)
            if !(interim && local) { plan = p; basePlan = p; saveBlob("plan", p); saveBlob("basePlan", p) }
        }
        // LUL-83: a missing key keeps the line, `"statusLine": null` clears it (also for a chat turn, which comes through here)
        statusLine = u.statusLineChange.applied(to: statusLine)
        // a response without a decision/question clears them: the server owns that state
        decision = notAnswered(u.decision)
        question = u.question
        if let s = u.activeStatuses { activeStatuses = s }
        saveExtra()
        if !handleReplan(u, fromReplanPull: fromReplanPull) { updating = false }
    }

    // MARK: Re-plan pull

    /// A change to the baby made the server plan again (the Dream feed switch: `replanAt` in the PATCH's answer): the planning light, and a
    /// pull after that time, as after an event write. Only for the baby on screen; nil (an older server) changes nothing.
    func expectReplan(at: Date?, baby id: String) {
        guard let at, id.lowercased() == currentBabyID else { return }
        if handleReplan(PlanUpdate(replanAt: at), fromReplanPull: false) { updating = true }
    }

    /// Seconds after `replanAt` that the pull waits, so the server's call has finished.
    var replanPullDelay: TimeInterval = 3
    /// The planner re-arms `replanAt` (now + 5 s) while a call runs, at most 60 s: a slow call takes several pulls.
    /// A chain stops after this many pulls or this many seconds, whichever comes first.
    static let maxReplanPulls = 12
    var maxReplanSpan: TimeInterval = 75
    private var replanChainStart = ContinuousClock.now
    private var replanTask: Task<Void, Never>?
    private var replanPulls = 0
    private var pullInFlight = false
    /// `createdAt` of the plan that started the pending pull: only a newer plan ends the wait.
    private var replanStamp = Date.distantPast

    /// Schedules, keeps or cancels the pull for an update. Returns whether one is still pending (or running).
    private func handleReplan(_ u: PlanUpdate, fromReplanPull: Bool) -> Bool {
        if let at = u.replanAt {
            let stamp = u.plan?.createdAt ?? plan?.createdAt ?? now
            replanStamp = fromReplanPull ? max(replanStamp, stamp) : (replanTask == nil ? stamp : max(replanStamp, stamp))
            return scheduleReplanPull(at, chained: fromReplanPull)
        }
        if !fromReplanPull, replanTask != nil || pullInFlight {
            // Not newer than the call that is running: it says nothing about that call.
            guard let created = u.plan?.createdAt, created > replanStamp else { return true }
        }
        replanTask?.cancel(); replanTask = nil
        replanPulls = 0; replanChainStart = .now
        return false
    }

    /// `update.replanAt`: one more model call waits for the end of the server's debounce window. Pull
    /// `GET /api/plan` a few seconds after that time, by the server's clock. A newer `replanAt` replaces the old one.
    private func scheduleReplanPull(_ at: Date, chained: Bool) -> Bool {
        replanTask?.cancel(); replanTask = nil
        if !chained && !pullInFlight && replanTask == nil { replanPulls = 0; replanChainStart = .now }
        let elapsed = ContinuousClock.now - replanChainStart
        guard replanPulls < Self.maxReplanPulls, elapsed < .seconds(maxReplanSpan), signedIn else { return false }
        let myEpoch = epoch
        let serverNow = now.addingTimeInterval(clockOffset)
        let delay = max(0, at.timeIntervalSince(serverNow)) + replanPullDelay
        replanTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled, let self, self.epoch == myEpoch else { return }
            await self.pullReplan(epoch: myEpoch)
        }
        return true
    }

    /// The server's clock minus the phone's, from the last answer's `Date` header or `serverTime`.
    private var clockOffset: TimeInterval { api.serverTimeOffset }

    private func pullReplan(epoch myEpoch: Int) async {
        replanTask = nil
        // Unsent events are not in the server's plan: it must not replace the phone's. The write's own answer has it.
        guard pendingCount == 0 else { rescheduleWhileAwaited(); return }
        replanPulls += 1
        let seq = writeSeq, stamp = plan?.createdAt
        pullInFlight = true
        defer { pullInFlight = false }
        do {
            let u = try await scoped { try await api.fetchPlan() }
            // Checked again after the wait: a write queued or accepted meanwhile, or a newer plan, make this one old.
            guard epoch == myEpoch, !Task.isCancelled, pendingCount == 0, writeSeq == seq, plan?.createdAt == stamp else {
                if epoch == myEpoch, !Task.isCancelled { rescheduleWhileAwaited() }
                return
            }
            pullInFlight = false
            apply(u, fromReplanPull: true)
        } catch {
            guard epoch == myEpoch else { return }
            // No connection, a route that is not there, a failing model: quiet. The next pull or push has the plan.
            if let e = error as? APIError, e == .unauthorized { handleUnauthorized(epoch: myEpoch); return }
            if replanTask == nil, pendingCount == 0 { updating = false }
        }
    }

    /// A pull that did not apply (a write was queued or came in meanwhile) while a plan is awaited: try again, until the chain gives up, then
    /// the last plan shows.
    private func rescheduleWhileAwaited() {
        guard planAwaited, replanTask == nil else { return }
        if !scheduleReplanPull(now.addingTimeInterval(replanPullDelay), chained: true) { let queued = pendingCount(forBaby: currentKey) > 0; setBarrier(currentKey) { $0.awaited = queued } }
    }

    // MARK: The doctor line

    /// The latest "call your doctor" line in the chat whose trigger was given on `surface` (LUL-86: `.home` for Home, `.onboarding`
    /// for onboarding), shown there as a banner until dismissed. A line a chat message triggered, or one stored before LUL-86 (no
    /// origin), is in the chat only. It comes from the chat itself, so it survives a relaunch and also covers a line that another
    /// phone's answer made. Dismissed per message id, and gone after a day.
    func doctorNotice(on surface: DoctorLineOrigin) -> ChatMessageDTO? {
        guard surface != .chat, let line = chat.last(where: { $0.doctorOrigin == surface }), !dismissedDoctorIDs.contains(line.id),
              now.timeIntervalSince(line.createdAt) < Self.doctorBannerAge else { return nil }
        return line
    }
    static let doctorBannerAge: TimeInterval = 24 * 3600
    private var dismissedDoctorIDs: [String] = []

    /// A doctor line with no origin in the answer to a question answered on `surface` takes that surface (LUL-86). An older or
    /// rolled-back server sends no `safetyOrigin`, and an untagged line is in the chat only, which the parent cannot see during
    /// onboarding. A line the server tagged keeps its tag; a line that comes any other way (a chat send, the history) is untouched.
    static func tagUntaggedDoctorLines(in turn: ChatTurn, as surface: DoctorLineOrigin) -> ChatTurn {
        var turn = turn
        for i in turn.messages.indices where turn.messages[i].isDoctorLine && turn.messages[i].safetyOrigin == nil {
            turn.messages[i].safetyOrigin = surface.rawValue
        }
        return turn
    }

    func dismissDoctorNotice(on surface: DoctorLineOrigin) {
        guard let id = doctorNotice(on: surface)?.id else { return }
        dismissedDoctorIDs = Array((dismissedDoctorIDs + [id]).suffix(30))
        saveBlob("doctorDismissed", dismissedDoctorIDs)
    }

    /// LUL-110: the one line Home shows in the plan-note spot. A plan flagged for another reason gets the plain flagged line, never the
    /// server's note, and keeps the spot even if the hint is there too; else the unlogged-sleep line. The hint is as old as the plan
    /// (the store refuses older plans after a write, and the local shift copies the old plan, field and all), so a sleep in the local log
    /// that is still going, or that ended after the wake, hides the line at once. The time it names is the ring's awake-since.
    var planNotice: PlanNotice? {
        if plan?.status == "flagged" { return .flagged }
        guard let u = plan?.likelyUnloggedSleep else { return nil }
        // Like the server, nothing for a wake 24 h old or older. The server cuts times to milliseconds, so the sleep the hint is measured
        // from can end a hair after `lastWakeAt` here: a sleep counts as after the wake only by more than a millisecond.
        guard now.timeIntervalSince(u.lastWakeAt) < PlanNotice.unloggedSleepMaxAge else { return nil }
        let after = u.lastWakeAt.addingTimeInterval(0.001)
        let logged = events.contains { $0.type == EventKind.sleep && !$0.deleted && ($0.end == nil || $0.end! > after) }
        if logged { return nil }
        // The time shown is the ring's awake-since (via `HomeModel.lastWake`: the later of the last logged sleep's end and any
        // later `day_start`), so the line and "Awake for" count from the same wake; the server's `lastWakeAt` only decides whether
        // the line shows, and is the time when nothing local says when the baby woke.
        let h = home
        // Within a minute (the server cuts to milliseconds) the two are the same wake: the server's time stays.
        let local = h.phase == .awake && h.sinceKnown && h.since <= now ? h.since : nil
        let wake = local.flatMap { abs($0.timeIntervalSince(u.lastWakeAt)) > 60 ? $0 : nil } ?? u.lastWakeAt
        return .unloggedSleep(since: wake)
    }

    /// The decision banner to show: none once its deadline has passed.
    /// The planner's own status line, hidden while a newer plan is awaited.
    var visibleStatusLine: String? { planAwaited ? nil : statusLine }

    private func pendingCount(forBaby id: String) -> Int {
        (try? context.fetchCount(FetchDescriptor<PendingOp>(predicate: #Predicate { $0.babyId == id }))) ?? 0
    }

    /// A write of this phone was answered with the revision it produced.
    func noteWrite(rev: Int?, eventID: String, baby: String? = nil) {
        guard let rev else { return }
        writeRevs[eventID.lowercased()] = rev
        setBarrier(baby ?? currentKey) { $0.minRev = max($0.minRev, rev) }
        bottlePlanChanged()   // LUL-81: the plan in force may already have seen this write
    }

    /// The answer to a write (POST, PATCH or DELETE): `replanPending` false with an answer plan older than the write means the turn ended
    /// without a plan that saw it (Undo cancelled it, or it failed): the earlier plan stands, the barrier goes back to its `logRev`, and the
    /// light goes out.
    func noteAnswer(eventID: String, rev: Int?, replanPending: Bool?, planLogRev: Int?, baby: String? = nil) {
        noteWrite(rev: rev, eventID: eventID, baby: baby)
        guard replanPending == false, let rev, let planLogRev, planLogRev < rev else { return }
        let key = baby ?? currentKey
        // the light goes out only when no write of this baby is still queued (a queued one has its own plan coming)
        let queued = pendingCount(forBaby: key) > 0
        setBarrier(key) { $0.minRev = planLogRev; $0.awaited = queued }
    }
    func noteDelete(eventID: String, rev: Int?, replanPending: Bool?, planLogRev: Int? = nil, baby: String? = nil) {
        noteAnswer(eventID: eventID, rev: rev, replanPending: replanPending, planLogRev: planLogRev, baby: baby)
    }

    /// The server's card, unless its deadline passed. A dream-feed card goes with "Dream feed now" / "overdue": once the feed is logged
    /// (here or elsewhere), skipped, past its window, the switch is off, the night is over, or a breast feed runs.
    func visibleDecision(_ d: DecisionDTO?, now: Date) -> DecisionDTO? {
        guard let d, !planAwaited else { return nil }
        if let deadline = d.deadline, deadline <= now { return nil }
        if Self.isDreamFeedDecision(d),
           !dreamFeedOn || !home.isNight || feed != nil || !feedPredictions.contains(where: { $0.isDreamFeed && !$0.isPastWindow }) {
            return nil
        }
        return d
    }

    /// The server's card about the dream feed: its prompt `<row>:dream_feed`, or a feed card (Feeding, not a wake or put-down card).
    static func isDreamFeedDecision(_ d: DecisionDTO) -> Bool {
        d.id.hasSuffix(":dream_feed") || DecisionBanner.topic(d) == .feed
    }

    /// The one decision card on Home: the server's (unless 10 more hid it for 10 minutes), else Home's own at the ideal time
    /// (`IdealTimeCards`), or the dream feed's while it is due. Never two.
    func homeDecision(now: Date) -> DecisionDTO? {
        if let d = visibleDecision(decision, now: now), !snoozed(d.id, now: now) { return d }
        let h = home
        let feeds = feed == nil ? feedPredictions : []
        return IdealTimeCards.card(rows: plan?.rows ?? [], openSleep: h.openSleep, events: events, now: now, baby: ref,
                                   feeds: feeds, isNight: h.isNight, overdueWake: OverdueWake.find(home: h, plan: plan, now: now) != nil)
    }

    /// A 10 more on this prompt (here or on another phone) in the last 10 minutes.
    private func snoozed(_ id: String, now: Date) -> Bool {
        events.contains { e in
            e.type == EventKind.decision && !e.deleted && e.text("choice") == "ten_more" && e.text("promptId") == id
                && e.start <= now && now < e.start.addingTimeInterval(IdealTimeCards.snooze)
        }
    }

    // MARK: Events

    @discardableResult
    func log(_ type: String, start: Date? = nil, end: Date? = nil, payload: [String: JSONValue] = [:], source: String = "tap") -> EventDTO {
        let e = EventDTO(type: type, start: start ?? now, end: end, payload: payload, source: source, updatedAt: now)
        telemetry.trackFirstEvent(type: type, source: source, onboarding: onboardingPending)
        ratingPrompt?.noteActivity()
        context.insert(Self.loggedHere(CachedEvent(e, localOnly: true, babyId: currentKey), at: now))
        enqueue("put", e.id)
        localShift(for: e)
        reloadEvents()
        flushSoon()
        if type == EventKind.breast || type == EventKind.bottle {
            completeDecision("feeding", at: e.start)
            // a feed logged anywhere (+, the ring's Log it, the Live Activity) answers the server's dream-feed card at once
            if let d = decision, Self.isDreamFeedDecision(d) { markAnswered(d.id); decision = nil; saveExtra() }
        }
        return e
    }

    /// `forcePut`: sent with POST /events even though the server has the event, so it can go in one batch with the next write (LUL-112).
    func update(_ e: EventDTO, forcePut: Bool = false) {
        var e = e; e.updatedAt = stamp(after: cached(e.id)?.updatedAt)
        if let c = cached(e.id), c.end != e.end { e.endedBy = nil }   // LUL-112: a new end removes the server's "closed automatically" mark
        // An edit of an event the server has is a PATCH, so it cannot bring back an event another phone deleted.
        // A new event, an event the server may not have, and a restore of a deleted event are pushed with POST.
        var kind = "put"
        if let c = cached(e.id) {
            if !c.localOnly && !c.tombstone && !forcePut { kind = "patch" }
            markEditedHere(c, as: e)
            c.apply(e)
        } else { context.insert(Self.loggedHere(CachedEvent(e, localOnly: true, babyId: currentKey), at: now)) }
        enqueue(kind, e.id)
        updating = true
        reloadEvents(); flushSoon()
    }

    /// Deletes an event. Returns false when there was nothing to delete.
    @discardableResult
    func delete(id: String) -> Bool {
        let id = id.lowercased()
        if let c = cached(id) {
            if c.tombstone { return false }
            if c.localOnly && !c.maybeOnServer && !inFlightEventIDs.contains(id) {
                // No PUT for it was ever sent: drop it and its queued writes, send nothing.
                writeSeq += 1; touchedSeq[id] = writeSeq
                for op in ops(for: id) { context.delete(op) }
                context.delete(c)
                try? context.save()
                refreshPendingCount(); reloadEvents()
                return true
            }
            c.tombstone = true; c.updatedAt = stamp(after: c.updatedAt)
        } else {
            // On the server but not in this cache (for example a chat turn whose answer never arrived).
            context.insert(CachedEvent(EventDTO(id: id, type: "unknown", start: now, updatedAt: Self.unknownClock, deleted: true), babyId: currentKey))
        }
        // The delete keeps its own clock: an edit or a restore queued after it gets a later one.
        let clock = cached(id).flatMap { $0.updatedAt == Self.unknownClock ? nil : $0.updatedAt }
        enqueue("delete", id, clock: clock)
        updating = true
        reloadEvents(); flushSoon()
        return true
    }

    func event(id: String) -> EventDTO? { let id = id.lowercased(); return events.first { $0.id == id } }

    /// The clock for a change to an event, always after the event's last stamp: the server lets the newer
    /// `updatedAt` win and a tie loses, so two quick edits must not share a time.
    private func stamp(after previous: Date?) -> Date {
        // At least a millisecond later: the wire has milliseconds, and a tie loses.
        guard let previous else { return now }
        return max(now, previous.addingTimeInterval(0.001))
    }

    /// LUL-81: when bottle `id` was logged, or its amounts or time edited, on this phone (nil: never, or not a bottle).
    func bottleLoggedHere(_ id: String) -> Date? { cached(id)?.loggedHereAt }

    /// A bottle logged on this phone: the follow-up card's window may run from now.
    private static func loggedHere(_ c: CachedEvent, at now: Date) -> CachedEvent {
        if c.type == EventKind.bottle { c.loggedHereAt = now }
        return c
    }

    /// An explicit edit of a bottle's time or amounts on this phone restarts the card's window; a note, the milk, an answer do not.
    private func markEditedHere(_ c: CachedEvent, as e: EventDTO) {
        if BottleFollowUp.restartsWindow(old: c.dto, new: e) { c.loggedHereAt = now }
    }

    private func cached(_ id: String) -> CachedEvent? {
        let id = id.lowercased()
        var d = FetchDescriptor<CachedEvent>(predicate: #Predicate { $0.id == id }); d.fetchLimit = 1
        return (try? context.fetch(d))?.first
    }

    private func allOps() -> [PendingOp] {
        (try? context.fetch(FetchDescriptor<PendingOp>(sortBy: [SortDescriptor(\.createdAt)]))) ?? []
    }

    private func ops(for eventID: String) -> [PendingOp] {
        (try? context.fetch(FetchDescriptor<PendingOp>(predicate: #Predicate { $0.eventID == eventID }))) ?? []
    }

    /// True while `eventID` still has an unsent op waiting in the outbox.
    func hasPendingOp(forEventID eventID: String) -> Bool {
        !ops(for: eventID.lowercased()).isEmpty
    }

    private func op(withID id: UUID) -> PendingOp? {
        var d = FetchDescriptor<PendingOp>(predicate: #Predicate { $0.id == id }); d.fetchLimit = 1
        return (try? context.fetch(d))?.first
    }

    private func refreshPendingCount() {
        pendingCount = (try? context.fetchCount(FetchDescriptor<PendingOp>())) ?? 0
    }

    private func enqueue(_ kind: String, _ id: String, clock: Date? = nil) {
        writeSeq += 1; touchedSeq[id] = writeSeq
        if logRevKnown { setBarrier(cached(id)?.babyId ?? currentKey) { $0.awaited = true } }
        // An op reads the latest cached copy when it is sent, so one waiting op per event and kind is enough.
        // The op on the wire right now does not count: it may carry an older copy.
        if let waiting = ops(for: id).first(where: { $0.kind == kind && !inFlightOpIDs.contains($0.id) }) {
            // a Lock Screen write (or its Undo) that joins a waiting op marks it, so the header goes with it
            if let a = widgetActionInScope { waiting.widgetAction = a }
        } else {
            lastOpAt = max(now, lastOpAt.addingTimeInterval(0.001))
            context.insert(PendingOp(kind: kind, eventID: id, createdAt: lastOpAt, clock: clock, babyId: cached(id)?.babyId ?? currentKey,
                                     widgetAction: widgetActionInScope))
        }
        try? context.save()
        refreshPendingCount()
    }

    private func localShift(for e: EventDTO) {
        updating = true
        guard e.type == EventKind.sleep, let base = basePlan else { return }
        let shifted = e.end.map { PlanShift.sleepEnded(plan: base, sleepStart: e.start, at: $0, eventID: e.id) }
            ?? PlanShift.sleepStarted(plan: base, at: e.start, eventID: e.id)
        if shifted != plan { plan = shifted; saveBlob("plan", shifted) }
    }

    /// Ends the open sleep or feed, e.g. the "Awake" and "Done" buttons.
    func endOpen(_ e: EventDTO, at t: Date? = nil) {
        var e = e; e.end = t ?? now
        localShift(for: e)
        update(e)
        sleepStateChanged()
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

    private func runFlush() async {
        let myEpoch = sessionEpoch
        // Events whose write failed with a 5xx (or similar) in this pass: later writes go on without them.
        // Every new flush tries them again, and nothing retries in a loop, so no clock-based backoff is needed.
        var skipped: Set<String> = []
        var failure: Error?
        // An op finished without a plan in its answer (dropped, 404, undecodable): a pull fetches the plan.
        var needsPlan = false
        var batchLimit = Self.maxBatch
        // A 5xx for a whole push says nothing about which event is the culprit: try them one at a time, and
        // give up for this flush after three failures in a row (an outage), so a bad event is skipped, not retried.
        var transientFailures = 0
        while signedIn, sessionEpoch == myEpoch {
            let queue = allOps().filter { !skipped.contains($0.eventID) }
            guard let first = queue.first else { break }
            // Each write goes out with its own baby's header, whichever baby is on screen; an answer's plan is shown only for that baby.
            let opBaby = first.babyId
            let onScreen = opBaby == currentKey
            if first.kind == "delete" || first.kind == "patch" {
                let outcome = await BabyScope.$current.withValue(Self.header(opBaby)) {
                    await WidgetActionScope.$current.withValue(first.widgetAction) {
                        await (first.kind == "delete" ? sendDelete(first, epoch: myEpoch) : sendPatch(first, epoch: myEpoch))
                    }
                }
                switch outcome {
                case .stop: return
                case .skip: skipped.insert(first.eventID); failure = lastFailure
                case .done(let planGone): connectionWorked(); if planGone && onScreen { needsPlan = true }
                case .update(let u): connectionWorked(); if onScreen { apply(u); needsPlan = false } else { keepPlan(u, forBaby: opBaby) }
                case .babyGone: await babyNotFound(Self.header(opBaby)); dropOps(ofBaby: opBaby)
                }
                continue
            }
            // The puts of one baby at the head of the queue go out together, up to the batch limit, in order (a Lock Screen write in its
            // own push, so its header covers only it).
            let opWidget = first.widgetAction
            var batch: [(opID: UUID, event: EventDTO)] = []
            for op in queue.prefix(while: { $0.kind == "put" && $0.babyId == opBaby && $0.widgetAction == opWidget }) {
                guard batch.count < batchLimit else { break }
                if let c = cached(op.eventID), !c.tombstone { batch.append((op.id, c.dto)) }
                else { context.delete(op) } // deleted since: the delete op that follows does the work
            }
            try? context.save()
            if batch.isEmpty { refreshPendingCount(); continue }
            for b in batch {
                // Set before the request: from here on the server may have it, whatever the answer.
                cached(b.event.id)?.maybeOnServer = true
                inFlightOpIDs.insert(b.opID); inFlightEventIDs.insert(b.event.id)
            }
            try? context.save()
            let response: PushResponse?
            let events = batch.map(\.event)
            do {
                response = try await BabyScope.$current.withValue(Self.header(opBaby)) {
                    try await WidgetActionScope.$current.withValue(opWidget) { try await api.pushEvents(events) }
                }
            }
            catch let e as APIError where e == .undecodable { response = nil } // 2xx: the server has them
            catch {
                inFlightOpIDs = []; inFlightEventIDs = []
                guard sessionEpoch == myEpoch else { return }
                if let e = error as? APIError, e == .offline || e == .unauthorized { handleFailure(error); return }
                if let e = error as? APIError, e.isBabyNotFound {
                    // That baby was removed: its writes can never land.
                    await babyNotFound(Self.header(opBaby)); dropOps(ofBaby: opBaby)
                    continue
                }
                if let e = error as? APIError, case .openSleep(let found) = e {
                    // LUL-112: a sleep is open on the server (another phone started it): nothing was saved. One by one, to find the new sleep.
                    if batch.count > 1 { batchLimit = 1; continue }
                    let rejected = batch[0].event
                    dropRejected(opID: batch[0].opID, eventID: rejected.id, kind: "put", quiet: true)
                    needsPlan = true
                    if onScreen { askAfterConflict(found, rejected: rejected); sleepStateChanged() }
                    else { lastError = OpenSleepAsk.offScreenMessage(baby: BabyRef(baby: babies.first { $0.id.lowercased() == opBaby.lowercased() })) }
                    continue
                }
                if let e = error as? APIError, Self.isRefusal(e) {
                    // The server refused the whole push (400 or 413): send them one by one to find the culprit.
                    if batch.count > 1 { batchLimit = 1; continue }
                    dropRejected(opID: batch[0].opID, eventID: batch[0].event.id, kind: "put")
                    needsPlan = true
                    continue
                }
                transientFailures += 1; failure = error
                if let e = error as? APIError, Self.isBlocked(e) {
                    // Not the server's own answer (a firewall page, a missing route, a wrong address): keep everything.
                    lastError = Self.blockedMessage(e)
                    skipped.formUnion(batch.map(\.event.id))
                    if transientFailures >= 3 { break }
                    continue
                }
                if batch.count > 1 { batchLimit = 1; continue }
                skipped.insert(batch[0].event.id)
                if transientFailures >= 3 { break }
                continue
            }
            inFlightOpIDs = []; inFlightEventIDs = []
            guard sessionEpoch == myEpoch else { return }
            transientFailures = 0
            connectionWorked()   // the server answered the push
            let results = Dictionary((response?.results ?? []).map { ($0.id, $0) }, uniquingKeysWith: { $1 })
            for b in batch {
                let id = b.event.id
                guard let r = results[id] else {
                    if response == nil { finishPut(b.opID, id) }
                    else { skipped.insert(id); failure = APIError.server(502, "no result for \(id)") }
                    continue
                }
                switch r.status {
                case .created, .unchanged, .updated:
                    // the phone's copy stays as it is; only who logged it comes from the server
                    if let m = r.event?.memberId, let c = cached(id), c.memberId != m { c.memberId = m }
                    noteWrite(rev: r.rev, eventID: id, baby: opBaby); finishPut(b.opID, id)
                case .stale:
                    // The server has a newer version of this event: it wins.
                    if let o = op(withID: b.opID) { context.delete(o) }
                    if let stored = r.event, ops(for: id).isEmpty, let c = cached(id) { c.apply(stored); c.localOnly = false }
                    else { cached(id)?.localOnly = false }
                case .rejected:
                    dropRejected(opID: b.opID, eventID: id, kind: "put", reason: r.error?.message)
                    needsPlan = true
                case .unknown:
                    // A result this build does not understand: keep the write, try again later.
                    skipped.insert(id); failure = failure ?? APIError.server(502, "unknown push status")
                }
            }
            try? context.save()
            refreshPendingCount()
            writeSeq += 1
            // the answer to the push: a re-plan that is not pending, with a plan older than the newest write, is a way out of the wait
            if let top = batch.compactMap({ results[$0.event.id]?.rev }).max() {
                noteAnswer(eventID: batch.last!.event.id, rev: top, replanPending: response?.replanPending, planLogRev: response?.update?.plan?.logRev, baby: opBaby)
            }
            if onScreen { if let u = response?.update { apply(u); needsPlan = false } else if response == nil { needsPlan = true } }
            else if let u = response?.update { keepPlan(u, forBaby: opBaby) }
            markSynced()
        }
        guard sessionEpoch == myEpoch else { return }
        reloadEvents()
        if let failure { handleFailure(failure) }
        else if pendingCount == 0 {
            updating = false
            if needsPlan { Task { [weak self] in await self?.refresh() } }
        }
    }

    private func finishPut(_ opID: UUID, _ eventID: String) {
        cached(eventID)?.localOnly = false
        if let o = op(withID: opID) { context.delete(o) }
    }

    /// The plan in the answer to another baby's write: kept in that baby's cache, for the switcher and for when it is shown.
    private func keepPlan(_ u: PlanUpdate, forBaby id: String) {
        guard !isFreeMode() else { return }
        guard let p = u.plan, let b = Self.header(id) else { return }
        if let rev = p.logRev, rev < barrier(forBaby: id).minRev { return }   // that baby's plan that has not seen its writes
        saveBlob("plan", p, baby: b); saveBlob("basePlan", p, baby: b)
    }

    private enum DeleteOutcome { case stop, skip, done(needsPlan: Bool), update(PlanUpdate), babyGone }

    /// The queued writes of a baby that is gone, and their cached rows.
    private func dropOps(ofBaby id: String) {
        for o in (try? context.fetch(FetchDescriptor<PendingOp>(predicate: #Predicate { $0.babyId == id }))) ?? [] { context.delete(o) }
        try? context.save(); refreshPendingCount()
    }
    private var lastFailure: Error?

    /// Sends one queued delete: `DELETE /api/events/:id?updatedAt=` with the clock of the local tombstone.
    private func sendDelete(_ op: PendingOp, epoch myEpoch: Int) async -> DeleteOutcome {
        let opID = op.id, eventID = op.eventID
        // An event this phone never saw has no clock here: the server stamps the delete itself.
        let known = op.clock ?? cached(eventID)?.updatedAt
        let at = known == Self.unknownClock ? nil : known
        inFlightOpIDs = [opID]; inFlightEventIDs = [eventID]
        defer { inFlightOpIDs = []; inFlightEventIDs = [] }
        func remove() {
            if let o = self.op(withID: opID) { context.delete(o) }
            try? context.save(); refreshPendingCount()
        }
        do {
            let r = try await api.deleteEvent(id: eventID, updatedAt: at)
            guard sessionEpoch == myEpoch else { return .stop }
            remove(); writeSeq += 1; markSynced()
            noteDelete(eventID: eventID, rev: r.rev, replanPending: r.replanPending, planLogRev: r.update?.plan?.logRev, baby: op.babyId)
            if let u = r.update { return .update(u) }
            return .done(needsPlan: false)
        } catch let e as APIError {
            guard sessionEpoch == myEpoch else { return .stop }
            switch e {
            case .undecodable: remove(); markSynced(); return .done(needsPlan: true) // 2xx: deleted
            case .stale(let stored):
                // Someone edited the event after this delete: their version wins and comes back.
                remove()
                if ops(for: eventID).isEmpty, let c = cached(eventID) { c.apply(stored); c.localOnly = false }
                try? context.save(); reloadEvents()
                return .done(needsPlan: false)
            case .offline, .unauthorized: handleFailure(e); return .stop
            default:
                if e.isBabyNotFound { return .babyGone }
                if Self.isEventNotFound(e) { remove(); return .done(needsPlan: true) } // already gone on the server
                if Self.isRefusal(e) {
                    dropRejected(opID: opID, eventID: eventID, kind: "delete")
                    return .done(needsPlan: true)
                }
                if Self.isBlocked(e) { lastError = Self.blockedMessage(e) }
                lastFailure = e; return .skip
            }
        } catch {
            guard sessionEpoch == myEpoch else { return .stop }
            lastFailure = error; return .skip
        }
    }

    /// Sends one queued edit of an event the server has: `PATCH /api/events/:id`.
    private func sendPatch(_ op: PendingOp, epoch myEpoch: Int) async -> DeleteOutcome {
        let opID = op.id, eventID = op.eventID
        func removeOp() {
            if let o = self.op(withID: opID) { context.delete(o) }
            try? context.save(); refreshPendingCount()
        }
        guard let c = cached(eventID), !c.tombstone else { removeOp(); return .done(needsPlan: false) } // deleted since
        let event = c.dto
        inFlightOpIDs = [opID]; inFlightEventIDs = [eventID]
        defer { inFlightOpIDs = []; inFlightEventIDs = [] }
        do {
            let r = try await api.patchEvent(event)
            guard sessionEpoch == myEpoch else { return .stop }
            noteAnswer(eventID: event.id, rev: r.rev, replanPending: r.replanPending, planLogRev: r.update?.plan?.logRev, baby: op.babyId)
            cached(eventID)?.localOnly = false
            removeOp(); writeSeq += 1; markSynced()
            if let u = r.update { return .update(u) }
            return .done(needsPlan: false)
        } catch let e as APIError {
            guard sessionEpoch == myEpoch else { return .stop }
            switch e {
            case .undecodable: removeOp(); markSynced(); return .done(needsPlan: true) // 2xx: stored
            case .stale(let stored):
                // The server has a newer version of this event: it wins.
                removeOp()
                if ops(for: eventID).isEmpty, let c = cached(eventID) { c.apply(stored); c.localOnly = false }
                try? context.save(); reloadEvents()
                return .done(needsPlan: false)
            case .offline, .unauthorized: handleFailure(e); return .stop
            case .openSleep(let found):
                // LUL-112: re-opening a sleep while another is open: nothing changed on the server. The op is removed whatever the parent
                // answers (cursor reset: the next pull brings the server's copy back), and the same sheet asks.
                dropRejected(opID: opID, eventID: eventID, kind: "patch", quiet: true)
                if op.babyId == currentKey { askAfterConflict(found, rejected: event, reopening: true) }
                else { lastError = OpenSleepAsk.offScreenMessage(baby: BabyRef(baby: babies.first { $0.id.lowercased() == op.babyId.lowercased() })) }
                return .done(needsPlan: true)
            default:
                if e.isBabyNotFound { return .babyGone }
                if Self.isEventNotFound(e) {
                    // The event is gone on the server (another phone deleted it): remove it here too, and do not
                    // bring it back. The next pull shows the delete.
                    for o in ops(for: eventID) { context.delete(o) }
                    if let c = cached(eventID) { context.delete(c) }
                    try? context.save(); refreshPendingCount(); reloadEvents()
                    return .done(needsPlan: false)
                }
                if Self.isRefusal(e) {
                    dropRejected(opID: opID, eventID: eventID, kind: "patch", reason: Self.serverMessage(e))
                    return .done(needsPlan: true)
                }
                if Self.isBlocked(e) { lastError = Self.blockedMessage(e) }
                lastFailure = e; return .skip
            }
        } catch {
            guard sessionEpoch == myEpoch else { return .stop }
            lastFailure = error; return .skip
        }
    }

    /// A write the server will never accept: drop it so it does not block the queue, and say so.
    /// `error.message` of the server's refusal, its own words.
    static func serverMessage(_ e: APIError) -> String? {
        if case .server(_, let body) = e { return OnboardingModel.serverMessage(body) }
        return nil
    }

    /// `quiet`: an open-sleep 409 is answered by its own sheet or message, not by this line.
    private func dropRejected(opID: UUID, eventID: String, kind: String, reason: String? = nil, quiet: Bool = false) {
        if let o = op(withID: opID) { context.delete(o) }
        if let c = cached(eventID), c.localOnly {
            // The server never had it: drop the local copy too, so the cache matches the server.
            for o in ops(for: eventID) { context.delete(o) }
            context.delete(c)
        } else if let c = cached(eventID) {
            // The server has this event, and the phone's copy is not what it holds. The next pull must bring the
            // server's copy back, so start it from the beginning (a pull only returns what changed after the cursor).
            if c.babyId == currentKey { cursor = nil }
            saveBlob("cursor", String?.none, baby: Self.header(c.babyId))
        }
        try? context.save()
        refreshPendingCount(); reloadEvents()
        // the server's own words when it gave them ("payload.takenMl: must be a number from 0 to 1000")
        if quiet { return }
        lastError = reason.map { "Lull could not save that change: \($0)" } ?? "Lull could not save a change: the server rejected it."
    }

    static func isNotFound(_ e: APIError) -> Bool {
        if case .server(let code, _) = e { return code == 404 || code == 410 }
        return false
    }

    /// 404 with the server's own `not_found` error: the event is not there (gone, or deleted).
    /// A 404 with any other body comes from something in front of the server, or a wrong address.
    static func isEventNotFound(_ e: APIError) -> Bool {
        if case .server(404, let body) = e { return body.contains("\"not_found\"") }
        return false
    }

    /// The server refuses the whole request: 400 (no usable list, an id that is not a UUID) or 413 (too big).
    /// Only these mean "the request itself is wrong"; the server refuses one event inside a 200 with `rejected`.
    static func isRefusal(_ e: APIError) -> Bool {
        if case .server(let code, _) = e { return code == 400 || code == 413 }
        return false
    }

    /// Any other 4xx (not a timeout or rate limit): not the server's own answer to an event, so nothing is dropped.
    static func isBlocked(_ e: APIError) -> Bool {
        if case .server(let code, _) = e { return (400..<500).contains(code) && ![400, 413, 408, 425, 429].contains(code) }
        return false
    }

    static func blockedMessage(_ e: APIError) -> String {
        if e.isAppUpdateRequired { return "Update Lull to use more than one baby. \(savedOnPhone)." }
        if case .server(let code, _) = e { return "Lull could not reach its server (error \(code)). \(savedOnPhone) and will be sent later." }
        return "Lull could not reach its server. \(savedOnPhone) and will be sent later."
    }

    // MARK: Retry with back-off

    /// The quiet "Offline" line on Home: shown after two failed pulls or writes in a row, gone at the next one that works.
    private(set) var offlineLine = OfflineLine()
    /// The line Home shows: not while the network-blocked message is up, which already says the changes are saved on this phone.
    /// Never with the stale line ("Plan not refreshed · Try again"): one quiet line at most, and offline is the stale line's note.
    var offlineLineShown: Bool { offlineLine.isShown && !(lastError.map(Self.isBlockedMessage) ?? false) && !staleLineShown }
    /// Home's "Plan not refreshed · Try again" line (or "Refreshing the plan…" while a re-plan runs).
    /// After two failures in a row, as the offline line was (#105): one blip shows nothing. A Try again that ended in a note keeps it.
    var staleLineShown: Bool { replanning || replanNote != nil || (planStaleShown && offlineLine.isShown) }
    /// The note under the stale line: why the last re-plan did not work, else "You're offline…" when the pulls keep failing offline.
    var staleNote: String? { replanNote ?? (staleLineShown && planStaleShown && lastPullOffline ? Self.replanOfflineNote : nil) }
    static func isBlockedMessage(_ m: String) -> Bool { m.contains(savedOnPhone) }
    /// The words every network-blocked message carries.
    static let savedOnPhone = "Your changes are saved on this phone"

    /// A write or a pull got through.
    private func connectionWorked() { if offlineLine != OfflineLine() { offlineLine.succeeded() } }

    /// How long to wait before a retry; tests replace it.
    var retryWait: (TimeInterval) async throws -> Void = { try await Task.sleep(for: .seconds($0)) }
    var retryJitter: () -> Double = { Double.random(in: 0.8...1.2) }
    private var retryTask: Task<Void, Never>?
    private var retryAttempt = 0
    var retryScheduled: Bool { retryTask != nil }

    /// After a failed pull the plan stays old and the planning light stays on; pulls are tried again, 2, 4, 8 ... 60 s apart.
    private func scheduleRetry() {
        guard retryTask == nil, signedIn, !inBackground else { return }
        let delay = Backoff.delay(attempt: retryAttempt, jitter: retryJitter())
        retryAttempt += 1
        retryTask = Task { [weak self] in
            guard let self else { return }
            do { try await self.retryWait(delay) } catch { return }
            guard !Task.isCancelled else { return }
            self.retryTask = nil
            await self.refresh()
        }
    }
    private func stopRetries() { retryTask?.cancel(); retryTask = nil; retryAttempt = 0 }
    private var inBackground = false
    /// The app leaves the foreground: nothing waits to retry.
    /// A pull that ended before this is not this foreground's: on return the hint waits for the new one.
    func pauseRetries() { inBackground = true; pulledThisForeground = false; retryTask?.cancel(); retryTask = nil }
    /// The app is back: if a pull is owed (the plan is old), it runs at once, and the back-off starts again.
    func resumeRetries() async {
        inBackground = false
        retryAttempt = 0
        if planNotRefreshed { await refresh(showPlanning: true) }
    }

    // MARK: Pull to refresh, and Try again on a stale plan

    /// A re-plan asked for by the parent (pull to refresh or Try again on a stale plan) is running: the planning light is on.
    private(set) var replanning = false
    /// Why the last re-plan did not work (the model was slow), under "Plan not refreshed"; nil once a plan arrives. Offline is `staleNote`.
    private(set) var replanNote: String? { didSet { if replanNote != nil { ratingPrompt?.errorOccurred() } } }
    /// Re-plans started (model calls asked for), for the tests.
    private(set) var replanAttempts = 0
    static let replanSlowNote = "Still couldn't refresh — the model is slow. Try again in a minute."
    static let replanOfflineNote = "You're offline. The plan refreshes once you're back."
    static let replanUnreachableNote = "Still couldn't reach Lull. Try again in a minute."
    /// A 409 from the re-plan (`POST /plan`): setup is not finished. Says what is missing (`no_key`, `no_birth_date`, `tools_missing`),
    /// else the server's own words.
    static func replanSetupNote(code: String?, message: String?, babyName: String?, isOwner: Bool = true, ownerName: String? = nil) -> String {
        switch code {
        case "no_key":
            // only the owner can add the key (server #190): a caregiver is told whom to ask
            guard isOwner else { return "Setup isn't finished: ask \(ownerName ?? "the family's owner") to add an OpenRouter key." }
            return "Setup isn't finished: add your OpenRouter key in Settings, then try again."
        case "no_birth_date":
            let whose = babyName.flatMap { $0.isEmpty ? nil : "\($0)'s" } ?? "your baby's"
            return "Setup isn't finished: add \(whose) birth date in Settings, then try again."
        case "tools_missing": return "Setup isn't finished: this phone hasn't told Lull what it can do yet. Try again in a minute."
        default:
            if let m = message?.trimmingCharacters(in: .whitespacesAndNewlines), !m.isEmpty { return "Setup isn't finished: \(m)" }
            return "Setup isn't finished, so Lull can't plan yet."
        }
    }
    /// `tools_missing` again after the tool list was sent again: this version lacks a tool the server now needs, which a re-send cannot
    /// fix. The server's message names the tool.
    static func replanUpdateNote(message: String?) -> String {
        guard let m = message?.trimmingCharacters(in: .whitespacesAndNewlines), !m.isEmpty else { return "Update Lull to keep planning." }
        return "Update Lull to keep planning. \(m)"
    }
    /// `tools_missing`: sends this phone's tool list again (the app sets it), so the next try can work.
    @ObservationIgnored var registerTools: (() async -> Void)?
    /// The tool list was sent again after a `tools_missing`, and no plan has worked since.
    @ObservationIgnored private var toolsResent = false
    /// Says how a Try again (or a pull to refresh on a stale plan) ended, for VoiceOver. Tests replace it.
    @ObservationIgnored var announce: (String) -> Void = { UIAccessibility.post(notification: .announcement, argument: $0) }
    @ObservationIgnored private var replanJob: Task<Void, Never>?
    @ObservationIgnored private var replanEnded: ContinuousClock.Instant?
    /// A second tap this soon after a re-plan ended does nothing.
    static let replanDebounce: Duration = .seconds(2)
    func allowReplanNowForTesting() { replanEnded = nil }

    /// Pull to refresh on Home, the day's feed and History: the pull the app makes when it comes back (sync only) for a fresh plan; for a
    /// stale one, that pull and then a new plan (`retryPlan`).
    func pullToRefresh() async {
        if planStaleShown || replanJob != nil { await retryPlan() } else { await refresh(showPlanning: true) }
    }

    /// "Try again" on a stale plan: pull, then ask the server to plan again (POST /plan, "manual", up to 120 s) only if the pull worked,
    /// nothing is on its way (its answer had no `replanAt`: the server is planning, and that pull brings the plan) and the plan is shifted or
    /// flagged, or there is none (a fresh plan needs nothing). One at a time: a pull or a tap while one runs waits for it. A pull that failed makes no model
    /// call (the note says offline, or that Lull could not be reached); a failed re-plan keeps the plan stale with a short note. VoiceOver
    /// hears how it ended.
    func retryPlan() async {
        if let job = replanJob { await job.value; return }
        if let ended = replanEnded, ContinuousClock.now - ended < Self.replanDebounce { return }
        let job = Task { [weak self] in
            guard let self else { return }
            await self.runReplan()
            self.replanEnded = ContinuousClock.now
            self.replanJob = nil
        }
        replanJob = job
        await job.value
    }

    private func runReplan() async {
        let myEpoch = epoch
        replanning = true
        defer { replanning = false }
        await refresh(showPlanning: true)
        guard signedIn, epoch == myEpoch else { return }
        if planNotRefreshed {
            // the pull failed: no model call. Offline, the note says so (`staleNote`); else Lull could not be reached.
            if !lastPullOffline { replanNote = Self.replanUnreachableNote }
            announce(lastPullOffline ? Self.replanOfflineNote : Self.replanUnreachableNote)
            return
        }
        // the server is already planning (#162 retries a slow model): the `replanAt` pull brings the plan
        // the planning light stays on until it comes (the plan without `replanAt` turns it off)
        if planOnItsWay { updating = true; announce("The new plan is on its way."); return }
        // a fresh plan needs nothing; a shifted or flagged one, or none at all, is asked for
        if let status = plan?.status, status != "shifted" && status != "flagged" { announce("Plan refreshed."); return }
        replanAttempts += 1
        do {
            let u = try await scoped { try await api.requestPlan(reason: "manual") }
            guard epoch == myEpoch else { return }
            apply(u)
            replanNote = nil
            toolsResent = false
            markSynced()
            announce("Plan refreshed.")
        } catch {
            guard epoch == myEpoch else { return }
            if let e = error as? APIError, e == .unauthorized { expireSession(); return }
            if let e = error as? APIError, e.isSubscriptionRequired {
                clearPlanForFreeMode()
                onSubscriptionRequired?()
                return
            }
            // a 409: setup is not finished (no key, no birth date, the tool list missing): say what, not "slow"
            if let e = error as? APIError, case .server(409, let body) = e {
                let message = OnboardingModel.serverMessage(body)
                let outdated = e.code == "tools_missing" && toolsResent
                let note = outdated ? Self.replanUpdateNote(message: message)
                                    : Self.replanSetupNote(code: e.code, message: message, babyName: baby?.name, isOwner: isFamilyOwner,
                                                           ownerName: familyOwnerName)
                replanNote = note
                setStale(true)
                announce(note)
                if e.code == "tools_missing" && !toolsResent { await registerTools?(); toolsResent = true }
                return
            }
            // the plan stays as it is, and stale: the model (or the connection) was too slow this time
            replanNote = Self.replanSlowNote
            setStale(true)
            announce(Self.replanSlowNote)
        }
    }

    /// A plan is on its way: a `replanAt` pull waits or runs, or this phone's write waits for its plan.
    private var planOnItsWay: Bool { replanTask != nil || pullInFlight || planAwaited }

    /// The last pull failed for want of a connection (not a server error).
    private(set) var lastPullOffline = false
    /// A pull of the baby on screen has worked since launch: its cache is the server's, not what was on the phone.
    private(set) var pulledSinceLaunch = false

    private func markSynced() {
        lastPullOffline = false
        pulledSinceLaunch = true
        connectionWorked()
        stopRetries()
        if planNotRefreshed { setStale(false) }
        onSyncOK?()
    }

    private func handleFailure(_ error: Error) {
        updating = false
        if let e = error as? APIError, e == .unauthorized { expireSession(); return }
        offlineLine.failed(error)
        lastPullOffline = (error as? APIError) == .offline
        setStale(true)
        onSyncFailed?(plan, events)
        scheduleRetry()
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
    func refresh(showPlanning: Bool = false) async {
        let startEpoch = epoch
        if showPlanning { foregroundPull = true; pulledThisForeground = false }
        // a pull that ended well, for the baby and the session it began under, with the app still in the foreground: the plan and the log
        // on screen are this foreground's, not the cache's
        defer {
            if showPlanning {
                foregroundPull = false
                if !planNotRefreshed && signedIn && epoch == startEpoch && !inBackground { pulledThisForeground = true }
            }
        }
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
        // The list first: a baby removed on another phone is dropped before its pull answers 404.
        await refreshBabies(force: false)
        guard signedIn, epoch == myEpoch else { return }
        let seq = writeSeq
        let editsAtStart = babyEdits
        do {
            var pageUpdate: PlanUpdate?
            var pending: Set<String> = []
            // Pull until the server says there is no more: 500 events a page.
            while true {
                let since = cursor
                let page = try await scoped { try await api.sync(since: since, limit: Self.maxBatch) }
                guard epoch == myEpoch else { return }
                // A pull without a header is about the oldest baby: from here on this cache is that baby's.
                if currentBabyID == nil, let b = page.baby { adopt(b.id) }
                // Re-read the queue: the parent may have changed something while the request was out.
                pending = Set(allOps().map(\.eventID))
                // An event written on this phone after the pull began is newer than this page, accepted or not.
                for e in page.events where !pending.contains(e.id) && (touchedSeq[e.id] ?? 0) <= seq {
                    if let c = cached(e.id) {
                        if c.dto != e { c.apply(e) }
                        c.localOnly = false
                    } else { context.insert(CachedEvent(e, babyId: currentKey)) }
                }
                try? context.save()
                cursor = page.cursor; saveBlob("cursor", page.cursor)
                pageUpdate = page.update ?? pageUpdate
                if let b = page.baby, babyEdits == editsAtStart { setBaby(b) }   // not a page read before a change made here
                applyVolumeUnit(page.family?.volumeUnit)   // LUL-34: the owner's switch reaches every caregiver here
                if !page.hasMore || page.cursor == since { break }
            }
            reloadEvents()
            touchedSeq = touchedSeq.filter { $0.value > seq }
            // A write accepted during the pull carried a newer plan than this answer, and a write still
            // queued is not in it: keep the local plan, and do not call the sync clean.
            if writeSeq == seq && pending.isEmpty {
                if let u = pageUpdate { apply(u) } else { updating = false }
                markSynced()
            }
            await refreshChat()
        } catch {
            guard epoch == myEpoch else { return }
            if let e = error as? APIError, e.isBabyNotFound { await babyNotFound(currentBabyID); return }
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

    /// A silent push arrived: one shared pull (events, plan and the Ask tab's messages) for the baby on screen when the push
    /// names it (or names no baby: an older server, or an alert), the other named babies into their own caches, and the baby
    /// list again when `babiesChanged`. True when the pull of the baby on screen worked (or none was needed).
    @discardableResult
    func handleSyncPush(_ userInfo: [AnyHashable: Any] = [:]) async -> Bool {
        if (userInfo["babiesChanged"] as? Bool) == true || (userInfo["babiesChanged"] as? NSNumber)?.boolValue == true { await refreshBabies() }
        if (userInfo["membersChanged"] as? Bool) == true || (userInfo["membersChanged"] as? NSNumber)?.boolValue == true { onMembersChanged?() }
        let named = ((userInfo["babyIds"] as? [Any]) ?? []).compactMap { ($0 as? String)?.lowercased() }
        var ok = true
        if named.isEmpty || currentBabyID == nil || named.contains(where: { $0 == currentBabyID }) {
            await refresh(timeout: 20)
            ok = !planNotRefreshed
        }
        for id in named where id != currentBabyID { await pullOther(id) }
        return ok
    }

    func refreshChat() async {
        let myEpoch = epoch
        var h: [ChatMessageDTO]
        let history: ChatHistoryDTO
        do { history = try await scoped { try await api.chatHistory() }; h = history.messages }
        catch let e as APIError where e == .unauthorized { handleUnauthorized(epoch: myEpoch); return }
        catch { return }
        guard epoch == myEpoch else { return }
        let undone = Set(chat.filter(\.undone).map(\.id))
        for i in h.indices where undone.contains(h[i].id) { h[i].undone = true }
        // a doctor line this phone tagged from the answer it sent keeps the tag while the server sends none (LUL-86)
        let origins = Dictionary(chat.compactMap { m in m.isDoctorLine ? m.safetyOrigin.map { (m.id, $0) } : nil }, uniquingKeysWith: { a, _ in a })
        for i in h.indices where h[i].isDoctorLine && h[i].safetyOrigin == nil { h[i].safetyOrigin = origins[h[i].id] }
        // keep local-only messages (a parent message not yet on the server) after the server list
        let known = Set(h.map(\.id))
        // the local "lost the connection" line goes once the real reply is in the server's list
        let replies = h.filter { $0.kind == "model" || $0.kind == "question" }
        h += chat.filter { m in
            guard !known.contains(m.id) else { return false }
            // the line belongs to its message: it goes only when a reply newer than that message is there, whatever else appeared meanwhile
            if let parentAt = Self.lostReplyParentTime(m.id) { return !replies.contains { $0.createdAt >= parentAt.addingTimeInterval(-Self.replySkew) } }
            return m.createdAt > (h.last?.createdAt ?? .distantPast)
        }
        chat = h; saveBlob("chat", h)
        chatSuggestion = history.suggestion
    }

    // MARK: Decisions, cues, notification actions

    /// A tap on a banner button. Putting down, Waking now and Feeding open the normal sheets (returned here) and log nothing until the parent
    /// confirms there; the others are logged at once. Notification buttons have no screen and log directly (`handleNotificationAction`).
    /// `shown` is the card the choice was on (`homeDecision`): the server's, or Home's own at the ideal time. 10 more hides the card for
    /// 10 minutes, then it comes back; Home's own cards are answered in the log only (`IdealTimeCards`).
    @discardableResult
    func choose(_ action: DecisionAction, in shown: DecisionDTO? = nil) -> DecisionFollowUp? {
        let d = shown ?? decision
        let local = d.map { IdealTimeCards.isLocal($0.id) } ?? false
        let pick = DecisionPick(decisionId: d?.id, question: d?.text ?? DecisionText.question(promptId: d?.id, category: nil, choice: action.choice, baby: ref),
                                answer: action.label, choice: action.choice, category: nil, sleepId: nil)
        var follow: DecisionFollowUp?
        var p = pick
        switch action.choice {
        case "putting_down" where home.openSleep == nil: follow = .asleep
        case "waking_now":
            // Home's own wake card names no sleep: the server's prompts for the nap (its pushes) stay as they are
            if let s = home.openSleep, let c = SleepConfirm.awake(sleep: s, now: now) { follow = .awake(c); p.sleepId = local ? nil : s.id }
        case "feeding" where feed == nil:
            follow = .feed
            // Home's dream feed card: the feed's decision goes on the server's prompt, as its push does (IdealTimeCards.answerContext)
            if local, let d {
                let c = IdealTimeCards.answerContext(cardID: d.id, choice: action.choice, openSleepID: nil)
                p.decisionId = c.promptId; p.category = c.category
            }
        default: break
        }
        if let follow { pendingDecision = p; return follow }
        // 10 more: the card comes back in 10 minutes (`snoozed`), so it is not marked answered
        let snooze = action.choice == "ten_more"
        if !local && !snooze { markAnswered(d?.id) }
        var context = d.map { ["decisionId": $0.id] } ?? [:]
        if local, let d {
            // Skip and Let him sleep answer the server's prompts for the row, so its pushes stop (IdealTimeCards.answerContext)
            let c = IdealTimeCards.answerContext(cardID: d.id, choice: action.choice, openSleepID: home.openSleep?.id)
            context["decisionId"] = c.promptId
            if let sid = c.sleepId { context["sleepId"] = sid }
            if let cat = c.category { context["category"] = cat }
            // the server's card for the same prompt is answered too
            if !snooze, decision?.id == c.promptId { markAnswered(c.promptId); decision = nil }
        }
        applyDecision(choice: action.choice, context: context, question: pick.question, answer: pick.answer)
        if !snooze, let d, decision?.id == d.id { decision = nil }
        saveExtra()
        return nil
    }

    func cancelPendingDecision() { pendingDecision = nil }

    /// When the last Awake / Asleep / Stirring was logged here: the sleep controls wait for the new plan (see `sleepControlsLocked`).
    private(set) var sleepChangeAt: Date?
    /// Bumped when the lock runs out, so Home draws again.
    private(set) var lockTick = 0
    static let sleepLockSeconds: TimeInterval = 15

    /// A sleep-state change was logged. A decision about sleep (wake, put down: any with a choice that now may not fit) is answered here, so it
    /// is gone at once and a later pull does not bring it back. A dream-feed question is not about sleep and stays.
    func sleepStateChanged() {
        sleepChangeAt = now
        if let d = decision, d.actions.contains(where: { Self.sleepChoices.contains($0.choice) }) {
            markAnswered(d.id); decision = nil; saveExtra()
        }
        Task { try? await Task.sleep(for: .seconds(Self.sleepLockSeconds + 0.5)); self.lockTick += 1 }
    }
    static let sleepChoices: Set<String> = ["waking_now", "ten_more", "let_sleep", "putting_down", "not_tired"]

    /// The conflicting sleep controls (the decision choices and the sleep buttons) are off while the plan for a sleep change is on its way,
    /// for 15 seconds at most. Undo is not one of them.
    func sleepControlsLocked(now at: Date, tick: Int = 0) -> Bool {
        guard isPlanning, let t = sleepChangeAt else { return false }
        return at.timeIntervalSince(t) < Self.sleepLockSeconds
    }

    /// The sheet the pending decision opened was confirmed with `choice`'s state change: log the decision at that time and answer the banner.
    func completeDecision(_ choice: String, at time: Date) {
        guard let p = pendingDecision, p.choice == choice else { return }
        pendingDecision = nil
        if let id = p.decisionId, !IdealTimeCards.isLocal(id) { markAnswered(id) }
        logDecision(choice: p.choice, context: ["decisionId": p.decisionId, "sleepId": p.sleepId, "category": p.category].compactMapValues { $0 }, question: p.question, answer: p.answer, at: time)
        if decision?.id == p.decisionId { decision = nil }
        saveExtra()
    }

    func markStaleForTesting() { setStale(true) }
    func setDecisionForTesting(_ d: DecisionDTO?) { decision = d }
    func setPlanForTesting(_ p: PlanDTO) { plan = p; basePlan = p }
    /// LUL-186: the Woke up card moves the plan's day start on the phone at once (and its Undo puts it back); the next plan from the
    /// server replaces it. Nothing without a plan.
    func setPlanDayStart(_ d: Date?) {
        guard plan != nil, plan?.dayStart != d else { return }
        plan?.dayStart = d
    }

    /// Logs the decision event and, for the actions that are also state changes, the sleep or feed (the notification buttons).
    /// `context` (decision id, sleep id, category) is copied into the decision event's payload.
    func applyDecision(choice: String, context info: [String: String] = [:], question: String? = nil, answer: String? = nil) {
        let h = home
        switch choice {
        case "waking_now":
            // A nudge about a specific sleep only ends that sleep, never whatever happens to be open now. Near the morning (the wake
            // button's Up for the day) it also starts the day, as the button does.
            if let s = h.openSleep, info["sleepId"] == nil || info["sleepId"]?.lowercased() == s.id {
                if WakeKind.of(h, now: now) == .upForTheDay { upForTheDay(at: now) } else { endOpen(s) }
            }
        case "putting_down": if h.openSleep == nil { log(EventKind.sleep, payload: ["location": "crib"]) }
        case "feeding": if h.openFeed == nil { log(EventKind.breast) }
        default: break
        }
        logDecision(choice: choice, context: info, question: question, answer: answer, at: nil)
    }

    private func logDecision(choice: String, context info: [String: String], question: String?, answer: String?, at time: Date?) {
        var payload: [String: JSONValue] = ["choice": .string(choice)]
        // The server's decision payload has `promptId`; `sleepId` and `category` are kept as extra fields.
        if let d = info["decisionId"] { payload["promptId"] = .string(d) }
        if let s = info["sleepId"] { payload["sleepId"] = .string(s.lowercased()) }
        if let c = info["category"] { payload["category"] = .string(c) }
        // the words the parent saw on the banner, so the Log can show them later (a notification button has none: the Log makes plain words)
        if let question { payload["question"] = .string(question) }
        if let answer { payload["answer"] = .string(answer) }
        log(EventKind.decision, start: time, payload: payload)
    }

    static let actionChoices = ["WAKING_NOW": "waking_now", "TEN_MORE": "ten_more", "LET_SLEEP": "let_sleep",
                                "PUTTING_DOWN": "putting_down", "NOT_TIRED": "not_tired", "FEEDING": "feeding", "SKIP": "skip"]

    /// Entry point for notification buttons. Works from a cold start in the background.
    /// Pulls first (briefly) so it acts on what the other phone logged, not on an old cache.
    func handleNotificationAction(_ identifier: String, category: String? = nil, userInfo: [AnyHashable: Any] = [:]) async {
        guard signedIn, let choice = Self.actionChoices[identifier] else { return }
        // A button on another baby's alert acts for that baby (and shows it): its writes carry that baby's header.
        if let b = userInfo["babyId"] as? String, b.lowercased() != currentBabyID {
            await openBaby(fromAlert: userInfo)
            // Not shown (a baby this phone does not know, and the list could not be read): write nothing for the baby on screen.
            // The alert stays in Notification Center, so the parent can act from the app.
            guard b.lowercased() == currentBabyID else { return }
        }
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

    func cue(_ kind: String) { log(EventKind.cue, payload: ["kind": .string(kind)]) }

    // MARK: Chat

    /// The reply being written: the dots until its first words, then the growing text. Nil when no reply is on its way.
    private(set) var chatStream: ChatStreamState?
    /// What the reply bubble on its way shows (the dots, then the words); nil: no bubble. The chat page draws exactly this, and the
    /// tests read it, so they check what is on screen (LUL-62 review).
    /// It is the stream state itself, not chatBusy: a recovered reply clears it at once while chatBusy holds until the plan pull ends
    /// (the reply and the dots showed together).
    var shownReply: ChatStreamState? { chatStream }
    /// Set once when a reply is complete, for VoiceOver to say (the streamed words are not read as they arrive).
    private(set) var replyAnnouncement: ReplyAnnouncement?
    /// The waits between pulls of the thread after a stream broke (the server finishes and saves the turn anyway).
    var streamRecoveryDelays: [TimeInterval] = [1, 3, 6, 10]

    func send(_ text: String) async {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        let parentAt = now
        appendChat(ChatMessageDTO(kind: "parent", text: t, createdAt: parentAt))
        let before = Set(chat.map(\.id))
        chatBusy = true
        chatStream = ChatStreamState()
        let myEpoch = epoch
        // another baby (or an account) may be on screen by the time this ends: its input and stream are not this one's to clear
        defer { if epoch == myEpoch { chatBusy = false; chatStream = nil } }
        var state = ChatStreamState()
        do {
            try await scoped {
                for try await event in api.streamChat(t) {
                    guard epoch == myEpoch else { return }
                    state.apply(event)
                    chatStream = state
                }
            }
            guard epoch == myEpoch else { return } // signed out meanwhile: this reply is for the old account
            if let turn = state.turn {
                // the authoritative turn replaces what was streamed, applied exactly like the JSON answer
                chatStream = nil
                apply(turn: turn)
                announceReply(turn.messages.filter { $0.kind == "model" }.map(\.text))
            } else {
                // an error event, or the stream ended without `done`
                await recoverReply(before: before, parentAt: parentAt, epoch: myEpoch)
            }
        }
        catch ChatStreamFailure.dropped { await recoverReply(before: before, parentAt: parentAt, epoch: myEpoch) }
        catch let e as APIError where e == .unauthorized { handleUnauthorized(epoch: myEpoch) }
        catch let e as APIError where e.isSubscriptionRequired {
            guard epoch == myEpoch else { return }
            onSubscriptionRequired?()
            appendChat(ChatMessageDTO(kind: "model", text: "AI chat is paused without an active Lull plan. You can still log events manually, or resume AI planning anytime.", createdAt: now))
        }
        catch let e as APIError where Self.isNotFound(e) {
            // The chat route is not on the server yet: say so, and nothing else changes.
            guard epoch == myEpoch else { return }
            appendChat(ChatMessageDTO(kind: "model", text: "Chat is not available yet. You can still log events and see them on Home.", createdAt: now))
        }
        catch let e as APIError where e == .undecodable {
            // the server answered 2xx: it took the message and saved the turn; pull it rather than call this a failure
            await recoverReply(before: before, parentAt: parentAt, epoch: myEpoch)
        }
        catch let e as APIError where e == .offline {
            // never reached the server: the phone's own line, with Retry (which sends the message again)
            guard epoch == myEpoch else { return }
            appendChat(ChatMessageDTO(kind: "model", text: ChatFailureRetry.clientOffline, createdAt: now))
        }
        catch let e as APIError {
            guard epoch == myEpoch else { return }
            if case .server(let code, _) = e, code >= 500 {
                // a server error: Retry, the message kept (the server may have it)
                appendChat(ChatMessageDTO(kind: "model", text: ChatFailureRetry.serverUnavailable, createdAt: now))
            } else {
                // a refusal (409 no_key, a cap): the server's own words, no Retry (it would be refused again)
                appendChat(ChatMessageDTO(kind: "model", text: Self.serverMessage(e) ?? "Lull could not send that message.", createdAt: now))
            }
        }
        catch {
            // a transport error (URLError) or anything else before the server answered: as offline
            guard epoch == myEpoch else { return }
            appendChat(ChatMessageDTO(kind: "model", text: ChatFailureRetry.clientOffline, createdAt: now))
        }
    }

    /// Retry under a failed reply: sends its message again. The phone's own failure line and the message before it were never on the
    /// server, so they go first (the thread keeps the message once). Nothing while a reply is on its way.
    func retryChat(failureID: String) async {
        guard !chatBusy, let text = ChatFailureRetry.retries(chat, now: now)[failureID], let i = chat.firstIndex(where: { $0.id == failureID }) else { return }
        if ChatFailureRetry.isLocalOnly(chat[i]) {
            var drop: Set<String> = [failureID]
            if let p = chat[..<i].lastIndex(where: { $0.kind == "parent" }), chat[p].text == text { drop.insert(chat[p].id) }
            chat.removeAll { drop.contains($0.id) }; saveBlob("chat", chat)
        }
        await send(text)
    }

    /// The stream broke after the message was sent: the server finishes the turn and saves it, so the thread is pulled until the reply is
    /// there. The message is never sent again.
    private func recoverReply(before: Set<String>, parentAt: Date, epoch myEpoch: Int) async {
        chatStream = ChatStreamState()   // the dots, while it is looked for
        for wait in streamRecoveryDelays {
            if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
            await refreshChat()
            guard epoch == myEpoch else { return }
            // a reply to this message: newer than it (an earlier turn's reply that was only pulled now does not count)
            let fresh = chat.filter { !before.contains($0.id) && $0.kind != "parent" && $0.createdAt >= parentAt.addingTimeInterval(-Self.replySkew) }
            if fresh.contains(where: { $0.kind == "model" || $0.kind == "question" }) {
                // the reply is there: the dots go now, not after the pull below (the reply and the dots showed together, LUL-62)
                chatStream = nil
                announceReply(fresh.filter { $0.kind == "model" }.map(\.text))
                // the turn also logged events, changed the plan and set its status: the normal pull brings them in (through the logRev barrier)
                await refresh()
                return
            }
        }
        guard epoch == myEpoch else { return }
        appendChat(ChatMessageDTO(id: Self.lostReplyID(parentAt: parentAt), kind: "model",
                                  text: "I lost the connection before the reply finished. It will show here when it is ready.", createdAt: now))
    }

    /// The local line that says the reply was lost; it goes when the real reply is pulled.
    static let lostReplyPrefix = "local.lost."
    /// The phone's clock and the server's can differ a little: a reply counts as this message's if it is no more than this before it.
    static let replySkew: TimeInterval = 10
    /// `local.lost.<the message's time in ms>.<uuid>`: the line is anchored to the message it is about.
    static func lostReplyID(parentAt: Date) -> String { "\(lostReplyPrefix)\(Int(parentAt.timeIntervalSince1970 * 1000)).\(UUID().uuidString)" }
    static func lostReplyParentTime(_ id: String) -> Date? {
        guard id.hasPrefix(lostReplyPrefix) else { return nil }
        let rest = id.dropFirst(lostReplyPrefix.count)
        guard let ms = rest.split(separator: ".").first.flatMap({ Double($0) }) else { return Date.distantPast }
        return Date(timeIntervalSince1970: ms / 1000)
    }

    private func announceReply(_ texts: [String]) {
        let text = texts.joined(separator: " ")
        if !text.isEmpty { replyAnnouncement = ReplyAnnouncement(text: text) }
    }

    /// `surface`: where the question was answered (Home's card or the chat's), sent so a doctor line it triggers says so (LUL-86).
    func answer(_ q: QuestionDTO, answers: [QuestionAnswer], on surface: DoctorLineOrigin) async {
        let summary = answers.map { $0.skipped ? "Skipped" : ($0.option ?? $0.text ?? "") }.joined(separator: ", ")
        let line = ChatMessageDTO(kind: "parent", text: summary, createdAt: now)
        appendChat(line)
        let shown = question
        if question?.id == q.id { question = nil }
        chatBusy = true
        chatStream = ChatStreamState()   // the dots while the answer is on its way
        defer { chatBusy = false; chatStream = nil }
        let myEpoch = epoch
        do {
            let turn = try await scoped { try await api.answerQuestion(id: q.id, answers: answers, surface: surface) }
            guard epoch == myEpoch else { return }
            apply(turn: Self.tagUntaggedDoctorLines(in: turn, as: surface)); saveExtra()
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

    /// A chat turn (also the answer to a question set): its events, messages and update. Also for onboarding.
    /// `answeredOn`: the surface of the question this turn answers (onboarding), for an untagged doctor line in it.
    func receive(turn: ChatTurn, answeredOn surface: DoctorLineOrigin? = nil) {
        apply(turn: surface.map { Self.tagUntaggedDoctorLines(in: turn, as: $0) } ?? turn)
    }

    private func apply(turn: ChatTurn) {
        for e in turn.events ?? [] {
            if let c = cached(e.id) { c.apply(e); c.localOnly = false } else {
                context.insert(CachedEvent(e, babyId: currentKey))
                if !e.deleted { telemetry.trackFirstEvent(type: e.type, source: e.source, onboarding: onboardingPending) }
            }
        }
        try? context.save()
        reloadEvents()
        for m in turn.messages where !chat.contains(where: { $0.id == m.id }) { chat.append(m) }
        saveBlob("chat", chat)
        if let u = turn.update { apply(u) }
        chatSuggestion = turn.suggestion ?? ChatHistoryDTO.latest(in: turn.messages)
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

    /// The account made while joining never joined: it has no baby, so the first-run setup takes over.
    func startOnboardingAfterAbandonedJoin() {
        // The rule of the sign-in: an account whose babies are all unnamed is new. A refresh may already have loaded its empty baby.
        if babies.allSatisfy({ $0.name == nil }) && baby?.name == nil { setOnboardingPending(true) }
    }

    /// Joined: the family's babies are this phone's, and there is nothing to set up.
    func finishJoining(babies list: [BabyDTO]) {
        setOnboardingPending(false)
        applyBabies(list)
    }

    /// `POST /api/account/leave` worked: the server ended this phone's sessions, so only the local state goes.
    func finishLeavingFamily() { session.token = nil; wipeLocal() }

    /// Set by the app: a sync push said the members changed.
    var onMembersChanged: (() -> Void)?
    /// Set by the app: a 402 `subscription_required` arrived on an AI route; refresh billing status.
    var onSubscriptionRequired: (() -> Void)?
    /// Set by the app: true when authoritative billing status is `free` (suppresses stale plan hydration across syncs & baby switches).
    var isFreeMode: () -> Bool = { false }

    /// Clears stale AI plan rows, prompts, and pending replans across all babies when the family's entitlement is `free`.
    func clearPlanForFreeMode() {
        replanTask?.cancel(); replanTask = nil; replanPulls = 0
        plan = nil; basePlan = nil; statusLine = nil; decision = nil; question = nil
        planNotRefreshed = false; replanNote = nil; updating = false
        let ids: [String?] = [nil, currentBabyID] + babies.map { Optional($0.id.lowercased()) }
        var cleared: Set<String> = []
        for id in ids {
            let marker = id ?? ""
            if cleared.contains(marker) { continue }
            cleared.insert(marker)
            saveBlob("plan", PlanDTO?.none, baby: id)
            saveBlob("basePlan", PlanDTO?.none, baby: id)
            saveBlob("extra", PlanUpdate?.none, baby: id)
            saveBlob("stale", false, baby: id)
        }
    }

    func wipeLocal() {
        epoch += 1; sessionEpoch += 1
        telemetry.rotate()   // the next account's events cannot be joined to this one's
        chatBusy = false; chatStream = nil; chatSuggestion = nil; chatInput = ""
        offlineLine = OfflineLine()   // a new account does not start offline
        loggedPredictions = [:]; writeRevs = [:]
        prefs.resetPrepareReminders()   // the next account does not inherit "on"
        volumeUnit = .ml
        currentBabyID = nil; babies = []; maxBabies = nil; babyNotice = nil; babiesFetchedAt = nil; recentBabies = []
        flushTask = nil; flushToken = nil; refreshTask = nil; refreshToken = nil
        inFlightOpIDs = []; inFlightEventIDs = []; cursor = nil; lastOpAt = .distantPast
        try? context.delete(model: CachedEvent.self)
        try? context.delete(model: PendingOp.self)
        try? context.delete(model: CacheBlob.self)
        try? context.save()
        events = []; plan = nil; basePlan = nil; statusLine = nil; decision = nil; question = nil; chat = []; pendingCount = 0
        activeStatuses = []; planNotRefreshed = false; answered = []; updating = false; lastError = nil; replanNote = nil; toolsResent = false; lastPullOffline = false
        replanTask?.cancel(); replanTask = nil; replanPulls = 0; dismissedDoctorIDs = []; pullInFlight = false; replanStamp = .distantPast
        stopRetries()   // no retry of the signed-out account's pull, and the back-off starts again
        let hadPronoun = baby?.pronoun != nil
        feedPauses = [:]; lastSaved = nil; baby = nil; pronounCardDone = false; babyEdits += 1
        if hadPronoun { onPronounChanged?() }   // the buttons go back to "they" until the next account's baby arrives
        touchedSeq = [:]; expiryNotice = nil; onboardingPending = false; onboardingBackfillDone = false; notificationPromptDone = false
        onboardedThisLaunch = false; promptedThisLaunch = false; pulledThisForeground = false
    }
}

// MARK: Writes for any baby (Lock Screen actions)

extension AppStore {
    /// Baby `baby`'s cached event `id`, if it is there and not deleted.
    func cachedEvent(_ id: String, ofBaby baby: String) -> EventDTO? {
        guard let c = cached(id), !c.tombstone, c.babyId == baby.lowercased() else { return nil }
        return c.dto
    }

    /// An edit of baby `baby`'s event, the baby on screen unchanged: a PATCH for an event the server has, else a POST.
    func update(_ e: EventDTO, forBaby baby: String, widgetAction: String? = nil) {
        let baby = baby.lowercased()
        if baby == currentBabyID { withWidgetAction(widgetAction) { update(e) }; return }
        var e = e; e.updatedAt = stamp(after: cached(e.id)?.updatedAt)
        var kind = "put"
        if let c = cached(e.id) {
            if !c.localOnly && !c.tombstone { kind = "patch" }
            markEditedHere(c, as: e)
            c.apply(e)
        } else { context.insert(Self.loggedHere(CachedEvent(e, localOnly: true, babyId: baby), at: now)) }
        withWidgetAction(widgetAction) { enqueue(kind, e.id) }
        flushSoon()
    }

    /// Deletes baby `baby`'s event, the baby on screen unchanged. False when there was nothing to delete.
    @discardableResult
    func delete(id: String, forBaby baby: String, widgetAction: String? = nil) -> Bool {
        let baby = baby.lowercased(), id = id.lowercased()
        if baby == currentBabyID { return withWidgetAction(widgetAction) { delete(id: id) } }
        guard let c = cached(id), c.babyId == baby, !c.tombstone else { return false }
        if c.localOnly && !c.maybeOnServer && !inFlightEventIDs.contains(id) {
            // never sent: dropped here, nothing goes out
            writeSeq += 1; touchedSeq[id] = writeSeq
            for op in ops(for: id) { context.delete(op) }
            context.delete(c)
            try? context.save()
            refreshPendingCount()
            return true
        }
        c.tombstone = true; c.updatedAt = stamp(after: c.updatedAt)
        let clock = c.updatedAt
        withWidgetAction(widgetAction) { enqueue("delete", id, clock: clock) }
        flushSoon()
        return true
    }

    /// The phone's breast-feed pause states of baby `baby` (the baby on screen: `feedPauses`).
    func feedPauses(ofBaby baby: String) -> [String: FeedPause] {
        let baby = baby.lowercased()
        return baby == currentBabyID ? feedPauses : (blob("feedPauses", [String: FeedPause].self, baby: baby) ?? [:])
    }

    func setFeedPauses(_ pauses: [String: FeedPause], ofBaby baby: String) {
        let baby = baby.lowercased()
        if baby == currentBabyID { feedPauses = pauses }
        saveBlob("feedPauses", pauses, baby: baby)
    }

    /// Baby `baby`'s plan in force, from its cache (the baby on screen: `plan`).
    func plan(ofBaby baby: String) -> PlanDTO? {
        let baby = baby.lowercased()
        return baby == currentBabyID ? plan : blob("plan", PlanDTO.self, baby: baby)
    }
}

/// Resumes a continuation once, whichever caller comes first.
private final class Once {
    private var k: CheckedContinuation<Void, Never>?
    init(_ k: CheckedContinuation<Void, Never>) { self.k = k }
    func fire() { k?.resume(); k = nil }
}

/// When Home says "Offline — your changes are saved on this phone": the phone is offline, or the pulls (and writes) have failed at least
/// twice in a row, so the back-off is retrying. Any pull or write that gets through clears it.
struct OfflineLine: Equatable {
    static let text = "Offline — your changes are saved on this phone"
    /// Pulls and writes that failed in a row, offline or not: a single blip (one failure, then a success) never shows the line.
    private(set) var failures = 0
    var isShown: Bool { failures >= 2 }
    mutating func failed(_ error: Error) { failures += 1 }
    mutating func succeeded() { failures = 0 }
}

// MARK: "Logged by"

extension AppStore {
    /// The other member's name ("Sam"), or nil for your own entries and unknown members, from the family's members (`FamilyModel`, through `familyAccount`).
    func loggedBy(_ e: EventDTO) -> String? { LoggedBy.text(memberId: e.memberId, account: familyAccount()) }
}
