import Foundation

enum APIError: Error, Equatable {
    case offline
    case unauthorized
    case server(Int, String)
    /// 409 `stale`: the stored event is newer than this edit or delete. The stored event is in the answer.
    case stale(EventDTO)
    /// The server answered 2xx but the body did not decode. The write itself was accepted.
    case undecodable
    /// 409 `open_sleep` (LUL-112): the baby already has an open sleep, and this build asked for the answer. Nothing was saved.
    case openSleep(OpenSleepInfo?)
}

/// What the app tells the server about this install: `PATCH /api/device`.
struct DeviceInfo: Encodable, Equatable {
    /// Nil before the parent has allowed notifications: the server takes any of the fields.
    var apnsToken: String?
    /// The push-to-start token of Lull's Live Activities (`Activity.pushToStartTokenUpdates`): the server starts a card with it.
    /// Nil leaves the server's as it is; `clearsLiveActivityStartToken` sends null (Live Activities turned off).
    var liveActivityStartToken: String?
    var clearsLiveActivityStartToken = false
    var apnsEnvironment: String
    var platform = "iphone"
    var appBuild: String
    /// The tools this build can run (spec 5.3). The server gives the model only the tools listed here, so without it
    /// there is no plan and no chat tools. Agreed with the planner.
    var toolManifest = DeviceInfo.supportedTools

    static let supportedTools = [
        "update_plan@1", "set_sleep_gradient@1", "show_decision@1", "ask_question@1", "set_profile_fact@1", "reply@1",
        "log_event@1", "edit_event@1", "delete_event@1", "get_events@1", "get_daily_summaries@1", "get_profile@1", "get_age_reference@1",
        "feed_prep_push@1",
    ]

    init(apnsToken: String? = nil, liveActivityStartToken: String? = nil, clearsLiveActivityStartToken: Bool = false,
         apnsEnvironment: String = DeviceInfo.currentEnvironment, appBuild: String) {
        self.apnsToken = apnsToken; self.liveActivityStartToken = liveActivityStartToken
        self.clearsLiveActivityStartToken = clearsLiveActivityStartToken; self.apnsEnvironment = apnsEnvironment; self.appBuild = appBuild
    }

    private enum CodingKeys: String, CodingKey { case apnsToken, liveActivityStartToken, apnsEnvironment, platform, appBuild, toolManifest }
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        if let apnsToken { try c.encode(apnsToken, forKey: .apnsToken) }
        if let liveActivityStartToken { try c.encode(liveActivityStartToken, forKey: .liveActivityStartToken) }
        else if clearsLiveActivityStartToken { try c.encodeNil(forKey: .liveActivityStartToken) }
        // The environment belongs to the tokens: sent with either one (a phone with alerts off can still have a start token, and a
        // sandbox build must not be taken for production), left out with neither.
        if apnsToken != nil || liveActivityStartToken != nil { try c.encode(apnsEnvironment, forKey: .apnsEnvironment) }
        try c.encode(platform, forKey: .platform); try c.encode(appBuild, forKey: .appBuild); try c.encode(toolManifest, forKey: .toolManifest)
    }

    /// A build run from Xcode gets tokens from the APNs sandbox; a release build from production.
    static var currentEnvironment: String {
        #if DEBUG
        "sandbox"
        #else
        "production"
        #endif
    }
}

/// Which baby a request is about. The store sets it around every baby-scoped call (events, sync, plan, chat, questions,
/// onboarding, `PATCH /baby`); the HTTP client sends it as `X-Lull-Baby`. A queued write is sent with its own baby's id,
/// not the baby on screen. Family routes (settings, models, device, account) are called outside a scope.
extension APIClient {
    func answerQuestion(id: String, answers: [QuestionAnswer]) async throws -> ChatTurn {
        try await answerQuestion(id: id, answers: answers, surface: nil)
    }
}

enum BabyScope {
    @TaskLocal static var current: String?
    static let header = "X-Lull-Baby"
}

/// A write made by a Lock Screen button (`commit`) or its Undo (`undo`). The queue keeps it with the write and the HTTP client sends it as
/// `X-Lull-Widget-Action` on `POST /events`, `PATCH /events/:id` and `DELETE /events/:id`, so the server holds the partner pushes back
/// while the card shows its 10-second Undo, and lets them go on Undo.
enum WidgetActionScope {
    @TaskLocal static var current: String?
    static let header = "X-Lull-Widget-Action"
    static let commit = "commit"
    static let undo = "undo"
}

/// Body of `PUT /api/live-activities`: this device's push token for one baby's Live Activity.
struct LiveActivityRegistration: Encodable, Equatable {
    var activityId: String
    var babyId: String
    var pushToken: String
    var apnsEnvironment: String? = DeviceInfo.currentEnvironment
}

/// The server's error code in a JSON error body (`{"error":{"code":"..."}}`), or nil.
extension APIError {
    var code: String? {
        guard case .server(_, let body) = self, let data = body.data(using: .utf8),
              let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let e = o["error"] as? [String: Any] else { return nil }
        return e["code"] as? String
    }
    /// 404 `baby_not_found`: the baby was removed (by another phone) or is not in this family.
    var isBabyNotFound: Bool { if case .server(404, _) = self { return code == "baby_not_found" }; return false }
    /// 409 `app_update_required`: a write without `X-Lull-Baby` while the family has 2 or more babies.
    var isAppUpdateRequired: Bool { if case .server(409, _) = self { return code == "app_update_required" }; return false }
    /// 402 `subscription_required`: AI routes paused while the family is on the free tier.
    var isSubscriptionRequired: Bool { if case .server(402, _) = self { return code == "subscription_required" }; return false }
}

/// Body of `POST /api/babies`. `id` is made on the phone, so a retry returns the same baby.
struct NewBaby: Encodable, Equatable {
    var id: String
    var name: String
    var pronoun: Pronoun
    var birthDate: String
    var dueDate: String?
    var feedingTypes: [String]
    /// "open" or "off" from the Add baby switch; nil leaves the key out.
    var dreamFeed: DreamFeed? = nil

    private enum CodingKeys: String, CodingKey { case id, name, pronoun, birthDate, dueDate, feedingTypes, dreamFeed }
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id); try c.encode(name, forKey: .name); try c.encode(pronoun, forKey: .pronoun)
        try c.encode(birthDate, forKey: .birthDate); try c.encode(dueDate, forKey: .dueDate); try c.encode(feedingTypes, forKey: .feedingTypes)
        try c.encodeIfPresent(dreamFeed, forKey: .dreamFeed)
    }
}

/// The server API (`server/README.md`) plus the routes the planner task will add (`ios/API.md`, "Proposed").
protocol APIClient: AnyObject {
    /// Server clock minus this phone's clock, in seconds, from the `Date` header or `serverTime` of the last answer.
    /// 0 until one arrived. Times the server sends (`replanAt`) are on its clock.
    var serverTimeOffset: TimeInterval { get }
    // Built on the server.
    func signIn(identityToken: String, nonce: String?, authorizationCode: String?, timeZone: String?) async throws -> SessionDTO
    func sync(since: String?, limit: Int) async throws -> SyncPage
    func pushEvents(_ events: [EventDTO]) async throws -> PushResponse
    /// `updatedAt` is the clock of this change; without it the server stamps its own time.
    func deleteEvent(id: String, updatedAt: Date?) async throws -> DeleteResponse
    /// An edit of an event the server has. 404 `not_found`: it is deleted there. 409: the stored event is newer.
    func patchEvent(_ event: EventDTO) async throws -> EventResponse
    func registerDevice(_ device: DeviceInfo) async throws
    /// `PUT /api/live-activities`: the push token of a Live Activity on this device (one per baby; a newer activity replaces the older).
    func upsertLiveActivity(_ registration: LiveActivityRegistration) async throws
    /// `DELETE /api/live-activities/:activityId`: the activity ended on this device. Idempotent.
    func deleteLiveActivity(activityId: String) async throws
    /// `PATCH /api/baby`: name, birth date, due date, feeding types.
    func updateBaby(_ fields: BabyFields) async throws -> BabyDTO
    /// A `PATCH /api/baby` that changes only the pronoun.
    func patchBaby(_ patch: BabyPatch) async throws -> BabyDTO
    func signOut() async throws
    func deleteAccount() async throws
    /// `POST /api/device/watch` (iPhone only; 429 `rate_limited` after 10 an hour): the device token of this iPhone's paired Apple Watch.
    /// `watchKey` is the Watch's own random UUID (sent by the Watch, never a directory id): minting again replaces only that Watch's token
    /// (a nil key replaces only key-less legacy tokens). At most 5 Watches stay paired; signing this iPhone out ends all their sessions.
    func mintWatchToken(appBuild: String?, watchKey: String?) async throws -> String
    /// `DELETE /api/device/watch[?watchKey=<uuid>]`: ends one Watch's session (a malformed key is a 400 and revokes nothing), or with a nil
    /// key ALL of this iPhone's Watches, without signing the iPhone out.
    func revokeWatchToken(watchKey: String?) async throws
    // Family: members, invites and roles (ios/API.md).
    /// `GET /api/account`.
    func account() async throws -> AccountDTO
    /// `PATCH /api/account` `{ displayName }`: only your own name.
    func setDisplayName(_ name: String) async throws -> AccountDTO
    /// `PATCH /api/account` `{ feedPrepEnabled?, feedPrepLeadMin? }`: only your own feed prep reminder setting.
    func setFeedPrepPrefs(enabled: Bool?, leadMin: Int?) async throws -> AccountDTO
    /// `POST /api/invites`: owners only (403 `owner_required`). 409 `family_full` at 6 caregivers; 429 `rate_limited`.
    func createInvite() async throws -> InviteDTO
    /// `DELETE /api/invites/:id`: owners only. 409 `invite_used`.
    func cancelInvite(id: String) async throws
    /// `GET /api/invites/:token/preview` (no sign-in): 404 `invite_not_found`, 410 `invite_expired` / `invite_used`.
    func previewInvite(token: String) async throws -> InvitePreviewDTO
    /// `POST /api/invites/:token/accept`: 409 `leave_confirmation_required` (with `willDeleteOldFamily`) unless `leaveAndDelete`;
    /// 409 `owner_must_transfer`, `already_in_family`, `family_full`.
    func acceptInvite(token: String, leaveAndDelete: Bool) async throws -> AcceptInviteResponse
    /// `POST /api/members/:id/owner`: owners only.
    func makeOwner(memberID: String) async throws -> AccountDTO
    /// `DELETE /api/members/:id`: owners only. 409 `cannot_remove_self`.
    func removeMember(id: String) async throws
    /// `POST /api/account/leave`: 409 `owner_must_transfer` for the last owner while others remain.
    func leaveFamily() async throws
    // Babies (family routes: no `X-Lull-Baby`).
    /// `GET /api/babies`: every baby in the family, oldest first.
    func babies() async throws -> BabyList
    /// `POST /api/babies`. 409 `baby_limit` at the family's limit (`BabiesModel.limit`).
    func createBaby(_ baby: NewBaby) async throws -> BabyDTO
    /// `PATCH /api/babies/:id`. 404 `baby_not_found`. `replanAt` when the change makes the server plan again (the Dream feed switch).
    func updateBaby(id: String, _ fields: BabyFields) async throws -> BabySaved
    /// `DELETE /api/babies/:id`: for good, with the baby's log, plan and chat. 409 `last_baby`.
    func deleteBaby(id: String) async throws
    // Proposed: not on the server yet. A 404 is answered calmly (see `AppStore`).
    func chatHistory() async throws -> ChatHistoryDTO
    func sendChat(_ text: String) async throws -> ChatTurn
    /// `POST /api/chat` as a stream (`Accept: text/event-stream`): the reply as it is written, ending with `done`. Errors before the stream
    /// starts keep their HTTP status (`APIError`); a break after it started throws `ChatStreamFailure.dropped`. An older server that
    /// answers JSON gives one `done`.
    func streamChat(_ text: String) -> AsyncThrowingStream<ChatStreamEvent, Error>
    /// `surface`: where the app shows the question (`X-Lull-Surface`, LUL-86); a doctor line the answer triggers carries it. Nil for
    /// onboarding (the server knows that set) and for a caller that does not say (the server takes Home).
    func answerQuestion(id: String, answers: [QuestionAnswer], surface: DoctorLineOrigin?) async throws -> ChatTurn
    func settings() async throws -> SettingsDTO
    /// Every model that can call tools, the recommended ones first. `query` narrows it on the server (the app filters on the phone).
    func models(query: String?) async throws -> [ModelInfo]
    func updateSettings(model: String?, reasoning: String?) async throws -> SettingsDTO
    func setKey(_ key: String) async throws -> SettingsDTO
    /// LUL-7: the Standard / Pro owner's opt-in to their own OpenRouter key (`PATCH /settings { preferByok }`).
    func setPreferByok(_ on: Bool) async throws -> SettingsDTO
    /// LUL-34: the owner's volume unit (`PATCH /settings { volumeUnit }`); a caregiver gets `403 owner_required`.
    func setVolumeUnit(_ unit: VolumeUnit) async throws -> SettingsDTO
    /// Deletes the stored key and turns optional BYOK off in one step (`DELETE /settings/key`): back to Lull's included AI.
    func deleteKey() async throws -> SettingsDTO
    func debugCalls() async throws -> [DebugCall]
    /// LUL-68: `GET /debug/calls?group=turn`, the last planner turns with their calls. An older server answers 404.
    func debugTurns() async throws -> [DebugTurn]
    /// `POST /api/onboarding/questions`: one set of 3 to 6 questions the model writes for this baby.
    func onboardingQuestions() async throws -> QuestionDTO
    /// `POST /api/plan`: plan now (for example `onboarding`, once today's events are written).
    func requestPlan(reason: String) async throws -> PlanUpdate
    /// `GET /api/plan`: the plan in force. Pulled a few seconds after `update.replanAt`.
    func fetchPlan() async throws -> PlanUpdate
    // Billing (StoreKit 2 + server entitlement status).
    /// `GET /api/billing/status`: authoritative family entitlement tier, status, and banner flags.
    func billingStatus() async throws -> BillingStatusDTO
    /// `POST /api/billing/sync`: verifies both StoreKit 2 JWS payloads and returns updated billing status.
    func syncBilling(signedTransactionInfo: String, signedRenewalInfo: String) async throws -> BillingStatusDTO
    /// `POST /api/telemetry`: one unlinked funnel event (`Telemetry`).
    func sendTelemetry(_ payload: TelemetryPayload) async throws
}

extension APIClient {
    /// The default: one JSON call, as one `done`.
    func streamChat(_ text: String) -> AsyncThrowingStream<ChatStreamEvent, Error> {
        AsyncThrowingStream { c in
            let task = Task {
                do { c.yield(.done(try await sendChat(text))); c.finish() } catch { c.finish(throwing: error) }
            }
            c.onTermination = { _ in task.cancel() }
        }
    }
}

final class HTTPAPIClient: APIClient {
    let base: URL
    let session: URLSession
    let tokenProvider: () -> String?
    /// `X-Lull-Device`: the APNs token, so the server does not send this device the silent push for its own write.
    let deviceProvider: () -> String?

    static let appVersionHeader = "X-Lull-App-Version"

    /// "1.0 (42)": goes in the device block of the sign-in.
    let appBuild: String
    /// "1.1": marketing version (`CFBundleShortVersionString`), sent as `X-Lull-App-Version` when non-empty.
    let appVersion: String?

    init(base: URL = URL(string: "https://lull.family/api")!, session: URLSession = .shared, tokenProvider: @escaping () -> String?,
         deviceProvider: @escaping () -> String? = { nil }, appBuild: String = DeviceRegistrar.bundleBuild(),
         appVersion: String? = DeviceRegistrar.bundleShortVersion()) {
        self.base = base; self.session = session; self.tokenProvider = tokenProvider; self.deviceProvider = deviceProvider; self.appBuild = appBuild
        let trimmed = appVersion?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.appVersion = trimmed.flatMap { $0.isEmpty ? nil : $0 }
    }

    /// A call that waits for a model (the first plan, the onboarding questions) can take a minute.
    static let modelCallTimeout: TimeInterval = 120

    private let offsetLock = NSLock()
    nonisolated(unsafe) private var offset: TimeInterval = 0
    var serverTimeOffset: TimeInterval { offsetLock.withLock { offset } }
    private func noteServerTime(_ t: Date) { offsetLock.withLock { offset = t.timeIntervalSinceNow } }

    private static let httpDate: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = TimeZone(identifier: "GMT")
        f.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        return f
    }()

    private func request(_ method: String, _ path: String, query: [URLQueryItem] = [], body: (any Encodable)? = nil,
                         timeout: TimeInterval = 40, headers: [String: String] = [:]) async throws -> Data {
        var url = base
        for part in path.split(separator: "/") { url.append(path: String(part)) }
        if !query.isEmpty, var c = URLComponents(url: url, resolvingAgainstBaseURL: false) {
            c.queryItems = query
            url = c.url ?? url
        }
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.timeoutInterval = timeout
        // A caller's headers first: the ones below (Authorization, X-Lull-Device, X-Lull-Baby, X-Lull-Widget-Action, LUL-75's
        // X-Lull-Hour-Cycle so the times the server writes follow the device's 12/24-hour setting, and X-Lull-App-Version) are set after,
        // so a caller can never override them.
        for (name, value) in headers { req.setValue(value, forHTTPHeaderField: name) }
        if let t = tokenProvider() { req.setValue("Bearer \(t)", forHTTPHeaderField: "Authorization") }
        if let d = deviceProvider() { req.setValue(d, forHTTPHeaderField: "X-Lull-Device") }
        if let b = BabyScope.current { req.setValue(b, forHTTPHeaderField: BabyScope.header) }
        if let w = WidgetActionScope.current { req.setValue(w, forHTTPHeaderField: WidgetActionScope.header) }
        req.setValue(Fmt.hourCycle, forHTTPHeaderField: Fmt.hourCycleHeader)
        if let v = appVersion { req.setValue(v, forHTTPHeaderField: Self.appVersionHeader) }
        // LUL-112: this build asks about an open sleep. A Lock Screen or widget write does not: the server closes the old sleep for it.
        if WidgetActionScope.current == nil { req.setValue(LullCaps.openSleepAsk, forHTTPHeaderField: LullCaps.header) }
        if let body {
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try LullJSON.encoder.encode(AnyEncodable(body))
        }
        let data: Data, resp: URLResponse
        do { (data, resp) = try await session.data(for: req) }
        catch let e as URLError where [.notConnectedToInternet, .networkConnectionLost, .timedOut, .cannotConnectToHost, .cannotFindHost, .dataNotAllowed].contains(e.code) {
            throw APIError.offline
        }
        guard let http = resp as? HTTPURLResponse else { throw APIError.offline }
        if let header = http.value(forHTTPHeaderField: "Date"), let t = Self.httpDate.date(from: header) { noteServerTime(t) }
        if http.statusCode == 401 { throw APIError.unauthorized }
        if http.statusCode == 409, let c = try? LullJSON.decoder.decode(OpenSleepConflictBody.self, from: data), c.error.code == "open_sleep" { throw APIError.openSleep(c.openSleep) }
        if http.statusCode == 409, let stale = try? LullJSON.decoder.decode(DeleteResponse.self, from: data) { throw APIError.stale(stale.event) }
        guard (200..<300).contains(http.statusCode) else {
            throw APIError.server(http.statusCode, String(data: data, encoding: .utf8) ?? "")
        }
        return data
    }

    private func get<T: Decodable>(_ path: String, query: [URLQueryItem] = []) async throws -> T {
        let data = try await request("GET", path, query: query)
        do { return try LullJSON.decoder.decode(T.self, from: data) } catch { throw APIError.undecodable }
    }
    private func send<T: Decodable>(_ method: String, _ path: String, query: [URLQueryItem] = [], _ body: (any Encodable)? = nil,
                                    timeout: TimeInterval = 40, headers: [String: String] = [:]) async throws -> T {
        let data = try await request(method, path, query: query, body: body, timeout: timeout, headers: headers)
        do { return try LullJSON.decoder.decode(T.self, from: data) } catch { throw APIError.undecodable }
    }

    func signIn(identityToken: String, nonce: String?, authorizationCode: String?, timeZone: String?) async throws -> SessionDTO {
        try await send("POST", "auth/apple", SignInBody(identityToken: identityToken, nonce: nonce, authorizationCode: authorizationCode, timeZone: timeZone,
                                                           volumeUnit: VolumeUnit.localeDefault.rawValue, device: SignInDevice(appBuild: appBuild)))
    }
    func sync(since: String?, limit: Int) async throws -> SyncPage {
        var q: [URLQueryItem] = []
        if let since { q.append(URLQueryItem(name: "since", value: since)) }
        q.append(URLQueryItem(name: "limit", value: String(limit)))
        let page: SyncPage = try await get("sync", query: q)
        if let t = page.serverTime { noteServerTime(t) } // finer than the Date header
        return page
    }
    func pushEvents(_ events: [EventDTO]) async throws -> PushResponse { try await send("POST", "events", PushBody(events: events)) }
    func deleteEvent(id: String, updatedAt: Date?) async throws -> DeleteResponse {
        let q = updatedAt.map { [URLQueryItem(name: "updatedAt", value: LullJSON.string($0))] } ?? []
        return try await send("DELETE", "events/\(id)", query: q)
    }
    func patchEvent(_ event: EventDTO) async throws -> EventResponse { try await send("PATCH", "events/\(event.id)", PatchBody(event)) }
    func registerDevice(_ device: DeviceInfo) async throws { _ = try await request("PATCH", "device", body: device) }
    func upsertLiveActivity(_ registration: LiveActivityRegistration) async throws {
        _ = try await BabyScope.$current.withValue(nil) { try await request("PUT", "live-activities", body: registration) }
    }
    func deleteLiveActivity(activityId: String) async throws {
        _ = try await BabyScope.$current.withValue(nil) { try await request("DELETE", "live-activities/\(activityId)") }
    }
    func updateBaby(_ fields: BabyFields) async throws -> BabyDTO {
        let r: BabyResponse = try await send("PATCH", "baby", fields)
        return r.baby
    }
    func patchBaby(_ patch: BabyPatch) async throws -> BabyDTO {
        let r: BabyResponse = try await send("PATCH", "baby", patch)
        return r.baby
    }
    func babies() async throws -> BabyList {
        try await BabyScope.$current.withValue(nil) { try await get("babies") }
    }
    func createBaby(_ baby: NewBaby) async throws -> BabyDTO {
        let r: BabyResponse = try await BabyScope.$current.withValue(nil) { try await send("POST", "babies", baby) }
        return r.baby
    }
    func updateBaby(id: String, _ fields: BabyFields) async throws -> BabySaved {
        let r: BabyResponse = try await BabyScope.$current.withValue(nil) { try await send("PATCH", "babies/\(id)", fields) }
        return BabySaved(baby: r.baby, replanAt: r.replanAt)
    }
    func deleteBaby(id: String) async throws {
        _ = try await BabyScope.$current.withValue(nil) { try await request("DELETE", "babies/\(id)") }
    }
    func signOut() async throws { _ = try await request("POST", "auth/signout") }
    func deleteAccount() async throws { _ = try await request("DELETE", "account") }
    func mintWatchToken(appBuild: String?, watchKey: String?) async throws -> String {
        struct Body: Encodable { var appBuild: String?; var watchKey: String? }
        struct Grant: Decodable { var token: String }
        let g: Grant = try await BabyScope.$current.withValue(nil) { try await send("POST", "device/watch", Body(appBuild: appBuild, watchKey: watchKey)) }
        return g.token
    }
    func revokeWatchToken(watchKey: String?) async throws {
        let query = watchKey.map { [URLQueryItem(name: "watchKey", value: $0)] } ?? []
        _ = try await BabyScope.$current.withValue(nil) { try await request("DELETE", "device/watch", query: query) }
    }

    // Family routes: no `X-Lull-Baby`.
    func account() async throws -> AccountDTO { try await BabyScope.$current.withValue(nil) { try await get("account") } }
    func setDisplayName(_ name: String) async throws -> AccountDTO {
        try await BabyScope.$current.withValue(nil) { try await send("PATCH", "account", ["displayName": name]) }
    }
    func setFeedPrepPrefs(enabled: Bool?, leadMin: Int?) async throws -> AccountDTO {
        try await BabyScope.$current.withValue(nil) {
            try await send("PATCH", "account", FeedPrepPatch(feedPrepEnabled: enabled, feedPrepLeadMin: leadMin))
        }
    }
    func createInvite() async throws -> InviteDTO {
        let r: InviteResponse = try await BabyScope.$current.withValue(nil) { try await send("POST", "invites", [String: String]()) }
        return r.invite
    }
    func cancelInvite(id: String) async throws { _ = try await BabyScope.$current.withValue(nil) { try await request("DELETE", "invites/\(id)") } }
    func previewInvite(token: String) async throws -> InvitePreviewDTO {
        try await BabyScope.$current.withValue(nil) { try await get("invites/\(token)/preview") }
    }
    func acceptInvite(token: String, leaveAndDelete: Bool) async throws -> AcceptInviteResponse {
        struct Body: Encodable { var leaveAndDelete: Bool }
        return try await BabyScope.$current.withValue(nil) { try await send("POST", "invites/\(token)/accept", Body(leaveAndDelete: leaveAndDelete)) }
    }
    func makeOwner(memberID: String) async throws -> AccountDTO {
        try await BabyScope.$current.withValue(nil) { try await send("POST", "members/\(memberID)/owner", [String: String]()) }
    }
    func removeMember(id: String) async throws { _ = try await BabyScope.$current.withValue(nil) { try await request("DELETE", "members/\(id)") } }
    func leaveFamily() async throws { _ = try await BabyScope.$current.withValue(nil) { try await request("POST", "account/leave") } }

    // Proposed routes.
    func chatHistory() async throws -> ChatHistoryDTO { try await get("chat") }
    func sendChat(_ text: String) async throws -> ChatTurn { try await send("POST", "chat", ["text": text]) }

    /// The pings come every 15 s: the request may be idle for longer than that, but not for a minute and a half.
    static let streamIdleTimeout: TimeInterval = 90

    func streamChat(_ text: String) -> AsyncThrowingStream<ChatStreamEvent, Error> {
        // read here, so the baby scope of the caller (`X-Lull-Baby`) is the one used
        let baby = BabyScope.current
        return AsyncThrowingStream { c in
            let task = Task {
                var started = false
                do {
                    var url = base
                    url.append(path: "chat")
                    var req = URLRequest(url: url)
                    req.httpMethod = "POST"
                    req.timeoutInterval = Self.streamIdleTimeout
                    req.setValue("text/event-stream", forHTTPHeaderField: "Accept")
                    req.setValue("application/json", forHTTPHeaderField: "Content-Type")
                    if let t = tokenProvider() { req.setValue("Bearer \(t)", forHTTPHeaderField: "Authorization") }
                    if let d = deviceProvider() { req.setValue(d, forHTTPHeaderField: "X-Lull-Device") }
                    if let baby { req.setValue(baby, forHTTPHeaderField: BabyScope.header) }
                    req.setValue(Fmt.hourCycle, forHTTPHeaderField: Fmt.hourCycleHeader)
                    if let v = appVersion { req.setValue(v, forHTTPHeaderField: Self.appVersionHeader) }
                    req.setValue(LullCaps.openSleepAsk, forHTTPHeaderField: LullCaps.header)
                    req.httpBody = try LullJSON.encoder.encode(["text": text])
                    let bytes: URLSession.AsyncBytes, resp: URLResponse
                    do { (bytes, resp) = try await session.bytes(for: req) }
                    catch let e as URLError where [.notConnectedToInternet, .networkConnectionLost, .timedOut, .cannotConnectToHost, .cannotFindHost, .dataNotAllowed].contains(e.code) {
                        throw APIError.offline
                    }
                    guard let http = resp as? HTTPURLResponse else { throw APIError.offline }
                    started = true
                    if http.statusCode == 401 { throw APIError.unauthorized }
                    let type = (http.value(forHTTPHeaderField: "Content-Type") ?? "").lowercased()
                    // an error before the stream, or an older server's JSON answer: read it whole
                    if !(200..<300).contains(http.statusCode) || !type.contains("text/event-stream") {
                        var body = Data()
                        for try await b in bytes { body.append(b) }
                        guard (200..<300).contains(http.statusCode) else { throw APIError.server(http.statusCode, String(data: body, encoding: .utf8) ?? "") }
                        guard let turn = try? LullJSON.decoder.decode(ChatTurn.self, from: body) else { throw APIError.undecodable }
                        c.yield(.done(turn)); c.finish(); return
                    }
                    var parser = SSEParser()
                    var finished = false
                    do {
                        // bytes go to the parser in small batches (flushed at each line end, so events are not held back)
                        var batch: [UInt8] = []
                        batch.reserveCapacity(1024)
                        let flush = { () throws -> Void in
                            for e in parser.feed(batch) {
                                guard let event = ChatStreamEvent.decode(e) else { continue }
                                if case .done = event { finished = true }
                                c.yield(event)
                            }
                            batch.removeAll(keepingCapacity: true)
                            if parser.overflowed { throw ChatStreamFailure.dropped }
                        }
                        for try await b in bytes {
                            batch.append(b)
                            if b == 0x0A || batch.count >= 1024 { try flush() }
                        }
                        if !batch.isEmpty { try flush() }
                    } catch is CancellationError { throw CancellationError() }
                    catch { throw ChatStreamFailure.dropped }
                    if finished { c.finish() } else { throw ChatStreamFailure.dropped }
                } catch is CancellationError {
                    c.finish()
                } catch {
                    // after the response began, any break is a dropped connection (the server keeps going and saves the turn)
                    if started, !(error is APIError), !(error is ChatStreamFailure) { c.finish(throwing: ChatStreamFailure.dropped) }
                    else { c.finish(throwing: error) }
                }
            }
            c.onTermination = { _ in task.cancel() }
        }
    }
    func answerQuestion(id: String, answers: [QuestionAnswer], surface: DoctorLineOrigin?) async throws -> ChatTurn {
        // After the last answer the server runs a model turn that saves the facts.
        try await send("POST", "questions/\(id)/answers", ["answers": answers], timeout: Self.modelCallTimeout,
                       headers: surface.map { ["X-Lull-Surface": $0.rawValue] } ?? [:])
    }
    func settings() async throws -> SettingsDTO { try await get("settings") }
    func models(query: String?) async throws -> [ModelInfo] {
        let q = (query ?? "").trimmingCharacters(in: .whitespaces)
        let r: ModelsResponse = try await get("models", query: q.isEmpty ? [] : [URLQueryItem(name: "q", value: q)])
        return r.models
    }
    func updateSettings(model: String?, reasoning: String?) async throws -> SettingsDTO {
        var body: [String: String] = [:]
        if let model { body["model"] = model }
        if let reasoning { body["reasoning"] = reasoning }
        return try await send("PATCH", "settings", body)
    }
    func setKey(_ key: String) async throws -> SettingsDTO { try await send("PUT", "settings/key", ["key": key]) }
    func setPreferByok(_ on: Bool) async throws -> SettingsDTO { try await send("PATCH", "settings", ["preferByok": on]) }
    func setVolumeUnit(_ unit: VolumeUnit) async throws -> SettingsDTO { try await send("PATCH", "settings", ["volumeUnit": unit.rawValue]) }
    func deleteKey() async throws -> SettingsDTO { try await send("DELETE", "settings/key") }
    func debugCalls() async throws -> [DebugCall] { try await get("debug/calls") }
    func debugTurns() async throws -> [DebugTurn] {
        let r: DebugTurns = try await get("debug/calls", query: [URLQueryItem(name: "group", value: "turn")])
        return r.turns
    }
    func onboardingQuestions() async throws -> QuestionDTO {
        struct Answer: Decodable { var question: QuestionDTO }
        let a: Answer = try await send("POST", "onboarding/questions", [String: String](), timeout: Self.modelCallTimeout)
        return a.question
    }
    func fetchPlan() async throws -> PlanUpdate { try await get("plan") }
    func requestPlan(reason: String) async throws -> PlanUpdate {
        try await send("POST", "plan", ["reason": reason], timeout: Self.modelCallTimeout)
    }
    func billingStatus() async throws -> BillingStatusDTO { try await get("billing/status") }
    func syncBilling(signedTransactionInfo: String, signedRenewalInfo: String) async throws -> BillingStatusDTO {
        try await send("POST", "billing/sync", BillingSyncRequest(signedTransactionInfo: signedTransactionInfo, signedRenewalInfo: signedRenewalInfo))
    }
    /// Only the token and the body: no device or baby header travels with an event.
    func sendTelemetry(_ payload: TelemetryPayload) async throws {
        var req = URLRequest(url: base.appending(path: "telemetry"))
        req.httpMethod = "POST"
        req.timeoutInterval = 5
        if let t = tokenProvider() { req.setValue("Bearer \(t)", forHTTPHeaderField: "Authorization") }
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try LullJSON.encoder.encode(payload)
        let (_, resp) = try await session.data(for: req)
        guard let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw APIError.server((resp as? HTTPURLResponse)?.statusCode ?? 0, "")
        }
    }
}

/// Body of `PATCH /api/events/:id`: the whole content, so `endAt` is sent as null when the event has no end.
struct PatchBody: Encodable {
    var type: String
    var startAt: Date
    var endAt: Date?
    var payload: [String: JSONValue]
    var updatedAt: Date

    init(_ e: EventDTO) { type = e.type; startAt = e.startAt; endAt = e.endAt; payload = e.payload; updatedAt = e.updatedAt }

    private enum CodingKeys: String, CodingKey { case type, startAt, endAt, payload, updatedAt }
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(type, forKey: .type); try c.encode(startAt, forKey: .startAt)
        try c.encode(endAt, forKey: .endAt) // null clears the end
        try c.encode(payload, forKey: .payload); try c.encode(updatedAt, forKey: .updatedAt)
    }
}

/// Body of `PATCH /api/account` for per-caregiver feed prep preferences: omits nil keys because the server uses `z.strictObject`.
struct FeedPrepPatch: Encodable, Equatable {
    var feedPrepEnabled: Bool?
    var feedPrepLeadMin: Int?

    private enum CodingKeys: String, CodingKey { case feedPrepEnabled, feedPrepLeadMin }
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        if let feedPrepEnabled { try c.encode(feedPrepEnabled, forKey: .feedPrepEnabled) }
        if let feedPrepLeadMin { try c.encode(feedPrepLeadMin, forKey: .feedPrepLeadMin) }
    }
}

/// Body of `POST /api/events`.
struct PushBody: Encodable { var events: [EventDTO] }

/// Body of `POST /api/auth/apple`. `nonce` is the raw value whose SHA-256 went to Apple; nil fields are left out.
/// `timeZone` is an IANA name; the server uses it when it creates the family.
struct SignInBody: Encodable, Equatable {
    var identityToken: String
    var nonce: String?
    var authorizationCode: String?
    var timeZone: String?
    /// LUL-34: the unit a brand-new family starts with (US locale: "oz"). The server ignores it for an existing family.
    var volumeUnit: String? = nil
    var device: SignInDevice?
}

/// The `device` block of the sign-in: what this install is and which tools it can run. A phone that signs in to a
/// family that already has a baby goes straight to Home and never runs onboarding, so the manifest travels here.
/// The push token comes later, when the parent allows notifications.
struct SignInDevice: Encodable, Equatable {
    var platform = "iphone"
    var appBuild: String
    var toolManifest = DeviceInfo.supportedTools
}

struct AnyEncodable: Encodable {
    let base: any Encodable
    init(_ b: any Encodable) { base = b }
    func encode(to encoder: Encoder) throws { try base.encode(to: encoder) }
}

/// What this device is called to the server: its APNs token, once it has one.
final class DeviceIdentity: @unchecked Sendable {
    static let shared = DeviceIdentity()
    private let lock = NSLock()
    private var token: String?
    var name: String? { lock.withLock { token } }
    func setPushToken(_ data: Data) { lock.withLock { token = data.map { String(format: "%02x", $0) }.joined() } }
}
