import XCTest

/// The + Log panel: three tiles (Feed, Sleep, Diaper) in a compact glass sheet with a drag handle, no title and no Cancel; rows at the
/// large text sizes; a glass popover from the + on the iPad.
final class LogPanelUITests: XCTestCase {
    @MainActor func launch(_ args: [String] = [], _ extra: [String: String] = [:]) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = args
        app.launchEnvironment = ["LULL_MOCK": "1", "LULL_NOW": "2026-12-08T14:10", "LULL_UITEST_NO_ANIM": "1"].merging(extra) { $1 }
        app.launch()
        return app
    }
    @MainActor func openPanel(_ app: XCUIApplication) -> XCUIElement {
        let plus = app.buttons["logButton"]
        XCTAssertTrue(plus.waitForExistence(timeout: 10)); plus.tap()
        let panel = app.descendants(matching: .any)["logMenu"].firstMatch
        XCTAssertTrue(panel.waitForExistence(timeout: 5))
        panel.waitForSettledFrame()
        return panel
    }
    var tiles: [String] { ["tile.feed", "tile.sleep", "tile.diaper"] }

    @MainActor func testThreeTilesInARowWithTheirLastEntry() throws {
        guard UIDevice.current.userInterfaceIdiom == .phone else { throw XCTSkip("the iPhone's sheet") }
        let app = launch()
        let panel = openPanel(app)
        XCTAssertFalse(app.buttons["logCancel"].exists, "no Cancel"); XCTAssertFalse(panel.staticTexts["Log"].exists, "no title")
        let f = tiles.map { app.buttons[$0].frame }
        if abs(f[0].minX - f[1].minX) < 1 {
            // a sheet too narrow for three tiles (the folded Duo): rows, in the same order
            XCTAssertLessThan(f[0].maxY, f[1].minY + 1); XCTAssertLessThan(f[1].maxY, f[2].minY + 1, "Feed, Sleep, Diaper as rows")
        } else {
            XCTAssertEqual(f[0].minY, f[1].minY, accuracy: 1); XCTAssertEqual(f[1].minY, f[2].minY, accuracy: 1, "one row")
            XCTAssertLessThan(f[0].maxX, f[1].minX); XCTAssertLessThan(f[1].maxX, f[2].minX, "Feed, Sleep, Diaper")
            XCTAssertEqual(f[0].width, f[2].width, accuracy: 1, "the same size: the first is no bigger")
        }
        XCTAssertTrue(app.buttons["tile.feed"].label.hasPrefix("Feed, "), app.buttons["tile.feed"].label)
        XCTAssertTrue(app.buttons["tile.sleep"].label.hasPrefix("Sleep, woke at "), app.buttons["tile.sleep"].label)
        let window = app.windows.firstMatch.frame
        if window.maxX - f.last!.maxX > 50 {
            XCTAssertLessThanOrEqual(f[0].minX - window.minX, 40, "real leading safe area inside the inset sheet, not mirrored side-strip padding")
            XCTAssertLessThan(f.last!.maxX, window.maxX - 50, "the tiles clear the side strip")
        } else {
            XCTAssertEqual(f[0].minX - window.minX, window.maxX - f[2].maxX, accuracy: 2, "the same margin on both sides")
        }
        let inset: CGFloat = window.height > 800 ? 34 : 0   // a Face ID iPhone's home indicator
        XCTAssertLessThanOrEqual(f.map(\.maxY).max()!, window.maxY - inset, "the tiles clear the home indicator")
        let rows = abs(f[0].minX - f[1].minX) < 1
        XCTAssertGreaterThan(f[0].minY, window.height * (rows ? 0.5 : 0.6), "a compact sheet at the bottom")
        // a tile opens its entry, Back returns to the tiles
        app.buttons["tile.sleep"].tap()
        let back = app.buttons["card.back"]   // the Sleep entry is the shared card: its round Back
        XCTAssertTrue(back.waitForExistence(timeout: 5)); back.tap()
        XCTAssertTrue(app.buttons["tile.diaper"].waitForExistence(timeout: 5), "back on the tiles")
    }

    @MainActor func testLogMenuPreservesFrameAfterBackFromAllEntries() throws {
        guard UIDevice.current.userInterfaceIdiom == .phone else { throw XCTSkip("the iPhone's sheet") }
        let app = launch()
        let panel = openPanel(app)
        let window = app.windows.firstMatch.frame
        let initialMenu = panel.frame
        let initialTiles = tiles.map { app.buttons[$0].frame }
        XCTAssertFalse(initialMenu.isEmpty, "logMenu has a settled frame")
        if window.maxX - initialTiles.last!.maxX > 50 {
            XCTAssertLessThanOrEqual(initialTiles[0].minX - window.minX, 40, "real leading safe area inside the inset sheet, not mirrored side-strip padding")
        }

        let entries: [(tile: String, back: String)] = [
            ("tile.feed", "card.back"),
            ("tile.sleep", "card.back"),
            ("tile.diaper", "logBack"),
        ]
        func assertFrame(_ actual: CGRect, matches expected: CGRect, _ label: String, file: StaticString = #filePath, line: UInt = #line) {
            XCTAssertEqual(actual.minX, expected.minX, accuracy: 1.5, "\(label) minX", file: file, line: line)
            XCTAssertEqual(actual.minY, expected.minY, accuracy: 1.5, "\(label) minY", file: file, line: line)
            XCTAssertEqual(actual.width, expected.width, accuracy: 1.5, "\(label) width", file: file, line: line)
            XCTAssertEqual(actual.height, expected.height, accuracy: 1.5, "\(label) height", file: file, line: line)
        }

        for round in 1...3 {
            for entry in entries {
                let tileButton = app.buttons[entry.tile].firstMatch
                XCTAssertTrue(tileButton.waitForExistence(timeout: 5), "round \(round): \(entry.tile) exists")
                tileButton.tap()
                let backButton = app.buttons[entry.back].firstMatch
                XCTAssertTrue(backButton.waitForExistence(timeout: 5), "round \(round): \(entry.back) after \(entry.tile)")
                backButton.tap()
                XCTAssertTrue(app.buttons["tile.feed"].firstMatch.waitForExistence(timeout: 5), "round \(round): returned to log menu after \(entry.tile)")
                let currentMenu = app.descendants(matching: .any)["logMenu"].firstMatch.waitForSettledFrame()
                assertFrame(currentMenu, matches: initialMenu, "round \(round) after \(entry.tile): logMenu")
                for (index, id) in tiles.enumerated() {
                    let currentTile = app.buttons[id].firstMatch.frame
                    assertFrame(currentTile, matches: initialTiles[index], "round \(round) after \(entry.tile): \(id)")
                }
            }
        }
    }

    @MainActor func testRowsAtTheLargeTextSizes() throws {
        guard UIDevice.current.userInterfaceIdiom == .phone else { throw XCTSkip("the iPhone's sheet") }
        let app = launch(["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryXXXL"])
        _ = openPanel(app)
        let f = tiles.map { app.buttons[$0].frame }
        XCTAssertEqual(f[0].minX, f[1].minX, accuracy: 1); XCTAssertEqual(f[1].minX, f[2].minX, accuracy: 1, "full-width rows")
        XCTAssertLessThan(f[0].maxY, f[1].minY + 1); XCTAssertLessThan(f[1].maxY, f[2].minY + 1, "Feed, Sleep, Diaper, top to bottom")
        let window = app.windows.firstMatch.frame
        XCTAssertLessThanOrEqual(f[2].maxY, window.maxY - (window.height > 800 ? 34 : 0), "the last row clears the home indicator")
    }

    @MainActor func testOnTheIPadAPopoverFromThePlus() throws {
        guard UIDevice.current.userInterfaceIdiom == .pad else { throw XCTSkip("iPad") }
        let app = launch()
        let panel = openPanel(app)
        XCTAssertEqual(panel.frame.width, 460, accuracy: 40, "about 460 points wide")
        let plus = app.buttons["logButton"].frame, window = app.windows.firstMatch.frame
        if plus.midX < window.width * 0.25 {
            XCTAssertGreaterThan(panel.frame.minX, plus.maxX - 1, "beside the rail's + it came from")
        } else {
            XCTAssertLessThan(panel.frame.maxY, plus.minY + 1, "above the bar's + it came from")
        }
        app.buttons["tile.sleep"].tap()
        XCTAssertTrue(app.buttons["stillAsleep"].firstMatch.waitForExistence(timeout: 8) || app.descendants(matching: .any)["stillAsleep"].firstMatch.exists,
                      "the Sleep entry opens")
    }
}

extension LogPanelUITests {
    /// Screens of the + panel for the pull request: at each state it drops /tmp/lanec-shot-<name> and waits while the shell takes the
    /// screen with simctl (landscape-safe). Skipped unless LULL_SHOT_MARKERS=1.
    @MainActor func testLogPanelShots() throws {
        guard ProcessInfo.processInfo.environment["LULL_SHOT_MARKERS"] == "1" else { throw XCTSkip("LULL_SHOT_MARKERS not set") }
        func mark(_ name: String) {
            sleep(1)
            if let dir = ProcessInfo.processInfo.environment["LULL_SHOT_DIR"] {
                try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: "\(dir)/xcui-\(name).png"))
            }
            FileManager.default.createFile(atPath: "/tmp/lanec-shot-\(name)", contents: nil); sleep(4)
        }
        let pad = UIDevice.current.userInterfaceIdiom == .pad
        var app = launch(); app.buttons["logButton"].tap(); mark(pad ? "portrait" : "day"); app.terminate()
        if pad {
            XCUIDevice.shared.orientation = .landscapeLeft; sleep(2)
            app = launch(); app.buttons["logButton"].tap(); mark("landscape"); app.terminate()
            XCUIDevice.shared.orientation = .portrait
            return
        }
        app = launch([], ["LULL_NOW": "2026-12-08T02:50", "LULL_PLAN_NIGHT": "open", "LULL_OPEN_NIGHT": "1"])
        XCTAssertTrue(app.buttons["logButton"].waitForExistence(timeout: 10)); app.buttons["logButton"].tap(); mark("night"); app.terminate()
        app = launch(["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryXXXL"]); app.buttons["logButton"].tap(); mark("xxxl"); app.terminate()
    }
}
