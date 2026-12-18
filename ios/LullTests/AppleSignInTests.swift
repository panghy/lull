import XCTest
import AuthenticationServices
@testable import Lull

/// Sign in with Apple: a random raw nonce per sign-in, its SHA-256 (lowercase hex) goes to Apple,
/// and the raw value goes to the server with the authorization code.
@MainActor final class AppleSignInTests: XCTestCase {
    final class Stub: URLProtocol, @unchecked Sendable {
        nonisolated(unsafe) static var seen: [URLRequest] = []
        nonisolated(unsafe) static var bodies: [Data] = []
        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func startLoading() {
            var data = request.httpBody ?? Data()
            if data.isEmpty, let s = request.httpBodyStream {
                s.open(); defer { s.close() }
                var buf = [UInt8](repeating: 0, count: 4096)
                while s.hasBytesAvailable { let n = s.read(&buf, maxLength: buf.count); if n <= 0 { break }; data.append(buf, count: n) }
            }
            Stub.seen.append(request); Stub.bodies.append(data)
            let resp = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(#"{"token":"tok","memberId":"m1"}"#.utf8))
            client?.urlProtocolDidFinishLoading(self)
        }
        override func stopLoading() {}
    }

    func client() -> HTTPAPIClient {
        Stub.seen = []; Stub.bodies = []
        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [Stub.self]
        return HTTPAPIClient(session: URLSession(configuration: cfg), tokenProvider: { nil })
    }

    func testSHA256HexIsLowercaseAndMatchesKnownVector() {
        XCTAssertEqual(AppleSignIn.sha256Hex("abc"), "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    }

    func testNonceIsRandomPerCall() {
        let a = AppleSignIn.makeNonce(), b = AppleSignIn.makeNonce()
        XCTAssertNotEqual(a, b)
        XCTAssertGreaterThanOrEqual(a.count, 32)
        XCTAssertTrue(a.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }, a)
    }

    func testHashSentToAppleMatchesRawNonce() {
        let req = ASAuthorizationAppleIDProvider().createRequest()
        let raw = AppleSignIn.configure(req)
        XCTAssertEqual(req.nonce, AppleSignIn.sha256Hex(raw))
        XCTAssertEqual(req.nonce?.count, 64)
        XCTAssertEqual(req.nonce, req.nonce?.lowercased())
        XCTAssertNotEqual(req.nonce, raw, "Apple gets the hash, never the raw value")
        XCTAssertEqual(req.requestedScopes ?? [], [])
    }

    func testEachConfigureUsesAFreshNonce() {
        let r1 = ASAuthorizationAppleIDProvider().createRequest(), r2 = ASAuthorizationAppleIDProvider().createRequest()
        XCTAssertNotEqual(AppleSignIn.configure(r1), AppleSignIn.configure(r2))
        XCTAssertNotEqual(r1.nonce, r2.nonce)
    }

    func testAuthorizationCodeIsUTF8OfTheCredentialData() {
        XCTAssertEqual(AppleSignIn.authorizationCode(from: Data("c1.0.abc".utf8)), "c1.0.abc")
        XCTAssertNil(AppleSignIn.authorizationCode(from: nil))
    }

    func testRequestBodyHasBothFields() async throws {
        let api = client()
        let s = try await api.signIn(identityToken: "idtok", nonce: "raw-nonce", authorizationCode: "auth-code", timeZone: "Europe/Amsterdam")
        XCTAssertEqual(s.token, "tok")
        let req = try XCTUnwrap(Stub.seen.first)
        XCTAssertEqual(req.httpMethod, "POST")
        XCTAssertEqual(req.url?.path, "/api/auth/apple")
        XCTAssertNil(req.value(forHTTPHeaderField: "Authorization"))
        let body = try XCTUnwrap(try JSONSerialization.jsonObject(with: Stub.bodies[0]) as? [String: Any])
        XCTAssertEqual(body["identityToken"] as? String, "idtok")
        XCTAssertEqual(body["nonce"] as? String, "raw-nonce")
        XCTAssertEqual(body["authorizationCode"] as? String, "auth-code")
        XCTAssertEqual(body["timeZone"] as? String, "Europe/Amsterdam")
        XCTAssertNotNil(body["device"], "the device block goes with the sign-in")
    }

    func testBodyOmitsFieldsThatAreNil() async throws {
        let api = client()
        _ = try await api.signIn(identityToken: "idtok", nonce: nil, authorizationCode: nil, timeZone: nil)
        let body = try XCTUnwrap(try JSONSerialization.jsonObject(with: Stub.bodies[0]) as? [String: Any])
        XCTAssertEqual(Set(body.keys), ["identityToken", "device", "volumeUnit"], "nil fields are left out; the device block stays")
    }

    func testMockRecordsWhatSignInSent() async throws {
        let mock = MockAPIClient(clock: { Date() })
        _ = try await mock.signIn(identityToken: "idtok", nonce: "n", authorizationCode: "c", timeZone: nil)
        XCTAssertEqual(mock.lastSignIn?.nonce, "n")
        XCTAssertEqual(mock.lastSignIn?.authorizationCode, "c")
        XCTAssertEqual(mock.lastSignIn?.identityToken, "idtok")
    }
}
