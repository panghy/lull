import XCTest
@testable import LullWatch

final class ComplicationTests: XCTestCase {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    func snap(_ tint: ComplicationTint? = .cue, start: TimeInterval? = -600, end: TimeInterval? = 600, label: String = "Nap soon") -> ComplicationSnapshot {
        ComplicationSnapshot(phaseIcon: "moon.stars.fill", targetDate: now.addingTimeInterval(600), phaseLabel: label, updatedAt: now, tint: tint,
                             trackStart: start.map { now.addingTimeInterval($0) }, trackEnd: end.map { now.addingTimeInterval($0) })
    }

    func testLegacyFourFieldJSONDecodes() throws {
        let json = #"{"phaseIcon":"moon.zzz.fill","targetDate":1800000000,"phaseLabel":"Asleep","updatedAt":1800000000}"#
        let d = JSONDecoder(); d.dateDecodingStrategy = .secondsSince1970
        let c = try d.decode(ComplicationSnapshot.self, from: Data(json.utf8))
        XCTAssertEqual(c.phaseLabel, "Asleep"); XCTAssertNil(c.tint); XCTAssertNil(c.trackStart); XCTAssertNil(c.trackEnd)
        XCTAssertEqual(c.mouthLabel, "LULL"); XCTAssertNil(c.progress(at: now))
    }

    func testFullSnapshotSerializesExactlyTheSevenKeys() throws {
        let data = try JSONEncoder().encode(snap())
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(Set(json.keys), ["phaseIcon", "targetDate", "phaseLabel", "updatedAt", "tint", "trackStart", "trackEnd"])
        XCTAssertEqual(Set(json.keys), ComplicationSnapshot.allowedKeys)
        XCTAssertEqual(ComplicationSnapshot.allowedKeys.count, 7)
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

    func testTimelineEveryTenMinutesEndingAtTrackEnd() {
        let s = snap(start: -600, end: 3000)
        let d = ComplicationTimeline.entryDates(now: now, snapshot: s)
        XCTAssertEqual(d.first, now); XCTAssertEqual(d.last, now.addingTimeInterval(3000))
        XCTAssertEqual(d.count, 6)
        XCTAssertEqual(d[1].timeIntervalSince(d[0]), 600)
    }

    func testTimelineCapsAtTwentyFourAndStillEndsAtTrackEnd() {
        let s = snap(start: -600, end: 3 * 24 * 3600)
        let d = ComplicationTimeline.entryDates(now: now, snapshot: s)
        XCTAssertEqual(d.count, 24); XCTAssertEqual(d.last, now.addingTimeInterval(3 * 24 * 3600))
        XCTAssertEqual(d, d.sorted())
    }

    func testTimelineUnboundedOrExpiredFallsBackToNowAndBackstop() {
        for s in [snap(start: nil, end: nil), snap(start: -1200, end: -600), nil] {
            XCTAssertEqual(ComplicationTimeline.entryDates(now: now, snapshot: s), [now])
            XCTAssertEqual(ComplicationTimeline.refreshDate(now: now, snapshot: s), now.addingTimeInterval(1800))
        }
    }

    func testTimelineStretchesEvenlyOnAnElevenHourNight() {
        let d = ComplicationTimeline.entryDates(now: now, snapshot: snap(start: -600, end: 11 * 3600))
        XCTAssertLessThanOrEqual(d.count, 24); XCTAssertEqual(d.last, now.addingTimeInterval(11 * 3600))
        let gaps = zip(d, d.dropFirst()).map { $1.timeIntervalSince($0) }
        XCTAssertLessThanOrEqual(try XCTUnwrap(gaps.max()), 11 * 3600 / 23 + 1)
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(gaps.min()), 600)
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
        let s = WatchNowState(mode: .awake, phaseLabel: "Bedtime soon", symbol: "moon.stars.fill", tint: .sun, clock: .countDown(to: now.addingTimeInterval(600)),
                              track: .solid, subline: nil, isOverdue: false, openSleepId: nil, openFeedId: nil, isBedtime: true)
        XCTAssertEqual(s.complication(now: now).phaseLabel, "Bedtime soon"); XCTAssertEqual(s.complication(now: now).mouthLabel, "BED")
        var nap = s; nap.isBedtime = false; nap.phaseLabel = "Nap soon"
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
        let s = WatchNowState(mode: .awake, phaseLabel: "Nap soon", symbol: "moon.stars.fill", tint: .sun, clock: .countDown(to: now.addingTimeInterval(600)),
                              track: .progress(now.addingTimeInterval(-3000)...now.addingTimeInterval(600)), subline: nil, isOverdue: false, openSleepId: nil, openFeedId: nil)
        let c = s.complication(now: now)
        XCTAssertEqual(c.tint, .cue); XCTAssertEqual(c.trackStart, now.addingTimeInterval(-3000)); XCTAssertEqual(c.trackEnd, now.addingTimeInterval(600))
        var o = s; o.isOverdue = true; o.track = .solid
        XCTAssertEqual(o.complication(now: now).tint, .overdue); XCTAssertNil(o.complication(now: now).trackStart)
        var a = s; a.mode = .asleep; a.phaseLabel = "Asleep"; XCTAssertEqual(a.complication(now: now).tint, .asleep)
        var n = s; n.mode = .nursing; XCTAssertEqual(n.complication(now: now).tint, .feeding)
    }
}
