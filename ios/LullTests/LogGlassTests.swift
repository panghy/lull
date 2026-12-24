import XCTest
import SwiftUI
import UIKit
@testable import Lull

/// The Liquid Glass log sheets: Home's sky blurred behind a tint in the state's colour (warm brown awake, indigo asleep or at night), 40%
/// at the top to 52% at the bottom and never under 35% at the top (the sun glow would push the secondary text under 4.5:1); solid with
/// Reduce Transparency.
@MainActor final class LogGlassTests: XCTestCase {
    func rgb(_ c: Color) -> [Int] {
        let r = c.resolve(in: EnvironmentValues())
        return [r.red, r.green, r.blue].map { Int((Double($0) * 255).rounded()) }
    }

    func testTheTintFollowsTheState() {
        XCTAssertEqual(rgb(SheetTint(state: .awake, reduceTransparency: false).color), [0x1C, 0x15, 0x0F], "warm brown by day")
        XCTAssertEqual(rgb(SheetTint(state: .night, reduceTransparency: false).color), [0x0A, 0x0B, 0x1E], "indigo at night")
        XCTAssertEqual(rgb(SheetTint(state: .asleep, reduceTransparency: false).color), [0x0A, 0x0B, 0x1E], "indigo for a day nap's sky too")
    }

    func testFortyToFiftyTwoPercentAndNeverUnder35AtTheTop() {
        for state in [StateTint.awake, .asleep, .night] {
            let t = SheetTint(state: state, reduceTransparency: false)
            XCTAssertEqual(t.top, 0.40, accuracy: 0.001); XCTAssertEqual(t.bottom, 0.52, accuracy: 0.001)
            XCTAssertGreaterThanOrEqual(t.top, SheetTint.minimumTop)
            XCTAssertTrue(t.seeThrough)
        }
        XCTAssertEqual(SheetTint.minimumTop, 0.35)
    }

    func testReduceTransparencyMakesItSolid() {
        let t = SheetTint(state: .awake, reduceTransparency: true)
        XCTAssertFalse(t.seeThrough, "no blur behind")
        XCTAssertEqual(t.top, 1); XCTAssertEqual(t.bottom, 1)
        XCTAssertEqual(rgb(t.color), [0x1C, 0x15, 0x0F], "in the same tint")
    }

    func testTheSleepActionSaysHowLongOnceItHasAnEnd() {
        let t = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertEqual(SleepEntry.actionTitle(start: t, end: nil), "Log sleep", "still asleep")
        XCTAssertEqual(SleepEntry.actionTitle(start: t, end: t), "Log sleep", "no length yet: not \"0 min\"")
        XCTAssertEqual(SleepEntry.actionTitle(start: t, end: t.addingTimeInterval(30)), "Log sleep")
        XCTAssertEqual(SleepEntry.actionTitle(start: t, end: t.addingTimeInterval(94 * 60)), "Log sleep · \(Fmt.duration(94 * 60))")
    }

    func testTheIPadSheetIs560By720AndNeverLargerThanTheWindow() {
        XCTAssertEqual(LogSheetSize.size(in: CGSize(width: 1032, height: 1376)), CGSize(width: 560, height: 720), "a full iPad")
        XCTAssertEqual(LogSheetSize.size(in: CGSize(width: 1376, height: 1032)), CGSize(width: 560, height: 720), "landscape")
        // a short Stage Manager window: 40 pt of margin across, 80 pt down
        XCTAssertEqual(LogSheetSize.size(in: CGSize(width: 580, height: 700)), CGSize(width: 540, height: 620))
    }

    /// Every log form (Asleep, Breast, Bottle, Past feed start/end, Sleep entry, Diaper, Awake, Stirring) renders the shared `TimeSelector`
    /// with its expected identifier prefix and >= 44 pt tap target.
    func testEveryLogFormUsesTheOneTimePicker() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        var picked = now
        let picker = TimeSelector(label: "Fell asleep", date: Binding(get: { picked }, set: { picked = $0 }), now: { now }, id: "start")
        let size = UIHostingController(rootView: picker).sizeThatFits(in: CGSize(width: 354, height: 400))
        XCTAssertGreaterThanOrEqual(size.height, 88, "TimeSelector renders its >= 44 pt time readout above the nudge row: \(size)")

        var root = URL(fileURLWithPath: #filePath)
        root.deleteLastPathComponent(); root.deleteLastPathComponent()
        try XCTSkipUnless(FileManager.default.fileExists(atPath: root.path + "/Lull/Log/LogSheet.swift"), "the app sources are not on this runner")
        let logSheet = try String(contentsOfFile: root.path + "/Lull/Log/LogSheet.swift", encoding: .utf8)
        let stirSheet = try String(contentsOfFile: root.path + "/Lull/Home/StirDetails.swift", encoding: .utf8)
        let timeSelector = try String(contentsOfFile: root.path + "/Lull/Log/TimeSelector.swift", encoding: .utf8)
        for id in ["pastStart", "pastEnd", "start", "when", "end"] {
            XCTAssertTrue(logSheet.contains("id: \"\(id)\""), "LogSheet uses TimeSelector id \(id)")
        }
        XCTAssertTrue(stirSheet.contains("TimeSelector(") && stirSheet.contains("id: \"start\""), "StirDetailsSheet uses TimeSelector")
        for part in ["open", "hint", "minus5", "minus1", "now", "plus1", "plus5"] {
            XCTAssertTrue(timeSelector.contains("\\(id).\(part)"), "TimeSelector exposes \(part)")
        }
    }
}
