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

    /// The phone's time zone as the server wants it: an IANA name. A zone that has none (`GMT+0100`) becomes the
    /// `Etc/GMT` name of the same whole-hour offset, and anything else `UTC`: the server refuses the whole sign-in
    /// for a name it does not know, and the zone cannot be changed later.
    static func timeZoneName(for tz: TimeZone = .current) -> String {
        if TimeZone.knownTimeZoneIdentifiers.contains(tz.identifier) { return tz.identifier }
        let secs = tz.secondsFromGMT()
        guard secs % 3600 == 0, abs(secs) <= 12 * 3600, secs != 0 else { return "UTC" }
        let hours = secs / 3600
        return hours > 0 ? "Etc/GMT-\(hours)" : "Etc/GMT+\(-hours)"
    }

    /// The credential's authorization code is UTF-8 text in a `Data`.
    static func authorizationCode(from data: Data?) -> String? {
        data.flatMap { String(data: $0, encoding: .utf8) }
    }
}

nonisolated extension VolumeUnit {
    /// LUL-34: what a brand-new family starts with: ounces for a US locale, millilitres elsewhere. Sent at sign-in; the server ignores it for an existing family.
    static func forLocale(_ locale: Locale) -> VolumeUnit { locale.measurementSystem == .us ? .oz : .ml }
    static var localeDefault: VolumeUnit { forLocale(.current) }
}
