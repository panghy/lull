import XCTest

/// The + panel's tiles, measured on the screen: each tile's title (Feed, Sleep, Diaper) and its last line ("Last 2:12 pm", "Woke 12:38")
/// against the tile behind them. TestFlight feedback found them too faint (pale text on pale glass on glass). The lines are found in the
/// pixels: inside a tile, the bands of rows that hold text, top to bottom icon, title, last line. In each band the text (its strongest
/// 2% of pixels) is measured against the band's median (the tile). Title 7:1 by day, 5.5:1 at night; the last line 4.5:1 (WCAG AA).
final class LogTileContrastUITests: XCTestCase {
    struct Band { var rows: Range<Int>; var contrast: Double }

    @MainActor func launch(_ extra: [String: String] = [:]) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment = ["LULL_MOCK": "1", "LULL_NOW": "2026-12-08T14:10"].merging(extra) { $1 }
        app.launch()
        return app
    }

    /// The text bands inside a tile (inset clear of its edge and stroke), with each band's contrast.
    @MainActor func bands(_ shot: XCUIScreenshot, _ frame: CGRect) -> [Band] {
        let image = shot.image
        guard let cg = image.cgImage else { return [] }
        let scale = CGFloat(cg.width) / image.size.width
        let r = frame.insetBy(dx: 12, dy: 6)
        let x0 = max(0, Int(r.minX * scale)), x1 = min(cg.width, Int(r.maxX * scale))
        let y0 = max(0, Int(r.minY * scale)), y1 = min(cg.height, Int(r.maxY * scale))
        guard x1 > x0, y1 > y0 else { return [] }
        var data = [UInt8](repeating: 0, count: cg.width * cg.height * 4)
        let ctx = CGContext(data: &data, width: cg.width, height: cg.height, bitsPerComponent: 8, bytesPerRow: cg.width * 4,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: cg.width, height: cg.height))
        func lin(_ c: UInt8) -> Double { let v = Double(c) / 255; return v <= 0.03928 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        func lum(_ x: Int, _ y: Int) -> Double { let i = (y * cg.width + x) * 4; return 0.2126 * lin(data[i]) + 0.7152 * lin(data[i + 1]) + 0.0722 * lin(data[i + 2]) }
        func ratio(_ a: Double, _ b: Double) -> Double { (max(a, b) + 0.05) / (min(a, b) + 0.05) }
        // the tile's own colour: the median of the whole inset area
        var all: [Double] = []
        for y in stride(from: y0, to: y1, by: 2) { for x in stride(from: x0, to: x1, by: 2) { all.append(lum(x, y)) } }
        all.sort()
        let tile = all[all.count / 2]
        // a row holds text when a few of its pixels stand clearly off the tile
        var inked: [Bool] = []
        for y in y0..<y1 {
            var n = 0
            for x in x0..<x1 where ratio(lum(x, y), tile) > 1.6 { n += 1 }
            inked.append(n >= 2)
        }
        var out: [Band] = [], start: Int?
        let gap = Int(2 * scale)   // rows of one line stay one band across a 2 pt gap (descenders, dots)
        var lastInk = -100
        for (i, ink) in inked.enumerated() {
            if ink {
                if let s = start, i - lastInk > gap { out.append(Band(rows: s..<(lastInk + 1), contrast: 0)); start = i }
                if start == nil { start = i }
                lastInk = i
            }
        }
        if let s = start { out.append(Band(rows: s..<(lastInk + 1), contrast: 0)) }
        out = out.filter { $0.rows.count >= Int(6 * scale) }   // a line of text is at least 6 pt tall
        return out.map { b in
            var px: [Double] = []
            for yy in b.rows { for x in x0..<x1 { px.append(lum(x, y0 + yy)) } }
            px.sort()
            let bg = px[px.count / 2], lo = px[Int(Double(px.count) * 0.02)], hi = px[Int(Double(px.count) * 0.98)]
            let text = abs(hi - bg) > abs(bg - lo) ? hi : lo
            return Band(rows: b.rows, contrast: ratio(bg, text))
        }
    }

    @MainActor func check(_ app: XCUIApplication, title: Double, line: Double, _ what: String) {
        let plus = app.buttons["logButton"]
        XCTAssertTrue(plus.waitForExistence(timeout: 10)); plus.tap()
        XCTAssertTrue(app.buttons["tile.diaper"].waitForExistence(timeout: 5)); sleep(2)   // the sheet settled
        let shot = XCUIScreen.main.screenshot()
        for id in ["tile.feed", "tile.sleep", "tile.diaper"] {
            let button = app.buttons[id]
            let b = bands(shot, button.frame)
            // "Feed, last at 2:12 PM": a tile with nothing logged yet has no last line
            let hasLine = button.label.contains(", ")
            print("TILE \(what) \(id) line=\(hasLine) bands \(b.map { "\($0.rows.count)px \(String(format: "%.2f", $0.contrast))" })")
            XCTAssertEqual(b.count, hasLine ? 3 : 2, "\(what) \(id): the icon, the title\(hasLine ? " and the last line" : "")")
            guard b.count >= 2 else { continue }
            XCTAssertGreaterThanOrEqual(b[1].contrast, title, "\(what) \(id): the title on its tile")
            if hasLine, b.count >= 3 { XCTAssertGreaterThanOrEqual(b[2].contrast, line, "\(what) \(id): the last line on its tile") }
        }
    }

    @MainActor func testTheTilesReadClearlyByDay() {
        check(launch(), title: 7, line: 4.5, UIDevice.current.userInterfaceIdiom == .pad ? "iPad day" : "day")
    }

    @MainActor func testTheTilesReadClearlyAtNight() {
        check(launch(["LULL_NOW": "2026-12-08T02:50", "LULL_PLAN_NIGHT": "open", "LULL_OPEN_NIGHT": "1"]), title: 5.5, line: 4.5,
              UIDevice.current.userInterfaceIdiom == .pad ? "iPad night" : "night")
    }
}
