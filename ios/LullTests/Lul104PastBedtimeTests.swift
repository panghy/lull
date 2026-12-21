import XCTest
import SwiftUI
@testable import Lull

/// LUL-104: the day ring ended at the planned bedtime, and `degrees(at:)` clamps later times to the right end, so a nap, a bottle or the
/// running clock after bedtime piled up at the edge (and a feed after it had no badge at all). P&D's rule: while it is a day ring its end is
/// the later of the planned bedtime, now and the end of the last logged event; the bedtime marker stays at its planned time, the stretch
/// after it is the overdue tint, and labels stay on their own arcs. Once bedtime is logged the night ring takes over, as before.
/// The day: planned bedtime 7:00 PM, now 7:40 PM, a nap 6:50 to 7:25 PM and a bottle at 7:30 PM.
@MainActor final class Lul104PastBedtimeTests: XCTestCase {
    var cal: Calendar = { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }()
    func t(_ h: Int, _ m: Int = 0) -> Date { cal.date(from: DateComponents(year: 2026, month: 12, day: 20, hour: h, minute: m))! }
    override func setUp() { Fmt.use24hOverride = false }
    override func tearDown() { Fmt.use24hOverride = nil }
    let widths: [CGFloat] = [230, 335, 362, 760]

    func sleep(_ id: String, _ s: Date, _ e: Date?) -> EventDTO { EventDTO(id: id, type: EventKind.sleep, start: s, end: e, updatedAt: e ?? s) }
    func bottle(_ id: String, _ at: Date) -> EventDTO { EventDTO(id: id, type: EventKind.bottle, start: at, end: at, payload: ["takenMl": 120], updatedAt: at) }
    /// The plan as of `createdAt`. Past bedtime it is a plan refreshed after the nap (7:35 PM) that says no night has begun (`nightKnown`, no
    /// `night`): a sleep from 6:50 PM would otherwise be the night by the clock rule (a sleep starting within 75 minutes of bedtime is a night
    /// sleep), and the ring would be the night ring.
    func plan(_ createdAt: Date, known: Bool) -> PlanDTO {
        var p = plan; p.createdAt = createdAt; p.nightKnown = known; p.night = nil; return p
    }
    var plan: PlanDTO {
        let bed = PlanRow(id: "bed", kind: PlanKind.bedtime, earliest: t(18, 45), likely: t(19), latest: t(19, 20),
                          gradient: Lull.Gradient(cueFrom: t(18, 40), idealDown: t(19), mustDownBy: t(19, 20), canWakeFrom: t(30, 30), shouldWakeBy: t(30, 50), mustWakeBy: t(31)))
        return PlanDTO(rows: [bed], dayStart: t(6, 57), createdAt: t(17, 34))
    }
    func day(nap: (Date, Date)? = nil) -> [EventDTO] {
        let nap = nap ?? (t(18, 50), t(19, 25))
        return [sleep("s0900", t(9), t(10)), sleep("nap", nap.0, nap.1), bottle("b0700", t(7, 5)), bottle("b1930", t(19, 30))]
    }
    func ring(_ ev: [EventDTO], now: Date) -> DayRingModel {
        let pl = now >= t(19) ? plan(t(19, 35), known: true) : plan
        let h = HomeModel.make(events: ev, plan: pl, now: now, calendar: cal)
        return DayRingModel.make(events: ev, plan: pl, now: now, calendar: cal, home: h, feedPaused: false, planIsStale: false)
    }
    var past: DayRingModel { ring(day(), now: t(19, 40)) }
    let endDeg = DayRingGeometry.startDegrees + DayRingGeometry.sweep

    // MARK: The ring's end

    func testPastBedtimeTheDayRingRunsOnToNow() {
        let m = past
        XCTAssertFalse(m.isNight, "bedtime is not logged: still the day ring")
        XCTAssertEqual(m.start, t(6, 57))
        XCTAssertEqual(m.end, t(19, 40), "the later of bedtime (7:00), now (7:40) and the last event (7:30)")
    }

    func testTheEndIsTheLastLoggedEventWhenThatIsLaterThanNow() {
        // a bottle logged for 7:50 with the clock at 7:40 (skew, or a backdated entry the other way): the ring still holds it
        let m = ring(day() + [bottle("late", t(19, 50))].map { var e = $0; e.start = t(19, 38); e.end = t(19, 50); return e }, now: t(19, 40))
        XCTAssertEqual(m.end, t(19, 50))
    }

    /// Before bedtime nothing changes: the ring's end is the planned bedtime exactly, whatever was logged.
    func testBeforeBedtimeTheEndIsExactlyBedtime() {
        for now in [t(12), t(18, 54), t(18, 59), t(19)] {
            let m = ring(day(nap: (t(17, 9), t(17, 32))).filter { $0.id != "b1930" }, now: now)
            XCTAssertEqual(m.end, t(19), "now \(now)")
            XCTAssertNil(m.bedtime, "no past-bedtime marker before bedtime")
            XCTAssertNil(m.pastBedtime)
        }
    }

    // MARK: Events past bedtime keep their own angles

    func testTheNapAndTheBottleAreInsideTheRingAtTheirOwnAngles() throws {
        let m = past
        XCTAssertEqual(m.sleeps.map(\.id), ["s0900", "nap"])
        for w in widths {
            let l = DayRingLayout(boxWidth: w)
            let tube = try XCTUnwrap(DayRing.sleepTubes(model: m, layout: l).first { $0.id == "nap" })
            // 35 minutes is under the minimum pill (LUL-103): it is drawn at the minimum, centred on its own middle, covering its own times
            XCTAssertLessThanOrEqual(tube.span.from, m.degrees(at: t(18, 50)) + 1e-9, "covers 6:50 (\(w) pt)")
            XCTAssertGreaterThanOrEqual(tube.span.to, m.degrees(at: t(19, 25)) - 1e-9, "covers its own 7:25, not clamped to the ring's end (\(w) pt)")
            XCTAssertEqual((tube.span.from + tube.span.to) / 2, m.degrees(at: t(19, 7).addingTimeInterval(30)), accuracy: 1e-9, "centred on 7:07:30 (\(w) pt)")
            XCTAssertLessThan(tube.span.to, endDeg - 1, "inside the ring, short of its end (\(w) pt)")
            XCTAssertFalse(tube.path.boundingRect.isEmpty)
            // the bottle is on the ring: a mark inside it, not past the end badge's clearance
            XCTAssertTrue(m.feeds.contains { $0.id == "b1930" }, "the 7:30 bottle is on the ring")
            let marks = m.markers(layout: l).filter { $0.ids.contains("b1930") }
            XCTAssertEqual(marks.count, 1, "a badge for it (\(w) pt)")
            XCTAssertLessThanOrEqual(try XCTUnwrap(marks.first).degrees, endDeg - l.badgeEndClearance + 1e-9)
        }
    }

    /// The labels stay on their arcs: the nap's "6:50" label is at its start, not pushed to the edge.
    func testTheNapsLabelIsAtItsOwnAngle() throws {
        let m = past
        let l = DayRingLayout(boxWidth: 362)
        let lab = try XCTUnwrap(m.placedLabels(layout: l).first { $0.label.text == "6:50" })
        XCTAssertEqual(lab.degrees, m.degrees(at: t(18, 50)) + DayRingLayout.labelOffset(.past), accuracy: 1e-9)
        XCTAssertLessThan(lab.degrees, endDeg - 5)
    }

    // MARK: The bedtime marker and the overdue stretch

    func testTheBedtimeMarkerStaysAtItsPlannedTime() throws {
        let m = past
        XCTAssertEqual(m.bedtime, t(19))
        let d = m.degrees(at: try XCTUnwrap(m.bedtime))
        XCTAssertEqual(d, DayRingGeometry.startDegrees + DayRingGeometry.sweep * 723.0 / 763.0, accuracy: 1e-9, "7:00 PM is 723 of the ring's 763 minutes")
        XCTAssertLessThan(d, endDeg - 5, "short of the ring's end")
    }

    func testTheStretchAfterBedtimeIsTheOverdueSpanToTheRingsEnd() throws {
        let m = past
        XCTAssertEqual(m.pastBedtime, t(19)...t(19, 40))
        XCTAssertEqual(m.pastBedtime?.upperBound, m.end)
    }

    /// P&D (r2): past bedtime the right caption says the planned bedtime in the overdue tint (the ring's end is "now", not a time worth
    /// a caption); there is no "~7:00" label inside the ring; the small tick marks the place. Before bedtime the caption is as it was.
    func testPastBedtimeTheRightCaptionIsThePlannedBedtimeInTheOverdueTint() throws {
        let m = past
        XCTAssertEqual(m.endAnchor.text, "~7:00 PM")
        XCTAssertTrue(m.endAnchor.isOverdue)
        XCTAssertFalse(m.startAnchor.isOverdue)
        XCTAssertEqual(DayRing.anchorColor(m.endAnchor, palette: .day, increasedContrast: false), RingPalette.day.overdue)
        XCTAssertTrue(DayRing.drawsAnchorText(m.endAnchor))
        XCTAssertFalse(m.labels.contains { $0.style == .planned && $0.time == t(19) }, "no in-ring planned label at the bedtime angle: \(m.labels)")
        XCTAssertFalse(m.labels.contains { $0.text == "~7:00" })
        Fmt.use24hOverride = true
        XCTAssertEqual(past.endAnchor.text, "~19:00", "24 hour phones")
    }

    func testBeforeBedtimeTheCaptionIsUnchanged() {
        let before = ring(day(nap: (t(17, 9), t(17, 32))).filter { $0.id != "b1930" }, now: t(18, 54))
        XCTAssertEqual(before.endAnchor.text, "~7:00 PM")
        XCTAssertFalse(before.endAnchor.isOverdue)
        XCTAssertEqual(DayRing.anchorColor(before.endAnchor, palette: .day, increasedContrast: false), RingPalette.day.lavender)
        XCTAssertFalse(before.labels.contains { $0.text == "~7:00" })
    }

    /// The caption is one line on every ring, the largest text on the SE (320 pt wide box) included: the Canvas draws it without wrapping
    /// (`Text` in a Canvas is laid out at its ideal width), so it is as wide as one line of 12.5 u semibold, "~7:00 PM", and fits the box.
    func testTheCaptionIsOneLineAndFitsTheBox() {
        let m = past
        for w in [230, 320, 362, 760] as [CGFloat] {
            let l = DayRingLayout(boxWidth: w)
            let font = UIFont.systemFont(ofSize: 12.5 * l.u, weight: .semibold)
            let size = (m.endAnchor.text as NSString).size(withAttributes: [.font: font])
            XCTAssertLessThan(size.height, 2 * font.lineHeight * 0.75, "one line (\(w) pt)")
            XCTAssertLessThanOrEqual(size.width, 2 * 38 * l.u, "the text fits where it is anchored (\(w) pt)")
        }
    }

    // MARK: Drawing

    func pixel(_ image: CGImage, _ p: CGPoint) -> [UInt8] {
        var px = [UInt8](repeating: 0, count: 4)
        let ctx = CGContext(data: &px, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.draw(image, in: CGRect(x: -p.x, y: p.y - CGFloat(image.height) + 1, width: CGFloat(image.width), height: CGFloat(image.height)))
        return px
    }
    func render(_ m: DayRingModel, _ w: CGFloat) throws -> CGImage {
        let r = ImageRenderer(content: DayRing(model: m, palette: .day, boxWidth: w)); r.scale = 1
        return try XCTUnwrap(r.cgImage)
    }

    /// A late event is drawn: the nap's 7:15 PM (15 minutes after bedtime) differs from the same ring with no nap.
    func testTheLateNapDrawsPixelsAfterBedtime() throws {
        let with = past, without = ring(day().filter { $0.id != "nap" }, now: t(19, 40))
        for w in widths {
            let l = DayRingLayout(boxWidth: w)
            let a = try render(with, w), b = try render(without, w)
            // after bedtime, before the sunrise-and-moon dissolve takes the end of a small ring (which fades the last 34 u): some minute differs
            let differs = (1...20).contains { min in
                let at = l.point(.degrees(with.degrees(at: t(19, min))), radius: l.radius)
                return pixel(a, at) != pixel(b, at)
            }
            XCTAssertTrue(differs, "the nap draws somewhere between 7:01 and 7:20 PM on the \(w) pt ring")
        }
    }

    /// A short nap after bedtime keeps the minimum visible pill (LUL-103's rule), inside the ring: one at 7:00 PM is centred on its own time; one
    /// at 7:20 to 7:25 PM (now 7:40) would poke past the end, so it slides in until its cap ends at the ring's end.
    func testAShortNapPastBedtimeKeepsTheMinimumPill() throws {
        let m = ring(day(nap: (t(19), t(19, 5))), now: t(19, 40))
        let late = ring(day(nap: (t(19, 20), t(19, 25))), now: t(19, 40))
        for w in widths {
            let l = DayRingLayout(boxWidth: w)
            let tube = try XCTUnwrap(DayRing.sleepTubes(model: m, layout: l).first { $0.id == "nap" })
            XCTAssertEqual(tube.span.to - tube.span.from, l.minSleepTubeDegrees, accuracy: 1e-9, "the minimum (\(w) pt)")
            XCTAssertEqual((tube.span.from + tube.span.to) / 2, m.degrees(at: t(19, 2).addingTimeInterval(30)), accuracy: 1e-9, "centred on 7:02:30 (\(w) pt)")
            XCTAssertLessThan(tube.span.to, endDeg)
            let t2 = try XCTUnwrap(DayRing.sleepTubes(model: late, layout: l).first { $0.id == "nap" })
            XCTAssertEqual(t2.span.to - t2.span.from, l.minSleepTubeDegrees, accuracy: 1e-9, "the minimum, unchanged (\(w) pt)")
            XCTAssertEqual(t2.span.to, endDeg, accuracy: 0.5, "the 7:20 nap's cap ends at the ring's end (\(w) pt)")
        }
    }

    /// The drawn output (not only the model): past bedtime the bedtime is read at the right edge on every ring, and no planned label is
    /// placed in the ring.
    func testTheDrawnOutputShowsTheBedtimeOnlyInTheCaption() throws {
        let m = past
        for w in widths {
            let l = DayRingLayout(boxWidth: w)
            let placed = m.placedLabels(layout: l).map(\.label)
            XCTAssertFalse(placed.contains { $0.style == .planned }, "no planned label in the ring (\(w) pt): \(placed.map(\.text))")
            XCTAssertFalse(placed.contains { $0.text.contains("7:00") }, "no 7:00 in the ring (\(w) pt)")
            let drawn = [m.startAnchor, m.endAnchor].filter(DayRing.drawsAnchorText)
            XCTAssertEqual(drawn.last?.text, "~7:00 PM", "the right caption (\(w) pt)")
        }
    }

    // MARK: Review items

    /// One bedtime: the geometry's. A plan whose bedtime is at or before the day start's first hour is not used (the day is 13 hours
    /// from its start); the model must not read the plan's bedtime again: no bedtime, no tint, the caption as it was.
    func testABedtimeTheGeometryRejectedIsNotABedtime() throws {
        let old = PlanRow(id: "old", kind: PlanKind.bedtime, earliest: t(18, 45).addingTimeInterval(-86400), likely: t(19).addingTimeInterval(-86400), latest: t(19, 20).addingTimeInterval(-86400), gradient: nil)
        let pl = PlanDTO(rows: [old], dayStart: nil, createdAt: t(7, 30))
        let ev = [sleep("night", t(21).addingTimeInterval(-86400), t(7)), bottle("b1", t(8))]
        let now = t(14)
        let h = HomeModel.make(events: ev, plan: pl, now: now, calendar: cal)
        let m = DayRingModel.make(events: ev, plan: pl, now: now, calendar: cal, home: h, feedPaused: false, planIsStale: false)
        XCTAssertFalse(m.isNight)
        XCTAssertNil(m.bedtime, "the geometry fell back to 13 hours: no bedtime to be past")
        XCTAssertNil(m.pastBedtime, "no tint")
        XCTAssertFalse(m.endAnchor.isOverdue)
        XCTAssertNotEqual(m.endAnchor.text, "~7:00 PM")
    }

    /// Yesterday's plan the next morning (dayStart and bedtime yesterday, he is up, the new plan has not landed): not a day ring a day
    /// long, half of it overdue. Either the night ring keeps it, or the day ring is as before and has no bedtime to be past.
    func testYesterdaysPlanTheNextMorningDoesNotStretchTheRing() throws {
        let yb = PlanRow(id: "ybed", kind: PlanKind.bedtime, earliest: t(18, 45).addingTimeInterval(-86400), likely: t(19).addingTimeInterval(-86400),
                         latest: t(19, 20).addingTimeInterval(-86400), gradient: Lull.Gradient(cueFrom: t(18, 40).addingTimeInterval(-86400), idealDown: t(19).addingTimeInterval(-86400), mustDownBy: t(19, 20).addingTimeInterval(-86400), canWakeFrom: t(6, 30), shouldWakeBy: t(6, 50), mustWakeBy: t(7)))
        let pl = PlanDTO(rows: [yb], dayStart: t(6, 57).addingTimeInterval(-86400), createdAt: t(17, 34).addingTimeInterval(-86400))
        let ev = [sleep("old", t(9).addingTimeInterval(-86400), t(10).addingTimeInterval(-86400)), sleep("night", t(19, 40).addingTimeInterval(-86400), t(6, 45)), bottle("b1", t(7, 5))]
        for now in [t(7, 30), t(8), t(10, 30)] {
            let h = HomeModel.make(events: ev, plan: pl, now: now, calendar: cal)
            let m = DayRingModel.make(events: ev, plan: pl, now: now, calendar: cal, home: h, feedPaused: false, planIsStale: false)
            XCTAssertLessThanOrEqual(m.end.timeIntervalSince(m.start), 18 * 3600, "the ring is not a day long (now \(now)): \(m.start) to \(m.end)")
            XCTAssertNil(m.pastBedtime, "none of it is overdue (now \(now))")
            XCTAssertNil(m.bedtime)
        }
    }

    /// VoiceOver: once past bedtime the ring's end is now; the bedtime target says the planned bedtime, at the tick's angle.
    func testTheBedtimeTargetSaysThePlannedBedtimePastIt() throws {
        let bed = PlanRow(id: "bed", kind: PlanKind.bedtime, earliest: t(18, 45), likely: t(19, 5), latest: t(19, 20),
                          gradient: Lull.Gradient(cueFrom: t(18, 40), idealDown: t(19), mustDownBy: t(19, 20), canWakeFrom: t(30, 30), shouldWakeBy: t(30, 50), mustWakeBy: t(31)))
        var pl = PlanDTO(rows: [bed], dayStart: t(6, 57), createdAt: t(18, 0)); pl.nightKnown = false
        let ev = [sleep("s0900", t(9), t(10)), bottle("b0700", t(7, 5))]
        let now = t(19, 3)
        let h = HomeModel.make(events: ev, plan: pl, now: now, calendar: cal)
        let m = DayRingModel.make(events: ev, plan: pl, now: now, calendar: cal, home: h, feedPaused: false, planIsStale: false)
        XCTAssertEqual(m.bedtime, t(19)); XCTAssertEqual(m.end, t(19, 3))
        let target = try XCTUnwrap(m.sleepTargets(layout: DayRingLayout(boxWidth: 362), calendar: cal).first { $0.id == "bedtime" })
        XCTAssertEqual(target.label, "Bedtime about 7:00 PM")
        XCTAssertEqual(target.degrees, m.degrees(at: t(19)), accuracy: 1e-6)
    }

    /// P&D (r2): the sunrise dissolve stays at the start; past bedtime the end is "now" and never fades the newest data; before bedtime
    /// both ends dissolve as before.
    func testPastBedtimeOnlyTheStartDissolves() throws {
        let m = past
        XCTAssertFalse(DayRing.dissolvesEnd(m)); XCTAssertTrue(DayRing.dissolvesStart(m))
        for w in widths {
            let l = DayRingLayout(boxWidth: w)
            let image = try render(m, w)
            let mid = pixel(image, l.point(.degrees(270), radius: l.radius))
            let s = pixel(image, l.point(.degrees(DayRingGeometry.startDegrees), radius: l.radius))
            XCTAssertLessThan(Int(s[3]), Int(mid[3]) * 3 / 4, "the start dissolves (\(w) pt): \(s) vs \(mid)")
            let e = pixel(image, l.point(.degrees(endDeg - 1), radius: l.radius))
            XCTAssertGreaterThanOrEqual(Int(e[3]), Int(mid[3]) * 3 / 4, "the end does not fade (\(w) pt): \(e) vs \(mid)")
        }
    }

    /// The nap 6:50 to 7:25 PM: its tube, right up to its end, is drawn at full strength (the end is 7:40, within the old dissolve's reach).
    func testTheNapTubeNearTheEndIsNotFaded() throws {
        // no bottle at 7:30 PM: its badge would cut the ring there
        let m = ring(day().filter { $0.id != "b1930" }, now: t(19, 40))
        for w in widths {
            let l = DayRingLayout(boxWidth: w)
            let tube = try XCTUnwrap(DayRing.sleepTubes(model: m, layout: l).first { $0.id == "nap" })
            let image = try render(m, w)
            let cap = l.capDegrees(tube.span.width)
            let px = pixel(image, l.point(.degrees(tube.span.to - cap), radius: l.radius))
            XCTAssertGreaterThanOrEqual(Int(px[3]), 250, "the nap's end is opaque (\(w) pt): \(px)")
        }
    }

    func testBeforeBedtimeBothEndsStillDissolve() throws {
        let m = ring(day(nap: (t(17, 9), t(17, 32))).filter { $0.id != "b1930" }, now: t(18, 54))
        XCTAssertTrue(DayRing.dissolvesEnd(m)); XCTAssertTrue(DayRing.dissolvesStart(m))
        for w in widths {
            let l = DayRingLayout(boxWidth: w)
            let image = try render(m, w)
            let mid = pixel(image, l.point(.degrees(270), radius: l.radius))
            for end in [DayRingGeometry.startDegrees, endDeg] {
                let e = pixel(image, l.point(.degrees(end), radius: l.radius))
                XCTAssertLessThan(Int(e[3]), Int(mid[3]) * 3 / 4, "the end at \(end) degrees dissolves (\(w) pt): \(e) vs \(mid)")
            }
        }
    }

    // MARK: The minimum pill near either end (P&D r2)

    /// A 5 minute nap ending at now, past bedtime: the minimum pill would poke its cap past the ring's end, so it shifts in until its cap
    /// ends exactly there; its length is the minimum, unchanged.
    func testAShortNapEndingAtNowPastBedtimeEndsExactlyAtTheRingsEnd() throws {
        let m = ring(day(nap: (t(19, 35), t(19, 40))), now: t(19, 40))
        XCTAssertEqual(m.end, t(19, 40))
        for w in widths {
            let l = DayRingLayout(boxWidth: w)
            let tube = try XCTUnwrap(DayRing.sleepTubes(model: m, layout: l).first { $0.id == "nap" })
            XCTAssertEqual(tube.span.to, endDeg, accuracy: 0.5, "the outer cap is at the ring's end (\(w) pt)")
            XCTAssertEqual(tube.span.to - tube.span.from, l.minSleepTubeDegrees, accuracy: 1e-9, "same length (\(w) pt)")
        }
    }

    /// The same at the start: a 5 minute nap just after the ring's start shifts out of the start's way.
    func testAShortNapAtTheStartStartsExactlyAtTheRingsStart() throws {
        let m = ring(day(nap: (t(7), t(7, 5))), now: t(19, 40))
        XCTAssertEqual(m.start, t(6, 57))
        for w in widths {
            let l = DayRingLayout(boxWidth: w)
            let tube = try XCTUnwrap(DayRing.sleepTubes(model: m, layout: l).first { $0.id == "nap" })
            XCTAssertEqual(tube.span.from, DayRingGeometry.startDegrees, accuracy: 0.5, "the outer cap is at the ring's start (\(w) pt)")
            XCTAssertEqual(tube.span.to - tube.span.from, l.minSleepTubeDegrees, accuracy: 1e-9, "same length (\(w) pt)")
        }
    }

    /// A short nap in the middle is centred, as before.
    func testAShortNapInTheMiddleIsStillCentred() throws {
        let m = ring(day(nap: (t(13), t(13, 5))), now: t(19, 40))
        for w in widths {
            let l = DayRingLayout(boxWidth: w)
            let tube = try XCTUnwrap(DayRing.sleepTubes(model: m, layout: l).first { $0.id == "nap" })
            XCTAssertEqual((tube.span.from + tube.span.to) / 2, m.degrees(at: t(13, 2).addingTimeInterval(30)), accuracy: 1e-9, "centred (\(w) pt)")
            XCTAssertEqual(tube.span.to - tube.span.from, l.minSleepTubeDegrees, accuracy: 1e-9)
        }
    }

    // MARK: The natural case (P&D): awake past the planned bedtime, no special plan

    func diaper(_ id: String, _ at: Date) -> EventDTO { EventDTO(id: id, type: EventKind.diaper, start: at, end: nil, payload: ["kind": "wet"], updatedAt: at) }
    /// A late nap ending before 5:45 PM (a nap by every rule), then awake; now 9:00 PM, bedtime 7:00 PM not logged; a feed at 7:10 PM and a
    /// nappy at 7:55 PM after it. The plan is an ordinary one: no `night` field, made at 5:34 PM.
    func natural(now: Date = Date(timeIntervalSince1970: 0)) -> DayRingModel {
        let n = now == Date(timeIntervalSince1970: 0) ? t(21) : now
        let ev = [sleep("s0900", t(9), t(10)), sleep("late", t(16, 30), t(17, 20)), bottle("b0700", t(7, 5)), bottle("b1910", t(19, 10)), diaper("d1955", t(19, 55))]
        let h = HomeModel.make(events: ev, plan: plan, now: n, calendar: cal)
        return DayRingModel.make(events: ev, plan: plan, now: n, calendar: cal, home: h, feedPaused: false, planIsStale: false)
    }

    func testTheNaturalCaseIsADayRingThatRunsOnToNow() {
        let m = natural()
        XCTAssertFalse(m.isNight)
        XCTAssertEqual(m.end, t(21)); XCTAssertEqual(m.bedtime, t(19))
        XCTAssertEqual(m.pastBedtime, t(19)...t(21))
    }

    func testAFeedAndANappyAfterBedtimeDrawInsideTheRingAtTheirOwnAngles() throws {
        let m = natural()
        XCTAssertTrue(m.feeds.contains { $0.id == "b1910" }); XCTAssertTrue(m.diapers.contains { $0.id == "d1955" })
        for w in widths {
            let l = DayRingLayout(boxWidth: w)
            let marks = m.markers(layout: l)
            for (id, at) in [("b1910", t(19, 10)), ("d1955", t(19, 55))] {
                let mk = try XCTUnwrap(marks.first { $0.ids == [id] }, "\(id) has its own badge (\(w) pt)")
                XCTAssertEqual(mk.degrees, m.degrees(at: at), accuracy: 1e-6, "\(id) is at its own angle (\(w) pt)")
                XCTAssertGreaterThan(mk.degrees, m.degrees(at: t(19)), "\(id) is after the bedtime marker (\(w) pt)")
                XCTAssertLessThan(mk.degrees, endDeg - l.badgeEndClearance, "\(id) is inside the ring, clear of its end (\(w) pt)")
            }
        }
    }

    // MARK: Once bedtime is logged, the night

    func testOnceBedtimeIsLoggedTheNightRingTakesOver() {
        let m = ring(day() + [sleep("night", t(19, 36), nil)], now: t(19, 40))
        XCTAssertTrue(m.isNight)
        XCTAssertNil(m.bedtime); XCTAssertNil(m.pastBedtime)
    }
}
