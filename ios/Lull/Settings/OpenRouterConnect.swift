import AuthenticationServices
import CryptoKit
import Foundation
import Security
import UIKit

enum OpenRouterConnectError: Error, Equatable {
    /// The parent closed the sign-in sheet. Not an error to show.
    case cancelled
    /// OpenRouter did not send a code back (the sign-in was refused, or the callback was not ours).
    case denied
    /// The callback's `state` is not the one this sign-in started with.
    case badState
    /// OpenRouter refused the code, or its answer had no key.
    case exchangeFailed
    /// No connection.
    case network
}

extension OpenRouterConnectError {
    /// What to tell the parent. Closing the sheet says nothing.
    var message: String? {
        switch self {
        case .cancelled: return nil
        case .network: return "Lull could not reach OpenRouter. Check your connection, or paste a key."
        case .denied, .badState, .exchangeFailed: return "Connecting to OpenRouter did not work. Try again, or paste a key."
        }
    }
}

/// "Connect with OpenRouter": OpenRouter's OAuth PKCE flow (https://openrouter.ai/docs/guides/overview/auth/oauth).
///
/// 1. The app opens `openrouter.ai/auth?callback_url=https://lull.family/openrouter/callback&code_challenge=…` in a sign-in
///    sheet. OpenRouter sends the browser back to that https URL; lull.family's apple-app-site-association names it (applinks,
///    webcredentials), so the sheet itself hands it back to the app (`ASWebAuthenticationSession`'s https callback). Only that
///    in-sheet callback completes a sign-in: the app does not handle the URL as a universal link anywhere else.
/// 2. The app swaps the code and the verifier for a key at `POST openrouter.ai/api/v1/auth/keys`.
/// 3. The caller sends the key to Lull's server (`PUT /api/settings/key`). It is never stored on the phone.
struct OpenRouterConnector {
    static let callbackURL = "https://lull.family/openrouter/callback"
    /// Where the sign-in sheet hands the callback back: an https host and path (associated domains), not a URL scheme.
    struct Callback: Equatable, Sendable { var host: String; var path: String }
    static let callback = Callback(host: "lull.family", path: "/openrouter/callback")
    static let exchangeURL = URL(string: "https://openrouter.ai/api/v1/auth/keys")!

    /// Ephemeral: nothing of the exchange, the key included, is written to disk by URLSession.
    var session: URLSession = URLSession(configuration: .ephemeral)
    /// Shows the sign-in sheet for the URL and returns the URL the sheet was sent back to (the https callback).
    var webAuth: (_ url: URL, _ callback: Callback) async throws -> URL
    /// Replaces the exchange with OpenRouter. For the mock build, where there is no OpenRouter.
    var exchangeOverride: ((_ code: String, _ verifier: String) async throws -> String)?

    // MARK: PKCE

    private static func base64url(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    private static func random(_ count: Int) -> String {
        var bytes = [UInt8](repeating: 0, count: count)
        if SecRandomCopyBytes(kSecRandomDefault, count, &bytes) != errSecSuccess { bytes = (0..<count).map { _ in UInt8.random(in: .min ... .max) } }
        return base64url(Data(bytes))
    }

    /// 32 random bytes: 43 characters of base64url.
    static func makeVerifier() -> String { random(32) }
    static func makeState() -> String { random(16) }
    static func challenge(for verifier: String) -> String { base64url(Data(SHA256.hash(data: Data(verifier.utf8)))) }

    static func authURL(challenge: String, state: String) -> URL {
        var c = URLComponents(string: "https://openrouter.ai/auth")!
        c.queryItems = [
            URLQueryItem(name: "callback_url", value: callbackURL),
            URLQueryItem(name: "code_challenge", value: challenge),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "state", value: state),
            URLQueryItem(name: "key_label", value: "Lull"),
        ]
        return c.url!
    }

    /// The code in the callback, from its query (never its fragment). Only `https://lull.family/openrouter/callback` as written (a
    /// trailing slash allowed, the host in any case; no percent-encoding, no port, no user) is ours: anything else, an error, a missing or empty code, or a `code`, `state` or `error` given twice is `denied`; a `state`
    /// that is not this sign-in's is `badState`.
    static func code(from url: URL, state: String) throws -> String {
        guard let c = URLComponents(url: url, resolvingAgainstBaseURL: false),
              // compared as written (percent-encoded), so /openrouter%2Fcallback or lull%2Efamily is not taken for the real thing
              c.scheme?.lowercased() == "https", c.percentEncodedHost?.lowercased() == callback.host, c.port == nil,
              c.percentEncodedUser == nil, c.percentEncodedPassword == nil,
              c.percentEncodedPath == callback.path || c.percentEncodedPath == callback.path + "/" else { throw OpenRouterConnectError.denied }
        let items = c.queryItems ?? []
        for name in ["code", "state", "error"] where items.filter({ $0.name == name }).count > 1 { throw OpenRouterConnectError.denied }
        func value(_ name: String) -> String? { items.first { $0.name == name }?.value }
        guard !items.contains(where: { $0.name == "error" }), let code = value("code"), !code.isEmpty else { throw OpenRouterConnectError.denied }
        guard value("state") == state else { throw OpenRouterConnectError.badState }
        return code
    }

    // MARK: The exchange

    private struct ExchangeBody: Encodable {
        var code: String
        var code_verifier: String
        var code_challenge_method = "S256"
    }
    private struct ExchangeAnswer: Decodable { var key: String? }

    func exchange(code: String, verifier: String) async throws -> String {
        if let exchangeOverride { return try await exchangeOverride(code, verifier) }
        var req = URLRequest(url: Self.exchangeURL)
        req.httpMethod = "POST"
        req.timeoutInterval = 30
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONEncoder().encode(ExchangeBody(code: code, code_verifier: verifier))
        let data: Data, resp: URLResponse
        do { (data, resp) = try await session.data(for: req) }
        catch is URLError { throw OpenRouterConnectError.network }
        guard let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              let key = (try? JSONDecoder().decode(ExchangeAnswer.self, from: data))?.key, !key.isEmpty else {
            throw OpenRouterConnectError.exchangeFailed
        }
        return key
    }

    // MARK: The flow

    /// Signs in to OpenRouter and returns a new key. Nothing is stored.
    func connect() async throws -> String {
        let verifier = Self.makeVerifier(), state = Self.makeState()
        let callback: URL
        do {
            callback = try await webAuth(Self.authURL(challenge: Self.challenge(for: verifier), state: state), Self.callback)
        } catch let e as ASWebAuthenticationSessionError where e.code == .canceledLogin {
            throw OpenRouterConnectError.cancelled
        } catch is URLError {
            throw OpenRouterConnectError.network
        } catch {
            throw OpenRouterConnectError.denied
        }
        let code = try Self.code(from: callback, state: state)
        return try await exchange(code: code, verifier: verifier)
    }

    // MARK: The real sign-in sheet

    /// ASWebAuthenticationSession, with OpenRouter's sign-in kept between uses (not ephemeral).
    @MainActor static func systemWebAuth(_ url: URL, _ callback: Callback) async throws -> URL {
        let once = ResumeOnce<URL>()
        return try await withCheckedThrowingContinuation { (k: CheckedContinuation<URL, any Error>) in
            once.set(k)
            let session = ASWebAuthenticationSession(url: url, callback: .https(host: callback.host, path: callback.path)) { @Sendable callback, error in
                if let callback { once.resume(callback) } else { once.fail(error ?? OpenRouterConnectError.denied) }
                Task { @MainActor in webAuthKeepAlive = nil } // the sheet is closed: let the session and its presenter go
            }
            let presenter = WebAuthPresenter()
            session.presentationContextProvider = presenter
            webAuthKeepAlive = (session, presenter)
            // start() false: the sheet never opens and the completion handler may not be called. A call that does come is ignored.
            if !session.start() { once.fail(OpenRouterConnectError.denied); webAuthKeepAlive = nil }
        }
    }
    @MainActor private static var webAuthKeepAlive: (ASWebAuthenticationSession, WebAuthPresenter)?

    static var system: OpenRouterConnector { OpenRouterConnector(webAuth: { try await systemWebAuth($0, $1) }) }
}

/// Resumes a continuation once, whichever caller comes first. A second resume would crash a raw continuation.
final class ResumeOnce<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false
    private var giveValue: ((T) -> Void)?
    private var giveError: ((any Error) -> Void)?

    func set<E: Error>(_ k: CheckedContinuation<T, E>) {
        giveValue = { k.resume(returning: $0) }
        giveError = { if let e = $0 as? E { k.resume(throwing: e) } }
    }

    private func claim() -> Bool { lock.withLock { if done { return false }; done = true; return true } }

    @discardableResult func resume(_ value: T) -> Bool { guard claim() else { return false }; giveValue?(value); return true }
    @discardableResult func fail(_ error: any Error) -> Bool { guard claim() else { return false }; giveError?(error); return true }
}

/// What to tell the parent when saving a key on Lull's server fails. Offline and a down OpenRouter are not "not accepted".
enum KeySaveFailure {
    /// The words onboarding's key step uses, so the key card says the same thing wherever it is opened.
    static func message(_ error: Error, connected: Bool = false) -> String {
        guard let e = error as? APIError else { return "The key could not be saved. Try again." }
        if e == .offline { return "Lull could not reach its server. Check your connection and try again." }
        if AppStore.isNotFound(e) { return "Settings are not available yet." }
        if case .server(let code, let body) = e {
            if body.contains("encryption_unavailable") { return "Lull's server cannot keep keys yet. That is a setup problem on our side, not yours. Try again later." }
            if code == 503 || body.contains("openrouter_unavailable") { return "Lull could not reach OpenRouter to check the key. Try again in a moment." }
            if code == 400 || code == 422 {
                return connected ? "OpenRouter did not accept the new key. Try again, or paste a key."
                                 : "OpenRouter did not accept that key. Check it and paste it again."
            }
        }
        return "The key could not be saved. Try again."
    }

    /// The key was fine and the save failed for a reason that may pass: keep it for "Save again".
    static func isRetriable(_ error: Error) -> Bool {
        guard let e = error as? APIError else { return true }
        if e == .offline { return true }
        if e == .unauthorized || AppStore.isNotFound(e) { return false }
        if case .server(let code, _) = e { return !(code == 400 || code == 422) }
        return true
    }
}

private final class WebAuthPresenter: NSObject, ASWebAuthenticationPresentationContextProviding {
    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first { $0.activationState == .foregroundActive }
            ?? UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        return scene?.keyWindow ?? scene?.windows.first ?? ASPresentationAnchor()
    }
}
