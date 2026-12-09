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
        let afterTask = String(src[task.lowerBound...].prefix(400))
        XCTAssertTrue(afterTask.contains("registerManifest"), "RootView's .task registers the manifest")
    }

    func testTheBuildStringIsVersionAndBuildNumber() {
        XCTAssertTrue(DeviceRegistrar.bundleBuild().contains("("))
    }
}
