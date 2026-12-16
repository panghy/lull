import XCTest
@testable import Lull

/// A sign-in that goes straight to Home (a reinstall, a second phone) never runs onboarding, so the tool manifest
/// has to travel with the sign-in itself: without it the planner gives the model no tools.
@MainActor final class SignInDeviceTests: XCTestCase {
    override func setUp() async throws {
        HTTPStub.requests = []
        HTTPStub.respond = { _, _ in (200, Fixtures.signInResponse) }
    }

    func client(build: String = "1.2 (34)") -> HTTPAPIClient {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [HTTPStub.self]
        return HTTPAPIClient(session: URLSession(configuration: cfg), tokenProvider: { nil }, appBuild: build)
    }

    func testSignInBodyCarriesTheDeviceBlockWithTheManifest() async throws {
        _ = try await client().signIn(identityToken: "idt", nonce: "raw", authorizationCode: "code", timeZone: "Europe/Amsterdam")
        let body = try XCTUnwrap(try JSONSerialization.jsonObject(with: HTTPStub.requests[0].body) as? [String: Any])
        let device = try XCTUnwrap(body["device"] as? [String: Any])
        XCTAssertEqual(Set(device.keys), ["platform", "appBuild", "toolManifest"], "no push token yet")
        XCTAssertEqual(device["platform"] as? String, "iphone")
        XCTAssertEqual(device["appBuild"] as? String, "1.2 (34)")
        XCTAssertEqual(device["toolManifest"] as? [String], DeviceInfo.supportedTools)
    }

    func testMockServerTakesTheManifestFromTheSignIn() async throws {
        let mock = MockAPIClient(clock: { Date() }, seed: false)
        mock.baby = BabyDTO(id: "b", name: "Mika", birthDate: "2026-10-01", dueDate: nil, feedingTypes: ["breast"])
        XCTAssertNil(mock.lastDevice)
        _ = try await mock.signIn(identityToken: "x", nonce: nil, authorizationCode: nil, timeZone: nil)
        XCTAssertEqual(mock.lastDevice?.toolManifest, DeviceInfo.supportedTools)
        // a phone that went straight to Home can now get the planner's tools
        _ = try await mock.requestPlan(reason: "manual")
    }

    func testHomeRegistersTheManifestAsABackstop() throws {
        let path = #filePath.replacingOccurrences(of: "LullTests/SignInDeviceTests.swift", with: "Lull/App/RootView.swift")
        let src = try String(contentsOfFile: path, encoding: .utf8)
        let task = try XCTUnwrap(src.range(of: ".task {"))
        // the whole .task block, to its closing brace (a fixed length broke when the block grew, #220), and nothing after it
        var depth = 0, end = src.endIndex
        for i in src[task.lowerBound...].indices {
            if src[i] == "{" { depth += 1 } else if src[i] == "}" { depth -= 1; if depth == 0 { end = src.index(after: i); break } }
        }
        XCTAssertNotEqual(end, src.endIndex, "the .task block closes")
        let block = String(src[task.lowerBound..<end])
        XCTAssertTrue(block.contains("registerManifest"), "RootView's .task registers the manifest")
        XCTAssertFalse(block.contains(".onChange(of: scenePhase)"), "only the .task block")
    }

    func testTheBuildStringIsVersionAndBuildNumber() {
        XCTAssertTrue(DeviceRegistrar.bundleBuild().contains("("))
    }
}
