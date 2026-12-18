import XCTest
@testable import LullWatch

/// LUL-39: TestFlight 37 aborted on launch (`WATCHKIT API Violation ... WKApplicationDelegate (null) implement handleBackgroundTasks:`)
/// because `LullWatchApp.init()` called `scheduleBackgroundRefresh` before WatchKit had a delegate.
final class WatchLaunchWiringTests: XCTestCase {
    private func source(_ name: String) throws -> String {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("LullWatch/App/\(name)")
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { throw XCTSkip("source not readable in this test host") }
        return text
    }

    /// The `@main` App struct, up to its `body`.
    private func appPreamble() throws -> String {
        let text = try source("LullWatchApp.swift")
        let start = try XCTUnwrap(text.range(of: "struct LullWatchApp: App"))
        let body = try XCTUnwrap(text.range(of: "var body: some Scene", range: start.upperBound..<text.endIndex))
        return String(text[start.lowerBound..<body.lowerBound])
    }

    func testAppInitDoesNotWireTheRuntime() throws {
        let preamble = try appPreamble()
        XCTAssertFalse(preamble.contains("init("), "App.init() runs before WatchKit has a delegate: wire in the delegate instead")
        XCTAssertFalse(preamble.contains("wire()"))
        XCTAssertFalse(preamble.contains("WKApplication.shared()"))
    }

    func testDelegateWiresTheRuntimeAtLaunch() throws {
        let text = try source("LullWatchApp.swift")
        let delegate = try XCTUnwrap(text.range(of: "func applicationDidFinishLaunching()"))
        XCTAssertTrue(text[delegate.upperBound...].prefix(160).contains("WatchRuntime.shared.wire()"))
        XCTAssertTrue(text.contains(".backgroundTask(.appRefresh("))
        XCTAssertTrue(text.contains(".backgroundTask(.watchConnectivity)"))
    }

    @MainActor func testFirstRefreshIsScheduledOnlyWhenSignedInAndNotDemo() {
        var dates: [Date] = []
        let signedIn = Fixture.store()
        XCTAssertTrue(WatchBackgroundRefresh.scheduleIfSignedIn(store: signedIn, isDemo: false) { dates.append($0) })
        XCTAssertEqual(dates.count, 1)
        XCTAssertFalse(WatchBackgroundRefresh.scheduleIfSignedIn(store: signedIn, isDemo: true) { dates.append($0) })
        XCTAssertFalse(WatchBackgroundRefresh.scheduleIfSignedIn(store: Fixture.store(signedIn: false), isDemo: false) { dates.append($0) })
        XCTAssertEqual(dates.count, 1)
    }
}
