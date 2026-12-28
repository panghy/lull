import XCTest
import SwiftData
@preconcurrency import UserNotifications
@testable import Lull

/// LUL-187: Server-synced per-caregiver feed prep reminders, one-time migration, kill switch,
/// local-vs-server switching, shared Skip/Snooze/Log-it-now actions, async snooze race fix,
/// delivered-banner reconciliation, and sign-out cleanup.
@MainActor final class Lul187FeedPrepSyncTests: XCTestCase {
    var cal: Calendar = { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }()
    func t(_ h: Int, _ m: Int = 0) -> Date { cal.date(from: DateComponents(year: 2026, month: 12, day: 11, hour: h, minute: m))! }
    static var containers: [ModelContainer] = []

    override func setUp() async throws {
        Fmt.use24hOverride = false
        HTTPStub.requests = []
        HTTPStub.respond = { _, _ in (200, "{}") }
        HTTPStub.headers = [:]
    }

    override func tearDown() async throws {
        Fmt.use24hOverride = nil
    }

    final class FakeCenter: NudgeCenter {
        var pending: [String: UNNotificationRequest] = [:]
        var removedIDs: [String] = []
        var addedAsyncIDs: [String] = []
        var delivered: [(id: String, babyId: String?, prediction: String?)] = []
        var removedDeliveredIDs: [String] = []
        var onAddAsync: (() async -> Void)?

        func pendingIDs(_ completion: @escaping @MainActor ([String]) -> Void) {
            let ids = Array(pending.keys)
            Task { @MainActor in completion(ids) }
        }
        func remove(_ ids: [String]) {
            removedIDs.append(contentsOf: ids)
            for id in ids { pending.removeValue(forKey: id) }
        }
        func add(_ r: UNNotificationRequest) { pending[r.identifier] = r }
        func addAsync(_ r: UNNotificationRequest) async {
            if let onAddAsync { await onAddAsync() }
            addedAsyncIDs.append(r.identifier)
            pending[r.identifier] = r
        }
        func deliveredPrepareIDs() async -> [(id: String, babyId: String?, prediction: String?)] { delivered }
        func removeDelivered(_ ids: [String]) {
            removedDeliveredIDs.append(contentsOf: ids)
            let drop = Set(ids)
            delivered.removeAll { drop.contains($0.id) }
        }
    }

    func http() -> HTTPAPIClient {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [HTTPStub.self]
        return HTTPAPIClient(session: URLSession(configuration: cfg), tokenProvider: { "tok" })
    }

    func feedRow(_ id: String, _ e: Date, _ l: Date, _ la: Date, method: String? = "bottle", ml: VolumeRange? = VolumeRange(min: 110, max: 130), dueNow: Bool? = nil) -> PlanRow {
        var r = PlanRow(id: id, kind: PlanKind.feed, earliest: e, likely: l, latest: la)
        r.method = method; r.volumeMl = ml; r.dueNow = dueNow
        return r
    }

    func bottlePlan(earliest: Date? = nil, likely: Date? = nil, latest: Date? = nil, dueNow: Bool? = nil) -> PlanDTO {
        let e = earliest ?? t(14, 25)
        let l = likely ?? t(14, 40)
        let la = latest ?? t(14, 55)
        return PlanDTO(rows: [
            feedRow("feed-1", e, l, la, method: "bottle", ml: VolumeRange(min: 110, max: 130), dueNow: dueNow),
            feedRow("feed-2", t(16, 0), t(16, 15), t(16, 30), method: "breast", ml: nil),
        ], dayStart: t(7, 5), createdAt: t(7))
    }

    func bottleHistory(now: Date) -> [EventDTO] {
        (1...3).map { d in
            let at = now.addingTimeInterval(-Double(d) * 86_400)
            return EventDTO(id: "00000000-0000-4000-8000-00000000000\(d)", type: EventKind.bottle, start: at, end: at, payload: ["takenMl": 120], updatedAt: at)
        }
    }

    func makeFeeds(now: Date, plan: PlanDTO? = nil) -> [FeedPrediction] {
        let p = plan ?? bottlePlan()
        let hist = bottleHistory(now: now)
        return FeedPrediction.list(plan: p, events: hist, home: HomeModel.make(events: hist, plan: p, now: now, calendar: cal), now: now)
    }

    func makeStore(now: Date, plan: PlanDTO? = nil, seedHistory: Bool = true) throws -> (AppStore, MockAPIClient) {
        let mock = MockAPIClient(clock: { now }, seed: false)
        mock.calendar = cal
        mock.usePlan(plan ?? bottlePlan())
        if seedHistory {
            for e in bottleHistory(now: now) { mock.serverUpsert(e) }
        }
        let c = try LullSchema.container(inMemory: true); Self.containers.append(c)
        let session = SessionStore(useKeychain: false); session.token = "t1"
        let s = AppStore(api: mock, context: c.mainContext, session: session, clock: { now }, calendar: cal)
        s.prefs = LogPrefs(defaults: UserDefaults(suiteName: "lull.lul187.\(UUID().uuidString)")!)
        return (s, mock)
    }

    func makeReminders(_ center: FakeCenter = FakeCenter(), babyID: String? = "9b1d2c3e-0000-4000-8000-0000000000b1") -> PrepareReminders {
        let r = PrepareReminders(center: center)
        r.calendar = cal
        r.baby = { BabyRef(name: "Theo", pronoun: .he) }
        r.babyID = { babyID }
        r.severalBabies = { false }
        return r
    }

    func settle() async { for _ in 0..<6 { await Task.yield() } }

    // MARK: 1. Models, Capability & Wire Contract

    func testDeviceInfoSupportedToolsIncludesFeedPrepPushCapability() {
        XCTAssertTrue(DeviceInfo.supportedTools.contains("feed_prep_push@1"))
    }

    func testAccountDTODecodesFeedPrepFieldsAndServerKillSwitch() throws {
        let raw = """
        {
          "member": { "id": "m-1", "displayName": "Alex", "role": "caregiver", "feedPrepEnabled": true, "feedPrepLeadMin": 30 },
          "members": [
            { "id": "m-0", "displayName": "Jordan", "role": "owner" },
            { "id": "m-1", "displayName": "Alex", "role": "caregiver" }
          ],
          "feedPrepServerEnabled": true
        }
        """
        let dto = try LullJSON.decoder.decode(AccountDTO.self, from: Data(raw.utf8))
        XCTAssertEqual(dto.member.feedPrepEnabled, true)
        XCTAssertEqual(dto.member.feedPrepLeadMin, 30)
        XCTAssertEqual(dto.feedPrepServerEnabled, true)
        XCTAssertNil(dto.members[0].feedPrepEnabled)
        XCTAssertNil(dto.members[0].feedPrepLeadMin)

        let unsetRaw = """
        {
          "member": { "id": "m-1", "displayName": "Alex", "role": "owner", "feedPrepEnabled": null, "feedPrepLeadMin": 15 },
          "members": [{ "id": "m-1", "displayName": "Alex", "role": "owner" }],
          "feedPrepServerEnabled": false
        }
        """
        let unset = try LullJSON.decoder.decode(AccountDTO.self, from: Data(unsetRaw.utf8))
        XCTAssertNil(unset.member.feedPrepEnabled)
        XCTAssertEqual(unset.member.feedPrepLeadMin, 15)
        XCTAssertEqual(unset.feedPrepServerEnabled, false)
    }

    func testHTTPAPIClientSetFeedPrepPrefsSendsStrictPatchWithoutNilKeys() async throws {
        let reply = #"{"member":{"id":"m-me","displayName":"Alex","role":"caregiver","feedPrepEnabled":true,"feedPrepLeadMin":30},"members":[{"id":"m-me","displayName":"Alex","role":"caregiver"}],"feedPrepServerEnabled":true}"#
        HTTPStub.respond = { _, _ in (200, reply) }

        let client = http()
        _ = try await BabyScope.$current.withValue("baby-should-not-leak") {
            try await client.setFeedPrepPrefs(enabled: true, leadMin: nil)
        }
        XCTAssertEqual(HTTPStub.requests.count, 1)
        XCTAssertEqual(HTTPStub.requests[0].request.httpMethod, "PATCH")
        XCTAssertEqual(HTTPStub.requests[0].request.url?.path, "/api/account")
        XCTAssertNil(HTTPStub.requests[0].request.value(forHTTPHeaderField: BabyScope.header), "account route must omit X-Lull-Baby")
        let body1 = try XCTUnwrap(try JSONSerialization.jsonObject(with: HTTPStub.requests[0].body) as? [String: Any])
        XCTAssertEqual(Set(body1.keys), ["feedPrepEnabled"])
        XCTAssertEqual(body1["feedPrepEnabled"] as? Bool, true)

        _ = try await client.setFeedPrepPrefs(enabled: nil, leadMin: 30)
        let body2 = try XCTUnwrap(try JSONSerialization.jsonObject(with: HTTPStub.requests[1].body) as? [String: Any])
        XCTAssertEqual(Set(body2.keys), ["feedPrepLeadMin"])
        XCTAssertEqual(body2["feedPrepLeadMin"] as? Int, 30)

        let account = try await client.setFeedPrepPrefs(enabled: false, leadMin: 20)
        let body3 = try XCTUnwrap(try JSONSerialization.jsonObject(with: HTTPStub.requests[2].body) as? [String: Any])
        XCTAssertEqual(Set(body3.keys), ["feedPrepEnabled", "feedPrepLeadMin"])
        XCTAssertEqual(body3["feedPrepEnabled"] as? Bool, false)
        XCTAssertEqual(body3["feedPrepLeadMin"] as? Int, 20)
        XCTAssertEqual(account.feedPrepServerEnabled, true)
    }

    // MARK: 2. One-Time Migration, Sync & Caregiver Prefs

    func testMigrationUploadsOnceWhenServerUnsetAndLocalEnabled() async throws {
        let now = t(14, 0)
        let mock = MockAPIClient(clock: { now }, seed: false)
        mock.feedPrepEnabled = nil
        mock.feedPrepLeadMin = 15
        let defaults = UserDefaults(suiteName: "lull.lul187.mig.\(UUID().uuidString)")!
        let prefs = LogPrefs(defaults: defaults)
        prefs.prepareReminders = true
        prefs.prepareLead = 30

        let family = FamilyModel(api: mock, defaults: defaults, clock: { now }, calendar: cal)
        let sync = FeedPrepSync()

        await family.load()
        let first = try XCTUnwrap(family.account)
        let uploaded = await sync.syncAccount(first, prefs: prefs) { enabled, lead in
            await family.setFeedPrepPrefs(enabled: enabled, leadMin: lead)
        }
        XCTAssertTrue(uploaded)
        XCTAssertEqual(mock.feedPrepPatches.count, 1)
        XCTAssertEqual(mock.feedPrepPatches[0].enabled, true)
        XCTAssertEqual(mock.feedPrepPatches[0].leadMin, 30)
        XCTAssertEqual(family.account?.member.feedPrepEnabled, true)
        XCTAssertEqual(family.account?.member.feedPrepLeadMin, 30)

        // A second account load never re-uploads.
        let again = await sync.syncAccount(try XCTUnwrap(family.account), prefs: prefs) { enabled, lead in
            await family.setFeedPrepPrefs(enabled: enabled, leadMin: lead)
        }
        XCTAssertFalse(again)
        XCTAssertEqual(mock.feedPrepPatches.count, 1)
    }

    func testMigrationDoesNotOverwriteServerWhenUnsetAndLocalDisabled() async throws {
        let now = t(14, 0)
        let mock = MockAPIClient(clock: { now }, seed: false)
        mock.feedPrepEnabled = nil
        let defaults = UserDefaults(suiteName: "lull.lul187.migoff.\(UUID().uuidString)")!
        let prefs = LogPrefs(defaults: defaults)
        prefs.prepareReminders = false

        let family = FamilyModel(api: mock, defaults: defaults, clock: { now }, calendar: cal)
        let sync = FeedPrepSync()
        await family.load()
        let uploaded = await sync.syncAccount(try XCTUnwrap(family.account), prefs: prefs) { enabled, lead in
            await family.setFeedPrepPrefs(enabled: enabled, leadMin: lead)
        }
        XCTAssertFalse(uploaded)
        XCTAssertTrue(mock.feedPrepPatches.isEmpty)
        XCTAssertNil(mock.feedPrepEnabled)
    }

    func testServerValuePullsIntoLocalAndNeverOverwritesServer() async throws {
        let now = t(14, 0)
        let mock = MockAPIClient(clock: { now }, seed: false)
        mock.feedPrepEnabled = false
        mock.feedPrepLeadMin = 45
        let defaults = UserDefaults(suiteName: "lull.lul187.pull.\(UUID().uuidString)")!
        let prefs = LogPrefs(defaults: defaults)
        prefs.prepareReminders = true
        prefs.prepareLead = 15

        let family = FamilyModel(api: mock, defaults: defaults, clock: { now }, calendar: cal)
        let sync = FeedPrepSync()
        await family.load()
        _ = await sync.syncAccount(try XCTUnwrap(family.account), prefs: prefs) { enabled, lead in
            await family.setFeedPrepPrefs(enabled: enabled, leadMin: lead)
        }
        XCTAssertTrue(mock.feedPrepPatches.isEmpty, "already set on server: never overwrite")
        XCTAssertFalse(prefs.prepareReminders, "pulled server false")
        XCTAssertEqual(prefs.prepareLead, 45, "pulled server leadMin")

        // Server flips to true + 20 min on another device.
        mock.feedPrepEnabled = true
        mock.feedPrepLeadMin = 20
        await family.load()
        _ = await sync.syncAccount(try XCTUnwrap(family.account), prefs: prefs) { enabled, lead in
            await family.setFeedPrepPrefs(enabled: enabled, leadMin: lead)
        }
        XCTAssertTrue(mock.feedPrepPatches.isEmpty)
        XCTAssertTrue(prefs.prepareReminders)
        XCTAssertEqual(prefs.prepareLead, 20)
    }

    func testMigrationRetriesAfterOfflineFailure() async throws {
        let now = t(14, 0)
        let mock = MockAPIClient(clock: { now }, seed: false)
        mock.feedPrepEnabled = nil
        let defaults = UserDefaults(suiteName: "lull.lul187.retry.\(UUID().uuidString)")!
        let prefs = LogPrefs(defaults: defaults)
        prefs.prepareReminders = true
        prefs.prepareLead = 20

        let family = FamilyModel(api: mock, defaults: defaults, clock: { now }, calendar: cal)
        let sync = FeedPrepSync()
        await family.load()

        mock.failOnce["setFeedPrepPrefs"] = .offline
        let firstTry = await sync.syncAccount(try XCTUnwrap(family.account), prefs: prefs) { enabled, lead in
            await family.setFeedPrepPrefs(enabled: enabled, leadMin: lead)
        }
        XCTAssertFalse(firstTry)
        XCTAssertTrue(mock.feedPrepPatches.isEmpty)

        let secondTry = await sync.syncAccount(try XCTUnwrap(family.account), prefs: prefs) { enabled, lead in
            await family.setFeedPrepPrefs(enabled: enabled, leadMin: lead)
        }
        XCTAssertTrue(secondTry)
        XCTAssertEqual(mock.feedPrepPatches.count, 1)
        XCTAssertEqual(mock.feedPrepEnabled, true)
        XCTAssertEqual(mock.feedPrepLeadMin, 20)
    }

    func testCaregiverCanSaveFeedPrepPrefsAndOnAccountLoadedFires() async throws {
        let now = t(14, 0)
        let mock = MockAPIClient(clock: { now }, seed: false)
        mock.becomeCaregiver(owner: "Jordan")
        let defaults = UserDefaults(suiteName: "lull.lul187.cg.\(UUID().uuidString)")!
        let family = FamilyModel(api: mock, defaults: defaults, clock: { now }, calendar: cal)
        var loaded: [AccountDTO] = []
        family.onAccountLoaded = { loaded.append($0) }

        await family.load()
        XCTAssertFalse(family.isOwner)
        XCTAssertTrue(family.feedPrepServerEnabled)
        XCTAssertEqual(loaded.count, 1)

        let ok = await family.setFeedPrepPrefs(enabled: true, leadMin: 20)
        XCTAssertTrue(ok, "caregivers can update their own feed prep prefs")
        XCTAssertEqual(family.account?.member.feedPrepEnabled, true)
        XCTAssertEqual(family.account?.member.feedPrepLeadMin, 20)
        XCTAssertEqual(loaded.count, 2)
    }

    // MARK: 3. Local vs Server Switching & DeviceRegistrar.onRegistered

    func testShouldUseServerRequiresAllFiveConditions() {
        XCTAssertTrue(PrepareReminders.shouldUseServer(signedIn: true, isFree: false, planNotRefreshed: false, apnsRegistered: true, serverEnabled: true))
        XCTAssertFalse(PrepareReminders.shouldUseServer(signedIn: false, isFree: false, planNotRefreshed: false, apnsRegistered: true, serverEnabled: true))
        XCTAssertFalse(PrepareReminders.shouldUseServer(signedIn: true, isFree: true, planNotRefreshed: false, apnsRegistered: true, serverEnabled: true))
        XCTAssertFalse(PrepareReminders.shouldUseServer(signedIn: true, isFree: false, planNotRefreshed: true, apnsRegistered: true, serverEnabled: true))
        XCTAssertFalse(PrepareReminders.shouldUseServer(signedIn: true, isFree: false, planNotRefreshed: false, apnsRegistered: false, serverEnabled: true))
        XCTAssertFalse(PrepareReminders.shouldUseServer(signedIn: true, isFree: false, planNotRefreshed: false, apnsRegistered: true, serverEnabled: false))
    }

    func testDeviceRegistrarOnRegisteredFiresWhenTokenRegisters() async {
        let now = t(14, 0)
        let mock = MockAPIClient(clock: { now }, seed: false)
        let r = DeviceRegistrar(api: mock)
        var fires = 0
        r.onRegistered = { fires += 1 }

        mock.failOnce["registerDevice"] = .offline
        await r.register(token: String(repeating: "aa", count: 32), build: "1.1.4 (1)")
        XCTAssertFalse(r.registered)
        XCTAssertEqual(fires, 0)

        await r.retryIfNeeded()
        XCTAssertTrue(r.registered)
        XCTAssertEqual(fires, 1)

        await r.retryIfNeeded()
        XCTAssertEqual(fires, 1, "already registered: does not fire again")

        r.reset()
        await r.register(token: String(repeating: "bb", count: 32), build: "1.1.4 (1)")
        XCTAssertEqual(fires, 2, "fires again after reset and re-register")
    }

    func testLocalVsServerSwitchingHandlesSyncOKFailedKillSwitchUnregisteredAndFree() async {
        let now = t(14, 0)
        let center = FakeCenter()
        let r = makeReminders(center)
        let fs = makeFeeds(now: now)

        func applyMode(signedIn: Bool = true, isFree: Bool = false, planNotRefreshed: Bool = false, apnsRegistered: Bool = true, serverEnabled: Bool = true) {
            if !signedIn || isFree || PrepareReminders.shouldUseServer(
                signedIn: signedIn, isFree: isFree, planNotRefreshed: planNotRefreshed,
                apnsRegistered: apnsRegistered, serverEnabled: serverEnabled
            ) {
                r.clear()
            } else {
                r.schedule(feeds: fs, now: now, enabled: true, lead: 15, skipped: [])
            }
        }

        // Before APNs registered: schedules local backup.
        applyMode(apnsRegistered: false)
        await settle()
        XCTAssertEqual(center.pending.count, 1, "unregistered APNs keeps local backup")

        // APNs registered + sync OK + serverEnabled: clears local (zero duplicates).
        applyMode(apnsRegistered: true, serverEnabled: true)
        await settle()
        XCTAssertEqual(center.pending.count, 0, "server mode clears local reminders")

        // Sync failed (offline): schedules local backup.
        applyMode(planNotRefreshed: true)
        await settle()
        XCTAssertEqual(center.pending.count, 1, "offline fallback schedules local")

        // Sync OK again: clears local.
        applyMode(planNotRefreshed: false)
        await settle()
        XCTAssertEqual(center.pending.count, 0)

        // Kill switch OFF while online: falls back to local.
        applyMode(serverEnabled: false)
        await settle()
        XCTAssertEqual(center.pending.count, 1, "kill switch OFF falls back to local")

        // Free tier: clears local even when kill switch OFF.
        applyMode(isFree: true, serverEnabled: false)
        await settle()
        XCTAssertEqual(center.pending.count, 0, "free tier clears local")
    }

    // MARK: 4. Shared PREP_SKIP, PREP_SNOOZE (with race regression), & Resilient PREP_LOG_NOW

    func testPrepSkipWritesSharedDecisionSwitchesBabyAndKeepsPredictionOnRing() async throws {
        let now = t(14, 25)
        let (store, mock) = try makeStore(now: now)
        let mia = BabyDTO(id: MockAPIClient.secondBabyID, name: "Mia", birthDate: "2026-02-14", dueDate: nil, feedingTypes: ["formula"], pronoun: "she")
        mock.addBaby(mia, awakeDay: false)
        // Put bottle plan & history on Mia.
        mock.usePlan(bottlePlan(), baby: mia.id)
        for e in bottleHistory(now: now) { mock.serverUpsert(e, baby: mia.id) }
        _ = await store.refreshBabies()
        await store.refresh()
        XCTAssertEqual(store.currentBabyID, mock.baby.id.lowercased())

        let center = FakeCenter()
        let r = makeReminders(center, babyID: mia.id)
        let key = "feed-1@\(Int(t(14, 25).timeIntervalSince1970))"
        let content = UNMutableNotificationContent()
        content.categoryIdentifier = PrepareCategory.id
        content.userInfo = ["babyId": mia.id, "prediction": key, "decisionId": "feed-1:feed_prep"]

        await r.handleAction(PrepareCategory.skip, content: content, store: store, shouldUseServer: true)

        XCTAssertEqual(store.currentBabyID, mia.id.lowercased(), "switched to Mia before writing skip")
        XCTAssertTrue(store.prefs.skippedPrepares(forBaby: mia.id).contains(key))
        XCTAssertFalse(store.prefs.skippedPrepares(forBaby: mock.baby.id).contains(key), "skipping Mia must not bleed onto Theo")
        let miaEvents = mock.events(of: mia.id)
        let skip = try XCTUnwrap(miaEvents.first { $0.type == EventKind.decision })
        XCTAssertEqual(skip.text("choice"), "skip")
        XCTAssertEqual(skip.text("promptId"), "feed-1:feed_prep")
        XCTAssertEqual(skip.text("category"), PrepareCategory.id)
        XCTAssertEqual(skip.text("prediction"), key)
        XCTAssertEqual(store.pendingCount, 0, "flushed to server")
        await store.refresh()
        XCTAssertTrue(store.feedPredictions.contains { $0.id == "feed-1" }, "regular bottle stays on Home ring after skip")

        // Unknown babyId: writes nothing to current baby.
        let beforeCount = store.events.count
        let bad = UNMutableNotificationContent()
        bad.categoryIdentifier = PrepareCategory.id
        bad.userInfo = ["babyId": "00000000-0000-4000-8000-000000009999", "prediction": key]
        await r.handleAction(PrepareCategory.skip, content: bad, store: store, shouldUseServer: true)
        XCTAssertEqual(store.events.count, beforeCount, "unknown baby must not write onto current baby")
    }

    func testPrepSnoozeServerBackedLogsTenMoreAndSkipsLocalSnooze() async throws {
        let now = t(14, 25)
        let (store, mock) = try makeStore(now: now)
        await store.refresh()
        let key = FeedPrediction.loggedKey(try XCTUnwrap(store.feedPredictions.first))

        let center = FakeCenter()
        let r = makeReminders(center, babyID: mock.baby.id)
        let content = UNMutableNotificationContent()
        content.categoryIdentifier = PrepareCategory.id
        content.title = "Prepare about 120 ml"
        content.userInfo = ["babyId": mock.baby.id, "prediction": key, "decisionId": "feed-1:feed_prep"]

        await r.handleAction(PrepareCategory.snooze, content: content, store: store, shouldUseServer: true)

        let decision = try XCTUnwrap(mock.pushedEvents.first { $0.type == EventKind.decision })
        XCTAssertEqual(decision.text("choice"), "ten_more")
        XCTAssertEqual(decision.text("promptId"), "feed-1:feed_prep")
        XCTAssertEqual(decision.text("category"), PrepareCategory.id)
        XCTAssertEqual(decision.text("prediction"), key)
        XCTAssertEqual(store.pendingCount, 0)
        XCTAssertTrue(center.addedAsyncIDs.isEmpty, "server owns snooze when flush succeeds")
        XCTAssertTrue(center.pending.isEmpty)
    }

    func testPrepSnoozeOfflineFallbackAwaitsAddAsyncWithoutRemoveBeforeAddRace() async throws {
        let now = t(14, 25)
        let (store, mock) = try makeStore(now: now)
        await store.refresh()
        let key = FeedPrediction.loggedKey(try XCTUnwrap(store.feedPredictions.first))
        mock.offline = true

        let center = FakeCenter()
        var addCompleted = false
        center.onAddAsync = {
            try? await Task.sleep(for: .milliseconds(25))
            addCompleted = true
        }
        let r = makeReminders(center, babyID: mock.baby.id)
        let content = UNMutableNotificationContent()
        content.categoryIdentifier = PrepareCategory.id
        content.title = "Prepare about 120 ml"
        content.userInfo = ["babyId": mock.baby.id, "prediction": key, "decisionId": "feed-1:feed_prep"]

        await r.handleAction(PrepareCategory.snooze, content: content, store: store, shouldUseServer: true)

        XCTAssertTrue(addCompleted, "handleAction must await addAsync before returning (fixes XPC suspension race)")
        let expectedID = PrepareReminders.snoozePrefix + key
        XCTAssertEqual(center.addedAsyncIDs, [expectedID])
        XCTAssertNotNil(center.pending[expectedID])
        XCTAssertFalse(center.removedIDs.contains(expectedID), "must NOT call remove([id]) before addAsync (eliminates remove-vs-add race)")
    }

    func testPrepSnoozeColdStartServerPushWithDecisionIDSendsSharedDecision() async throws {
        let now = t(14, 25)
        let (store, mock) = try makeStore(now: now)
        await store.refresh()
        let key = FeedPrediction.loggedKey(try XCTUnwrap(store.feedPredictions.first))

        let center = FakeCenter()
        let r = makeReminders(center, babyID: mock.baby.id)
        let content = UNMutableNotificationContent()
        content.categoryIdentifier = PrepareCategory.id
        content.userInfo = ["babyId": mock.baby.id, "prediction": key, "decisionId": "feed-1:feed_prep"]

        // Cold background launch: registrar.registered may still be false, so shouldUseServer is false,
        // but server alert carries decisionId and phone is online.
        await r.handleAction(PrepareCategory.snooze, content: content, store: store, shouldUseServer: false)

        let decision = try XCTUnwrap(mock.pushedEvents.first { $0.type == EventKind.decision })
        XCTAssertEqual(decision.text("choice"), "ten_more")
        XCTAssertTrue(center.addedAsyncIDs.isEmpty)
    }

    func testParseKeyAndResilientMatchWithin30MinWindow() {
        let parsed = PrepareReminders.parseKey("feed-1@1797000300")
        XCTAssertEqual(parsed?.rowID, "feed-1")
        XCTAssertEqual(parsed?.earliestSec, 1797000300)
        XCTAssertNil(PrepareReminders.parseKey("no-at-sign"))
        XCTAssertNil(PrepareReminders.parseKey("@123"))
        XCTAssertNil(PrepareReminders.parseKey("feed-1@abc"))

        let now = t(14, 0)
        let shifted3Min = makeFeeds(now: now, plan: bottlePlan(earliest: t(14, 28), likely: t(14, 43), latest: t(14, 58)))
        let originalKey = "feed-1@\(Int(t(14, 25).timeIntervalSince1970))"
        XCTAssertEqual(PrepareReminders.matchFeed(key: originalKey, in: shifted3Min)?.id, "feed-1", "+3 min shift matches")

        let shifted30Min = makeFeeds(now: now, plan: bottlePlan(earliest: t(14, 55), likely: t(15, 10), latest: t(15, 25)))
        XCTAssertEqual(PrepareReminders.matchFeed(key: originalKey, in: shifted30Min)?.id, "feed-1", "+30 min boundary matches")

        let shifted31Min = makeFeeds(now: now, plan: bottlePlan(earliest: t(14, 56), likely: t(15, 11), latest: t(15, 26)))
        XCTAssertNil(PrepareReminders.matchFeed(key: originalKey, in: shifted31Min), ">30 min shift rejected")

        // Dream feed with same id is never matched.
        var dream = PlanRow(id: "feed-1", kind: PlanKind.dreamFeed, earliest: t(14, 25), likely: t(14, 40), latest: t(14, 55))
        dream.method = "bottle"; dream.volumeMl = VolumeRange(min: 110, max: 130)
        let dreamFeeds = makeFeeds(now: now, plan: PlanDTO(rows: [dream], dayStart: t(7, 5), createdAt: t(7)))
        XCTAssertNil(PrepareReminders.matchFeed(key: originalKey, in: dreamFeeds), "dream feed rejected")
    }

    func testPrepLogNowMatchesMovedRowAfterReplanAndRejectsFarRow() async throws {
        let now = t(14, 25)
        let originalKey = "feed-1@\(Int(t(14, 25).timeIntervalSince1970))"

        // Plan moved +4 minutes after alert fired -> still logs!
        let (store, mock) = try makeStore(now: now, plan: bottlePlan(earliest: t(14, 29), likely: t(14, 44), latest: t(14, 59)))
        await store.refresh()
        let logged = await store.handlePrepareAction(PrepareCategory.logNow, userInfo: ["babyId": mock.baby.id, "prediction": originalKey])
        XCTAssertEqual(logged?.type, EventKind.bottle)
        XCTAssertEqual(logged?.payload["takenMl"]?.doubleValue, 120)

        // Plan moved +45 minutes -> rejected (>30 min away).
        let (storeFar, mockFar) = try makeStore(now: now, plan: bottlePlan(earliest: t(15, 10), likely: t(15, 25), latest: t(15, 40)))
        await storeFar.refresh()
        let rejected = await storeFar.handlePrepareAction(PrepareCategory.logNow, userInfo: ["babyId": mockFar.baby.id, "prediction": originalKey])
        XCTAssertNil(rejected)
    }

    // MARK: 5. Delivered-Banner Reconciliation & Two-Caregiver Sync

    func testReconcileDeliveredRemovesStaleAndPreservesActiveAndOtherBabyBanners() async {
        let now = t(14, 25)
        let activeFeeds = makeFeeds(now: now) // feed-1 at 14:25..14:55, likely 14:40
        let activeKey = FeedPrediction.loggedKey(activeFeeds[0])
        let shiftedKey = "feed-1@\(Int(t(14, 22).timeIntervalSince1970))" // within 3 min -> still active
        let oldKey = "feed-0@\(Int(t(11, 0).timeIntervalSince1970))"
        let babyA = "baby-a", babyB = "baby-b"

        let center = FakeCenter()
        center.delivered = [
            (id: "d-active", babyId: babyA, prediction: activeKey),
            (id: "d-shifted", babyId: babyA, prediction: shiftedKey),
            (id: "d-stale", babyId: babyA, prediction: oldKey),
            (id: "d-unscoped-stale", babyId: nil, prediction: oldKey),
            (id: "d-other-baby", babyId: babyB, prediction: oldKey),
        ]
        let r = makeReminders(center, babyID: babyA)
        await r.reconcileDelivered(activeFeeds: activeFeeds, babyID: babyA, skipped: [])

        XCTAssertEqual(Set(center.removedDeliveredIDs), ["d-stale", "d-unscoped-stale"])
        XCTAssertEqual(Set(center.delivered.map(\.id)), ["d-active", "d-shifted", "d-other-baby"])

        // Now mark activeKey skipped -> both d-active and d-shifted (same row within ±30m) clear!
        await r.reconcileDelivered(activeFeeds: activeFeeds, babyID: babyA, skipped: [activeKey])
        XCTAssertEqual(Set(center.delivered.map(\.id)), ["d-other-baby"])

        // Due feed also clears delivered banner.
        let dueFeeds = makeFeeds(now: t(14, 45), plan: bottlePlan(dueNow: true))
        center.delivered = [(id: "d-due", babyId: babyA, prediction: activeKey)]
        await r.reconcileDelivered(activeFeeds: dueFeeds, babyID: babyA, skipped: [])
        XCTAssertTrue(center.delivered.isEmpty, "due feed banner removed")
    }

    func testTwoCaregiverBottleLogAndSkipReconcileCaregiverBDeliveredBanner() async throws {
        let now = t(14, 25)
        // Scenario 1: Caregiver A logs a bottle -> Caregiver B pulls via handleSyncPush -> delivered banner clears.
        let (storeB1, mock1) = try makeStore(now: now)
        await storeB1.refresh()
        let key1 = FeedPrediction.loggedKey(try XCTUnwrap(storeB1.feedPredictions.first))
        let center1 = FakeCenter()
        center1.delivered = [(id: "apns-1", babyId: mock1.baby.id, prediction: key1)]
        let r1 = makeReminders(center1, babyID: mock1.baby.id)

        // Caregiver A logs the bottle on the server.
        let bottleByA = EventDTO(
            id: "11111111-0000-4000-8000-0000000000a1",
            type: EventKind.bottle,
            start: now,
            end: now,
            payload: ["milk": "formula", "offeredMl": 120, "takenMl": 120],
            updatedAt: now,
            memberId: "m-caregiver-a"
        )
        mock1.serverUpsert(bottleByA)

        let ok1 = await storeB1.handleSyncPush(["babyIds": [mock1.baby.id]])
        XCTAssertTrue(ok1)
        await r1.reconcileDelivered(activeFeeds: storeB1.feedPredictions, babyID: storeB1.currentBabyID, skipped: storeB1.skippedPrepareKeys())
        XCTAssertTrue(center1.delivered.isEmpty, "Caregiver A's bottle cancels Caregiver B's delivered banner")

        // Scenario 2: Caregiver A taps Skip -> Caregiver B pulls via handleSyncPush -> delivered banner clears while feed stays on ring.
        let (storeB2, mock2) = try makeStore(now: now)
        await storeB2.refresh()
        let key2 = FeedPrediction.loggedKey(try XCTUnwrap(storeB2.feedPredictions.first))
        let center2 = FakeCenter()
        center2.delivered = [(id: "apns-2", babyId: mock2.baby.id, prediction: key2)]
        let r2 = makeReminders(center2, babyID: mock2.baby.id)

        let skipByA = EventDTO(
            id: "22222222-0000-4000-8000-0000000000a2",
            type: EventKind.decision,
            start: now,
            payload: ["choice": "skip", "promptId": "feed-1:feed_prep", "category": .string(PrepareCategory.id), "prediction": .string(key2)],
            updatedAt: now,
            memberId: "m-caregiver-a"
        )
        mock2.serverUpsert(skipByA)

        let ok2 = await storeB2.handleSyncPush(["babyIds": [mock2.baby.id]])
        XCTAssertTrue(ok2)
        XCTAssertTrue(storeB2.feedPredictions.contains { $0.id == "feed-1" }, "feed stays on Caregiver B's Home ring")
        await r2.reconcileDelivered(activeFeeds: storeB2.feedPredictions, babyID: storeB2.currentBabyID, skipped: storeB2.skippedPrepareKeys())
        XCTAssertTrue(center2.delivered.isEmpty, "Caregiver A's Skip clears Caregiver B's delivered banner")
    }

    // MARK: 6. Sign-Out Cleanup

    func testSignOutClearsLocalPrefsFamilyAccountMigrationStateAndPendingAlerts() async throws {
        let now = t(14, 0)
        let (store, mock) = try makeStore(now: now)
        let defaults = UserDefaults(suiteName: "lull.lul187.signout.\(UUID().uuidString)")!
        let family = FamilyModel(api: mock, defaults: defaults, clock: { now }, calendar: cal)
        let sync = FeedPrepSync()
        let center = FakeCenter()
        let r = makeReminders(center, babyID: mock.baby.id)

        store.prefs.prepareReminders = true
        store.prefs.prepareLead = 30
        store.prefs.skipPrepare("feed-1@123")
        r.schedule(feeds: makeFeeds(now: now), now: now, enabled: true, lead: 30, skipped: [])
        await settle()
        XCTAssertEqual(center.pending.count, 1)

        await family.load()
        _ = await sync.syncAccount(try XCTUnwrap(family.account), prefs: store.prefs) { enabled, lead in
            await family.setFeedPrepPrefs(enabled: enabled, leadMin: lead)
        }
        XCTAssertNotNil(family.account)

        store.wipeLocal()
        family.reset()
        sync.reset()
        r.clear()
        await settle()

        XCTAssertFalse(store.prefs.prepareReminders)
        XCTAssertEqual(store.prefs.prepareLead, PrepareReminders.defaultLead)
        XCTAssertTrue(store.prefs.skippedPrepares.isEmpty)
        XCTAssertNil(family.account)
        XCTAssertFalse(family.feedPrepServerEnabled)
        XCTAssertTrue(center.pending.isEmpty)
    }

    // MARK: 7. r2 Regression Tests (Cold Wake, Kill Switch Snooze, Multi-Baby Reconcile, Save Coalescing, Twin Skip Scoping, Precedence)

    func testColdBackgroundWakePersistsAPNsAndServerEnabledAvoidingDuplicateLocalAlerts() async throws {
        let now = t(14, 0)
        let mock = MockAPIClient(clock: { now }, seed: false)
        mock.feedPrepServerEnabled = true
        let deviceDefaults = UserDefaults(suiteName: "lull.lul187.cold.dev.\(UUID().uuidString)")!
        let familyDefaults = UserDefaults(suiteName: "lull.lul187.cold.fam.\(UUID().uuidString)")!

        // Launch 1: user registers APNs and loads account while online.
        let r1 = DeviceRegistrar(api: mock, defaults: deviceDefaults)
        let f1 = FamilyModel(api: mock, defaults: familyDefaults, clock: { now }, calendar: cal)
        await r1.register(token: String(repeating: "ab", count: 32), build: "1.1.4 (1)")
        await f1.load()
        XCTAssertTrue(r1.isAPNsRegistered)
        XCTAssertTrue(f1.feedPrepServerEnabled)
        XCTAssertEqual(f1.knownFeedPrepServerEnabled, true)

        // Launch 2: cold background wake (RootView.task never runs; neither register() nor family.load() called yet).
        let r2 = DeviceRegistrar(api: mock, defaults: deviceDefaults)
        let f2 = FamilyModel(api: mock, defaults: familyDefaults, clock: { now }, calendar: cal)
        XCTAssertTrue(r2.isAPNsRegistered, "persisted APNs registration survives cold launch")
        XCTAssertTrue(f2.feedPrepServerEnabled, "persisted feedPrepServerEnabled survives cold launch")
        XCTAssertEqual(f2.knownFeedPrepServerEnabled, true)

        let center = FakeCenter()
        let reminders = makeReminders(center, babyID: mock.baby.id)
        let serverActive = PrepareReminders.shouldUseServer(
            signedIn: true,
            isFree: false,
            planNotRefreshed: false,
            apnsRegistered: r2.isAPNsRegistered,
            serverEnabled: f2.feedPrepServerEnabled
        )
        XCTAssertTrue(serverActive, "cold wake stays in server mode (no duplicate local prep.* alerts)")
        if serverActive {
            reminders.clear()
        } else {
            reminders.schedule(feeds: makeFeeds(now: now), now: now, enabled: true, lead: 15, skipped: [])
        }
        await settle()
        XCTAssertTrue(center.pending.isEmpty, "0 local prep.* alerts scheduled on cold background wake")

        // Sign-out clears persisted state so the next account starts clean.
        r2.reset()
        f2.reset()
        let r3 = DeviceRegistrar(api: mock, defaults: deviceDefaults)
        let f3 = FamilyModel(api: mock, defaults: familyDefaults, clock: { now }, calendar: cal)
        XCTAssertFalse(r3.isAPNsRegistered)
        XCTAssertFalse(f3.feedPrepServerEnabled)
        XCTAssertNil(f3.knownFeedPrepServerEnabled)

        // Switching to a different account drops any prior persisted feedPrepServerEnabled flag.
        familyDefaults.set("m-old-user", forKey: "family.account")
        familyDefaults.set(true, forKey: "family.feedPrepServerEnabled")
        mock.feedPrepServerEnabled = false
        let f4 = FamilyModel(api: mock, defaults: familyDefaults, clock: { now }, calendar: cal)
        await f4.load()
        XCTAssertFalse(f4.feedPrepServerEnabled)
        XCTAssertEqual(f4.knownFeedPrepServerEnabled, false)
    }

    func testPrepSnoozeWithDecisionIDFallsBackToLocalWhenKillSwitchIsOffAndNoOpsWhenFree() async throws {
        let now = t(14, 25)
        let (store, mock) = try makeStore(now: now)
        await store.refresh()
        let key = FeedPrediction.loggedKey(try XCTUnwrap(store.feedPredictions.first))

        let content = UNMutableNotificationContent()
        content.categoryIdentifier = PrepareCategory.id
        content.title = "Prepare about 120 ml"
        content.userInfo = ["babyId": mock.baby.id, "prediction": key, "decisionId": "feed-1:feed_prep"]

        // Kill switch OFF while online: MUST NOT take server-only snooze branch (server would silently drop it).
        let centerOff = FakeCenter()
        let rOff = makeReminders(centerOff, babyID: mock.baby.id)
        await rOff.handleAction(
            PrepareCategory.snooze,
            content: content,
            store: store,
            shouldUseServer: false,
            isFree: false,
            serverEnabled: false
        )
        XCTAssertFalse(mock.pushedEvents.contains { $0.type == EventKind.decision }, "must not send server-only snooze when kill switch is OFF")
        let expectedID = PrepareReminders.snoozePrefix + key
        XCTAssertEqual(centerOff.addedAsyncIDs, [expectedID], "falls back to local async snooze")
        XCTAssertNotNil(centerOff.pending[expectedID])

        // Free tier: no server snooze AND no local snooze.
        let centerFree = FakeCenter()
        let rFree = makeReminders(centerFree, babyID: mock.baby.id)
        await rFree.handleAction(
            PrepareCategory.snooze,
            content: content,
            store: store,
            shouldUseServer: false,
            isFree: true,
            serverEnabled: true
        )
        XCTAssertFalse(mock.pushedEvents.contains { $0.type == EventKind.decision }, "Free tier sends no snooze decision")
        XCTAssertTrue(centerFree.addedAsyncIDs.isEmpty, "Free tier schedules no local snooze")
    }

    func testReconcileAllDeliveredClearsAllBabiesOnFreeAndPullsOtherBabyOnForeground() async throws {
        let now = t(14, 25)
        let (store, mock) = try makeStore(now: now)
        let mia = BabyDTO(id: MockAPIClient.secondBabyID, name: "Mia", birthDate: "2026-02-14", dueDate: nil, feedingTypes: ["formula"], pronoun: "she")
        mock.addBaby(mia, awakeDay: false)
        mock.usePlan(bottlePlan(), baby: mia.id)
        for e in bottleHistory(now: now) { mock.serverUpsert(e, baby: mia.id) }
        _ = await store.refreshBabies()
        await store.refresh()
        XCTAssertEqual(store.currentBabyID, mock.baby.id.lowercased())

        let key = "feed-1@\(Int(t(14, 25).timeIntervalSince1970))"
        // Caregiver A logs Mia's bottle on server while this phone (in Low Power Mode) missed the silent push.
        let bottleForMia = EventDTO(
            id: "33333333-0000-4000-8000-0000000000a3",
            type: EventKind.bottle,
            start: now,
            end: now,
            payload: ["milk": "formula", "offeredMl": 120, "takenMl": 120],
            updatedAt: now,
            memberId: "m-caregiver-a"
        )
        mock.serverUpsert(bottleForMia, baby: mia.id)

        let center = FakeCenter()
        center.delivered = [
            (id: "banner-theo", babyId: mock.baby.id, prediction: key),
            (id: "banner-mia", babyId: mia.id, prediction: key),
        ]
        let r = makeReminders(center, babyID: mock.baby.id)

        // Foreground active: pulls Mia (because Mia has a delivered banner) and clears Mia's stale banner while keeping Theo's active banner.
        await r.reconcileAllDelivered(store: store, isFree: false, pullOtherBabies: true)
        XCTAssertEqual(center.delivered.map(\.id), ["banner-theo"], "Mia's stale banner cleared via pullOther; Theo's active banner kept")

        // Downgrade to Free: clears ALL delivered PREPARE_BOTTLE banners across every baby.
        center.delivered = [
            (id: "banner-theo", babyId: mock.baby.id, prediction: key),
            (id: "banner-mia", babyId: mia.id, prediction: key),
        ]
        await r.reconcileAllDelivered(store: store, isFree: true)
        XCTAssertTrue(center.delivered.isEmpty, "Free downgrade clears delivered banners for ALL babies")
    }

    func testFeedPrepSaveErrorsStayLocalRollBackConsistentlyAndCoalesceRapidChanges() async throws {
        let now = t(14, 0)
        let mock = MockAPIClient(clock: { now }, seed: false)
        mock.feedPrepEnabled = false
        mock.feedPrepLeadMin = 15
        let defaults = UserDefaults(suiteName: "lull.lul187.save.\(UUID().uuidString)")!
        let prefs = LogPrefs(defaults: defaults)
        let family = FamilyModel(api: mock, defaults: defaults, clock: { now }, calendar: cal)
        let sync = FeedPrepSync()
        family.onAccountLoaded = { account in
            _ = sync.reconcileLocal(with: account, prefs: prefs)
        }
        await family.load()

        // 1. Offline failure: sets feedPrepError (NOT family.errorMessage) and rolls prefs back to baseline.
        mock.failOnce["setFeedPrepPrefs"] = .offline
        let failed = await sync.save(enabled: true, leadMin: 15, prefs: prefs) { en, lead in
            await family.setFeedPrepPrefs(enabled: en, leadMin: lead)
        }
        XCTAssertFalse(failed)
        XCTAssertNotNil(family.feedPrepError, "inline error surfaced in Notifications")
        XCTAssertNil(family.errorMessage, "must NOT leak feed prep errors into CaregiversSection")
        XCTAssertFalse(prefs.prepareReminders, "rolled back local toggle on failure")
        XCTAssertEqual(prefs.prepareLead, 15, "rolled back local lead on failure")

        // 2. Rapid concurrent toggle ON + lead change to 30 min: serialized & coalesced, no clobbering.
        let gate = AsyncGate()
        var callCount = 0
        let firstTask = Task {
            await sync.save(enabled: true, leadMin: 15, prefs: prefs) { en, lead in
                callCount += 1
                if callCount == 1 { await gate.wait() }
                return await family.setFeedPrepPrefs(enabled: en, leadMin: lead)
            }
        }
        await settle()
        XCTAssertTrue(sync.isSaving)

        // While request #1 is still in flight, user changes lead time to 30 min.
        let secondTask = Task {
            await sync.save(enabled: nil, leadMin: 30, prefs: prefs) { en, lead in
                await family.setFeedPrepPrefs(enabled: en, leadMin: lead)
            }
        }
        await settle()
        XCTAssertEqual(prefs.prepareLead, 30, "optimistic lead preserved while request #1 is in flight")
        XCTAssertEqual(mock.feedPrepPatches.count, 0, "request #2 coalesced behind in-flight request #1")

        await gate.open()
        let ok1 = await firstTask.value
        let ok2 = await secondTask.value
        XCTAssertTrue(ok1)
        XCTAssertTrue(ok2)
        XCTAssertFalse(sync.isSaving)
        XCTAssertNil(family.feedPrepError)
        XCTAssertEqual(mock.feedPrepPatches.count, 2)
        XCTAssertEqual(mock.feedPrepPatches[0].enabled, true)
        XCTAssertEqual(mock.feedPrepPatches[0].leadMin, 15)
        XCTAssertNil(mock.feedPrepPatches[1].enabled)
        XCTAssertEqual(mock.feedPrepPatches[1].leadMin, 30)
        XCTAssertEqual(mock.feedPrepEnabled, true)
        XCTAssertEqual(mock.feedPrepLeadMin, 30)
        XCTAssertTrue(prefs.prepareReminders)
        XCTAssertEqual(prefs.prepareLead, 30, "rapid lead change never clobbered by stale request #1 response")

        // 3. Failure on lead change rolls back only leadMin, keeping committed enabled == true.
        mock.failOnce["setFeedPrepPrefs"] = .offline
        let failedLead = await sync.save(enabled: nil, leadMin: 45, prefs: prefs) { en, lead in
            await family.setFeedPrepPrefs(enabled: en, leadMin: lead)
        }
        XCTAssertFalse(failedLead)
        XCTAssertTrue(prefs.prepareReminders, "keeps committed ON state")
        XCTAssertEqual(prefs.prepareLead, 30, "rolls back only failed lead change")
    }

    func testTwinSkipsAreBabyScopedAndDoNotBleedAcrossIdenticalSchedules() async {
        let now = t(14, 0)
        let defaults = UserDefaults(suiteName: "lull.lul187.twins.\(UUID().uuidString)")!
        let prefs = LogPrefs(defaults: defaults)
        let feeds = makeFeeds(now: now)
        let key = FeedPrediction.loggedKey(feeds[0])
        let theoID = "baby-theo", miaID = "baby-mia"

        // Skip feed-1 for Mia only.
        prefs.skipPrepare(key, babyID: miaID)
        XCTAssertTrue(prefs.skippedPrepares(forBaby: miaID).contains(key))
        XCTAssertFalse(prefs.skippedPrepares(forBaby: theoID).contains(key), "skipping Mia must not suppress Theo's identical schedule")

        let center = FakeCenter()
        let miaReminders = makeReminders(center, babyID: miaID)
        let theoReminders = makeReminders(center, babyID: theoID)

        XCTAssertTrue(miaReminders.points(feeds: feeds, now: now, lead: 15, skipped: prefs.skippedPrepares(forBaby: miaID)).isEmpty)
        XCTAssertEqual(theoReminders.points(feeds: feeds, now: now, lead: 15, skipped: prefs.skippedPrepares(forBaby: theoID)).count, 1)

        // Delivered banners: Mia's clears, Theo's stays.
        center.delivered = [
            (id: "d-mia", babyId: miaID, prediction: key),
            (id: "d-theo", babyId: theoID, prediction: key),
        ]
        await miaReminders.reconcileDelivered(activeFeeds: feeds, babyID: miaID, skipped: prefs.skippedPrepares(forBaby: miaID))
        await theoReminders.reconcileDelivered(activeFeeds: feeds, babyID: theoID, skipped: prefs.skippedPrepares(forBaby: theoID))
        XCTAssertEqual(center.delivered.map(\.id), ["d-theo"])

        // Legacy unscoped skip (written by older version) still applies for backwards compatibility.
        let legacyKey = "feed-legacy@\(Int(t(15, 0).timeIntervalSince1970))"
        prefs.skipPrepare(legacyKey)
        XCTAssertTrue(prefs.skippedPrepares(forBaby: theoID).contains(legacyKey))
        XCTAssertTrue(prefs.skippedPrepares(forBaby: miaID).contains(legacyKey))
    }

    func testIsFeedPrepDecisionMatchesServerPrecedence() {
        let now = t(14, 0)
        // promptId with ":" takes strict precedence over category & prediction (matches server/lib/nudges/feed-prep-decision.ts).
        let dreamWithBogusCategory = EventDTO(
            type: EventKind.decision,
            start: now,
            payload: ["choice": "skip", "promptId": "df-1:dream_feed", "category": .string(PrepareCategory.id), "prediction": "df-1@123"]
        )
        XCTAssertFalse(PrepareReminders.isFeedPrepDecision(dreamWithBogusCategory), "non-feed_prep promptId with ':' must return false")

        let feedPrepPrompt = EventDTO(
            type: EventKind.decision,
            start: now,
            payload: ["choice": "skip", "promptId": "feed-1:feed_prep"]
        )
        XCTAssertTrue(PrepareReminders.isFeedPrepDecision(feedPrepPrompt))

        let categoryOnly = EventDTO(
            type: EventKind.decision,
            start: now,
            payload: ["choice": "skip", "category": .string(PrepareCategory.id)]
        )
        XCTAssertTrue(PrepareReminders.isFeedPrepDecision(categoryOnly))

        let predictionOnly = EventDTO(
            type: EventKind.decision,
            start: now,
            payload: ["choice": "skip", "prediction": "feed-1@1797000300"]
        )
        XCTAssertTrue(PrepareReminders.isFeedPrepDecision(predictionOnly))

        let wakeDecision = EventDTO(
            type: EventKind.decision,
            start: now,
            payload: ["choice": "ten_more", "promptId": "nap-1:should_wake_by", "category": "WAKE"]
        )
        XCTAssertFalse(PrepareReminders.isFeedPrepDecision(wakeDecision))
    }

    func testFeedPrepSkipAndSnoozeDecisionsAreHiddenInTodayTimelineAndHistoryWeek() {
        let now = t(14, 0)
        let baby = BabyRef(name: "Theo", pronoun: .he)

        let prepSkip = EventDTO(
            id: "prep-skip",
            type: EventKind.decision,
            start: t(13, 30),
            payload: [
                "choice": "skip",
                "promptId": "feed-1:feed_prep",
                "category": .string(PrepareCategory.id),
                "prediction": "feed-1@1797000300",
            ],
            updatedAt: t(13, 30)
        )
        let prepSnooze = EventDTO(
            id: "prep-snooze",
            type: EventKind.decision,
            start: t(13, 35),
            payload: [
                "choice": "ten_more",
                "promptId": "feed-1:feed_prep",
                "category": .string(PrepareCategory.id),
                "prediction": "feed-1@1797000300",
            ],
            updatedAt: t(13, 35)
        )
        let categoryOnlyPrepSkip = EventDTO(
            id: "prep-cat-only",
            type: EventKind.decision,
            start: t(13, 36),
            payload: ["choice": "skip", "category": .string(PrepareCategory.id)],
            updatedAt: t(13, 36)
        )
        let predictionOnlyPrepSnooze = EventDTO(
            id: "prep-pred-only",
            type: EventKind.decision,
            start: t(13, 37),
            payload: ["choice": "ten_more", "prediction": "feed-2@1797011100"],
            updatedAt: t(13, 37)
        )
        let dreamSkip = EventDTO(
            id: "dream-skip",
            type: EventKind.decision,
            start: t(13, 40),
            payload: FeedPrediction.skipDecision(rowID: "dream-1"),
            updatedAt: t(13, 40)
        )

        // 1. DecisionText.hidesInTimeline hides all feed_prep skip/snooze variants, but keeps dream-feed skip visible.
        XCTAssertTrue(DecisionText.hidesInTimeline(prepSkip), "feed_prep skip must be hidden from timeline and History")
        XCTAssertTrue(DecisionText.hidesInTimeline(prepSnooze), "feed_prep ten_more must be hidden from timeline and History")
        XCTAssertTrue(DecisionText.hidesInTimeline(categoryOnlyPrepSkip), "PREPARE_BOTTLE category-only skip must be hidden")
        XCTAssertTrue(DecisionText.hidesInTimeline(predictionOnlyPrepSnooze), "prediction-@ fallback ten_more must be hidden")
        XCTAssertFalse(DecisionText.hidesInTimeline(dreamSkip), "dream-feed skip must remain visible in timeline and History")

        let prepOnly = [prepSkip, prepSnooze, categoryOnlyPrepSkip, predictionOnlyPrepSnooze]
        let mixed = prepOnly + [dreamSkip]

        // 2. TodayTimeline: feed_prep decisions never appear; dream-feed skip still renders.
        let prepOnlyTimeline = TodayTimeline.sections(events: prepOnly, plan: nil, now: now, calendar: cal, baby: baby)
        XCTAssertTrue(prepOnlyTimeline.flatMap(\.entries).isEmpty, "feed_prep decisions alone must produce no TodayTimeline rows")

        let mixedTimeline = TodayTimeline.sections(events: mixed, plan: nil, now: now, calendar: cal, baby: baby)
        let mixedEntries = mixedTimeline.flatMap(\.entries)
        XCTAssertEqual(mixedEntries.map(\.id), ["decision-dream-skip"])
        XCTAssertEqual(mixedEntries.first?.title, "Feed Theo?")
        XCTAssertTrue(mixedEntries.first?.detail.contains("Skip") == true)

        // 3. HistoryWeek / HistoryDay: feed_prep decisions never appear in day rows or week day-chip dots; dream-feed skip still does.
        XCTAssertTrue(HistoryDay.events(on: now, in: prepOnly, calendar: cal).isEmpty, "feed_prep decisions must be hidden from HistoryDay.events")
        XCTAssertTrue(HistoryDay.daysWithEntries(prepOnly, calendar: cal).isEmpty, "feed_prep decisions alone must not mark a HistoryWeek day chip")

        let historyEvents = HistoryDay.events(on: now, in: mixed, calendar: cal)
        XCTAssertEqual(historyEvents.map(\.id), ["dream-skip"])
        XCTAssertEqual(HistoryDay.daysWithEntries(mixed, calendar: cal), [cal.startOfDay(for: now)])
    }

    func testFeedPrepSnoozeDoesNotSuppressLiveActivityProjection() throws {
        var bottleRow = PlanRow(id: "feed-1", kind: PlanKind.feed, earliest: t(13, 50), likely: t(14, 0), latest: t(14, 20))
        bottleRow.method = "bottle"
        bottleRow.volumeMl = VolumeRange(min: 110, max: 130)
        let plan = PlanDTO(rows: [bottleRow], dayStart: t(7, 0), createdAt: t(7, 0))

        let upcomingNow = t(13, 45)
        let dueNow = t(14, 2)
        let prepSnoozeUpcoming = EventDTO(
            id: "prep-snooze-1",
            type: EventKind.decision,
            start: t(13, 43),
            payload: [
                "choice": "ten_more",
                "promptId": "feed-1:feed_prep",
                "category": .string(PrepareCategory.id),
                "prediction": .string("feed-1@\(Int(bottleRow.earliest.timeIntervalSince1970))"),
            ],
            updatedAt: t(13, 43)
        )
        let prepSnoozeDue = EventDTO(
            id: "prep-snooze-2",
            type: EventKind.decision,
            start: t(13, 58),
            payload: [
                "choice": "ten_more",
                "promptId": "feed-1:feed_prep",
                "category": .string(PrepareCategory.id),
                "prediction": .string("feed-1@\(Int(bottleRow.earliest.timeIntervalSince1970))"),
            ],
            updatedAt: t(13, 58)
        )
        let realFeedSnooze = EventDTO(
            id: "la-feed-snooze",
            type: EventKind.decision,
            start: t(13, 43),
            payload: ["choice": "ten_more", "promptId": "feed-1:feed"],
            updatedAt: t(13, 43)
        )

        // 1. Upcoming bottle feed: feed_prep ten_more must NOT snooze rowSnoozeUntil or hide Live Activity; real feed ten_more MUST snooze.
        XCTAssertNil(LiveActivityProjection.rowSnoozeUntil("feed-1", live: [prepSnoozeUpcoming], now: upcomingNow))
        let upcomingState = try XCTUnwrap(LiveActivityProjection.project(LiveActivityProjection.Input(
            babyName: "Theo", colorIndex: 2, babyCount: 1, dreamFeedOn: false,
            plan: plan, events: [prepSnoozeUpcoming], now: upcomingNow, isNight: false, nightStartedAt: nil, calendar: cal
        )))
        XCTAssertEqual(upcomingState.phaseKind, .feedUpcoming)
        XCTAssertEqual(upcomingState.planRowId, "feed-1")

        XCTAssertNotNil(LiveActivityProjection.rowSnoozeUntil("feed-1", live: [realFeedSnooze], now: upcomingNow))
        XCTAssertNil(LiveActivityProjection.project(LiveActivityProjection.Input(
            babyName: "Theo", colorIndex: 2, babyCount: 1, dreamFeedOn: false,
            plan: plan, events: [realFeedSnooze], now: upcomingNow, isNight: false, nightStartedAt: nil, calendar: cal
        )), "real feed Live Activity ten_more must still snooze projection")

        // 2. Due bottle feed: feed_prep ten_more must NOT suppress feed_due Live Activity.
        let dueState = try XCTUnwrap(LiveActivityProjection.project(LiveActivityProjection.Input(
            babyName: "Theo", colorIndex: 2, babyCount: 1, dreamFeedOn: false,
            plan: plan, events: [prepSnoozeDue], now: dueNow, isNight: false, nightStartedAt: nil, calendar: cal
        )))
        XCTAssertEqual(dueState.phaseKind, .feedDue)
        XCTAssertEqual(dueState.planRowId, "feed-1")

        // 3. Segmented night feed: feed_prep ten_more must NOT hide the next segmented night feed; real feed ten_more MUST snooze it.
        var nightFeedRow = PlanRow(id: "feed-night-1", kind: PlanKind.feed, earliest: t(22, 20), likely: t(22, 30), latest: t(22, 50))
        nightFeedRow.method = "bottle"
        nightFeedRow.volumeMl = VolumeRange(min: 110, max: 130)
        let nightPlan = PlanDTO(rows: [nightFeedRow], dayStart: t(7, 0), createdAt: t(7, 0))
        let openNight = EventDTO(id: "sleep-night", type: EventKind.sleep, start: t(20, 0), end: nil, updatedAt: t(20, 0))
        let nightNow = t(21, 0)
        let nightPrepSnooze = EventDTO(
            id: "prep-snooze-night",
            type: EventKind.decision,
            start: t(20, 58),
            payload: [
                "choice": "ten_more",
                "promptId": "feed-night-1:feed_prep",
                "category": .string(PrepareCategory.id),
                "prediction": .string("feed-night-1@\(Int(nightFeedRow.earliest.timeIntervalSince1970))"),
            ],
            updatedAt: t(20, 58)
        )
        let nightRealSnooze = EventDTO(
            id: "la-night-feed-snooze",
            type: EventKind.decision,
            start: t(20, 58),
            payload: ["choice": "ten_more", "promptId": "feed-night-1:feed"],
            updatedAt: t(20, 58)
        )

        let segmentedState = try XCTUnwrap(LiveActivityProjection.project(LiveActivityProjection.Input(
            babyName: "Theo", colorIndex: 2, babyCount: 1, dreamFeedOn: false,
            plan: nightPlan, events: [openNight, nightPrepSnooze], now: nightNow,
            isNight: true, nightStartedAt: t(20, 0), birthDate: "2026-11-20", calendar: cal
        )))
        XCTAssertEqual(segmentedState.segmentedNight, true)
        XCTAssertEqual(segmentedState.planRowId, "feed-night-1")

        XCTAssertNil(LiveActivityProjection.project(LiveActivityProjection.Input(
            babyName: "Theo", colorIndex: 2, babyCount: 1, dreamFeedOn: false,
            plan: nightPlan, events: [openNight, nightRealSnooze], now: nightNow,
            isNight: true, nightStartedAt: t(20, 0), birthDate: "2026-11-20", calendar: cal
        )), "real feed ten_more must still snooze segmented night feed")

        // 4. wakeSnoozeUntil also ignores feed_prep decisions while preserving real sleep snoozes.
        let napSleep = EventDTO(id: "nap-sleep", type: EventKind.sleep, start: t(12, 30), end: nil, updatedAt: t(12, 30))
        let bogusPrepSleepSnooze = EventDTO(
            id: "prep-nap-snooze",
            type: EventKind.decision,
            start: t(13, 43),
            payload: ["choice": "ten_more", "promptId": "n1:feed_prep", "category": .string(PrepareCategory.id)],
            updatedAt: t(13, 43)
        )
        let realWakeSnooze = EventDTO(
            id: "real-wake-snooze",
            type: EventKind.decision,
            start: t(13, 43),
            payload: ["choice": "ten_more", "promptId": "n1:should_wake_by", "category": "WAKE"],
            updatedAt: t(13, 43)
        )
        XCTAssertNil(LiveActivityProjection.wakeSnoozeUntil(napSleep, rowId: "n1", live: [bogusPrepSleepSnooze], now: upcomingNow))
        XCTAssertNotNil(LiveActivityProjection.wakeSnoozeUntil(napSleep, rowId: "n1", live: [realWakeSnooze], now: upcomingNow))
    }
}
