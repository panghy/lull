import Foundation
@preconcurrency import UserNotifications

/// The prepare-bottle alert's category and buttons.
enum PrepareCategory {
    static let id = "PREPARE_BOTTLE"
    static let logNow = "PREP_LOG_NOW"
    static let snooze = "PREP_SNOOZE"
    static let skip = "PREP_SKIP"

    static var category: UNNotificationCategory {
        func a(_ id: String, _ title: String) -> UNNotificationAction { UNNotificationAction(identifier: id, title: title, options: []) }
        return UNNotificationCategory(identifier: id, actions: [a(logNow, "Log it now"), a(snooze, "Remind me in 10 min"), a(skip, "Skip this feed")],
                                      intentIdentifiers: [], options: [])
    }
}

/// Settings → Notifications → "Remind me to prepare bottles": server-synced pushes when signed in, paid, synced, APNs-registered,
/// and server pushes are enabled; falls back to local alerts ("Prepare about 120 ml", "Theo's feed at 2:40 PM",
/// "Lull · window 2:25 – 2:55 PM") while offline, before APNs registration completes, or when the server kill switch is off.
final class PrepareReminders {
    static let prefix = "prep."
    static let snoozePrefix = "prep.snooze."
    static let leadOptions = [5, 10, 15, 20, 30, 45]
    static let defaultLead = 15
    static let snoozeSeconds: TimeInterval = 10 * 60
    /// Maximum drift between the alert's `earliest` timestamp and a re-planned feed row of the same `rowID`.
    static let matchShiftTolerance: TimeInterval = 30 * 60

    /// Server pushes are authoritative ONLY when signed in, paid, synced, APNs registered, and the server kill switch is on.
    static func shouldUseServer(
        signedIn: Bool,
        isFree: Bool,
        planNotRefreshed: Bool,
        apnsRegistered: Bool,
        serverEnabled: Bool
    ) -> Bool {
        signedIn && !isFree && !planNotRefreshed && apnsRegistered && serverEnabled
    }

    /// Parses `<rowId>@<earliestSec>` into `(rowID, earliestSec)`. Returns `nil` when malformed.
    static func parseKey(_ key: String) -> (rowID: String, earliestSec: TimeInterval)? {
        guard let at = key.lastIndex(of: "@") else { return nil }
        let rowID = String(key[..<at])
        let rawSec = key[key.index(after: at)...]
        guard !rowID.isEmpty, let sec = TimeInterval(rawSec), sec.isFinite else { return nil }
        return (rowID, sec)
    }

    /// Finds the predicted feed matching `key` (`<rowId>@<earliestSec>`): exact key first, then same `rowID` (non-dream-feed)
    /// within ±30 min of `earliestSec` so a minor re-plan shift after the alert fired still matches.
    static func matchFeed(key: String, in feeds: [FeedPrediction]) -> FeedPrediction? {
        if let exact = feeds.first(where: { !$0.isDreamFeed && FeedPrediction.loggedKey($0) == key }) { return exact }
        guard let parsed = parseKey(key) else { return nil }
        return feeds.first { f in
            !f.isDreamFeed && f.id == parsed.rowID && abs(f.earliest.timeIntervalSince1970 - parsed.earliestSec) <= matchShiftTolerance
        }
    }

    /// Resolves `<rowId>:feed_prep` for a `feed_prep` decision event from alert `userInfo` or prediction `key`.
    static func promptID(userInfo: [AnyHashable: Any], predictionKey key: String) -> String? {
        if let raw = userInfo["decisionId"] as? String, !raw.isEmpty { return raw }
        if let parsed = parseKey(key) { return "\(parsed.rowID):feed_prep" }
        return nil
    }

    /// True if `key` matches any skipped key exactly or shares the same `rowID` within ±30 min.
    static func isSkipped(key: String, skipped: Set<String>) -> Bool {
        if skipped.contains(key) { return true }
        guard let parsed = parseKey(key) else { return false }
        return skipped.contains { s in
            guard let sp = parseKey(s) else { return false }
            return sp.rowID == parsed.rowID && abs(sp.earliestSec - parsed.earliestSec) <= matchShiftTolerance
        }
    }

    /// Exact parity with `server/lib/nudges/feed-prep-decision.ts`:
    /// 1. If `promptId` contains `:`, it is feed-prep iff it ends with `:feed_prep`.
    /// 2. Else if `category` uppercased is `PREPARE_BOTTLE`, true.
    /// 3. Else true iff `prediction` contains `@` (fallback must stay in sync with `server/lib/nudges/feed-prep-decision.ts`).
    static func isFeedPrepDecision(_ e: EventDTO) -> Bool {
        if let promptId = e.text("promptId"), promptId.contains(":") {
            return promptId.hasSuffix(":feed_prep")
        }
        if e.text("category")?.uppercased() == PrepareCategory.id {
            return true
        }
        return e.text("prediction")?.contains("@") == true
    }

    /// Combines local skipped keys with synced family-wide `feed_prep` skip `decision` events.
    static func skippedKeys(events: [EventDTO], localSkipped: Set<String>, feeds: [FeedPrediction] = []) -> Set<String> {
        var out = localSkipped
        for e in events where e.type == EventKind.decision && !e.deleted && e.text("choice") == "skip" {
            guard Self.isFeedPrepDecision(e) else { continue }
            let promptId = e.text("promptId")
            let prediction = e.text("prediction")
            if let prediction, !prediction.isEmpty {
                out.insert(prediction)
                if let matched = matchFeed(key: prediction, in: feeds) {
                    out.insert(FeedPrediction.loggedKey(matched))
                }
            } else if let promptId, promptId.hasSuffix(":feed_prep") {
                let rowID = String(promptId.dropLast(":feed_prep".count))
                for f in feeds where !f.isDreamFeed && f.id == rowID && e.start >= f.earliest.addingTimeInterval(-FeedPrediction.earlyLead) {
                    out.insert(FeedPrediction.loggedKey(f))
                }
            }
        }
        return out
    }

    let center: NudgeCenter
    var calendar = Calendar.current
    var baby: () -> BabyRef = { .they }
    var babyID: () -> String? = { nil }
    var severalBabies: () -> Bool = { false }
    /// Bumped by every schedule and clear: a slower callback from an older call does nothing.
    private var generation = 0

    init(center: NudgeCenter = SystemNudgeCenter()) { self.center = center }

    struct Point: Equatable {
        /// The feed (`FeedPrediction.loggedKey`): what Log it now and Skip this feed act on.
        var key: String
        var date: Date
        var title: String
        var subtitle: String
        var body: String
    }

    /// One alert per predicted bottle still ahead, `lead` minutes before its likely time: not for a breast feed, a feed already due, a
    /// skipped one, or one whose alert time has passed. Not for the dream feed: it has its own alert ("Dream feed window", the server's
    /// push and `LocalNudges`).
    func points(feeds: [FeedPrediction], now: Date, lead: Int, skipped: Set<String>) -> [Point] {
        let b = baby(), several = severalBabies()
        let whose = b.alertName.map { "\($0)'s" } ?? b.Possessive
        return feeds.compactMap { f in
            let bottle = f.method == .bottle || (f.method == .unknown && f.amountMl != nil)
            let key = FeedPrediction.loggedKey(f)
            let at = f.likely.addingTimeInterval(-Double(lead) * 60)
            guard bottle, !f.isDreamFeed, !f.isDueNow, at > now, !Self.isSkipped(key: key, skipped: skipped) else { return nil }
            let what = f.amountMl.map { "Prepare about \(f.unit.format($0))" } ?? "Prepare a bottle"
            return Point(key: key, date: at, title: several ? "\(b.alertName ?? "Baby"): \(what)" : what,
                         subtitle: "Lull · window \(RingText.spacedRange(f.earliest, f.latest, calendar: calendar))",
                         body: "\(whose) feed at \(RingText.time(f.likely, calendar: calendar))")
        }
    }

    func content(_ p: Point) -> UNMutableNotificationContent {
        let c = UNMutableNotificationContent()
        c.title = p.title; c.subtitle = p.subtitle; c.body = p.body
        c.categoryIdentifier = PrepareCategory.id
        c.threadIdentifier = "lull"
        var info: [String: Any] = ["prediction": p.key]
        if let id = babyID() { info["babyId"] = id }
        c.userInfo = info
        // Prepare reminders are never time-sensitive: only must-put-down and must-wake alerts use .timeSensitive.
        c.interruptionLevel = .active
        c.sound = .default
        return c
    }

    func requests(_ points: [Point]) -> [UNNotificationRequest] {
        points.prefix(20).map { p in
            let comps = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: p.date)
            return UNNotificationRequest(identifier: Self.prefix + p.key, content: content(p), trigger: UNCalendarNotificationTrigger(dateMatching: comps, repeats: false))
        }
    }

    /// Replaces the pending alerts with the ones for `feeds` (none when off). A snoozed alert stays while its feed is still predicted (not
    /// logged, skipped or dropped by the plan) and the setting is on.
    func schedule(feeds: [FeedPrediction], now: Date, enabled: Bool, lead: Int, skipped: Set<String>) {
        generation += 1
        let gen = generation
        let reqs = enabled ? requests(points(feeds: feeds, now: now, lead: lead, skipped: skipped)) : []
        let current = Set(feeds.map(FeedPrediction.loggedKey))
        center.pendingIDs { [weak self] ids in
            guard let self, gen == self.generation else { return }
            let stale = ids.filter { id in
                guard id.hasPrefix(Self.prefix) else { return false }
                guard id.hasPrefix(Self.snoozePrefix) else { return true }
                let key = String(id.dropFirst(Self.snoozePrefix.count))
                return !enabled || Self.isSkipped(key: key, skipped: skipped) || !current.contains(key)
            }
            self.center.remove(stale)
            for r in reqs { self.center.add(r) }
        }
    }

    /// Remind me in 10 min: replaces the snooze alert atomically (no remove-before-add race) and awaits XPC commit.
    func snooze(_ content: UNNotificationContent, now: Date) async {
        guard let key = content.userInfo["prediction"] as? String,
              let c = content.mutableCopy() as? UNMutableNotificationContent else { return }
        let id = Self.snoozePrefix + key
        let req = UNNotificationRequest(identifier: id, content: c, trigger: UNTimeIntervalNotificationTrigger(timeInterval: Self.snoozeSeconds, repeats: false))
        await center.addAsync(req)
    }

    /// Removes delivered `PREPARE_BOTTLE` banners for `babyID` (or unscoped banners with `babyId == nil`) whose feed has been
    /// skipped, logged, dropped from the plan, or is already due/non-bottle. Never touches another baby's banners or other categories.
    func reconcileDelivered(activeFeeds: [FeedPrediction], babyID: String?, skipped: Set<String>) async {
        let delivered = await center.deliveredPrepareIDs()
        guard !delivered.isEmpty else { return }
        let targetBaby = babyID?.lowercased()
        let activeBottles = activeFeeds.filter { f in
            let bottle = f.method == .bottle || (f.method == .unknown && f.amountMl != nil)
            return bottle && !f.isDreamFeed && !f.isDueNow
        }
        let stale = delivered.compactMap { item -> String? in
            if let itemBaby = item.babyId?.lowercased() {
                guard let targetBaby, itemBaby == targetBaby else { return nil }
            }
            guard let key = item.prediction, !key.isEmpty else { return item.id }
            if Self.isSkipped(key: key, skipped: skipped) { return item.id }
            return Self.matchFeed(key: key, in: activeBottles) == nil ? item.id : nil
        }
        if !stale.isEmpty { center.removeDelivered(stale) }
    }

    /// Removes every delivered `PREPARE_BOTTLE` banner across all babies (e.g. on Free downgrade).
    func removeAllDelivered() async {
        let ids = await center.deliveredPrepareIDs().map(\.id)
        if !ids.isEmpty { center.removeDelivered(ids) }
    }

    /// Returns distinct lowercased `babyId`s (excluding `currentBabyID`) that currently have delivered `PREPARE_BOTTLE` banners.
    func otherDeliveredBabyIDs(excluding currentBabyID: String?) async -> [String] {
        let current = currentBabyID?.lowercased()
        var seen: Set<String> = []
        var out: [String] = []
        for item in await center.deliveredPrepareIDs() {
            guard let raw = item.babyId?.lowercased(), !raw.isEmpty, raw != current, !seen.contains(raw) else { continue }
            seen.insert(raw)
            out.append(raw)
        }
        return out
    }

    /// Reconciles delivered `PREPARE_BOTTLE` banners across all affected babies. On Free, clears every banner across every baby.
    /// When `pullOtherBabies` is true (foreground `.active`), pulls fresh state only for non-current babies that actually have
    /// delivered banners sitting in Notification Center so stale Lock Screen alerts clear even after Low Power Mode.
    func reconcileAllDelivered(
        store: AppStore,
        isFree: Bool,
        namedBabyIDs: [String] = [],
        pullOtherBabies: Bool = false
    ) async {
        guard store.signedIn else { return }
        if isFree {
            await removeAllDelivered()
            return
        }
        let currentFeeds = store.feedPredictions
        let currentSkipped = store.skippedPrepareKeys(forBaby: store.currentBabyID, feeds: currentFeeds)
        await reconcileDelivered(activeFeeds: currentFeeds, babyID: store.currentBabyID, skipped: currentSkipped)

        let deliveredOthers = await otherDeliveredBabyIDs(excluding: store.currentBabyID)
        let deliveredSet = Set(deliveredOthers)
        var toReconcile: [String] = []
        var seen: Set<String> = []
        for raw in namedBabyIDs + deliveredOthers {
            let id = raw.lowercased()
            guard !id.isEmpty, id != store.currentBabyID, !seen.contains(id) else { continue }
            seen.insert(id)
            toReconcile.append(id)
        }
        for id in toReconcile {
            if pullOtherBabies && deliveredSet.contains(id) {
                _ = await store.pullOther(id)
            }
            if let otherFeeds = store.feedPredictions(forBaby: id) {
                let otherSkipped = store.skippedPrepareKeys(forBaby: id, feeds: otherFeeds)
                await reconcileDelivered(activeFeeds: otherFeeds, babyID: id, skipped: otherSkipped)
            }
        }
    }

    /// Handles any `PREPARE_BOTTLE` notification action (`PREP_LOG_NOW`, `PREP_SKIP`, `PREP_SNOOZE`),
    /// coordinating server-synced decisions, kill-switch/Free guards, flush verification, and async local fallback.
    func handleAction(
        _ id: String,
        content: UNNotificationContent,
        store: AppStore,
        shouldUseServer: Bool,
        isFree: Bool = false,
        serverEnabled: Bool? = nil,
        reschedule: @MainActor () -> Void = {}
    ) async {
        guard store.signedIn else { return }
        if id == PrepareCategory.snooze {
            guard !isFree else { return }
            let userInfo = content.userInfo
            guard let key = userInfo["prediction"] as? String else { return }
            let hasServerDecision = (userInfo["decisionId"] as? String).map { !$0.isEmpty } ?? false
            let killSwitchOff = (serverEnabled == false)
            let useServer = !killSwitchOff && (shouldUseServer || (hasServerDecision && !store.planNotRefreshed))
            if useServer {
                guard await store.switchToAlertBabyIfNeeded(userInfo) else { return }
                let decision = store.logPrepareDecision(choice: "ten_more", key: key, userInfo: userInfo)
                await store.flush()
                if !store.hasPendingOp(forEventID: decision.id) {
                    reschedule()
                    return
                }
            }
            await snooze(content, now: store.now)
            return
        }
        _ = await store.handlePrepareAction(id, userInfo: content.userInfo)
        reschedule()
        await store.flush()
    }

    /// Signed out, or server pushes active: none.
    func clear() {
        generation += 1
        let gen = generation
        center.pendingIDs { [weak self] ids in
            guard let self, gen == self.generation else { return }
            self.center.remove(ids.filter { $0.hasPrefix(Self.prefix) })
        }
    }
}

/// Syncs per-caregiver feed prep preferences between `AccountDTO` and local `LogPrefs`, including one-time v1.1.3→v1.1.4 migration
/// and serialized/coalesced user edits with rollback on failure.
@MainActor
final class FeedPrepSync {
    private var migratedMemberIDs: Set<String> = []
    private var inFlight = false
    private var pendingSave: (enabled: Bool?, leadMin: Int?)?
    private var baseline: (enabled: Bool, leadMin: Int)?
    private var waiters: [CheckedContinuation<Bool, Never>] = []

    /// True while a user-initiated save burst is in flight.
    var isSaving: Bool { inFlight }

    /// Reset on sign-out so the next account can migrate cleanly if needed.
    func reset() {
        migratedMemberIDs = []
        pendingSave = nil
        baseline = nil
    }

    /// Clears a failed migration attempt so the next online account load retries.
    func clearMigrationAttempt(for memberID: String) { migratedMemberIDs.remove(memberID) }

    /// Applies non-nil server values synchronously to `prefs`. Returns `leadMin` to upload once when server is unset (`nil`)
    /// and local reminders are enabled (not yet migrated for this member), else `nil`.
    /// Skips overwriting `prefs` while a newer coalesced local edit is queued behind an in-flight save.
    func reconcileLocal(with account: AccountDTO, prefs: LogPrefs) -> Int? {
        if let serverEnabled = account.member.feedPrepEnabled {
            if pendingSave == nil {
                prefs.prepareReminders = serverEnabled
                if let lead = account.member.feedPrepLeadMin, PrepareReminders.leadOptions.contains(lead) {
                    prefs.prepareLead = lead
                }
            }
            return nil
        }
        guard !inFlight, prefs.prepareReminders, !migratedMemberIDs.contains(account.member.id) else { return nil }
        migratedMemberIDs.insert(account.member.id)
        return prefs.prepareLead
    }

    /// Reconciles `account` with local `prefs` and performs the one-time upload when unset + locally enabled.
    /// Returns `true` when an upload succeeded.
    @discardableResult
    func syncAccount(_ account: AccountDTO, prefs: LogPrefs, upload: @MainActor (Bool, Int) async -> Bool) async -> Bool {
        guard let lead = reconcileLocal(with: account, prefs: prefs) else { return false }
        let ok = await upload(true, lead)
        if !ok { clearMigrationAttempt(for: account.member.id) }
        return ok
    }

    /// Persists a user change to `enabled` / `leadMin` optimistically into `prefs` and serially to the server.
    /// Rapid concurrent edits coalesce into one follow-up request without reordering; on failure, `prefs` rolls back
    /// to the last committed server baseline so UI and local prefs never diverge.
    @discardableResult
    func save(
        enabled: Bool? = nil,
        leadMin: Int? = nil,
        prefs: LogPrefs,
        send: @escaping @MainActor (Bool?, Int?) async -> Bool
    ) async -> Bool {
        guard enabled != nil || leadMin != nil else { return true }
        if !inFlight {
            baseline = (prefs.prepareReminders, prefs.prepareLead)
        }
        if let enabled { prefs.prepareReminders = enabled }
        if let leadMin { prefs.prepareLead = leadMin }

        if inFlight {
            let prev = pendingSave
            pendingSave = (enabled: enabled ?? prev?.enabled, leadMin: leadMin ?? prev?.leadMin)
            return await withCheckedContinuation { waiters.append($0) }
        }

        inFlight = true
        var current: (enabled: Bool?, leadMin: Int?) = (enabled, leadMin)
        var lastOK = true
        while true {
            let ok = await send(current.enabled, current.leadMin)
            lastOK = ok
            if ok {
                let committedEnabled = current.enabled ?? baseline?.enabled ?? prefs.prepareReminders
                let committedLead = current.leadMin ?? baseline?.leadMin ?? prefs.prepareLead
                baseline = (committedEnabled, committedLead)
            }
            if let next = pendingSave {
                pendingSave = nil
                current = next
                continue
            }
            if !ok, let base = baseline {
                prefs.prepareReminders = base.enabled
                prefs.prepareLead = base.leadMin
            }
            break
        }
        inFlight = false
        baseline = nil
        let pendingWaiters = waiters
        waiters = []
        for w in pendingWaiters { w.resume(returning: lastOK) }
        return lastOK
    }
}

extension AppStore {
    /// Logs a shared `EventKind.decision` event for a `PREPARE_BOTTLE` notification action (`skip` or `ten_more`).
    @discardableResult
    func logPrepareDecision(choice: String, key: String, userInfo: [AnyHashable: Any]) -> EventDTO {
        var payload: [String: JSONValue] = [
            "choice": .string(choice),
            "category": .string(PrepareCategory.id),
            "prediction": .string(key),
        ]
        if let promptId = PrepareReminders.promptID(userInfo: userInfo, predictionKey: key) {
            payload["promptId"] = .string(promptId)
        }
        return log(EventKind.decision, payload: payload)
    }

    /// Ensures the alert's `babyId` (when present) is the current baby before writing. Returns `false` if the baby could not be shown.
    func switchToAlertBabyIfNeeded(_ userInfo: [AnyHashable: Any]) async -> Bool {
        if let b = userInfo["babyId"] as? String, b.lowercased() != currentBabyID {
            await openBaby(fromAlert: userInfo)
            return b.lowercased() == currentBabyID
        }
        return true
    }

    /// Predicted feeds for baby `id` from its cached plan and events. Returns `nil` if that baby has no cached plan.
    func feedPredictions(forBaby id: String) -> [FeedPrediction]? {
        let lower = id.lowercased()
        if lower == currentBabyID { return feedPredictions }
        guard let p = plan(ofBaby: lower) else { return nil }
        let evs = events(ofBaby: lower)
        let h = HomeModel.make(events: evs, plan: p, now: now, calendar: calendar)
        let b = babies.first { $0.id == lower }
        return FeedPrediction.list(plan: p, events: evs, home: h, now: now, dreamFeedOn: b?.dreamFeed == .open,
                                   unit: volumeUnit, feedingTypes: b?.feedingTypes ?? [])
    }

    /// All skipped feed-prep prediction keys for baby `id`: baby-scoped local skips plus synced family-wide `feed_prep` skip decisions.
    func skippedPrepareKeys(forBaby id: String? = nil, feeds: [FeedPrediction]? = nil) -> Set<String> {
        let target = id?.lowercased() ?? currentBabyID
        let evs = target.map { events(ofBaby: $0) } ?? events
        let fs = feeds ?? (target.flatMap { feedPredictions(forBaby: $0) } ?? feedPredictions)
        return PrepareReminders.skippedKeys(events: evs, localSkipped: prefs.skippedPrepares(forBaby: target), feeds: fs)
    }

    /// A prepare alert's button. Log it now logs the bottle now (as Log it does: the amount to offer, Undo) and returns it; Skip this feed
    /// remembers the feed locally (scoped by baby) and writes a shared `decision` event so the server cancels everyone's alert (the prediction stays on the ring).
    /// Nil when no bottle was logged.
    @discardableResult
    func handlePrepareAction(_ id: String, userInfo: [AnyHashable: Any]) async -> EventDTO? {
        guard signedIn, let key = userInfo["prediction"] as? String else { return nil }
        switch id {
        case PrepareCategory.skip:
            guard await switchToAlertBabyIfNeeded(userInfo) else { return nil }
            let targetBaby = (userInfo["babyId"] as? String) ?? currentBabyID
            prefs.skipPrepare(key, babyID: targetBaby)
            _ = logPrepareDecision(choice: "skip", key: key, userInfo: userInfo)
            return nil
        case PrepareCategory.logNow:
            // another baby's alert: that baby, and nothing for the one on screen if it cannot be shown
            guard await switchToAlertBabyIfNeeded(userInfo) else { return nil }
            await refresh(timeout: 5)
            guard signedIn, let p = PrepareReminders.matchFeed(key: key, in: feedPredictions) else { return nil }
            return logPredicted(p)
        default:
            return nil
        }
    }
}
