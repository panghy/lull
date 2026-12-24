import Foundation
import Observation
import UIKit

/// Lull's Live Activities on this phone: one per baby, kept in step with the store, their push tokens on the server, the Lock Screen
/// buttons with their 10-second Undo, and the Settings switch.
///
/// - Tokens: the push-to-start token goes to `PATCH /api/device` (`liveActivityStartToken`), each activity's own push token to
///   `PUT /api/live-activities`; an activity that ends is removed with `DELETE /api/live-activities/:id`. Tokens that could not be sent
///   are sent again at the next reconcile.
/// - Reconcile: each baby's card is updated to `LiveActivityProjection`, ended when there is nothing to show, and started when the app
///   is open and there is. A pull or a write here reconciles only the baby it was about; the foreground and a silent wake reconcile every
///   baby, after pulling the babies with a card that are not on screen. A baby whose pull failed keeps its card as it is: a stale cache
///   never ends a card the server (a partner's phone) started.
@MainActor @Observable final class LiveActivityManager {
    typealias State = LullActivityAttributes.ContentState

    @ObservationIgnored let store: AppStore
    @ObservationIgnored let api: APIClient
    @ObservationIgnored let host: LiveActivityHost
    @ObservationIgnored let defaults: UserDefaults
    static let enabledKey = "liveActivities.enabled"
    /// Turned off while the server could not be told: the start token still to clear, and activity tokens still to delete.
    static let pendingClearKey = "liveActivities.pendingClearStartToken"
    static let pendingDeletesKey = "liveActivities.pendingDeletes"

    /// Settings → Notifications → Live Activities: on unless turned off on this phone.
    private(set) var enabled: Bool
    /// Live Activities allowed in iOS Settings.
    var systemEnabled: Bool { host.areActivitiesEnabled }

    /// How long a Lock Screen action can be undone.
    @ObservationIgnored var undoSeconds: TimeInterval = 10
    @ObservationIgnored var wait: (TimeInterval) async -> Void = { try? await Task.sleep(for: .seconds($0)) }
    @ObservationIgnored var newToken: () -> String = { UUID().uuidString.lowercased() }
    /// ActivityKit starts a card from the app only while it is in the foreground (the server's push-to-start does the rest).
    @ObservationIgnored var canStart: () -> Bool = { UIApplication.shared.applicationState == .active }
    @ObservationIgnored var appBuild = DeviceRegistrar.bundleBuild()
    @ObservationIgnored var apnsToken: () -> String? = { DeviceIdentity.shared.name }
    /// Sends the queued writes (`store.flush`).
    @ObservationIgnored var flushWrites: () async -> Void = {}

    /// The push-to-start token ActivityKit gave, and the one the server has.
    private(set) var startToken: String?
    @ObservationIgnored private var startTokenSent: String?
    /// Each activity's push token (and its baby), and the tokens the server has, by activity id.
    @ObservationIgnored private var tokens: [String: (baby: String, token: String)] = [:]
    @ObservationIgnored private(set) var uploaded: [String: String] = [:]
    /// What Undo of Done needs (the feed's pause state), by Undo token.
    @ObservationIgnored private var reopens: [String: ReopenFeed] = [:]
    @ObservationIgnored private var reconcileTask: Task<Void, Never>?
    @ObservationIgnored private var scheduledAll = false
    @ObservationIgnored private var scheduledBabies: Set<String> = []
    /// The Undo hold on each baby's card (its token), while it runs: no reconcile or settle replaces it.
    @ObservationIgnored private(set) var holds: [String: String] = [:]

    init(store: AppStore, api: APIClient, host: LiveActivityHost, defaults: UserDefaults = .standard) {
        self.store = store; self.api = api; self.host = host; self.defaults = defaults
        enabled = defaults.object(forKey: Self.enabledKey) as? Bool ?? true
        flushWrites = { [store] in await store.flush() }
    }

    /// Starts the token streams. Once, at launch.
    func start() {
        host.observe(startToken: { [weak self] t in Task { await self?.startTokenChanged(t) } },
                     pushToken: { [weak self] id, baby, t in Task { await self?.pushTokenChanged(activityId: id, babyId: baby, token: t) } },
                     ended: { [weak self] id in Task { await self?.activityEnded(id) } })
    }

    func handle(for baby: String) -> LiveActivityHandle? {
        let baby = baby.lowercased()
        return host.running.first { $0.babyId.lowercased() == baby }
    }

    // MARK: What each baby's card shows

    /// Baby `id`'s card now, from its cache: the projection with this phone's own pause of a breast feed. Nil: no card.
    func projectedState(forBaby raw: String) -> State? {
        let id = raw.lowercased()
        let babies = store.babies
        guard let info = babies.first(where: { $0.id == id }) ?? (store.isCurrentBaby(id) ? store.baby : nil) else { return nil }
        let events = store.events(ofBaby: id)
        let plan = store.isFreeMode() ? nil : store.plan(ofBaby: id)
        let now = store.now
        let home = HomeModel.make(events: events, plan: plan, now: now, calendar: store.calendar, baby: info)
        let input = LiveActivityProjection.Input(
            babyName: BabyLook.name(info.name), colorIndex: BabyLook.colourIndex(of: id, in: babies.isEmpty ? [info] : babies),
            babyCount: max(1, babies.count), dreamFeedOn: info.dreamFeed == .open, plan: plan, events: events, now: now, isNight: home.isNight,
            nightStartedAt: plan?.night?.startedAt, knowledge: store.isCurrentBaby(id) ? store.feedKnowledge : FeedKnowledge(), volumeUnit: store.volumeUnit,
            feedingTypes: info.feedingTypes, birthDate: info.birthDate, dueDate: info.dueDate, calendar: store.calendar)
        guard var s = LiveActivityProjection.project(input) else { return nil }
        if s.phaseKind == .feedBreast, let fid = s.openEventId, let e = events.first(where: { $0.id == fid }),
           let p = store.feedPauses(ofBaby: id)[fid] {
            // the count-up starts later by the time paused, so it shows feeding time; paused, it stands still
            s.startedAt = LiveActivityProjection.sec(e.start.addingTimeInterval(p.pausedTotal))
            let f = AppStore.session(e, pause: p)
            if f.isPaused { s.localFeedPausedSec = Int(f.activeElapsed(now: now)) }
        }
        return s
    }

    private var babyIds: [String] {
        let ids = store.babies.map { $0.id.lowercased() }
        if ids.isEmpty, let current = store.currentBabyID { return [current] }
        return ids
    }

    // MARK: Reconcile

    /// Brings the cards in line with the store: only `scope`'s babies, or (nil) every baby after pulling the babies with a card that are
    /// not on screen. A card holding its Undo is left alone until the Undo has run out.
    func reconcile(only scope: Set<String>? = nil) async {
        guard store.signedIn, enabled else { await endAll(); await retryClears(); return }
        var unsure: Set<String> = []
        if scope == nil {
            unsure = await pullRunning()
            let known = Set(babyIds)
            var seen: Set<String> = []
            for h in host.running {
                let b = h.babyId.lowercased()
                // a second card for one baby, or a removed baby's card (the list is current)
                if !seen.insert(b).inserted || (!known.contains(b) && !unsure.contains(b)) { await h.end(immediately: true) }
            }
        }
        if scope != nil, let current = store.currentBabyID?.lowercased(), handle(for: current) != nil, currentCacheStale { unsure.insert(current) }
        let now = store.now.timeIntervalSince1970
        for baby in scope.map({ $0.map { $0.lowercased() }.sorted() }) ?? babyIds where !unsure.contains(baby) {
            if holds[baby] != nil { continue }
            if let u = handle(for: baby)?.state.localUndo, u.expiresAt > now { continue }
            await settle(baby)
        }
        await uploadPending()
    }

    /// The foreground's pull is over: every card, when it worked; only the tokens, when it did not (the cache is not the server's).
    func afterRefresh() async {
        if store.planNotRefreshed { await uploadPending() } else { await reconcile() }
    }

    /// The baby on screen's cache is not the server's yet: its pull failed, or has not run since launch.
    private var currentCacheStale: Bool { store.planNotRefreshed || !store.pulledSinceLaunch }

    /// The babies with a card that are not on screen, pulled (and the list, for a card of a baby not in it). Returns those whose cache
    /// could not be brought up to date, with the baby on screen when its own pull did not work.
    private func pullRunning() async -> Set<String> {
        let running = Set(host.running.map { $0.babyId.lowercased() })
        var unsure: Set<String> = []
        if !running.isSubset(of: Set(babyIds)), !(await store.refreshBabies()) { unsure = running.subtracting(babyIds) }
        if let current = store.currentBabyID?.lowercased(), running.contains(current), currentCacheStale { unsure.insert(current) }
        let known = Set(babyIds)
        for b in running.sorted() where known.contains(b) && !store.isCurrentBaby(b) {
            if !(await store.pullOther(b)) { unsure.insert(b) }
        }
        return unsure
    }

    /// A reconcile shortly, once a burst of changes is over: of `baby` only (a pull or a write about it), or (nil) of every baby.
    func scheduleReconcile(only baby: String? = nil) {
        if let baby { scheduledBabies.insert(baby.lowercased()) } else { scheduledAll = true }
        reconcileTask?.cancel()
        reconcileTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled, let self else { return }
            let scope: Set<String>? = self.scheduledAll ? nil : self.scheduledBabies
            self.scheduledAll = false; self.scheduledBabies = []
            await self.reconcile(only: scope)
        }
    }

    /// Baby `baby`'s card to its projection: updated, ended (nothing to show), or started (the app is open). Not while it holds its Undo.
    func settle(_ baby: String) async {
        guard holds[baby.lowercased()] == nil else { return }
        let state = enabled ? projectedState(forBaby: baby) : nil
        if let h = handle(for: baby) {
            guard let state else { await h.end(immediately: true); return }
            // the same card as shown (a server push, say) keeps its window start: no update for a few seconds' (or a wake lead's) difference
            let merged = LiveActivityProjection.keepingShownWindow(state, shown: h.state)
            if h.state != merged { await h.update(merged, staleDate: merged.staleDate) }
        } else if let state, host.areActivitiesEnabled, canStart() {
            // a card ActivityKit refuses is no error the parent can act on; a debug build keeps why, for the UI tests (LUL-84)
            do {
                _ = try host.request(babyId: baby.lowercased(), state: state, staleDate: state.staleDate)
                #if DEBUG
                lastRequestError = nil
                #endif
            } catch {
                #if DEBUG
                lastRequestError = String(describing: error)
                #endif
            }
        }
    }

    #if DEBUG
    /// What ActivityKit said to the last request it refused (nil once a card starts). Debug builds only (LUL-84).
    @ObservationIgnored private(set) var lastRequestError: String?
    /// The UI tests' readout (LULL_LA_READOUT): the running cards' phases, the two switches, and `lastRequestError`.
    var testReadout: String {
        UITestSwitches.liveActivityReadout(phases: host.running.map { $0.state.phase }, enabled: enabled,
                                          systemEnabled: host.areActivitiesEnabled, error: lastRequestError)
    }
    #endif

    func endAll() async { for h in host.running { await h.end(immediately: true) } }

    // MARK: Lock Screen buttons

    /// A Live Activity button: writes at once (to the cache and the queue, sent with `X-Lull-Widget-Action: commit`), holds
    /// "<what> · Undo" on the card for 10 seconds, then settles the card, unless Undo (or another action) replaced the hold meanwhile.
    func perform(_ r: LullActivityRequest) async {
        guard store.signedIn else { return }
        let baby = r.babyId.lowercased()
        if r.action == .undo { await undo(r); return }
        // a card a partner's phone started: what it is about may not be in this cache yet
        if let id = r.eventId, store.cachedEvent(id, ofBaby: baby) == nil { await store.pullBaby(baby) }
        else if !store.babies.contains(where: { $0.id == baby }), !store.isCurrentBaby(baby) { await store.pullBaby(baby) }
        let shown = handle(for: baby)?.state
        guard let outcome = LockScreenActionRunner(store: store).run(r),
              case let .undoable(label, ids, sleepId, reopen) = outcome else {
            await settle(baby)
            await flushWrites()
            return
        }
        let token = newToken()
        holds[baby] = token
        if let reopen { reopens[token] = reopen }
        let banner = UndoBanner(token: token, label: label, actionKind: r.action.rawValue, targetEventIds: ids, sleepId: sleepId,
                                expiresAt: store.now.addingTimeInterval(undoSeconds).timeIntervalSince1970)
        // the card shows where things stand now (the feed that started), or what it showed (the nap that ended), with the Undo
        if var held = projectedState(forBaby: baby) ?? shown, let h = handle(for: baby) {
            held.localUndo = banner
            // the stale date is past the hold, so the card stays and Undo stays tappable
            await h.update(held, staleDate: store.now.addingTimeInterval(undoSeconds + 2))
        }
        // the 10 seconds start now, while the writes go out
        let flush = Task { await flushWrites() }
        await wait(undoSeconds)
        reopens[token] = nil
        if holds[baby] == token {
            holds[baby] = nil
            if handle(for: baby)?.state.localUndo?.token == token { await settle(baby) }
        }
        await flush.value
    }

    /// Undo on the card: only the hold that is showing (its token) is undone; its writes go out with `X-Lull-Widget-Action: undo`.
    private func undo(_ r: LullActivityRequest) async {
        let baby = r.babyId.lowercased()
        guard let h = handle(for: baby), let banner = h.state.localUndo, banner.token == r.token else { return }
        if holds[baby] == banner.token { holds[baby] = nil }
        LockScreenActionRunner(store: store).undo(banner, babyId: baby, reopen: reopens.removeValue(forKey: banner.token))
        await settle(baby)
        if let h = handle(for: baby), h.state.localUndo?.token == banner.token {
            // the projection is the same as before the hold: still drop the hold
            var s = h.state; s.localUndo = nil
            await h.update(s, staleDate: s.staleDate)
        }
        await flushWrites()
    }

    // MARK: Tokens

    func startTokenChanged(_ t: String) async {
        startToken = t
        await sendStartToken()
    }

    private func sendStartToken() async {
        guard enabled, store.signedIn, let t = startToken, startTokenSent != t else { return }
        do {
            try await api.registerDevice(DeviceInfo(apnsToken: apnsToken(), liveActivityStartToken: t, appBuild: appBuild))
            startTokenSent = t
        } catch {}
    }

    func pushTokenChanged(activityId: String, babyId: String, token: String) async {
        tokens[activityId] = (babyId.lowercased(), token)
        await uploadPending()
    }

    /// Sends the tokens the server does not have yet, reading ActivityKit's current ones first (a silent wake can end before the token
    /// streams deliver), and retries what turning Live Activities off could not tell the server.
    func uploadPending() async {
        guard store.signedIn else { return }
        await retryClears()
        guard enabled else { return }
        if let t = host.pushToStartToken { startToken = t }
        for h in host.running { if let t = h.pushToken { tokens[h.activityId] = (h.babyId.lowercased(), t) } }
        await sendStartToken()
        for (id, t) in tokens where uploaded[id] != t.token {
            do {
                try await api.upsertLiveActivity(LiveActivityRegistration(activityId: id, babyId: t.baby, pushToken: t.token))
                uploaded[id] = t.token
            } catch let e as APIError where e.isBabyNotFound {
                tokens[id] = nil
            } catch {}
        }
    }

    func activityEnded(_ id: String) async {
        tokens[id] = nil
        uploaded[id] = nil
        guard store.signedIn else { return }
        do { try await api.deleteLiveActivity(activityId: id) } catch { pendingDeletes.insert(id) }
    }

    /// Activity tokens the server has not deleted yet (kept on the phone until it has).
    private var pendingDeletes: Set<String> {
        get { Set(defaults.stringArray(forKey: Self.pendingDeletesKey) ?? []) }
        set { newValue.isEmpty ? defaults.removeObject(forKey: Self.pendingDeletesKey) : defaults.set(newValue.sorted(), forKey: Self.pendingDeletesKey) }
    }

    /// Sends what the server was not told yet: the start token cleared (still off), and the activity tokens to delete.
    private func retryClears() async {
        guard store.signedIn else { return }
        if !enabled, defaults.bool(forKey: Self.pendingClearKey) {
            do {
                try await api.registerDevice(DeviceInfo(clearsLiveActivityStartToken: true, appBuild: appBuild))
                defaults.removeObject(forKey: Self.pendingClearKey)
            } catch {}
        }
        for id in pendingDeletes.sorted() {
            do { try await api.deleteLiveActivity(activityId: id); pendingDeletes.remove(id) } catch {}
        }
    }

    // MARK: The switch

    /// Off: every card ends now, the server forgets this phone's start token (null) and its activity tokens. On: the tokens go back and
    /// the cards come back.
    func setEnabled(_ on: Bool) async {
        enabled = on
        defaults.set(on, forKey: Self.enabledKey)
        if on {
            defaults.removeObject(forKey: Self.pendingClearKey)
            startTokenSent = nil
            await reconcile()
            return
        }
        let ids = Set(tokens.keys).union(uploaded.keys).union(host.running.map(\.activityId))
        holds = [:]
        await endAll()
        startTokenSent = nil
        tokens = [:]; uploaded = [:]
        // kept until the server has them, so a phone offline now still clears them later
        defaults.set(true, forKey: Self.pendingClearKey)
        pendingDeletes.formUnion(ids)
        await retryClears()
    }

    /// Signed out: no card stays, and the next account starts clean.
    func signedOut() async {
        await endAll()
        tokens = [:]; uploaded = [:]; startTokenSent = nil; reopens = [:]; holds = [:]
        defaults.removeObject(forKey: Self.pendingClearKey); defaults.removeObject(forKey: Self.pendingDeletesKey)
    }
}

/// The Lock Screen intents' way into the app (`LullActivityIntent.perform`).
@MainActor enum LiveActivityActions {
    static func perform(_ r: LullActivityRequest) async {
        let env = AppEnvironment.shared
        env.session.reloadIfNeeded()
        guard env.session.token != nil else { return }
        await env.liveActivities.perform(r)
    }
}
