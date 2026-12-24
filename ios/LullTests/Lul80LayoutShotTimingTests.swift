import Foundation
import XCTest

/// LUL-80 Comment 3: regression guard ensuring `LayoutShot.swift` tracks explicit shots so `tearDown()`'s
/// `keepLayoutShotUnlessSkipped()` acts strictly as a fallback (never overwriting or duplicating asserted screens),
/// and that every layout test in `DuoLayoutUITests`, `HomeFitUITests`, and `MarginAuditUITests` captures labeled
/// `keepLayoutShot(...)` screenshots at assertion time (including distinct shots per screen on multi-screen tests).
final class Lul80LayoutShotTimingTests: XCTestCase {
    private struct SwiftMethod {
        let name: String
        let body: String
    }

    private func uiTestsFile(_ name: String) throws -> String {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("LullUITests")
            .appendingPathComponent(name)
        try XCTSkipUnless(FileManager.default.fileExists(atPath: url.path), "the UI test sources are not on this runner")
        return try String(contentsOf: url, encoding: .utf8)
    }

    /// Extracts member-level `func <name>(...) { ... }` bodies (at brace depth 1 inside a type/extension),
    /// ignoring braces inside comments and string literals.
    private func extractMethods(from source: String) -> [SwiftMethod] {
        let chars = Array(source)
        let n = chars.count
        var i = 0
        var braceDepth = 0
        var methods: [SwiftMethod] = []

        func isIdentChar(_ c: Character) -> Bool {
            c.isLetter || c.isNumber || c == "_"
        }

        func skipLineComment() {
            while i < n && chars[i] != "\n" { i += 1 }
        }

        func skipBlockComment() {
            i += 2
            var depth = 1
            while i < n && depth > 0 {
                if i + 1 < n && chars[i] == "/" && chars[i + 1] == "*" {
                    depth += 1; i += 2
                } else if i + 1 < n && chars[i] == "*" && chars[i + 1] == "/" {
                    depth -= 1; i += 2
                } else {
                    i += 1
                }
            }
        }

        func skipStringLiteral() {
            i += 1 // opening quote
            while i < n {
                if chars[i] == "\\" {
                    if i + 1 < n && chars[i + 1] == "(" {
                        i += 2
                        var parenDepth = 1
                        while i < n && parenDepth > 0 {
                            if i + 1 < n && chars[i] == "/" && chars[i + 1] == "/" {
                                skipLineComment()
                            } else if i + 1 < n && chars[i] == "/" && chars[i + 1] == "*" {
                                skipBlockComment()
                            } else if chars[i] == "\"" {
                                skipStringLiteral()
                            } else if chars[i] == "(" {
                                parenDepth += 1; i += 1
                            } else if chars[i] == ")" {
                                parenDepth -= 1; i += 1
                            } else {
                                i += 1
                            }
                        }
                    } else {
                        i += 2
                    }
                } else if chars[i] == "\"" {
                    i += 1
                    return
                } else {
                    i += 1
                }
            }
        }

        func scanToMatchingBrace() -> Int {
            // Assumes chars[i] == "{"
            i += 1
            var localDepth = 1
            while i < n && localDepth > 0 {
                if i + 1 < n && chars[i] == "/" && chars[i + 1] == "/" {
                    skipLineComment()
                } else if i + 1 < n && chars[i] == "/" && chars[i + 1] == "*" {
                    skipBlockComment()
                } else if chars[i] == "\"" {
                    skipStringLiteral()
                } else if chars[i] == "{" {
                    localDepth += 1; i += 1
                } else if chars[i] == "}" {
                    localDepth -= 1; i += 1
                } else {
                    i += 1
                }
            }
            return i
        }

        while i < n {
            if i + 1 < n && chars[i] == "/" && chars[i + 1] == "/" {
                skipLineComment()
                continue
            }
            if i + 1 < n && chars[i] == "/" && chars[i + 1] == "*" {
                skipBlockComment()
                continue
            }
            if chars[i] == "\"" {
                skipStringLiteral()
                continue
            }
            if chars[i] == "{" {
                braceDepth += 1
                i += 1
                continue
            }
            if chars[i] == "}" {
                braceDepth = max(0, braceDepth - 1)
                i += 1
                continue
            }
            // Match `func <name>(` at member scope (braceDepth == 1)
            if braceDepth == 1,
               i + 5 <= n,
               chars[i] == "f", chars[i + 1] == "u", chars[i + 2] == "n", chars[i + 3] == "c",
               (i == 0 || !isIdentChar(chars[i - 1])),
               chars[i + 4].isWhitespace {
                var j = i + 4
                while j < n && chars[j].isWhitespace { j += 1 }
                let nameStart = j
                while j < n && isIdentChar(chars[j]) { j += 1 }
                let name = String(chars[nameStart..<j])
                // Advance to opening `{` of the function body
                while j < n && chars[j] != "{" && chars[j] != "\n" {
                    j += 1
                }
                // Handle multiline signatures before `{`
                while j < n && chars[j] != "{" {
                    j += 1
                }
                if !name.isEmpty && j < n && chars[j] == "{" {
                    let bodyStart = j
                    i = j
                    let bodyEnd = scanToMatchingBrace()
                    let body = String(chars[bodyStart..<bodyEnd])
                    methods.append(SwiftMethod(name: name, body: body))
                    continue
                }
            }
            i += 1
        }
        return methods
    }

    /// Extracts all non-comment `keepLayoutShot(...)` call arguments in order.
    private func keepLayoutShotArguments(in body: String) -> [(offset: Int, arg: String)] {
        let chars = Array(body)
        let n = chars.count
        let needle = Array("keepLayoutShot(")
        let m = needle.count
        var results: [(offset: Int, arg: String)] = []
        var i = 0

        func skipString() {
            i += 1
            while i < n {
                if chars[i] == "\\" {
                    if i + 1 < n && chars[i + 1] == "(" {
                        i += 2
                        var parenDepth = 1
                        while i < n && parenDepth > 0 {
                            if chars[i] == "\"" {
                                skipString()
                            } else if chars[i] == "(" {
                                parenDepth += 1; i += 1
                            } else if chars[i] == ")" {
                                parenDepth -= 1; i += 1
                            } else {
                                i += 1
                            }
                        }
                    } else {
                        i += 2
                    }
                } else if chars[i] == "\"" {
                    i += 1
                    return
                } else {
                    i += 1
                }
            }
        }

        while i < n {
            if i + 1 < n && chars[i] == "/" && chars[i + 1] == "/" {
                while i < n && chars[i] != "\n" { i += 1 }
                continue
            }
            if i + 1 < n && chars[i] == "/" && chars[i + 1] == "*" {
                i += 2
                var depth = 1
                while i < n && depth > 0 {
                    if i + 1 < n && chars[i] == "/" && chars[i + 1] == "*" {
                        depth += 1; i += 2
                    } else if i + 1 < n && chars[i] == "*" && chars[i + 1] == "/" {
                        depth -= 1; i += 2
                    } else {
                        i += 1
                    }
                }
                continue
            }
            if chars[i] == "\"" {
                skipString()
                continue
            }
            if i + m <= n,
               (i == 0 || !(chars[i - 1].isLetter || chars[i - 1].isNumber || chars[i - 1] == "_")),
               Array(chars[i..<(i + m)]) == needle {
                let offset = i
                i += m
                let argStart = i
                var depth = 1
                while i < n && depth > 0 {
                    if chars[i] == "\"" {
                        skipString()
                    } else if chars[i] == "(" {
                        depth += 1; i += 1
                    } else if chars[i] == ")" {
                        depth -= 1
                        if depth == 0 { break }
                        i += 1
                    } else {
                        i += 1
                    }
                }
                let arg = String(chars[argStart..<i]).trimmingCharacters(in: .whitespacesAndNewlines)
                results.append((offset, arg))
                if i < n { i += 1 }
                continue
            }
            i += 1
        }
        return results
    }

    private func effectiveBody(for method: SwiftMethod, in allMethods: [SwiftMethod]) -> String {
        let byName = Dictionary(allMethods.map { ($0.name, $0.body) }, uniquingKeysWith: { first, _ in first })
        var visited: Set<String> = [method.name]
        var combined = method.body
        var queue = [method.body]
        while let current = queue.popLast() {
            for (helperName, helperBody) in byName where !helperName.hasPrefix("test") && helperName != "tearDown" && !visited.contains(helperName) {
                if current.contains("\(helperName)(") {
                    visited.insert(helperName)
                    combined += "\n" + helperBody
                    queue.append(helperBody)
                }
            }
        }
        return combined
    }

    // MARK: - 1. LayoutShot.swift fallback-only tracking & tearDown reset

    func testLayoutShotTracksCapturedShotsAndSuppressesTearDownFallback() throws {
        let source = try uiTestsFile("LayoutShot.swift")
        let methods = extractMethods(from: source)
        let keepShot = try XCTUnwrap(methods.first { $0.name == "keepLayoutShot" }, "LayoutShot.swift must define keepLayoutShot")
        let keepUnlessSkipped = try XCTUnwrap(methods.first { $0.name == "keepLayoutShotUnlessSkipped" }, "LayoutShot.swift must define keepLayoutShotUnlessSkipped")

        // Swift 6 strict-concurrency safe @MainActor per-test tracking keyed by ObjectIdentifier
        XCTAssertTrue(source.contains("@MainActor"), "LayoutShot tracking must be @MainActor-isolated for Swift 6 strict concurrency")
        XCTAssertTrue(source.contains("ObjectIdentifier("), "LayoutShot tracking must key per-test state by ObjectIdentifier")

        // keepLayoutShot marks the current test as captured
        XCTAssertTrue(
            keepShot.body.contains("markCaptured(self)") || keepShot.body.contains("insert("),
            "keepLayoutShot(_:) must record that this test captured an explicit shot"
        )

        // keepLayoutShotUnlessSkipped resets state via defer on every exit path (skipped, already captured, or fallback)
        XCTAssertTrue(
            keepUnlessSkipped.body.contains("defer") && (keepUnlessSkipped.body.contains("clear(self)") || keepUnlessSkipped.body.contains("remove(")),
            "keepLayoutShotUnlessSkipped() must clear per-test tracking in a defer block so state never leaks between tests"
        )

        // keepLayoutShotUnlessSkipped skips shooting when skipped OR already captured, and still takes fallback otherwise
        XCTAssertTrue(keepUnlessSkipped.body.contains("hasBeenSkipped"), "keepLayoutShotUnlessSkipped() must still respect hasBeenSkipped")
        XCTAssertTrue(
            keepUnlessSkipped.body.contains("hasCaptured(self)") || keepUnlessSkipped.body.contains("contains("),
            "keepLayoutShotUnlessSkipped() must skip shooting when the test already called keepLayoutShot(_:)"
        )
        XCTAssertTrue(keepUnlessSkipped.body.contains("keepLayoutShot("), "keepLayoutShotUnlessSkipped() must still take a fallback shot when no explicit shot was captured")
    }

    // MARK: - 2. Every layout test in DuoLayout, HomeFit, and MarginAudit captures at assertion time

    func testEveryLayoutTestInDuoHomeFitAndMarginAuditCapturesKeepLayoutShotDirectly() throws {
        let suites: [(file: String, minLayoutTests: Int)] = [
            ("DuoLayoutUITests.swift", 16),
            ("HomeFitUITests.swift", 1),
            ("MarginAuditUITests.swift", 1)
        ]

        for suite in suites {
            let source = try uiTestsFile(suite.file)
            let methods = extractMethods(from: source)

            let tearDown = try XCTUnwrap(methods.first { $0.name == "tearDown" }, "\(suite.file) must keep tearDown()")
            XCTAssertTrue(
                tearDown.body.contains("keepLayoutShotUnlessSkipped()"),
                "\(suite.file) tearDown() must retain keepLayoutShotUnlessSkipped() as the failing-test fallback"
            )

            // Exclude opt-in LULL_SHOT_DIR manual screenshot harnesses
            let layoutTests = methods.filter { $0.name.hasPrefix("test") && !$0.body.contains("LULL_SHOT_DIR") }
            XCTAssertGreaterThanOrEqual(
                layoutTests.count,
                suite.minLayoutTests,
                "\(suite.file) should have at least \(suite.minLayoutTests) layout tests (found \(layoutTests.count))"
            )

            for test in layoutTests {
                let combined = effectiveBody(for: test, in: methods)
                let shots = keepLayoutShotArguments(in: combined)
                XCTAssertFalse(
                    shots.isEmpty,
                    "\(suite.file).\(test.name) must call keepLayoutShot(\"<label>\") at assertion time rather than relying only on tearDown()"
                )
                for shot in shots {
                    XCTAssertFalse(
                        shot.arg.isEmpty,
                        "\(suite.file).\(test.name) must pass a descriptive label to keepLayoutShot(_:)"
                    )
                }

                // Any test calling app.terminate() must capture its layout shot before terminating the app
                if let termRange = combined.range(of: "app.terminate()") {
                    let termOffset = combined.distance(from: combined.startIndex, to: termRange.lowerBound)
                    XCTAssertTrue(
                        shots.contains { $0.offset < termOffset },
                        "\(suite.file).\(test.name) must call keepLayoutShot(...) before app.terminate()"
                    )
                }
            }
        }
    }

    // MARK: - 3. Multi-screen / multi-state layout tests capture distinct labeled shots per asserted screen

    func testMultiScreenLayoutTestsCaptureDistinctLabeledShotsPerScreen() throws {
        // DuoLayoutUITests multi-screen / multi-state tests
        let duoMethods = extractMethods(from: try uiTestsFile("DuoLayoutUITests.swift"))
        let duoByName = Dictionary(duoMethods.map { ($0.name, $0.body) }, uniquingKeysWith: { first, _ in first })

        func assertOrderedShots(
            in body: String,
            testLabel: String,
            beforeMarker marker: String,
            expectedMinBefore: Int = 1,
            expectedMinAfter: Int = 1
        ) throws {
            let markerRange = try XCTUnwrap(body.range(of: marker), "\(testLabel): expected marker `\(marker)`")
            let markerOffset = body.distance(from: body.startIndex, to: markerRange.lowerBound)
            let shots = keepLayoutShotArguments(in: body)
            let before = shots.filter { $0.offset < markerOffset }
            let after = shots.filter { $0.offset > markerOffset }
            XCTAssertGreaterThanOrEqual(before.count, expectedMinBefore, "\(testLabel): must capture shot before `\(marker)`")
            XCTAssertGreaterThanOrEqual(after.count, expectedMinAfter, "\(testLabel): must capture shot after `\(marker)`")
            let labels = shots.map(\.arg)
            XCTAssertEqual(Set(labels).count, labels.count, "\(testLabel): multi-screen shots must have distinct labels (\(labels))")
        }

        // Portrait Home -> Feed scroll tests
        try assertOrderedShots(
            in: XCTUnwrap(duoByName["testPortraitHasTheRailAndOneHomeColumnWithNoPaging"]),
            testLabel: "DuoLayoutUITests.testPortraitHasTheRailAndOneHomeColumnWithNoPaging",
            beforeMarker: "scroll.swipeUp()"
        )
        try assertOrderedShots(
            in: XCTUnwrap(duoByName["testPortraitCentresTheRingBetweenTheChipAndTheStatusCard"]),
            testLabel: "DuoLayoutUITests.testPortraitCentresTheRingBetweenTheChipAndTheStatusCard",
            beforeMarker: "scroll.swipeUp()"
        )

        // Dock + -> Log menu
        try assertOrderedShots(
            in: XCTUnwrap(duoByName["testTheDockPlusOpensTheLog"]),
            testLabel: "DuoLayoutUITests.testTheDockPlusOpensTheLog",
            beforeMarker: "plus.tap()"
        )

        // Every tab (Home, Chat, History, Settings)
        let everyTab = try XCTUnwrap(duoByName["testEveryTabFillsTheSameContentAreaBesideTheRail"])
        let everyTabShots = keepLayoutShotArguments(in: everyTab)
        XCTAssertGreaterThanOrEqual(everyTabShots.count, 4, "testEveryTabFillsTheSameContentAreaBesideTheRail must capture all 4 tabs (home, chat, history, settings)")
        XCTAssertEqual(Set(everyTabShots.map(\.arg)).count, everyTabShots.count, "testEveryTabFillsTheSameContentAreaBesideTheRail must use distinct labels per tab")
        for tabMarker in ["tab.chat", "tab.history", "tab.settings"] {
            try assertOrderedShots(
                in: everyTab,
                testLabel: "DuoLayoutUITests.testEveryTabFillsTheSameContentAreaBesideTheRail",
                beforeMarker: tabMarker
            )
        }

        // Landscape Home ring -> Settings split
        try assertOrderedShots(
            in: XCTUnwrap(duoByName["testLandscapeShowsTheRingAndATwoPaneRightColumn"]),
            testLabel: "DuoLayoutUITests.testLandscapeShowsTheRingAndATwoPaneRightColumn",
            beforeMarker: "app.buttons[\"tab.settings\"].tap()"
        )

        // Landscape Settings headings -> boundary scroll (both direct test and shared gutter helper)
        try assertOrderedShots(
            in: XCTUnwrap(duoByName["testLandscapeSettingsSplitSitsBesideTheRailWithItsHeadingsOnOneLine"]),
            testLabel: "DuoLayoutUITests.testLandscapeSettingsSplitSitsBesideTheRailWithItsHeadingsOnOneLine",
            beforeMarker: "swipeUp()"
        )
        try assertOrderedShots(
            in: XCTUnwrap(duoByName["assertSettingsGutter"]),
            testLabel: "DuoLayoutUITests.assertSettingsGutter",
            beforeMarker: "swipeUp()"
        )

        // Baby chip: Home -> Stats -> scrolled Stats across both orientations
        let babyChip = try XCTUnwrap(duoByName["testTheBabyChipDoesNotMoveBetweenHomeAndStats"])
        try assertOrderedShots(
            in: babyChip,
            testLabel: "DuoLayoutUITests.testTheBabyChipDoesNotMoveBetweenHomeAndStats",
            beforeMarker: "app.buttons[\"tab.stats\"].tap()",
            expectedMinBefore: 1,
            expectedMinAfter: 2
        )
        try assertOrderedShots(
            in: babyChip,
            testLabel: "DuoLayoutUITests.testTheBabyChipDoesNotMoveBetweenHomeAndStats",
            beforeMarker: "swipeUp()",
            expectedMinBefore: 2,
            expectedMinAfter: 1
        )
        XCTAssertTrue(
            keepLayoutShotArguments(in: babyChip).allSatisfy { $0.arg.contains("\\(") },
            "testTheBabyChipDoesNotMoveBetweenHomeAndStats must include orientation/window in shot labels so portrait and landscape shots stay distinct"
        )

        // Portrait + Landscape baseline loop
        let baseline = try XCTUnwrap(duoByName["testUnfoldedPortraitNavAndChipShareTightTopBaselineAndEquidistantPlus"])
        let baselineShots = keepLayoutShotArguments(in: baseline)
        XCTAssertFalse(
            baselineShots.isEmpty,
            "testUnfoldedPortraitNavAndChipShareTightTopBaselineAndEquidistantPlus must call keepLayoutShot(...)"
        )
        XCTAssertTrue(
            baselineShots.allSatisfy { $0.arg.contains("\\(") },
            "testUnfoldedPortraitNavAndChipShareTightTopBaselineAndEquidistantPlus must include orientation/window in its shot label"
        )

        // HomeFitUITests: More below hint -> dismissed after scroll
        let homeFitMethods = extractMethods(from: try uiTestsFile("HomeFitUITests.swift"))
        let homeFitTest = try XCTUnwrap(homeFitMethods.first { $0.name == "testLargeTextShowsTheMoreBelowHintAndTheFirstScrollDismissesIt" })
        try assertOrderedShots(
            in: homeFitTest.body,
            testLabel: "HomeFitUITests.testLargeTextShowsTheMoreBelowHintAndTheFirstScrollDismissesIt",
            beforeMarker: "swipeUp()"
        )

        // MarginAuditUITests: Home -> Chat across portrait & landscape
        let marginMethods = extractMethods(from: try uiTestsFile("MarginAuditUITests.swift"))
        let marginTest = try XCTUnwrap(marginMethods.first { $0.name == "testHomeAndChatStartClearOfTheStatusBarAtOneSideMargin" })
        try assertOrderedShots(
            in: marginTest.body,
            testLabel: "MarginAuditUITests.testHomeAndChatStartClearOfTheStatusBarAtOneSideMargin",
            beforeMarker: "openTab(app, \"chat\""
        )
        XCTAssertTrue(
            keepLayoutShotArguments(in: marginTest.body).allSatisfy { $0.arg.contains("\\(") },
            "MarginAuditUITests.testHomeAndChatStartClearOfTheStatusBarAtOneSideMargin must include orientation in shot labels so portrait and landscape shots stay distinct"
        )
    }
}
