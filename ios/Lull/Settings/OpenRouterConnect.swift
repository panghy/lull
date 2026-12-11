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
///    sheet. OpenRouter documents https and localhost callbacks, so the callback is an https page on Lull's server that
///    redirects to `lull://openrouter?code=…`, which the sheet hands back to the app.
/// 2. The app swaps the code and the verifier for a key at `POST openrouter.ai/api/v1/auth/keys`.
/// 3. The caller sends the key to Lull's server (`PUT /api/settings/key`). It is never stored on the phone.
struct OpenRouterConnector {
    static let callbackURL = "https://lull.family/openrouter/callback"
    static let appScheme = "lull"
    static let appHost = "openrouter"
    static let exchangeURL = URL(string: "https://openrouter.ai/api/v1/auth/keys")!

    var session: URLSession = .shared
    /// Shows the sign-in sheet for the URL and returns the URL the sheet was sent back to (scheme `lull`).
    var webAuth: (_ url: URL, _ callbackScheme: String) async throws -> URL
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
        ]
        return c.url!
    }

    /// The code in the callback. A callback for another host, with an error, or without a code is `denied`; a `state` that is
    /// not this sign-in's is `badState`.
    static func code(from url: URL, state: String) throws -> String {
        guard url.scheme == appScheme, url.host == appHost,
              let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems else { throw OpenRouterConnectError.denied }
        func value(_ name: String) -> String? { items.first { $0.name == name }?.value }
        guard value("error") == nil, let code = value("code"), !code.isEmpty else { throw OpenRouterConnectError.denied }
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
            callback = try await webAuth(Self.authURL(challenge: Self.challenge(for: verifier), state: state), Self.appScheme)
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
    @MainActor static func systemWebAuth(_ url: URL, _ scheme: String) async throws -> URL {
        try await withCheckedThrowingContinuation { (k: CheckedContinuation<URL, Error>) in
            let session = ASWebAuthenticationSession(url: url, callbackURLScheme: scheme) { callback, error in
                if let callback { k.resume(returning: callback) } else { k.resume(throwing: error ?? OpenRouterConnectError.denied) }
            }
            let presenter = WebAuthPresenter()
            session.presentationContextProvider = presenter
            webAuthKeepAlive = (session, presenter)
            if !session.start() { k.resume(throwing: OpenRouterConnectError.denied) }
        }
    }
    @MainActor private static var webAuthKeepAlive: (ASWebAuthenticationSession, WebAuthPresenter)?

    static var system: OpenRouterConnector { OpenRouterConnector(webAuth: { try await systemWebAuth($0, $1) }) }
}

private final class WebAuthPresenter: NSObject, ASWebAuthenticationPresentationContextProviding {
    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first { $0.activationState == .foregroundActive }
            ?? UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        return scene?.keyWindow ?? scene?.windows.first ?? ASPresentationAnchor()
    }
}
