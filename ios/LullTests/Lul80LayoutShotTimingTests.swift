import Foundation
import XCTest

/// LUL-80 Comment 3: verifies `LayoutShot.swift` tracks explicit shots so `tearDown()`'s
/// `keepLayoutShotUnlessSkipped()` acts as a fallback (or failure-screen capture) without duplicating
/// passing shots, and that every layout test in `DuoLayoutUITests`, `HomeFitUITests`, and
/// `MarginAuditUITests` calls `keepLayoutShot("...")` directly.
final class Lul80LayoutShotTimingTests: XCTestCase {
    private func uiTestsFile(_ name: String) throws -> String {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("LullUITests")
            .appendingPathComponent(name)
        try XCTSkipUnless(FileManager.default.fileExists(atPath: url.path), "the UI test sources are not on this runner")
        return try String(contentsOf: url, encoding: .utf8)
    }

    func testLayoutShotTracksCapturedShotsAndCapturesFailureScreenOnTearDown() throws {
        let source = try uiTestsFile("LayoutShot.swift")
        for token in [
            "@MainActor",
            "ObjectIdentifier(",
            "markCaptured",
            "hasCaptured",
            "defer { LayoutShotTracker.clear",
            "hasBeenSkipped",
            "failureCount",
            "unexpectedExceptionCount",
            "\"failure\""
        ] {
            XCTAssertTrue(source.contains(token), "LayoutShot.swift must contain `\(token)`")
        }
    }

    func testEveryLayoutTestCallsKeepLayoutShotDirectly() throws {
        let suites: [(file: String, minLayoutTests: Int, helpers: [String])] = [
            ("DuoLayoutUITests.swift", 16, ["assertSettingsGutter", "assertHistoryGutter"]),
            ("HomeFitUITests.swift", 1, []),
            ("MarginAuditUITests.swift", 1, [])
        ]

        for suite in suites {
            let source = try uiTestsFile(suite.file)
            XCTAssertTrue(
                source.contains("keepLayoutShotUnlessSkipped()"),
                "\(suite.file) tearDown() must retain keepLayoutShotUnlessSkipped()"
            )

            // Verify any shared layout-assertion helpers capture explicit shots themselves.
            for helper in suite.helpers {
                let helperBody = source.components(separatedBy: "func \(helper)(").dropFirst().first?
                    .components(separatedBy: "func test").first ?? ""
                XCTAssertTrue(
                    helperBody.contains("keepLayoutShot(\""),
                    "\(suite.file).\(helper) must call keepLayoutShot(\"...\")"
                )
            }

            // Split on `func test` and exclude opt-in LULL_SHOT_DIR screenshot harnesses (ignoring doc comments for the next test).
            let testChunks = source.components(separatedBy: "func test").dropFirst()
            var layoutTestCount = 0
            for chunk in testChunks {
                let name = "test" + (chunk.split(separator: "(", maxSplits: 1).first ?? "")
                let code = chunk.components(separatedBy: "\n")
                    .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
                    .joined(separator: "\n")
                if code.contains("LULL_SHOT_DIR") { continue }
                layoutTestCount += 1
                let hasDirectShot = code.contains("keepLayoutShot(\"")
                let delegatesToShotHelper = suite.helpers.contains { code.contains("\($0)(") }
                XCTAssertTrue(
                    hasDirectShot || delegatesToShotHelper,
                    "\(suite.file).\(name) must call keepLayoutShot(\"...\") directly (or via a shot-capturing helper)"
                )
            }

            XCTAssertGreaterThanOrEqual(
                layoutTestCount,
                suite.minLayoutTests,
                "\(suite.file) should have at least \(suite.minLayoutTests) layout tests (found \(layoutTestCount))"
            )
        }
    }
}
