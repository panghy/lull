import XCTest
@testable import LullWatch

final class ComplicationHoursMinutesTests: XCTestCase {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    func at(_ s: TimeInterval) -> Date { now.addingTimeInterval(s) }

    func testHourBoundaryCountUpAndDown() {
        XCTAssertEqual(ComplicationFormatter.reducedTimer(target: now, now: at(3599)), "59:\u{2014}")
        XCTAssertEqual(ComplicationFormatter.reducedTimer(target: now, now: at(3600)), "1h00m")
        XCTAssertEqual(ComplicationFormatter.reducedTimer(target: at(3599), now: now), "59:\u{2014}")
        XCTAssertEqual(ComplicationFormatter.reducedTimer(target: at(3600), now: now), "1h00m")
        XCTAssertEqual(ComplicationFormatter.display(target: now, now: at(3599), reduced: false), .liveSeconds(now))
        XCTAssertEqual(ComplicationFormatter.display(target: now, now: at(3600), reduced: false), .hoursMinutes(hours: 1, minutes: 0))
    }

    func testZeroPaddingAndLargeValues() {
        let cases: [(TimeInterval, String)] = [(3600, "1h00m"), (3900, "1h05m"), (5160, "1h26m"), (36900, "10h15m")]
        for (secs, text) in cases {
            XCTAssertEqual(ComplicationFormatter.reducedTimer(target: now, now: at(secs)), text)
            XCTAssertEqual(ComplicationFormatter.reducedTimer(target: at(secs), now: now), text)
        }
        XCTAssertEqual(ComplicationFormatter.display(target: now, now: at(36900), reduced: true), .hoursMinutes(hours: 10, minutes: 15))
    }

    func testWristUpEqualsWristDownAtOneHourAndAbove() {
        for secs in stride(from: 3600.0, through: 40_000, by: 137) {
            for (t, n) in [(now, at(secs)), (at(secs), now)] {
                XCTAssertEqual(ComplicationFormatter.display(target: t, now: n, reduced: false), ComplicationFormatter.display(target: t, now: n, reduced: true), "\(secs)")
            }
        }
    }

    func testUnderAnHourKeepsLiveUpAndMinutesDown() {
        XCTAssertEqual(ComplicationFormatter.display(target: now, now: at(765), reduced: false), .liveSeconds(now))
        XCTAssertEqual(ComplicationFormatter.display(target: now, now: at(765), reduced: true), .reducedMinutes(12))
    }

    func testSpokenDuration() {
        XCTAssertEqual(ComplicationFormatter.spokenDuration(hours: 1, minutes: 0), "1 hour")
        XCTAssertEqual(ComplicationFormatter.spokenDuration(hours: 1, minutes: 1), "1 hour 1 minute")
        XCTAssertEqual(ComplicationFormatter.spokenDuration(hours: 1, minutes: 26), "1 hour 26 minutes")
        XCTAssertEqual(ComplicationFormatter.spokenDuration(hours: 10, minutes: 15), "10 hours 15 minutes")
        XCTAssertEqual(ComplicationFormatter.spokenDuration(hours: 2, minutes: 0), "2 hours")
    }

    func snapshot(target: TimeInterval) -> ComplicationSnapshot {
        ComplicationSnapshot(phaseIcon: "moon.zzz.fill", targetDate: at(target), phaseLabel: "Asleep", updatedAt: now, tint: .asleep, trackStart: nil, trackEnd: nil)
    }

    func testTimelineLandsOnHourTransitionsWithoutExtraEntries() {
        // count-up: target 59m50s ago -> 1h00m at +10s
        let up = ComplicationTimeline.entryDates(now: now, snapshot: snapshot(target: -3590))
        XCTAssertTrue(up.contains(at(10)))
        XCTAssertEqual(ComplicationFormatter.reducedTimer(target: at(-3590), now: at(10)), "1h00m")
        XCTAssertEqual(ComplicationFormatter.reducedTimer(target: at(-3590), now: at(9)), "59:\u{2014}")
        // count-down: target 1h00m10s ahead -> 1h00m until +10s, then 59:— from the 1 s past tick
        let down = ComplicationTimeline.entryDates(now: now, snapshot: snapshot(target: 3610))
        XCTAssertTrue(down.contains(at(11)))
        XCTAssertEqual(ComplicationFormatter.reducedTimer(target: at(3610), now: at(10)), "1h00m")
        XCTAssertEqual(ComplicationFormatter.reducedTimer(target: at(3610), now: at(11)), "59:\u{2014}")
        // budget: at most one entry per minute for the hour, same as before
        XCTAssertLessThanOrEqual(up.count, 62); XCTAssertLessThanOrEqual(down.count, 62)
        XCTAssertEqual(ComplicationTimeline.refreshDate(now: now, snapshot: snapshot(target: 3610)), at(3600))
    }
}
