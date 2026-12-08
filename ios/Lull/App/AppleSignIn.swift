import AuthenticationServices
import CryptoKit
import Foundation
import Security

/// Sign in with Apple, replay protection: each sign-in makes a random raw nonce, Apple gets its SHA-256 as
/// lowercase hex (`request.nonce`, echoed in the identity token), and the server gets the raw value.
enum AppleSignIn {
    /// 32 random bytes, base64url without padding.
    static func makeNonce() -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        if SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) != errSecSuccess {
            bytes = (0..<32).map { _ in UInt8.random(in: .min ... .max) }
        }
        return Data(bytes).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    static func sha256Hex(_ s: String) -> String {
        SHA256.hash(data: Data(s.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// Prepares the request for one sign-in and returns the raw nonce to send to the server later.
    @discardableResult
    static func configure(_ request: ASAuthorizationAppleIDRequest) -> String {
        let raw = makeNonce()
        request.requestedScopes = []
        request.nonce = sha256Hex(raw)
        return raw
    }

    /// The credential's authorization code is UTF-8 text in a `Data`.
    static func authorizationCode(from data: Data?) -> String? {
        data.flatMap { String(data: $0, encoding: .utf8) }
    }
}
