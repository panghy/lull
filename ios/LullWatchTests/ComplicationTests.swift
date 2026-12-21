import XCTest
@testable import LullWatch

final class ComplicationTests: XCTestCase {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    func snap(_ tint: ComplicationTint? = .cue, start: TimeInterval? = -600, end: TimeInterval? = 600, label: String = "Nap soon") -> ComplicationSnapshot {
        ComplicationSnapshot(phaseIcon: "moon.stars.fill", targetDate: now.addingTimeInterval(600), phaseLabel: label, updatedAt: now, tint: tint,
                             trackStart: start.map { now.addingTimeInterval($0) }, trackEnd: end.map { now.addingTimeInterval($0) },
                             elapsedSince: now.addingTimeInterval(-7500), elapsedWord: "Awake", babyColorIndex: 2)
    }

    func testLegacyFourFieldJSONDecodes() throws {
        let json = #"{"phaseIcon":"moon.zzz.fill","targetDate":1800000000,"phaseLabel":"Asleep","updatedAt":1800000000}"#
        let d = JSONDecoder(); d.dateDecodingStrategy = .secondsSince1970
        let c = try d.decode(ComplicationSnapshot.self, from: Data(json.utf8))
        XCTAssertEqual(c.phaseLabel, "Asleep"); XCTAssertNil(c.tint); XCTAssertNil(c.trackStart); XCTAssertNil(c.trackEnd)
        XCTAssertEqual(c.mouthLabel, "LULL"); XCTAssertNil(c.progress(at: now))
    }

    /// LUL-70 adds the elapsed time (a time and the generic word) and the baby's colour slot for the rectangular face: still no name.
    func testFullSnapshotSerializesExactlyTheTenKeys() throws {
        let data = try JSONEncoder().encode(snap())
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(Set(json.keys), ["phaseIcon", "targetDate", "phaseLabel", "updatedAt", "tint", "trackStart", "trackEnd",
                                        "elapsedSince", "elapsedWord", "babyColorIndex"])
        XCTAssertEqual(Set(json.keys), ComplicationSnapshot.allowedKeys)
        XCTAssertEqual(ComplicationSnapshot.allowedKeys.count, 10)
        XCTAssertFalse(ComplicationSnapshot.allowedKeys.contains { $0.lowercased().contains("name") })
    }

    func testProgressClampingAndEdges() {
        XCTAssertEqual(snap().progress(at: now.addingTimeInterval(-5000)), 0)
        XCTAssertEqual(try XCTUnwrap(snap().progress(at: now)), 0.5, accuracy: 0.0001)
        XCTAssertEqual(snap().progress(at: now.addingTimeInterval(600)), 1)
        XCTAssertEqual(snap().progress(at: now.addingTimeInterval(9000)), 1)
        XCTAssertEqual(snap(.overdue).progress(at: now.addingTimeInterval(-300)), 1)
        XCTAssertNil(snap(start: nil).progress(at: now)); XCTAssertNil(snap(end: nil).progress(at: now))
        XCTAssertNil(snap(start: 600, end: -600).progress(at: now)); XCTAssertNil(snap(start: 0, end: 0).progress(at: now))
    }

    func testMouthLabelAcrossPhases() {
        XCTAssertEqual(snap(.awake, label: "Awake").mouthLabel, "AWAKE")
        XCTAssertEqual(snap(.cue, label: "Nap soon").mouthLabel, "NAP")
        XCTAssertEqual(snap(.cue, label: "Bedtime soon").mouthLabel, "BED")
        XCTAssertEqual(snap(.asleep, label: "Asleep").mouthLabel, "SLEEP")
        XCTAssertEqual(snap(.feeding, label: "Feeding").mouthLabel, "FEED")
        XCTAssertEqual(snap(.overdue, label: "Overdue").mouthLabel, "OVERDUE")
        XCTAssertEqual(snap(nil).mouthLabel, "LULL")
    }

    func at(_ s: TimeInterval) -> Date { now.addingTimeInterval(s) }
    func timed(target: TimeInterval, end: TimeInterval?) -> ComplicationSnapshot {
        ComplicationSnapshot(phaseIcon: "moon.zzz.fill", targetDate: at(target), phaseLabel: "Asleep", updatedAt: now, tint: .asleep,
                             trackStart: end == nil ? nil : at(-600), trackEnd: end.map { at($0) })
    }
    func assertWellFormed(_ d: [Date], file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(d.first, now, file: file, line: line)
        XCTAssertEqual(d, Array(Set(d)).sorted(), file: file, line: line)
        XCTAssertTrue(d.dropFirst().allSatisfy { $0 > now }, file: file, line: line)
    }

    func testReducedTimerBoundariesCountUpAndDown() {
        let cases: [(TimeInterval, String)] = [(0, "0:\u{2014}"), (59, "0:\u{2014}"), (765, "12:\u{2014}"), (3599, "59:\u{2014}"), (3600, "1h00m"), (3900, "1h05m"), (5190, "1h26m"), (36900, "10h15m")]
        for (secs, text) in cases {
            XCTAssertEqual(ComplicationFormatter.reducedTimer(target: now, now: at(secs)), text, "up \(secs)")
            XCTAssertEqual(ComplicationFormatter.reducedTimer(target: at(secs), now: now), text, "down \(secs)")
        }
    }

    func testTimelineCountUpTicksOnTargetMinuteBoundaries() {
        // elapsed 12m25s -> next tick when elapsed hits 13:00
        let d = ComplicationTimeline.entryDates(now: now, snapshot: timed(target: -745, end: nil))
        assertWellFormed(d)
        XCTAssertEqual(d[1], at(-745 + 780)); XCTAssertEqual(d[2].timeIntervalSince(d[1]), 60)
        XCTAssertLessThanOrEqual(try! XCTUnwrap(d.last), at(3600)); XCTAssertEqual(d.count, 61)
    }

    func testTimelineCountDownTicksOneSecondPastMarkAndCrossesTarget() {
        let d = ComplicationTimeline.entryDates(now: now, snapshot: timed(target: 150, end: nil))
        assertWellFormed(d)
        XCTAssertEqual(Array(d.prefix(5)), [now, at(31), at(91), at(150), at(210)])
        XCTAssertEqual(ComplicationFormatter.reducedTimer(target: at(150), now: d[1]), "1:\u{2014}")
        XCTAssertEqual(ComplicationFormatter.reducedTimer(target: at(150), now: at(149)), "0:\u{2014}")
        // exact 12:00 remaining ticks to 11:— immediately
        let e = ComplicationTimeline.entryDates(now: now, snapshot: timed(target: 720, end: nil))
        XCTAssertEqual(e[1], at(1)); XCTAssertEqual(ComplicationFormatter.reducedTimer(target: at(720), now: e[1]), "11:\u{2014}")
    }

    func testTimelineUnboundedOrOverdueTrackHasNoTail() {
        for end in [nil, -300 as TimeInterval?] {
            let d = ComplicationTimeline.entryDates(now: now, snapshot: timed(target: -100, end: end))
            assertWellFormed(d); XCTAssertLessThanOrEqual(try! XCTUnwrap(d.last), at(3600))
        }
    }

    func testTimelineStretchedTailBeyondHorizonIsCappedAndEndsAtTrackEnd() {
        let ends: [TimeInterval] = [2 * 3600, 11 * 3600, 3 * 24 * 3600]
        for end in ends {
            let d = ComplicationTimeline.entryDates(now: now, snapshot: timed(target: -100, end: end))
            assertWellFormed(d)
            XCTAssertEqual(d.last, at(end)); XCTAssertLessThanOrEqual(d.count, 86)
            let tail = d.filter { $0 > at(3600) }
            XCTAssertLessThanOrEqual(tail.count, 24)
            let gaps = zip(tail, tail.dropFirst()).map { $1.timeIntervalSince($0) }
            if let g = gaps.min() { XCTAssertGreaterThanOrEqual(g, 60) }
            XCTAssertGreaterThanOrEqual(tail[0].timeIntervalSince(at(3600)), 600)
        }
    }

    func testTimelineFarPastAndFutureTargetsStayBounded() {
        for off: TimeInterval in [-365 * 86400, 365 * 86400] {
            let d = ComplicationTimeline.entryDates(now: now, snapshot: timed(target: off, end: nil))
            assertWellFormed(d); XCTAssertLessThanOrEqual(d.count, 65)
            XCTAssertGreaterThanOrEqual(d.count, 60)  // a minute tick each minute either way
        }
    }

    func testReducedTimerSurvivesOneULPAtWholeMinuteBoundary() {
        let ref = Date(timeIntervalSinceReferenceDate: 1073741823.1)
        XCTAssertEqual(ComplicationFormatter.reducedTimer(target: ref, now: ref.addingTimeInterval(60)), "1:\u{2014}")
        let small = Date(timeIntervalSinceReferenceDate: 90.71301334386506)
        XCTAssertEqual(ComplicationFormatter.reducedTimer(target: small, now: small.addingTimeInterval(60)), "1:\u{2014}")
        XCTAssertEqual(ComplicationFormatter.reducedTimer(target: now, now: at(59.999)), "0:\u{2014}")
    }

    func testTimelineTargetJustUnderAndExactlyOneMinuteAway() {
        let a = ComplicationTimeline.entryDates(now: now, snapshot: timed(target: 59.5, end: nil))
        assertWellFormed(a); XCTAssertEqual(Array(a.prefix(4)), [now, at(0.5), at(59.5), at(119.5)])
        let b = ComplicationTimeline.entryDates(now: now, snapshot: timed(target: 60, end: nil))
        assertWellFormed(b); XCTAssertEqual(Array(b.prefix(4)), [now, at(1), at(60), at(120)])
    }

    func testTimelineWithoutTargetIsJustNowWithBackstop() {
        for s in [snap(start: nil, end: nil), nil] {
            let none = s.map { var c = $0; c.targetDate = nil; return c }
            XCTAssertEqual(ComplicationTimeline.entryDates(now: now, snapshot: none), [now])
            XCTAssertEqual(ComplicationTimeline.refreshDate(now: now, snapshot: none), at(1800))
        }
        XCTAssertEqual(ComplicationTimeline.refreshDate(now: now, snapshot: timed(target: -100, end: nil)), at(3600))
    }

    func testChangeGuardSeesTintAndTrackChanges() {
        let base = snap()
        var tinted = base; tinted.tint = .overdue
        var tracked = base; tracked.trackEnd = base.trackEnd!.addingTimeInterval(60)
        var later = base; later.updatedAt = now.addingTimeInterval(99)
        XCTAssertTrue(tinted.differsInContent(from: base)); XCTAssertTrue(tracked.differsInContent(from: base))
        XCTAssertFalse(later.differsInContent(from: base)); XCTAssertTrue(base.differsInContent(from: nil))
        var noTrack = base; noTrack.trackStart = nil; noTrack.trackEnd = nil
        XCTAssertTrue(base.differsInContent(from: noTrack))
    }

    @MainActor func testPublishReloadsOnceAndDedupesUnchangedContent() {
        let store = Fixture.store(snapshot: { var s = Fixture.snapshot(); s.events[Fixture.baby1] = [Fixture.sleep(open: true)]; return s }())
        var reloaded = 0
        store.reloadComplications = { reloaded += 1 }
        store.publishComplication(); store.publishComplication()
        XCTAssertEqual(reloaded, 1)
    }

    func testBedtimeCueSaysBedtimeSoonAndMouthWordBed() {
        let s = WatchNowState(mode: .awake, phaseLabel: "Bedtime in", symbol: "moon.stars.fill", tint: .sun, clock: .countDown(to: now.addingTimeInterval(600)),
                              track: .solid, subline: nil, isOverdue: false, openSleepId: nil, openFeedId: nil, isBedtime: true, inCueZone: true)
        XCTAssertEqual(s.complication(now: now).phaseLabel, "Bedtime soon"); XCTAssertEqual(s.complication(now: now).mouthLabel, "BED")
        var nap = s; nap.isBedtime = false; nap.phaseLabel = "Nap in"
        XCTAssertEqual(nap.complication(now: now).phaseLabel, "Nap soon", "LUL-79: no number on the face, so \"soon\"")
        XCTAssertEqual(nap.complication(now: now).mouthLabel, "NAP")
    }

    func testCircularTimerCenteringLayoutContract() throws {
        XCTAssertGreaterThanOrEqual(ComplicationLayout.timerHorizontalInset, 6)
        XCTAssertEqual(ComplicationLayout.arcSweepDegrees, 230)
        XCTAssertLessThanOrEqual(ComplicationLayout.timerMinimumScale, 0.6)
        let path = #filePath.replacingOccurrences(of: "LullWatchTests/ComplicationTests.swift", with: "LullWatchWidgets/LullWatchWidgets.swift")
        let src = try String(contentsOfFile: path, encoding: .utf8)
        XCTAssertTrue(src.contains(".multilineTextAlignment(.center)"))
        XCTAssertTrue(src.contains(".frame(maxWidth: .infinity, alignment: .center)"))
        XCTAssertTrue(src.contains(".padding(.horizontal, ComplicationLayout.timerHorizontalInset)"))
    }

    func testWatchNowStatePopulatesTintAndTrack() {
        let s = WatchNowState(mode: .awake, phaseLabel: "Nap in", symbol: "moon.stars.fill", tint: .sun, clock: .countDown(to: now.addingTimeInterval(600)),
                              track: .progress(now.addingTimeInterval(-3000)...now.addingTimeInterval(600)), subline: nil, isOverdue: false, openSleepId: nil, openFeedId: nil,
                              inCueZone: true)
        let c = s.complication(now: now)
        XCTAssertEqual(c.tint, .cue); XCTAssertEqual(c.trackStart, now.addingTimeInterval(-3000)); XCTAssertEqual(c.trackEnd, now.addingTimeInterval(600))
        var o = s; o.isOverdue = true; o.track = .solid
        XCTAssertEqual(o.complication(now: now).tint, .overdue); XCTAssertNil(o.complication(now: now).trackStart)
        var a = s; a.mode = .asleep; a.phaseLabel = "Asleep"; XCTAssertEqual(a.complication(now: now).tint, .asleep)
        var n = s; n.mode = .nursing; XCTAssertEqual(n.complication(now: now).tint, .feeding)
    }
}
