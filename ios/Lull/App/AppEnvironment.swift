import Foundation
import SwiftData
import UIKit
@preconcurrency import UserNotifications

/// Builds the store once for the whole process, so notification buttons can use it before any view exists.
@MainActor
final class AppEnvironment {
    static let shared = AppEnvironment()

    let container: ModelContainer
    let store: AppStore
    let session: SessionStore
    let api: APIClient
    let isMock: Bool
    let nudges = LocalNudges()
    /// "Remind me to prepare bottles": server-synced pushes when online & registered, local backup otherwise.
    let prepare = PrepareReminders()
    /// Per-caregiver feed prep preference sync & one-time v1.1.3→v1.1.4 migration.
    let feedPrepSync = FeedPrepSync()
    let registrar: DeviceRegistrar
    /// "Connect with OpenRouter". The mock build answers by itself: there is no OpenRouter to sign in to.
    let connector: OpenRouterConnector
    /// Members, invites and the one-time "joined" notice.
    let family: FamilyModel
    /// Joining a family from an invite link or a scanned code.
    let join: JoinModel
    /// StoreKit 2 purchases, restores, `Transaction.updates`, and authoritative server entitlement status.
    let billing: BillingManager
    /// The Lock Screen, Dynamic Island and Watch cards (one per baby), their tokens and their buttons.
    let liveActivities: LiveActivityManager
    /// The Home Screen and Lock Screen widgets' snapshot in the App Group.
    let widgets: WidgetSnapshotPublisher
    /// The paired Apple Watch: its one-time token handoff, quiet hints and sign-out (LUL-6).
    let watchBridge: PhoneWatchBridge
    /// The calm App Store rating prompt (LUL-8).
    let ratingPrompt: RatingPromptCoordinator
    /// The "Turn on reminders" hint on Home (LUL-108): what this phone remembers about it, and its two buttons.
    let remindersHint: RemindersHintModel
    /// StoreKit's review prompt may be asked: never against the mock server or in a test run.
    let allowsSystemReview: Bool
    /// A UI test asked for no animations (LULL_UITEST_NO_ANIM, debug builds on the mock server only).
    let uiTestNoAnimations: Bool

    private init() {
        // Test switches (LULL_MOCK, LULL_NOW, ...) are read in debug builds only.
        #if DEBUG
        let env = ProcessInfo.processInfo.environment
        #else
        let env: [String: String] = [:]
        #endif
        // The mock server exists only in debug builds: a release build always talks to lull.family.
        #if DEBUG
        isMock = env["LULL_MOCK"] == "1"
        // LULL_UITEST_NO_ANIM=1 (LUL-84): no animation, UIKit's here and SwiftUI's at the root (LullApp)
        uiTestNoAnimations = UITestSwitches.animationsOff(env, isMock: isMock)
        if uiTestNoAnimations { UIView.setAnimationsEnabled(false) }
        #else
        isMock = false
        uiTestNoAnimations = false
        #endif
        session = SessionStore(useKeychain: !isMock)
        let underTest = env["XCTestConfigurationFilePath"] != nil
        try? FileManager.default.createDirectory(at: .applicationSupportDirectory, withIntermediateDirectories: true)
        container = LullSchema.openOrFallback(inMemory: isMock || underTest).0

        var clock: () -> Date = { Date() }
        if let fixed = env["LULL_NOW"] {
            let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd'T'HH:mm"; f.locale = Locale(identifier: "en_US_POSIX")
            if let base = f.date(from: fixed) {
                // LULL_SCREENSHOT=1: the clock stands still, so every screenshot run draws the same minute and the same ring
                if env["LULL_SCREENSHOT"] == "1" {
                    clock = { base }
                } else {
                    let up = ProcessInfo.processInfo.systemUptime
                    clock = { base.addingTimeInterval(ProcessInfo.processInfo.systemUptime - up) }
                }
            }
        }
        if isMock {
            // LULL_ONBOARDING=1: a new, signed-out account with no key, no events and no plan (the first-run flow).
            let firstRun = env["LULL_ONBOARDING"] == "1"
            if !firstRun { session.token = "mock-token" }
            let questionPreset = env["LULL_QUESTION"].flatMap(MockAPIClient.QuestionPreset.init(rawValue:))
            let mock = MockAPIClient(clock: clock, seed: env["LULL_SEED"] != "0" && !firstRun, decision: env["LULL_DECISION"] == "1" || env["LULL_DECISION"] == "putdown",
                                     question: questionPreset != nil, offline: env["LULL_OFFLINE"] == "1", hasKey: !firstRun,
                                     lastNight: env["LULL_LAST_NIGHT"] == "1", planNight: env["LULL_PLAN_NIGHT"])
            mock.questionPreset = questionPreset
            // LULL_MISSING_ROUTES=settings,onboarding,plan,chat: the proposed routes answer 404, like the server today.
            // LULL_SLOW_PULL=<seconds>: every pull takes that long (the planning light shows while it runs).
            if let d = Double(env["LULL_SLOW_PULL"] ?? "") { mock.onSnapshot = { try? await Task.sleep(for: .seconds(d)) } }
            // LULL_SLOW_WRITE=<seconds>: every write takes that long (its plan too: the sleep buttons stay locked meanwhile, up to 15 s).
            if let d = Double(env["LULL_SLOW_WRITE"] ?? "") { mock.onPut = { try? await Task.sleep(for: .seconds(d)) } }
            mock.decisionIsPutDown = env["LULL_DECISION"] == "putdown"
            mock.missingRoutes = Set((env["LULL_MISSING_ROUTES"] ?? "").split(separator: ",").map(String.init))
            // LULL_PLAN_NOTE=text: the plan is flagged with that note (the planner's `plan.status == "flagged"`).
            mock.planFlaggedNote = env["LULL_PLAN_NOTE"]
            // LULL_UNLOGGED_SLEEP=1: the plan carries `likelyUnloggedSleep`, the last wake 5 h 30 min before the mock clock (LUL-110).
            // The seeded naps since that wake go too: a sleep logged after it would hide the line (Home hides it once one is logged).
            // One nap ends at the wake, so the log, the ring's "Awake for" and `lastWakeAt` all say the same time.
            if env["LULL_UNLOGGED_SLEEP"] == "1" {
                let t = mock.clock().addingTimeInterval(-5.5 * 3600)
                mock.planUnloggedSleepSince = t; mock.dropSleeps(endingAfter: t); mock.logWake(at: t)
            }
            // LULL_FAIL_MODEL_SAVE=1: the first PATCH /settings fails (no connection), the second works.
            if env["LULL_FAIL_MODEL_SAVE"] == "1" { mock.failOnce["settingsUpdate"] = .offline }
            // LULL_BABY=1: an account with a baby that has no pronoun yet (Home asks once).
            if env["LULL_BABY"] == "1" { mock.baby = BabyDTO(id: mock.baby.id, name: "Mika", birthDate: "2026-09-16", dueDate: nil, feedingTypes: ["breast"]) }
            // LULL_BABIES=2: a family with two babies, Theo (the seeded day) and Mia (awake, her own day); =4: also Ava and Leo (the limit).
            if env["LULL_BABIES"] == "2" || env["LULL_BABIES"] == "4" {
                mock.baby = BabyDTO(id: mock.baby.id, name: "Theo", birthDate: "2026-05-12", dueDate: nil, feedingTypes: ["breast", "formula"], pronoun: "he")
                mock.addBaby(BabyDTO(id: MockAPIClient.secondBabyID, name: "Mia", birthDate: "2026-02-14", dueDate: "2026-03-08", feedingTypes: ["formula", "solids"], pronoun: "she"),
                             awakeDay: true)
                if env["LULL_BABIES"] == "4" {
                    mock.addBaby(BabyDTO(id: "9b1d2c3e-0000-4000-8000-0000000000b3", name: "Ava", birthDate: "2026-11-17", dueDate: nil, feedingTypes: ["breast"], pronoun: "she"))
                    mock.addBaby(BabyDTO(id: "9b1d2c3e-0000-4000-8000-0000000000b4", name: "Leo", birthDate: "2025-12-01", dueDate: nil, feedingTypes: ["formula"], pronoun: "he"))
                }
            }
            // LULL_VOLUME_UNIT=oz: the family reads ounces (LUL-34).
            if let u = VolumeUnit.parse(env["LULL_VOLUME_UNIT"]) { mock.volumeUnit = u }
            // LULL_MAX_BABIES=n: the server sends its limit with the list
            if let n = env["LULL_MAX_BABIES"].flatMap(Int.init) { mock.serverMaxBabies = n }
            // LULL_FAMILY=sam: Sam is already a caregiver; =caregiver: this phone is a caregiver in Jordan's family; =sam-later: Sam joins
            // 4 seconds after launch (a sync push says so); =owners: Sam is a second owner.
            switch env["LULL_FAMILY"] {
            case "sam": mock.simulateJoin(name: "Sam")
            case "caregiver": mock.becomeCaregiver(owner: "Jordan")
            case "owners": mock.simulateJoin(name: "Sam"); Task { _ = try? await mock.makeOwner(memberID: mock.members[1].id) }
            default: break
            }
            // LULL_INVITE=Jordan:Theo,Mia: an invite (token "mocktoken") from Jordan's family, for this phone to join. LULL_HAS_DATA=0: this
            // phone's own family is empty (no leave question).
            if let inv = env["LULL_INVITE"] {
                let parts = inv.split(separator: ":", maxSplits: 1).map(String.init)
                mock.prepareInvite(token: "mocktoken", inviter: parts.first ?? "Jordan", babies: (parts.count > 1 ? parts[1] : "Theo").split(separator: ",").map(String.init))
            }
            if env["LULL_HAS_DATA"] == "0" || firstRun { mock.hasFamilyData = false }
            // LULL_CHAT_STREAM=1: the chat reply streams (dots, then words); =reset: words, a reset, then the words again; =slow: the dots
            // stay for 3 s; =drop: the connection drops after some words (the saved turn is pulled); =long: a reply several screens long;
            // =longtokens: that reply a word at a time (LUL-67, for measuring).
            // LULL_CHAT_REPLY: the mock's reply text (a short one, or paragraphs with blank lines between them)
            // LULL_CHAT_SUGGESTIONS=0: an older server, no suggested follow-ups
            if env["LULL_CHAT_SUGGESTIONS"] == "0" { mock.chatSuggestions = [] }
            // LULL_CHAT_FAIL=offline: the first chat send cannot reach the server; =model: the first turn fails on the server's side
            if env["LULL_CHAT_FAIL"] == "offline" { mock.failOnce["chat"] = .offline }
            if env["LULL_CHAT_FAIL"] == "model" { mock.chatModelFailOnce = true }
            // LULL_STATS_RESET=1: Stats as on a fresh install (Week, midnight to midnight)
            if env["LULL_STATS_RESET"] == "1" { for k in [StatsPrefs.rangeKey, StatsPrefs.boundaryKey] { UserDefaults.standard.removeObject(forKey: k) } }
            // LULL_COMING_UP_RESET=1: "Coming up" collapsed, as on a fresh install
            if env["LULL_COMING_UP_RESET"] == "1" { UserDefaults.standard.removeObject(forKey: ComingUp.storageKey) }
            if let reply = env["LULL_CHAT_REPLY"] { mock.chatReplyOverride = reply.replacingOccurrences(of: "\\n", with: "\n") }
            if let mode = env["LULL_CHAT_STREAM"] {
                let words = ["Today he ", "is on track. ", "His next nap is ", "planned near 3:45, ", "a little after his usual window."]
                // slow on purpose: a UI test needs seconds to look at each stage. LULL_CHAT_FIRST_TOKEN_MS and LULL_CHAT_STREAM_SPEED
                // (LUL-84) in UITestSwitches.streamTiming
                // (UITestSwitches is debug-only; a release build has no mock server, so nothing here runs in one)
                #if DEBUG
                let timing = UITestSwitches.streamTiming(mode: mode, env: env)
                mock.streamDelayMs = timing.delayMs
                mock.streamFirstDelayMs = timing.firstDelayMs
                #endif
                switch mode {
                case "reset": mock.streamScript = [.delta("Let me check the "), .delta("log first. "), .reset] + words.map { .delta($0) }
                case "drop": mock.streamScript = [.delta("Today he "), .delta("is on track. ")]; mock.streamEnd = .dropped
                case "long":
                    // a reply several screens long, a paragraph at a time, ending with a line to look for
                    let paragraphs = (1...30).map { "Paragraph \($0): his naps were steady today, so the plan keeps the next one near 3:45 and bedtime at 7:00.\n\n" }
                    let parts = paragraphs + ["That is the end of the reply."]
                    mock.streamScript = parts.map { .delta($0) }
                    // its waits (700 ms a paragraph, 1500 ms first) are set above, from the mode
                    mock.chatReplyOverride = parts.joined()
                case "longtokens":
                    // LUL-67 (measuring only): the same long reply a word at a time, as a model streams it, to time each token's redraw
                    let paragraphs = (1...30).map { "Paragraph \($0): his naps were steady today, so the plan keeps the next one near 3:45 and bedtime at 7:00.\n\n" }
                    let text = paragraphs.joined() + "That is the end of the reply."
                    mock.streamScript = text.split(separator: " ", omittingEmptySubsequences: false).enumerated().map { i, w in .delta(i == 0 ? String(w) : " " + w) }
                    mock.chatReplyOverride = text
                default: mock.streamScript = words.map { .delta($0) }
                }
            }
            // LULL_STALE_PLAN=1: the first pull works, the next two fail (503), and the server's plan is shifted until a re-plan works: Home's
            // plan goes stale (the line shows), and Try again (its pull works) asks for a new plan.
            // LULL_REPLAN_FAIL=1: the first re-plan (POST /plan) fails as a model timeout. LULL_REPLAN_DELAY=<seconds>: each re-plan takes that long.
            if env["LULL_STALE_PLAN"] == "1" { mock.markPlanShifted() }
            if env["LULL_REPLAN_FAIL"] == "1" { mock.failOnce["plan"] = .server(504, #"{"error":{"code":"model_timeout","message":"The model took too long."}}"#) }
            if let d = Double(env["LULL_REPLAN_DELAY"] ?? "") { mock.onPlan = { try? await Task.sleep(for: .seconds(d)) } }
            // LULL_UNNAMED=1: the first baby has no name (the server's name is optional).
            if env["LULL_UNNAMED"] == "1" { mock.baby.name = nil }
            // LULL_PARTNER=1: a second member, Sam, who logged one of the seeded feeds (with LULL_RING_FEEDS=1)
            if env["LULL_PARTNER"] == "1" { mock.addPartner() }
            // LUL-112: LULL_OPEN_SLEEP_BY=sam (Sam started the open sleep), LULL_OPEN_SLEEP_RACE=1 (another phone has one open on the server: a new
            // sleep is answered 409 open_sleep), LULL_AUTO_ENDED=1 (the latest ended sleep was closed by the server)
            mock.applyOpenSleepSwitches(env)
            // LULL_DEMO=day|replan: the App Store screenshot demo family (ScreenshotDemo); =replan also shows the authored re-plan line
            if let demo = env["LULL_DEMO"], demo == "day" || demo == "replan" { mock.useScreenshotDemo(replan: demo == "replan") }
            // LULL_TIER=free|byok|standard|pro|grace|transition|comped: configure mock entitlement state.
            switch env["LULL_TIER"] {
            case "free": mock.billingStatusValue = .free
            case "byok": mock.billingStatusValue = .sample(tier: .byok)
            case "standard": mock.billingStatusValue = .sample(tier: .standard)
            case "pro": mock.billingStatusValue = .sample(tier: .pro)
            case "grace": mock.billingStatusValue = .sample(tier: .standard, status: .gracePeriod, showBillingGraceBanner: true)
            case "transition":
                mock.billingStatusValue = .sample(tier: .standard, status: .transitionGrace, isPayer: false,
                                                  showTransitionGraceBanner: true, transitionGraceUntil: clock().addingTimeInterval(5 * 86_400))
            case "comped": mock.billingStatusValue = .sample(tier: .pro, isComplimentary: true)
            default:
                if firstRun { mock.billingStatusValue = .free }
            }
            api = mock
        } else {
            let s = session
            api = HTTPAPIClient(tokenProvider: { s.token }, deviceProvider: { DeviceIdentity.shared.name })
        }
        let registrarDefaults = (isMock || underTest) ? (UserDefaults(suiteName: "lull.mock.device.\(UUID().uuidString)") ?? .standard) : .standard
        registrar = DeviceRegistrar(api: api, defaults: registrarDefaults)
        if isMock {
            var c = OpenRouterConnector(webAuth: { url, _ in
                let state = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "state" }?.value ?? ""
                return URL(string: "https://lull.family/openrouter/callback?code=mock&state=\(state)")!
            })
            c.exchangeOverride = { _, _ in "sk-or-mock-connected" }
            connector = c
        } else {
            connector = .system
        }
        #if DEBUG
        let debugBuild = true
        #else
        let debugBuild = false
        #endif
        let telemetryAPI = api
        Telemetry.shared.configure(enabled: Telemetry.isEnabled(debug: debugBuild, isMock: isMock, environment: env)) { p in
            try await telemetryAPI.sendTelemetry(p)
        }
        store = AppStore(api: api, context: container.mainContext, session: session, clock: clock)
        // LULL_EXPIRY_NOTICE=1 (mock server only): the landing screen shows the long session-expired notice, to see it fit (LUL-56)
        if isMock, env["LULL_EXPIRY_NOTICE"] == "1" {
            store.expiryNotice = "You were signed out. 3 changes that had not been sent were lost."
        }
        allowsSystemReview = RatingPromptCoordinator.allowsSystemReview(isMock: isMock, environment: ProcessInfo.processInfo.environment)
        let ratingDefaults = (isMock || underTest) ? (UserDefaults(suiteName: "lull.mock.rating.\(UUID().uuidString)") ?? .standard) : .standard
        ratingPrompt = RatingPromptCoordinator(store: RatingPromptStore(defaults: ratingDefaults), clock: clock, calendar: .current,
                                               appVersion: RatingPromptCoordinator.bundleVersion)
        // LUL-108: the mock server and the unit tests never ask the system. LULL_NOTIF_AUTH=off|denied|on (default on) is the phone's permission.
        let hintDefaults = (isMock || underTest) ? (UserDefaults(suiteName: "lull.mock.remindersHint.\(UUID().uuidString)") ?? .standard) : .standard
        // LULL_REMINDERS_HINT=missed: Not now was tapped 30 hours before the (mock) clock (past the 24 h quiet period), so a limit that went unanswered since shows the missed wording
        if isMock, env["LULL_REMINDERS_HINT"] == "missed" {
            let seeded = RemindersHint.State(notNowCount: 1, lastNotNow: clock().addingTimeInterval(-30 * 3600))
            hintDefaults.set(try? JSONEncoder().encode(seeded), forKey: RemindersHintModel.defaultsKey)
        }
        if isMock || underTest {
            var status: UNAuthorizationStatus
            switch env["LULL_NOTIF_AUTH"] {
            case "off": status = .notDetermined
            case "denied": status = .denied
            default: status = .authorized
            }
            remindersHint = RemindersHintModel(defaults: hintDefaults, clock: clock, authStatus: { status },
                                               requestPermission: { status = .authorized; return true },
                                               registerForPush: {}, openSettings: {})
        } else {
            remindersHint = RemindersHintModel(
                defaults: hintDefaults, clock: clock,
                authStatus: { await UNUserNotificationCenter.current().notificationSettings().authorizationStatus },
                requestPermission: { await NotificationSetup.requestPermission() },
                registerForPush: { UIApplication.shared.registerForRemoteNotifications() },
                openSettings: {
                    if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                })
        }
        // the unit tests' host app shows no Live Activities
        liveActivities = LiveActivityManager(store: store, api: api, host: underTest ? NoLiveActivityHost() : ActivityKitHost(),
                                             defaults: underTest ? (UserDefaults(suiteName: "lull.test.live.\(UUID().uuidString)") ?? .standard) : .standard)
        let storeKitBackend: StoreKitBackend
        if isMock {
            let mockBackend = MockStoreKitBackend()
            #if DEBUG
            if UITestSwitches.paywallIntroIneligible(env, isMock: isMock) {
                mockBackend.catalog = MockStoreKitBackend.catalog(introOfferEligible: false)
            }
            #endif
            storeKitBackend = mockBackend
        } else {
            storeKitBackend = LiveStoreKitBackend()
        }
        billing = BillingManager(api: api, backend: storeKitBackend)
        // The mock server and the unit tests keep the widgets' snapshot in a private temporary directory, never in the real App Group, and
        // reload no widget.
        let widgetReload: (WidgetSnapshotPublisher.Reload) -> Void = (isMock || underTest) ? { _ in } : { WidgetSnapshotPublisher.systemReload($0) }
        let widgetBuild: () -> WidgetSnapshot? = { [store, billing] in WidgetSnapshotBuilder.make(store: store, isFree: billing.isFree) }
        widgets = WidgetSnapshotPublisher(store: .forRun(isMock: isMock, underTest: underTest), build: widgetBuild, reload: widgetReload)
        // The mock server and the unit tests have no Watch: nothing talks to WatchConnectivity there.
        let watchSession = session
        watchBridge = PhoneWatchBridge(transport: (isMock || underTest) ? NullWatchTransport() : SystemWatchTransport(), api: api,
                                       defaults: (isMock || underTest) ? (UserDefaults(suiteName: "lull.mock.watch.\(UUID().uuidString)") ?? .standard) : .standard,
                                       appBuild: DeviceRegistrar.bundleBuild(), isSignedIn: { watchSession.token != nil },
                                       hints: { [store] in
                                           PhoneWatchBridge.Hints(activeBabyId: store.currentBabyID, lastMl: store.prefs.lastMl, lastMilk: store.prefs.lastMilk,
                                                                  lastLocation: store.prefs.lastLocation, volumeUnit: store.volumeUnit)
                                       },
                                       // built from the cache only (a Free family's plan left out), never from a push's userInfo
                                       complication: { [store, billing] in WatchComplicationBuilder.make(store: store, isFree: billing.isFree) })
        family = FamilyModel(api: api, defaults: isMock ? (UserDefaults(suiteName: "lull.mock.family.\(UUID().uuidString)") ?? .standard) : .standard, clock: clock)
        family.isPayer = { [billing] in billing.isPayer }
        family.payerName = { [billing] in billing.payerName }
        family.payerMemberId = { [billing] in billing.payerMemberId }
        family.hasSubscriptionPayer = { [billing] in billing.hasSubscriptionPayer }
        let sessionRef = session
        join = JoinModel(api: api, signedIn: { sessionRef.token != nil })
        join.onJoined = { [store, billing] r in
            store.finishJoining(babies: r.babies)
            Task { await billing.refreshStatus() }
        }
        join.setName = { [family] name in await family.setName(name) }
        join.onAbandon = { [store] in store.startOnboardingAfterAbandonedJoin() }
        family.babyNames = { [store] in store.babies.compactMap(\.name) }
        store.familyAccount = { [family] in family.account }   // "Logged by" reads the family's members
        store.onMembersChanged = { [family] in Task { await family.load() } }
        store.isFreeMode = { [billing] in billing.isFree }
        store.onSubscriptionRequired = { [billing, ratingPrompt] in ratingPrompt.errorOccurred(); Task { await billing.refreshStatus() } }
        store.ratingPrompt = ratingPrompt
        ratingPrompt.inputs = { [store, billing] in RatingPromptLiveInputs.from(store: store, billing: billing.status, now: store.now) }
        ratingPrompt.isModalPresented = { RatingPromptCoordinator.windowHasPresentation() }
        ratingPrompt.launched()
        billing.onBecameFree = { [weak self] in
            self?.store.clearPlanForFreeMode()
            self?.nudges.clear()
            self?.prepare.clear()
            Task { await self?.prepare.removeAllDelivered() }
            self?.widgets.becameFree()   // no widget keeps a plan's prediction once the plan lapsed
            self?.watchBridge.publishComplication()   // nor the Watch face
        }
        billing.onUnauthorized = { [store] in store.expireSession() }
        // LULL_STALE_PLAN=1: two pulls, a moment after the launch's, fail: the plan on screen is stale. The back-off waits 2 minutes, so it
        // does not mend it before the test taps Try again.
        if isMock, env["LULL_STALE_PLAN"] == "1", let mock = api as? MockAPIClient {
            store.retryWait = { _ in try await Task.sleep(for: .seconds(120)) }
            Task { [store] in
                try? await Task.sleep(for: .seconds(2))
                mock.failAlways["snapshot"] = .server(503, "unavailable")
                await store.refresh(); await store.refresh()
                mock.failAlways["snapshot"] = nil
            }
        }
        if isMock, env["LULL_FAMILY"] == "sam-later", let mock = api as? MockAPIClient {
            let family = family
            Task { try? await Task.sleep(for: .seconds(4)); mock.simulateJoin(name: "Sam"); await family.load() }
        }
        // LULL_BACKFILL_DONE=1: the account finished its first-run setup long ago (adding a baby must still ask for that baby's day).
        if isMock, env["LULL_BACKFILL_DONE"] == "1" { store.markBackfillDone() }
        // LULL_START_STALE=1: launch as if the last pull had failed (an old cached plan).
        if isMock, env["LULL_START_STALE"] == "1" { store.markStaleForTesting() }
        // The mock build starts with nothing remembered, so each UI test starts from the same Log sheet.
        if isMock { store.prefs = LogPrefs(defaults: UserDefaults(suiteName: "lull.mock.\(UUID().uuidString)") ?? .standard) }
        let n = nudges, r = registrar
        n.baby = { [store] in store.ref }
        n.babyID = { [store] in store.currentBabyID }
        n.severalBabies = { [store] in store.babies.count > 1 }
        prepare.baby = { [store] in store.ref }
        prepare.babyID = { [store] in store.currentBabyID }
        prepare.severalBabies = { [store] in store.babies.count > 1 }
        store.onFeedsChanged = { [weak self] in
            self?.widgets.schedule()
            self?.watchBridge.scheduleComplication()
            self?.reschedulePrepareReminders()
            Task { await self?.reconcileDeliveredPrepareReminders() }
            self?.rescheduleBackupNudges()   // a feed that covers the dream feed drops its nudge
            self?.reconcileCurrentBaby()   // the card follows a write made here at once
        }
        store.registerTools = { [weak self] in await self?.registrar.resendManifest() }
        store.onPronounChanged = { [weak self] in
            NotificationSetup.register(baby: self?.store.ref ?? .they)   // the buttons say him, her or them
            self?.rescheduleBackupNudges()
        }
        // Another baby on screen: the buttons and the backup alerts follow it.
        store.onBabyChanged = { [weak self] in
            self?.widgets.schedule()
            self?.watchBridge.publishHints()
            self?.watchBridge.publishComplication()
            NotificationSetup.register(baby: self?.store.ref ?? .they)
            self?.rescheduleBackupNudges()
            self?.reschedulePrepareReminders()
            Task { await self?.reconcileDeliveredPrepareReminders() }
            self?.reconcileCurrentBaby()
        }
        store.onSyncFailed = { [weak self, store] plan, events in
            self?.ratingPrompt.errorOccurred()
            guard self?.billing.isFree != true else { self?.nudges.clear(); self?.prepare.clear(); return }
            if let plan { n.schedule(plan: plan, events: events, dreamFeeds: store.dreamFeedIDs) }
            self?.reschedulePrepareReminders()
        }
        store.onVolumeUnitChanged = { [weak self] in self?.volumeUnitChanged() }
        store.onBabyEdited = { [weak self] in self?.widgets.schedule(); self?.watchBridge.publishComplication() }
        // the last baby gone: an explicit empty payload wipes the Watch face
        store.onBabyRemoved = { [weak self] in self?.widgets.babyRemoved(); self?.watchBridge.publishComplication() }
        store.onSyncOK = { [weak self] in
            self?.widgets.schedule()
            n.clear(); Task { await r.retryIfNeeded() }; self?.reconcileCurrentBaby()
            self?.reschedulePrepareReminders()
            Task { await self?.reconcileDeliveredPrepareReminders() }
            self?.watchBridge.publishHints()
            self?.watchBridge.publishComplication()
            Task { await self?.watchBridge.provisionIfNeeded() }
        }
        store.onSessionExpired = { [weak self] in self?.afterSignOut() }
        let st = store
        registrar.onUnauthorized = { st.expireSession() }
        registrar.onRegistered = { [weak self] in self?.reschedulePrepareReminders() }
        family.onAccountLoaded = { [weak self] account in self?.handleAccountLoaded(account) }
        LegacyDefaults.removeNightMode()
        if !underTest { liveActivities.start(); watchBridge.start() }
        widgets.schedule()   // a launch signed out removes what an earlier session left
    }

    /// `lull://baby/<id>` (a tap on a Live Activity): that baby's Home, as an alert's tap does; `.../feed/<row>` also opens the Feeding
    /// card of that predicted feed.
    func openDeepLink(_ link: LullDeepLink) async {
        session.reloadIfNeeded()
        guard session.token != nil, await store.openBaby(id: link.babyId) else { return }
        NotificationCenter.default.post(name: NotificationRouting.openHome, object: nil)
        switch link {
        case .feed(_, let row):
            NotificationCenter.default.post(name: NotificationRouting.openPredictedFeed, object: nil, userInfo: row.map { ["rowId": $0] })
        case .sleep:
            NotificationCenter.default.post(name: NotificationRouting.openLogSleep, object: nil)
        case .baby: break
        }
    }

    /// LUL-34: the family's volume unit changed (the owner here, or on another phone): every surface that words a volume follows now.
    func volumeUnitChanged() {
        widgets.publishNow()               // the Home / Lock Screen widgets' labels
        liveActivities.scheduleReconcile() // the Lock Screen / Dynamic Island cards
        watchBridge.publishHints()         // the Apple Watch
        reschedulePrepareReminders()       // "Prepare about 4 oz" alerts already scheduled carry the old unit
    }

    /// Sign in with Apple's identity token to the server. `joining`: the account is for a family that is being joined, so no onboarding.
    func signIn(identityToken: String, nonce: String?, authorizationCode: String?, joining: Bool = false) async throws {
        let s = try await api.signIn(identityToken: identityToken, nonce: nonce, authorizationCode: authorizationCode, timeZone: AppleSignIn.timeZoneName())
        // Before the token: the screen that shows next depends on whether this account is new.
        store.afterSignIn(baby: s.baby, joining: joining, volumeUnit: s.family?.volumeUnit)
        session.token = s.token
        store.expiryNotice = nil
        Telemetry.shared.track(.signInCompleted(source: joining ? .joinInvite : .signIn, isNewFamily: s.created == true))
        billing.startListening()
        await billing.refreshStatus()
        await family.load()
        await watchBridge.provisionIfNeeded()
    }

    func registerPush(token: Data) {
        DeviceIdentity.shared.setPushToken(token)
        let hex = token.map { String(format: "%02x", $0) }.joined()
        let build = DeviceRegistrar.bundleBuild()
        let r = registrar
        Task { await r.register(token: hex, build: build) }
    }

    /// The last step of onboarding, and the Settings row: ask for permission, and register for pushes when granted.
    /// The mock build never shows the system prompt.
    func requestNotificationPermission() async -> Bool {
        if isMock { return true }
        let granted = await NotificationSetup.requestPermission()
        if granted { UIApplication.shared.registerForRemoteNotifications() }
        return granted
    }

    /// Settings → Sign out / Delete account.
    func endSession(deleteAccount: Bool, force: Bool) async -> AppStore.EndSessionResult {
        let r = await store.endSession(deleteAccount: deleteAccount, force: force)
        if r == .done { afterSignOut() }
        return r
    }

    /// Re-plans the offline backup nudges, for example after the night-mode switch changes.
    func rescheduleBackupNudges() {
        guard !billing.isFree else { nudges.clear(); return }
        guard store.planNotRefreshed, let plan = store.plan else { return }
        nudges.schedule(plan: plan, events: store.events, dreamFeeds: store.dreamFeedIDs)
    }

    /// True when server-synced feed prep pushes are active for this device (zero local duplicates).
    var shouldUseServerFeedPrep: Bool {
        PrepareReminders.shouldUseServer(
            signedIn: store.signedIn,
            isFree: billing.isFree,
            planNotRefreshed: store.planNotRefreshed,
            apnsRegistered: registrar.isAPNsRegistered,
            serverEnabled: family.feedPrepServerEnabled
        )
    }

    /// Reconciles an incoming `AccountDTO` with local feed prep prefs (one-time migration if unset + locally on).
    private func handleAccountLoaded(_ account: AccountDTO) {
        if let lead = feedPrepSync.reconcileLocal(with: account, prefs: store.prefs) {
            let memberID = account.member.id
            Task { [weak self] in
                guard let self else { return }
                let ok = await self.family.setFeedPrepPrefs(enabled: true, leadMin: lead)
                if !ok { self.feedPrepSync.clearMigrationAttempt(for: memberID) }
                self.reschedulePrepareReminders()
            }
        }
        reschedulePrepareReminders()
    }

    /// Persists the caregiver's feed prep toggle or lead time serially to `PATCH /api/account`, rolling back on failure.
    @discardableResult
    func saveFeedPrepPrefs(enabled: Bool? = nil, leadMin: Int? = nil) async -> Bool {
        guard store.signedIn else {
            if let enabled { store.prefs.prepareReminders = enabled }
            if let leadMin { store.prefs.prepareLead = leadMin }
            reschedulePrepareReminders()
            return true
        }
        let ok = await feedPrepSync.save(enabled: enabled, leadMin: leadMin, prefs: store.prefs) { [weak self] en, lead in
            guard let self else { return false }
            return await self.family.setFeedPrepPrefs(enabled: en, leadMin: lead)
        }
        reschedulePrepareReminders()
        return ok
    }

    /// Best-effort removal of delivered `PREPARE_BOTTLE` banners across the current baby and any other affected babies.
    func reconcileDeliveredPrepareReminders(userInfo: [AnyHashable: Any] = [:], pullOtherBabies: Bool = false) async {
        let named = ((userInfo["babyIds"] as? [Any]) ?? []).compactMap { ($0 as? String)?.lowercased() }
        await prepare.reconcileAllDelivered(store: store, isFree: billing.isFree, namedBabyIDs: named, pullOtherBabies: pullOtherBabies)
    }

    /// How many times the prepare alerts were rebuilt (a seam for tests).
    private(set) var prepareRescheduleCount = 0

    /// Clears local prepare-bottle alerts when server pushes are active (or signed out / Free), or schedules local backup alerts when offline,
    /// before APNs registration finishes, or when the server kill switch is off.
    func reschedulePrepareReminders() {
        prepareRescheduleCount += 1
        let s = store
        guard s.signedIn, !billing.isFree else { prepare.clear(); return }
        if shouldUseServerFeedPrep {
            prepare.clear()
            return
        }
        let feeds = s.feedPredictions
        let skipped = s.skippedPrepareKeys(forBaby: s.currentBabyID, feeds: feeds)
        prepare.schedule(feeds: feeds, now: s.now, enabled: s.prefs.prepareReminders, lead: s.prefs.prepareLead, skipped: skipped)
    }

    /// A prepare alert's button: shared `Skip`, shared `Remind me in 10 min` (with async local fallback), and resilient `Log it now`.
    func handlePrepareAction(_ id: String, content: UNNotificationContent) async {
        await prepare.handleAction(
            id,
            content: content,
            store: store,
            shouldUseServer: shouldUseServerFeedPrep,
            isFree: billing.isFree,
            serverEnabled: family.knownFeedPrepServerEnabled
        ) {
            self.reschedulePrepareReminders()
        }
    }

    /// The phone stops getting this account's nudges: local ones, delivered ones and pushes.
    /// This phone left its family (the server removed its member and sessions): back to the sign-in.
    func leftFamily() {
        store.finishLeavingFamily()
        afterSignOut()
    }

    /// The card of the baby on screen, whose cache just changed (the other babies' caches did not).
    private func reconcileCurrentBaby() {
        guard let id = store.currentBabyID else { return }
        liveActivities.scheduleReconcile(only: id)
    }

    private func afterSignOut() {
        widgets.signedOut()   // the widgets' file goes now, not after the debounce
        watchBridge.signedOut()
        billing.reset()
        family.reset()
        feedPrepSync.reset()
        nudges.clear()
        prepare.clear()
        registrar.reset()
        let live = liveActivities
        Task { await live.signedOut() }
        UNUserNotificationCenter.current().removeAllDeliveredNotifications()
        if !isMock { UIApplication.shared.unregisterForRemoteNotifications() }
    }
}
