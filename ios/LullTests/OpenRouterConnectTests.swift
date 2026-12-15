import XCTest
import AuthenticationServices
import SwiftData
@testable import Lull

/// "Connect with OpenRouter": OAuth PKCE (https://openrouter.ai/docs/guides/overview/auth/oauth). The key is exchanged
/// on the phone and handed to the server with PUT /api/settings/key; the phone never stores it.
@MainActor final class OpenRouterConnectTests: XCTestCase {
    var cal: Calendar = {
        var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "Europe/Amsterdam")!; return c
    }()
    var clockNow: Date!
    var containers: [ModelContainerBox] = []
    final class ModelContainerBox { let c: Any; init(_ c: Any) { self.c = c } }

    override func setUp() async throws {
        clockNow = cal.date(from: DateComponents(year: 2026, month: 12, day: 8, hour: 14, minute: 10))!
        HTTPStub.requests = []; HTTPStub.headers = [:]
        HTTPStub.respond = { _, _ in (200, "{}") }
    }

    func stubSession() -> URLSession {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [HTTPStub.self]
        return URLSession(configuration: cfg)
    }

    func connector(web: @escaping (URL, OpenRouterConnector.Callback) async throws -> URL) -> OpenRouterConnector {
        OpenRouterConnector(session: stubSession(), webAuth: web)
    }

    /// A browser that signs in and comes back with `code`, echoing the state of the request.
    func approving(code: String = "the-code", capture: ((URL) -> Void)? = nil) -> (URL, OpenRouterConnector.Callback) async throws -> URL {
        { url, callback in
            capture?(url)
            XCTAssertEqual(callback, OpenRouterConnector.Callback(host: "lull.family", path: "/openrouter/callback"), "the https callback, not a URL scheme")
            let state = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "state" }?.value ?? ""
            return URL(string: "https://lull.family/openrouter/callback?code=\(code)&state=\(state)")!
        }
    }

    // MARK: PKCE

    func testChallengeMatchesTheRFC7636Example() {
        XCTAssertEqual(OpenRouterConnector.challenge(for: "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk"),
                       "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM")
    }

    func testVerifierIsLongRandomAndUrlSafe() {
        let a = OpenRouterConnector.makeVerifier(), b = OpenRouterConnector.makeVerifier()
        XCTAssertNotEqual(a, b)
        XCTAssertTrue((43...128).contains(a.count), "\(a.count)")
        XCTAssertNil(a.rangeOfCharacter(from: CharacterSet(charactersIn: "+/=").union(.whitespaces)))
        XCTAssertNotEqual(OpenRouterConnector.makeState(), OpenRouterConnector.makeState())
    }

    // MARK: The authorization URL

    func testAuthURLHasTheCallbackTheChallengeAndTheState() throws {
        let url = OpenRouterConnector.authURL(challenge: "CH", state: "ST")
        let c = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false))
        XCTAssertEqual(c.scheme, "https"); XCTAssertEqual(c.host, "openrouter.ai"); XCTAssertEqual(c.path, "/auth")
        let q = Dictionary(uniqueKeysWithValues: (c.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        XCTAssertEqual(q["callback_url"], "https://lull.family/openrouter/callback")
        XCTAssertEqual(q["code_challenge"], "CH")
        XCTAssertEqual(q["code_challenge_method"], "S256")
        XCTAssertEqual(q["state"], "ST")
        XCTAssertEqual(q["key_label"], "Lull", "the parent can tell this key from the others at OpenRouter")
        XCTAssertEqual(q.count, 5)
    }

    // MARK: The callback (https://lull.family/openrouter/callback, a universal link the sign-in sheet hands back)

    let cb = "https://lull.family/openrouter/callback"

    func testCallbackGivesTheCode() throws {
        XCTAssertEqual(try OpenRouterConnector.code(from: URL(string: "\(cb)?code=abc&state=ST")!, state: "ST"), "abc")
    }

    func testCallbackWithATrailingSlashIsAccepted() throws {
        XCTAssertEqual(try OpenRouterConnector.code(from: URL(string: "\(cb)/?code=c&state=s")!, state: "s"), "c")
    }

    func testTheOldAppSchemeCallbackIsRefused() {
        for s in ["lull://openrouter?code=abc&state=ST", "lull://openrouter/?code=abc&state=ST"] {
            XCTAssertThrowsError(try OpenRouterConnector.code(from: URL(string: s)!, state: "ST"), s) { XCTAssertEqual($0 as? OpenRouterConnectError, .denied, s) }
        }
    }

    func testOnlyHttpsLullFamilyAndTheCallbackPathAreAccepted() {
        for s in ["http://lull.family/openrouter/callback?code=abc&state=ST",          // not https
                  "https://evil.example/openrouter/callback?code=abc&state=ST",       // another host
                  "https://lull.family.evil.example/openrouter/callback?code=abc&state=ST",
                  "https://sub.lull.family/openrouter/callback?code=abc&state=ST",
                  "https://lull.family/openrouter/callbackx?code=abc&state=ST",       // another path
                  "https://lull.family/openrouter?code=abc&state=ST",
                  "https://lull.family/openrouter/callback/extra?code=abc&state=ST",
                  "https://lull.family:8443/openrouter/callback?code=abc&state=ST",   // another port
                  "https://user@lull.family/openrouter/callback?code=abc&state=ST"] { // a user part
            XCTAssertThrowsError(try OpenRouterConnector.code(from: URL(string: s)!, state: "ST"), s) { XCTAssertEqual($0 as? OpenRouterConnectError, .denied, s) }
        }
    }

    func testAnEncodedSlashOrEncodedHostIsNotTheCallbackPath() {
        for s in ["https://lull.family/openrouter%2Fcallback?code=abc&state=ST", "https://lull.family/openrouter%2fcallback/?code=abc&state=ST",
                  "https://lull.family/%6Fpenrouter/callback?code=abc&state=ST", "https://lull%2Efamily/openrouter/callback?code=abc&state=ST"] {
            XCTAssertThrowsError(try OpenRouterConnector.code(from: URL(string: s)!, state: "ST"), s) { XCTAssertEqual($0 as? OpenRouterConnectError, .denied, s) }
        }
    }

    func testAnUppercaseHostIsTheSameHost() throws {
        XCTAssertEqual(try OpenRouterConnector.code(from: URL(string: "https://LULL.Family/openrouter/callback?code=abc&state=ST")!, state: "ST"), "abc")
    }

    func testACodeOnlyInTheFragmentIsDenied() {
        XCTAssertThrowsError(try OpenRouterConnector.code(from: URL(string: "\(cb)#code=abc&state=ST")!, state: "ST")) {
            XCTAssertEqual($0 as? OpenRouterConnectError, .denied)
        }
        XCTAssertThrowsError(try OpenRouterConnector.code(from: URL(string: "\(cb)?state=ST#code=abc")!, state: "ST")) {
            XCTAssertEqual($0 as? OpenRouterConnectError, .denied)
        }
    }

    func testCallbackWithAnotherStateIsRefused() {
        XCTAssertThrowsError(try OpenRouterConnector.code(from: URL(string: "\(cb)?code=abc&state=OTHER")!, state: "ST")) {
            XCTAssertEqual($0 as? OpenRouterConnectError, .badState)
        }
        XCTAssertThrowsError(try OpenRouterConnector.code(from: URL(string: "\(cb)?code=abc")!, state: "ST")) {
            XCTAssertEqual($0 as? OpenRouterConnectError, .badState)
        }
    }

    func testCallbackWithoutACodeOrWithAnErrorIsDenied() {
        for s in ["\(cb)?state=ST", "\(cb)?error=missing_code&state=ST", "\(cb)?code=&state=ST", "\(cb)?code=abc&error=&state=ST"] {
            XCTAssertThrowsError(try OpenRouterConnector.code(from: URL(string: s)!, state: "ST"), s) {
                XCTAssertEqual($0 as? OpenRouterConnectError, .denied, s)
            }
        }
    }

    func testCallbackWithARepeatedCodeStateOrErrorIsDenied() {
        for s in ["\(cb)?code=abc&code=xyz&state=ST", "\(cb)?code=abc&state=ST&state=ST", "\(cb)?code=abc&state=OTHER&state=ST",
                  "\(cb)?code=abc&state=ST&error=x&error=y"] {
            XCTAssertThrowsError(try OpenRouterConnector.code(from: URL(string: s)!, state: "ST"), s) {
                XCTAssertEqual($0 as? OpenRouterConnectError, .denied, s)
            }
        }
    }

    // MARK: The exchange

    func testExchangeRequestHasTheCodeAndTheVerifierAndNoAuthorization() async throws {
        HTTPStub.respond = { _, _ in (200, #"{"key":"sk-or-v1-abc","user_id":"u"}"#) }
        let key = try await connector(web: approving()).exchange(code: "the-code", verifier: "VER")
        XCTAssertEqual(key, "sk-or-v1-abc")
        let r = try XCTUnwrap(HTTPStub.requests.last)
        XCTAssertEqual(r.request.httpMethod, "POST")
        XCTAssertEqual(r.request.url?.absoluteString, "https://openrouter.ai/api/v1/auth/keys")
        XCTAssertEqual(r.request.value(forHTTPHeaderField: "Content-Type"), "application/json")
        XCTAssertNil(r.request.value(forHTTPHeaderField: "Authorization"))
        let body = try XCTUnwrap(try JSONSerialization.jsonObject(with: r.body) as? [String: String])
        XCTAssertEqual(body, ["code": "the-code", "code_verifier": "VER", "code_challenge_method": "S256"])
    }

    func testExchangeFailuresAreNamed() async {
        for (code, body) in [(403, #"{"error":"bad code"}"#), (400, "{}"), (500, "oops")] {
            HTTPStub.respond = { _, _ in (code, body) }
            do { _ = try await connector(web: approving()).exchange(code: "c", verifier: "v"); XCTFail("\(code)") }
            catch { XCTAssertEqual(error as? OpenRouterConnectError, .exchangeFailed, "\(code)") }
        }
        HTTPStub.respond = { _, _ in (200, #"{"nokey":1}"#) }
        do { _ = try await connector(web: approving()).exchange(code: "c", verifier: "v"); XCTFail() }
        catch { XCTAssertEqual(error as? OpenRouterConnectError, .exchangeFailed) }
    }

    // MARK: The whole flow

    func testConnectSignsInExchangesAndReturnsTheKey() async throws {
        HTTPStub.respond = { _, _ in (200, #"{"key":"sk-or-v1-xyz"}"#) }
        var started: URL?
        let key = try await connector(web: approving(code: "C1", capture: { started = $0 })).connect()
        XCTAssertEqual(key, "sk-or-v1-xyz")
        // the verifier sent in the exchange is the one whose challenge was in the sign-in URL
        let q = try XCTUnwrap(URLComponents(url: XCTUnwrap(started), resolvingAgainstBaseURL: false)?.queryItems)
        let challenge = q.first { $0.name == "code_challenge" }?.value
        let body = try XCTUnwrap(try JSONSerialization.jsonObject(with: XCTUnwrap(HTTPStub.requests.last).body) as? [String: String])
        XCTAssertEqual(body["code"], "C1")
        XCTAssertEqual(OpenRouterConnector.challenge(for: try XCTUnwrap(body["code_verifier"])), challenge)
    }

    func testCancellingTheSheetIsCancelled() async {
        let c = connector { _, _ in throw ASWebAuthenticationSessionError(.canceledLogin) }
        do { _ = try await c.connect(); XCTFail() } catch { XCTAssertEqual(error as? OpenRouterConnectError, .cancelled) }
        XCTAssertTrue(HTTPStub.requests.isEmpty, "nothing is exchanged")
    }

    func testADeniedSignInDoesNotExchange() async {
        let c = connector { _, _ in URL(string: "https://lull.family/openrouter/callback?error=missing_code")! }
        do { _ = try await c.connect(); XCTFail() } catch { XCTAssertEqual(error as? OpenRouterConnectError, .denied) }
        XCTAssertTrue(HTTPStub.requests.isEmpty)
    }

    func testAnOfflinePhoneIsNamed() async {
        let c = connector { _, _ in throw URLError(.notConnectedToInternet) }
        do { _ = try await c.connect(); XCTFail() } catch { XCTAssertEqual(error as? OpenRouterConnectError, .network) }
    }

    // MARK: Onboarding and Settings

    func makeStore() throws -> (AppStore, MockAPIClient) {
        let mock = MockAPIClient(clock: { self.clockNow }, seed: false)
        mock.calendar = cal
        let c = try LullSchema.container(inMemory: true); containers.append(ModelContainerBox(c))
        let session = SessionStore(useKeychain: false); session.token = "t1"
        return (AppStore(api: mock, context: c.mainContext, session: session, clock: { self.clockNow }, calendar: cal), mock)
    }

    func onboarding(_ store: AppStore, _ mock: MockAPIClient) -> OnboardingModel {
        let registrar = DeviceRegistrar(api: mock)
        let m = OnboardingModel(store: store, api: mock, calendar: cal, now: { self.clockNow }, requestNotifications: { true },
                                registerDevice: { await registrar.registerManifest() })
        m.step = .key
        return m
    }

    func testOnboardingConnectSavesTheKeyOnTheServerAndGoesToTheModel() async throws {
        let (store, mock) = try makeStore()
        let m = onboarding(store, mock)
        HTTPStub.respond = { _, _ in (200, #"{"key":"sk-or-v1-abc123"}"#) }
        m.connector = connector(web: approving())
        let ok = await m.connectOpenRouter()
        XCTAssertTrue(ok)
        XCTAssertEqual(mock.keyReceived, "sk-or-v1-abc123")
        XCTAssertEqual(m.step, .model)
        XCTAssertNil(m.error)
    }

    func testTheKeyIsNotKeptOnThePhone() async throws {
        let (store, mock) = try makeStore()
        let m = onboarding(store, mock)
        HTTPStub.respond = { _, _ in (200, #"{"key":"sk-or-v1-SECRETKEY"}"#) }
        m.connector = connector(web: approving())
        _ = await m.connectOpenRouter()
        XCTAssertEqual(m.keyText, "")
        XCTAssertFalse(UserDefaults.standard.dictionaryRepresentation().description.contains("SECRETKEY"))
        let blobs = (try? store.context.fetch(FetchDescriptor<CacheBlob>())) ?? []
        XCTAssertFalse(blobs.contains { String(decoding: $0.data, as: UTF8.self).contains("SECRETKEY") })
    }

    func testCancellingStaysOnTheKeyStepQuietly() async throws {
        let (store, mock) = try makeStore()
        let m = onboarding(store, mock)
        m.connector = connector { _, _ in throw ASWebAuthenticationSessionError(.canceledLogin) }
        let ok = await m.connectOpenRouter()
        XCTAssertFalse(ok)
        XCTAssertEqual(m.step, .key)
        XCTAssertNil(m.error, "closing the sheet is not an error")
        XCTAssertNil(mock.keyReceived)
        XCTAssertFalse(m.busy)
    }

    func testFailuresSayWhatHappenedAndKeepPasteAsAWayOut() async throws {
        let (store, mock) = try makeStore()
        let m = onboarding(store, mock)
        m.connector = connector { _, _ in URL(string: "https://lull.family/openrouter/callback?code=c&state=wrong")! }
        var ok = await m.connectOpenRouter()
        XCTAssertFalse(ok)
        XCTAssertNotNil(m.error); XCTAssertEqual(m.step, .key)
        m.error = nil
        HTTPStub.respond = { _, _ in (403, "{}") }
        m.connector = connector(web: approving())
        ok = await m.connectOpenRouter()
        XCTAssertFalse(ok)
        XCTAssertTrue(m.error?.contains("paste") == true || m.error?.contains("Paste") == true, m.error ?? "nil")
        m.error = nil
        m.connector = connector { _, _ in throw URLError(.notConnectedToInternet) }
        ok = await m.connectOpenRouter()
        XCTAssertFalse(ok)
        XCTAssertNotNil(m.error)
    }

    func testTheServerRefusingTheKeyIsShown() async throws {
        let (store, mock) = try makeStore()
        let m = onboarding(store, mock)
        HTTPStub.respond = { _, _ in (200, #"{"key":"not-an-or-key"}"#) } // the mock server refuses it, like OpenRouter would
        m.connector = connector(web: approving())
        let ok = await m.connectOpenRouter()
        XCTAssertFalse(ok)
        XCTAssertEqual(m.step, .key)
        XCTAssertNotNil(m.error)
    }

    func testSettingsConnectReplacesTheKey() async throws {
        let (_, mock) = try makeStore()
        HTTPStub.respond = { _, _ in (200, #"{"key":"sk-or-v1-new"}"#) }
        let s = SettingsModel(api: mock)
        s.connector = connector(web: approving())
        await s.connectOpenRouter()
        XCTAssertEqual(mock.keyReceived, "sk-or-v1-new")
        XCTAssertNil(s.keyError)
        s.connector = connector { _, _ in throw ASWebAuthenticationSessionError(.canceledLogin) }
        await s.connectOpenRouter()
        XCTAssertNil(s.keyError, "cancelling is quiet")
        HTTPStub.respond = { _, _ in (403, "{}") }
        s.connector = connector(web: approving())
        await s.connectOpenRouter()
        XCTAssertNotNil(s.keyError)
    }

    // MARK: A save that fails after Connect keeps the key in memory

    func testASaveThatFailsKeepsTheKeyAndRetriesWithoutANewSignIn() async throws {
        let (store, mock) = try makeStore()
        let m = onboarding(store, mock)
        HTTPStub.respond = { _, _ in (200, #"{"key":"sk-or-v1-kept"}"#) }
        var signIns = 0
        m.connector = connector { url, scheme in signIns += 1; return try await self.approving()(url, scheme) }
        mock.failOnce["key"] = .offline
        let first = await m.connectOpenRouter()
        XCTAssertFalse(first)
        XCTAssertTrue(m.hasUnsavedConnectedKey)
        XCTAssertNotNil(m.error)
        XCTAssertEqual(m.step, .key)
        let retried = await m.retryConnectedKeySave()
        XCTAssertTrue(retried)
        XCTAssertEqual(signIns, 1, "no second sign-in")
        XCTAssertEqual(mock.keyReceived, "sk-or-v1-kept")
        XCTAssertFalse(m.hasUnsavedConnectedKey)
        XCTAssertEqual(m.step, .model)
    }

    func testAKeyTheServerRefusesIsDroppedNotKept() async throws {
        let (store, mock) = try makeStore()
        let m = onboarding(store, mock)
        HTTPStub.respond = { _, _ in (200, #"{"key":"not-an-or-key"}"#) }
        m.connector = connector(web: approving())
        _ = await m.connectOpenRouter()
        XCTAssertFalse(m.hasUnsavedConnectedKey, "a refused key is not offered again")
    }

    func testTheKeptKeyIsDroppedOnSignOutAndWhenLeavingTheStep() async throws {
        let (store, mock) = try makeStore()
        let m = onboarding(store, mock)
        HTTPStub.respond = { _, _ in (200, #"{"key":"sk-or-v1-kept"}"#) }
        m.connector = connector(web: approving())
        mock.failOnce["key"] = .server(503, #"{"error":{"code":"openrouter_unavailable"}}"#)
        _ = await m.connectOpenRouter()
        XCTAssertTrue(m.hasUnsavedConnectedKey)
        m.back()
        XCTAssertFalse(m.hasUnsavedConnectedKey, "going to another step forgets it")
    }

    func testSettingsKeepsTheKeyAndRetries() async throws {
        let (_, mock) = try makeStore()
        HTTPStub.respond = { _, _ in (200, #"{"key":"sk-or-v1-new"}"#) }
        let s = SettingsModel(api: mock)
        var signIns = 0
        s.connector = connector { url, scheme in signIns += 1; return try await self.approving()(url, scheme) }
        mock.failOnce["key"] = .server(503, #"{"error":{"code":"openrouter_unavailable"}}"#)
        await s.connectOpenRouter()
        XCTAssertTrue(s.hasUnsavedConnectedKey)
        await s.retryConnectedKeySave()
        XCTAssertEqual(signIns, 1)
        XCTAssertEqual(mock.keyReceived, "sk-or-v1-new")
        XCTAssertFalse(s.hasUnsavedConnectedKey); XCTAssertNil(s.keyError)
    }

    func testSettingsSaysThatTheOldKeyStaysAtOpenRouter() {
        XCTAssertTrue(SettingsModel.connectNote.contains("old key"))
        XCTAssertFalse(SettingsModel.connectNote.contains("openrouter.ai/keys"), "Guideline 3.1.1: no external OpenRouter URL in Settings")
    }

    // MARK: Settings tells failures apart

    func testSettingsErrorsAreAccurate() async throws {
        let cases: [(APIError, String)] = [
            (.offline, "reach"),
            (.server(503, #"{"error":{"code":"openrouter_unavailable"}}"#), "OpenRouter"),
            (.server(503, #"{"error":{"code":"encryption_unavailable"}}"#), "setup"),
            (.server(400, #"{"error":{"code":"invalid_key"}}"#), "did not accept that key"),
            (.server(500, "boom"), "try again"),
        ]
        var seen: Set<String> = []
        for (failure, word) in cases {
            let (_, mock) = try makeStore()
            let s = SettingsModel(api: mock)
            mock.failOnce["key"] = failure
            await s.setKey("sk-or-v1-abc")
            let message = try XCTUnwrap(s.keyError, "\(failure)")
            XCTAssertTrue(message.localizedCaseInsensitiveContains(word), "\(failure): \(message)")
            if word != "did not accept that key" { XCTAssertFalse(message.contains("did not accept"), "\(failure): \(message)") }
            seen.insert(message)
        }
        XCTAssertEqual(seen.count, cases.count, "each case has its own message")
    }

    func testSettingsPasteAlsoSaysWhenTheRouteIsMissing() async throws {
        let (_, mock) = try makeStore()
        mock.missingRoutes = ["settings"]
        let s = SettingsModel(api: mock)
        await s.setKey("sk-or-v1-abc")
        XCTAssertEqual(s.keyError, "Settings are not available yet.")
    }

    // MARK: The sign-in sheet's one-time resume

    func testResumeOnceOnlyCountsTheFirst() async {
        let once = ResumeOnce<Int>()
        let v = await withCheckedContinuation { (k: CheckedContinuation<Int, Never>) in
            once.set(k)
            once.resume(1)
            once.resume(2) // a second call would crash a raw continuation
        }
        XCTAssertEqual(v, 1)
        XCTAssertFalse(once.resume(3))
    }

    // MARK: A 2xx the app cannot read means the key was saved

    func testAnUnreadableSuccessAnswerCountsAsSavedInOnboarding() async throws {
        let (store, mock) = try makeStore()
        let m = onboarding(store, mock)
        HTTPStub.respond = { _, _ in (200, #"{"key":"sk-or-v1-abc"}"#) }
        m.connector = connector(web: approving())
        mock.undecodableKeyOnce = true
        let ok = await m.connectOpenRouter()
        XCTAssertTrue(ok, "the server stored it: do not make the parent connect again")
        XCTAssertEqual(mock.keyReceived, "sk-or-v1-abc")
        XCTAssertEqual(m.step, .model)
        XCTAssertNil(m.error)
        XCTAssertFalse(m.hasUnsavedConnectedKey)
    }

    func testAnUnreadableSuccessAnswerCountsAsSavedWhenPasting() async throws {
        let (store, mock) = try makeStore()
        let m = onboarding(store, mock)
        m.keyText = "sk-or-v1-pasted"
        mock.undecodableKeyOnce = true
        let ok = await m.saveKey()
        XCTAssertTrue(ok)
        XCTAssertEqual(m.step, .model)
    }

    func testAnUnreadableSuccessAnswerCountsAsSavedInSettings() async throws {
        let (_, mock) = try makeStore()
        HTTPStub.respond = { _, _ in (200, #"{"key":"sk-or-v1-new"}"#) }
        let s = SettingsModel(api: mock)
        s.connector = connector(web: approving())
        mock.undecodableKeyOnce = true
        await s.connectOpenRouter()
        XCTAssertNil(s.keyError)
        XCTAssertFalse(s.hasUnsavedConnectedKey)
        XCTAssertNotNil(s.settings, "the settings are read again to show the new key")
        mock.undecodableKeyOnce = true
        await s.setKey("sk-or-v1-pasted")
        XCTAssertNil(s.keyError)
    }
}
