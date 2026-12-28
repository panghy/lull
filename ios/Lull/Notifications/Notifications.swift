import UIKit
@preconcurrency import UserNotifications

enum NudgeCategory {
    static let putDown = "PUT_DOWN"
    static let wake = "WAKE"
    static let dreamFeed = "DREAM_FEED"
}

enum NotificationSetup {
    static func categories(baby: BabyRef = .they) -> Set<UNNotificationCategory> {
        func a(_ id: String, _ title: String) -> UNNotificationAction { UNNotificationAction(identifier: id, title: title, options: []) }
        return [
            UNNotificationCategory(identifier: NudgeCategory.wake,
                                   actions: [a("WAKING_NOW", "Wake now"), a("TEN_MORE", "10 more minutes"), a("LET_SLEEP", "Let \(baby.object) sleep")],
                                   intentIdentifiers: [], options: []),
            UNNotificationCategory(identifier: NudgeCategory.putDown,
                                   actions: [a("PUTTING_DOWN", "Putting down"), a("TEN_MORE", "10 more minutes"), a("NOT_TIRED", "Not tired")],
                                   intentIdentifiers: [], options: []),
            UNNotificationCategory(identifier: NudgeCategory.dreamFeed,
                                   actions: [a("FEEDING", "Feeding"), a("SKIP", "Skip")],
                                   intentIdentifiers: [], options: []),
            PrepareCategory.category,
        ]
    }

    static func register(baby: BabyRef = .they) { UNUserNotificationCenter.current().setNotificationCategories(categories(baby: baby)) }

    static func requestPermission() async -> Bool {
        (try? await UNUserNotificationCenter.current()
            .requestAuthorization(options: [.alert, .sound, .badge])) ?? false
    }
}

/// The parts of `UNUserNotificationCenter` the backup nudges use, so tests can supply a fake.
protocol NudgeCenter: AnyObject {
    /// Calls back later on the main actor, like the real center.
    func pendingIDs(_ completion: @escaping @MainActor ([String]) -> Void)
    func remove(_ ids: [String])
    func add(_ r: UNNotificationRequest)
    /// Awaits commit to Notification Center so background notification action handlers never race suspension.
    func addAsync(_ r: UNNotificationRequest) async
    /// Delivered `PREPARE_BOTTLE` banners currently showing in Notification Center.
    func deliveredPrepareIDs() async -> [(id: String, babyId: String?, prediction: String?)]
    /// Removes delivered notifications by identifier.
    func removeDelivered(_ ids: [String])
}

extension NudgeCenter {
    func addAsync(_ r: UNNotificationRequest) async { add(r) }
    func deliveredPrepareIDs() async -> [(id: String, babyId: String?, prediction: String?)] { [] }
    func removeDelivered(_ ids: [String]) {}
}

final class SystemNudgeCenter: NudgeCenter {
    let center = UNUserNotificationCenter.current()
    func pendingIDs(_ completion: @escaping @MainActor ([String]) -> Void) {
        center.getPendingNotificationRequests { reqs in
            let ids = reqs.map(\.identifier)
            Task { @MainActor in completion(ids) }
        }
    }
    func remove(_ ids: [String]) { center.removePendingNotificationRequests(withIdentifiers: ids) }
    func add(_ r: UNNotificationRequest) { center.add(r) }
    func addAsync(_ r: UNNotificationRequest) async { try? await center.add(r) }
    func deliveredPrepareIDs() async -> [(id: String, babyId: String?, prediction: String?)] {
        let delivered = await center.deliveredNotifications()
        return delivered.compactMap { n in
            let req = n.request
            guard req.content.categoryIdentifier == PrepareCategory.id else { return nil }
            let info = req.content.userInfo
            return (id: req.identifier, babyId: info["babyId"] as? String, prediction: info["prediction"] as? String)
        }
    }
    func removeDelivered(_ ids: [String]) {
        guard !ids.isEmpty else { return }
        center.removeDeliveredNotifications(withIdentifiers: ids)
    }
}

/// Offline backup. The server's push is the main path; these exist for when the last sync failed.
final class LocalNudges {
    static let prefix = "local."
    let center: NudgeCenter
    var calendar = Calendar.current
    /// How the alerts refer to the baby: him, her or them.
    var baby: () -> BabyRef = { .they }
    /// The baby the alerts are about: its id goes in each alert, so a tap or a button acts for it.
    var babyID: () -> String? = { nil }
    /// With 2 or more babies the title leads with the name, as the server's alerts do ("Mia: Wake her by 1:40").
    var severalBabies: () -> Bool = { false }
    /// Ids this object added and has not removed since. Removed by id, so nothing depends on the async read.
    private var scheduledIDs: Set<String> = []
    /// Bumped by every schedule and clear. A slower callback from an older call does nothing.
    private var generation = 0

    init(center: NudgeCenter = SystemNudgeCenter()) { self.center = center }

    struct Point: Equatable {
        var id: String
        var date: Date
        var title: String
        var body: String
        var category: String
        /// "act" points are time-sensitive.
        var act: Bool
    }

    func points(plan: PlanDTO, now: Date) -> [Point] { points(plan: plan, events: [], now: now) }

    /// Points from the plan, minus the ones the logged events have made moot: no "put him down" once the row's put-down is met
    /// (`putDownMet`, the server's rule), and no wake nudges for a row whose sleep has ended.
    /// `dreamFeeds`: the dream feeds still predicted (`AppStore.dreamFeedIDs`); a dream feed row not among them (fed, or the switch is
    /// off) has no Dream feed window nudge. Nil: not known, every dream feed row has one.
    func points(plan: PlanDTO, events: [EventDTO], now: Date, dreamFeeds: Set<String>? = nil) -> [Point] {
        let rows = plan.rows.sorted { $0.likely < $1.likely }
        let sleeps = events.filter { $0.type == EventKind.sleep && !$0.deleted }
        var slept: [String: EventDTO] = [:]
        for s in sleeps {
            guard let r = HomeModel.row(for: s, rows: rows) else { continue }
            // A short or far-off sleep that has ended is not this row's nap: its nudges stay.
            if let end = s.end, !PlanShift.isNap(start: s.start, end: end, row: r) { continue }
            if let prev = slept[r.id], prev.start > s.start { continue }
            slept[r.id] = s
        }
        var out: [Point] = []
        let b = baby(), several = severalBabies()
        let who = several ? b.object : b.alertWho, whoIs = several ? b.Is : b.alertIs
        func title(_ t: String) -> String { several ? "\(b.alertName ?? "Baby"): \(t)" : t }
        for row in rows {
            let g = row.gradient
            switch row.kind {
            case PlanKind.dreamFeed:
                if let dreamFeeds, !dreamFeeds.contains(row.id) { continue }
                out.append(Point(id: "\(row.id).dream", date: row.likely, title: title("Dream feed window"), body: "Time for the dream feed?", category: NudgeCategory.dreamFeed, act: false))
            default:
                let sleep = slept[row.id]
                if let d = g?.mustDownBy, !Self.putDownMet(row: row, rows: rows, sleeps: sleeps, downBy: d) { out.append(Point(id: "\(row.id).down", date: d, title: title("Put \(who) down now"), body: "\(whoIs) past the ideal window.", category: NudgeCategory.putDown, act: true)) }
                if sleep?.end != nil { continue }
                if let d = g?.shouldWakeBy { out.append(Point(id: "\(row.id).should", date: d, title: title("Wake \(who) by \(Fmt.time(d, calendar: calendar))"), body: "This protects the next nap and bedtime.", category: NudgeCategory.wake, act: false)) }
                if let d = g?.mustWakeBy { out.append(Point(id: "\(row.id).must", date: d, title: title("Wake \(who) now"), body: "Lights up, sleep sack off, diaper, talk.", category: NudgeCategory.wake, act: true)) }
            }
        }
        return out.filter { $0.date > now }.sorted { $0.date < $1.date }
    }

    /// The put-down nudge is moot, by the server's rule (#188 `planPoints` and `sleepSatisfiesPutDown`; it is time-sensitive): the
    /// planner tied the row to a sleep, or a sleep of this row is open, or ran 20 min or more until the down-by, or (a nap) began
    /// after the cue (`OverdueSleep.had`). A catnap before bedtime or a false start keeps it.
    static func putDownMet(row: PlanRow, rows: [PlanRow], sleeps: [EventDTO], downBy: Date) -> Bool {
        row.sleepEventId != nil || sleeps.contains { OverdueSleep.had($0, row: row, rows: rows, downBy: downBy) }
    }

    func requests(plan: PlanDTO, events: [EventDTO], now: Date, dreamFeeds: Set<String>? = nil) -> [UNNotificationRequest] {
        var out: [UNNotificationRequest] = []
        for p in points(plan: plan, events: events, now: now, dreamFeeds: dreamFeeds).prefix(30) {
            let c = UNMutableNotificationContent()
            c.title = p.title; c.body = p.body; c.categoryIdentifier = p.category
            c.threadIdentifier = "lull"
            if let id = babyID() { c.userInfo = ["babyId": id] }
            // "act" points (must put down, must wake) are time-sensitive; should wake and dream feed stay .active.
            c.interruptionLevel = p.act ? .timeSensitive : .active
            c.sound = .default
            let comps = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: p.date)
            let trigger = UNCalendarNotificationTrigger(dateMatching: comps, repeats: false)
            out.append(UNNotificationRequest(identifier: Self.prefix + p.id, content: c, trigger: trigger))
        }
        return out
    }

    /// Replaces the pending backup nudges. The old ones are removed before the new ones are added.
    func schedule(plan: PlanDTO, events: [EventDTO], now: Date = Date(), dreamFeeds: Set<String>? = nil) {
        generation += 1
        let gen = generation
        let reqs = requests(plan: plan, events: events, now: now, dreamFeeds: dreamFeeds)
        center.pendingIDs { [weak self] ids in
            guard let self, gen == self.generation else { return }
            let stale = Set(ids.filter { $0.hasPrefix(Self.prefix) }).union(self.scheduledIDs)
            self.center.remove(Array(stale))
            for r in reqs { self.center.add(r) }
            self.scheduledIDs = Set(reqs.map(\.identifier))
        }
    }

    func clear() {
        generation += 1
        let gen = generation
        center.remove(Array(scheduledIDs))
        scheduledIDs = []
        center.pendingIDs { [weak self] ids in
            guard let self, gen == self.generation else { return }
            self.center.remove(ids.filter { $0.hasPrefix(Self.prefix) })
        }
    }
}

/// Sends the APNs token to the server, and again after a failure until it succeeds.
final class DeviceRegistrar {
    let api: APIClient
    private let defaults: UserDefaults?
    private static let registeredKey = "device.apnsRegistered"
    private(set) var token: String?
    private var build = "0"
    private(set) var registered = false
    /// Persisted across cold launches so background wakes know APNs is already registered (cleared on `reset()`).
    private(set) var persistedRegistered = false
    /// True once APNs registration succeeded in this session or a previous launch of this signed-in session.
    var isAPNsRegistered: Bool { registered || persistedRegistered }
    /// The tool manifest reached the server (with a push token or alone).
    private(set) var manifestSent = false
    private let bundleBuild: String
    private var inFlight = false
    /// Bumped by `reset()`: an answer to a request from the old session is ignored.
    private var generation = 0
    /// Called when the server answers 401 to a registration of the current session.
    var onUnauthorized: (() -> Void)?
    /// Called when `registered` transitions from `false` to `true` (APNs token reached the server).
    var onRegistered: (() -> Void)?

    init(api: APIClient, build: String? = nil, defaults: UserDefaults? = nil) {
        self.api = api
        self.defaults = defaults
        bundleBuild = build ?? Self.bundleBuild()
        self.build = bundleBuild
        persistedRegistered = defaults?.bool(forKey: Self.registeredKey) ?? false
    }

    /// "1.0 (42)": the version and the build number, as the server stores `appBuild`.
    static func bundleBuild() -> String {
        let info = Bundle.main.infoDictionary
        return "\(info?["CFBundleShortVersionString"] as? String ?? "0") (\(info?["CFBundleVersion"] as? String ?? "0"))"
    }

    /// "1.1": the marketing version (`CFBundleShortVersionString`), or nil when absent or blank.
    static func bundleShortVersion() -> String? {
        guard let v = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String else { return nil }
        let trimmed = v.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// Tells the server which tools this build can run, before any push token exists. Once per account;
    /// call it again after a failure or when the app becomes active.
    func registerManifest() async {
        guard !manifestSent, !manifestInFlight else { return }
        manifestInFlight = true
        defer { manifestInFlight = false }
        let gen = generation
        do { try await api.registerDevice(DeviceInfo(appBuild: build)); if gen == generation { manifestSent = true } }
        catch let e as APIError where e == .unauthorized { if gen == generation { onUnauthorized?() } }
        catch {}
    }
    private var manifestInFlight = false
    /// The server says it has no tool list for this phone (409 `tools_missing`): send it again, even if it went once.
    func resendManifest() async { manifestSent = false; await registerManifest() }

    func register(token: String, build: String) async {
        self.token = token; self.build = build; registered = false
        await attempt()
    }

    /// Call after a successful sync or when the app becomes active.
    func retryIfNeeded() async {
        guard !registered, token != nil else { return }
        await attempt()
    }

    /// After sign-out: the next account must register again.
    func reset() {
        registered = false; persistedRegistered = false; manifestSent = false; token = nil; generation += 1
        defaults?.removeObject(forKey: Self.registeredKey)
    }

    private func attempt() async {
        guard let token, !inFlight else { return }
        inFlight = true
        defer { inFlight = false }
        let gen = generation
        do {
            try await api.registerDevice(DeviceInfo(apnsToken: token, appBuild: build))
            if gen == generation {
                let wasRegistered = registered
                registered = true
                persistedRegistered = true
                defaults?.set(true, forKey: Self.registeredKey)
                manifestSent = true
                if !wasRegistered { onRegistered?() }
            }
        }
        catch let e as APIError where e == .unauthorized { if gen == generation { onUnauthorized?() } }
        catch {}
    }
}

final class AppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        NotificationSetup.register(baby: AppEnvironment.shared.store.ref)
        UNUserNotificationCenter.current().delegate = self
        return true
    }

    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        AppEnvironment.shared.registerPush(token: deviceToken)
    }

    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {}

    /// A push while the app runs (for example the other parent logged something, the silent 'sync' push): pull so Home and the Ask tab
    /// are current. The app does not poll: this, the launch, the foreground and its own writes are what bring the other phone's changes.
    func application(_ application: UIApplication, didReceiveRemoteNotification userInfo: [AnyHashable: Any]) async -> UIBackgroundFetchResult {
        let env = AppEnvironment.shared
        env.session.reloadIfNeeded()
        guard env.session.token != nil else { return .noData }
        // a silent sync push names the babies that changed (and whether the list did); any other push pulls the baby on screen
        let ok = await env.store.handleSyncPush(userInfo)
        // LUL-187: best-effort removal of delivered bottle-prep banners once another caregiver logged or skipped the feed.
        if ok { await env.reconcileDeliveredPrepareReminders(userInfo: userInfo) }
        // after a push-to-start (`liveActivityReconcile`), or any pull: the cards, and their new tokens to the server. A failed pull
        // only sends the tokens: a stale cache must not end a card.
        if ok { await env.liveActivities.reconcile() } else { await env.liveActivities.uploadPending() }
        // flush the widgets now (a debounced publish would lose the race with iOS suspending the app), but only after a real pull: a failed
        // one must not stamp a stale cache with a fresh updatedAt
        if ok { env.widgets.publishNow() }
        // the Watch face, rebuilt from the cache the pull just filled: the push's userInfo is never forwarded to the Watch
        if ok, env.session.token != nil { env.watchBridge.publishComplication() }
        return ok ? .newData : .failed
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let id = response.actionIdentifier
        // The decision a nudge is about is on Home: a tap on the banner or a button opens Home, whatever tab was showing.
        if NotificationRouting.opensHome(actionID: id) { await MainActor.run { NotificationCenter.default.post(name: NotificationRouting.openHome, object: nil) } }
        // A tap on the banner shows the baby the alert is about (`babyId`); a button acts for it (`handleNotificationAction`).
        if id == UNNotificationDefaultActionIdentifier {
            AppEnvironment.shared.session.reloadIfNeeded()
            await AppEnvironment.shared.store.openBaby(fromAlert: response.notification.request.content.userInfo)
        }
        guard id != UNNotificationDefaultActionIdentifier, id != UNNotificationDismissActionIdentifier else { return }
        let env = AppEnvironment.shared
        env.session.reloadIfNeeded()
        let content = response.notification.request.content
        if content.categoryIdentifier == PrepareCategory.id {
            await env.handlePrepareAction(id, content: content)
            env.widgets.publishNow()
            return
        }
        await env.store.handleNotificationAction(id, category: content.categoryIdentifier, userInfo: content.userInfo)
        await env.store.flush()
        env.widgets.publishNow()
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        // An alert push while the app is open does not reach didReceiveRemoteNotification unless it carries
        // content-available, so pull here too (refresh() shares one request between callers).
        let env = AppEnvironment.shared
        env.session.reloadIfNeeded()
        if env.session.token != nil { Task { await env.store.refresh(timeout: 20) } }
        return [.banner, .sound, .list]
    }
}
