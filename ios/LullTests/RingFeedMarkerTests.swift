import XCTest
import SwiftUI
@testable import Lull

/// Feeds on the day ring: one small dot per feed on the track, close feeds merged into one "…" marker, and what VoiceOver and the
/// feeds sheet say about them.
@MainActor final class RingFeedMarkerTests: XCTestCase {
    var cal: Calendar = { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }()
    func t(_ h: Int, _ m: Int = 0) -> Date { cal.date(from: DateComponents(year: 2026, month: 12, day: 11, hour: h, minute: m))! }
    override func setUp() { Fmt.use24hOverride = false }
    override func tearDown() { Fmt.use24hOverride = nil }

    /// At a 360 wide box u is 1: a dot is 10 u wide, and two dot diameters along the track (20 u at radius 146) are 7.85 degrees.
    let l = DayRingLayout(boxWidth: 360)
    let st = DayRingGeometry.startDegrees, end = DayRingGeometry.startDegrees + DayRingGeometry.sweep
    func p(_ id: String, _ d: Double) -> DayRingLayout.FeedPoint { DayRingLayout.FeedPoint(id: id, degrees: d) }

    // MARK: Sizes

    func testTheDotSitsInsideTheTrackAndTheMergeDistanceIsTwoDots() {
        XCTAssertEqual(l.feedDotRadius, 5)
        XCTAssertLessThan(2 * l.feedClusterRadius, l.pillWidth, "even the … marker sits inside a sleep pill, and so inside the 28 u track")
        XCTAssertEqual(l.feedMergeDegrees, 20.0 / 146 * 180 / .pi, accuracy: 1e-9)
        let wide = DayRingLayout(boxWidth: 362)
        XCTAssertEqual(wide.feedMergeDegrees, l.feedMergeDegrees, accuracy: 1e-9, "an angle: the same at every size")
    }

    // MARK: Clustering

    func testNoFeedsNoMarkers() {
        XCTAssertEqual(l.feedMarkers([]), [])
    }

    func testOneFeedIsOneDotAtItsTime() {
        XCTAssertEqual(l.feedMarkers([p("a", 200)]), [DayRingLayout.FeedMarker(ids: ["a"], degrees: 200)])
    }

    func testTwoCloseFeedsBecomeOneMarkerAtTheirMiddle() {
        let m = l.feedMarkers([p("b", 204), p("a", 200)])
        XCTAssertEqual(m, [DayRingLayout.FeedMarker(ids: ["a", "b"], degrees: 202)], "in time order, centred between them")
        XCTAssertTrue(m[0].isCluster)
    }

    func testTwoFeedsTwoDotsApartStaySeparate() {
        let m = l.feedMarkers([p("a", 200), p("b", 200 + l.feedMergeDegrees + 0.1)])
        XCTAssertEqual(m.map(\.ids), [["a"], ["b"]])
        XCTAssertFalse(m[0].isCluster)
    }

    func testThreeCloseFeedsBecomeOneMarker() {
        let m = l.feedMarkers([p("a", 250), p("b", 253), p("c", 256), p("far", 300)])
        XCTAssertEqual(m.map(\.ids), [["a", "b", "c"], ["far"]])
        XCTAssertEqual(m[0].degrees, 253, accuracy: 1e-9)
    }

    func testAChainOfCloseFeedsIsOneMarkerEvenWhenItsEndsAreFarApart() {
        // each 6 degrees from the next, 18 from first to last: one cluster, centred on the middle of its span
        let m = l.feedMarkers([p("a", 220), p("b", 226), p("c", 232), p("d", 238)])
        XCTAssertEqual(m.map(\.ids), [["a", "b", "c", "d"]])
        XCTAssertEqual(m[0].degrees, 229, accuracy: 1e-9)
    }

    func testALongChainIsSplitSoNoMarkerSpansMoreThanTheCap() {
        // feeds every 6 degrees with an 18 degree cap: a new marker starts once the group would reach past 18 degrees from its first feed
        let feeds = stride(from: 200.0, through: 236, by: 6).enumerated().map { p("f\($0.offset)", $0.element) }
        let m = l.feedMarkers(feeds, maxSpanDegrees: 18)
        XCTAssertEqual(m.map(\.ids), [["f0", "f1", "f2", "f3"], ["f4", "f5", "f6"]])
        XCTAssertEqual(m.map(\.degrees), [209, 230])
        XCTAssertEqual(l.feedMarkers(feeds).count, 1, "with no cap the chain is one marker")
    }

    func testNearTheRingsEndsAMarkerIsKeptClearOfTheAnchor() {
        let dotClear = Double((l.anchorRadius + l.feedDotRadius + l.u) / l.radius) * 180 / .pi
        let clusterClear = Double((l.anchorRadius + l.feedClusterRadius + l.u) / l.radius) * 180 / .pi
        XCTAssertEqual(l.feedMarkers([p("wake", st)])[0].degrees, st + dotClear, accuracy: 1e-9, "a feed at wake-up sits just past the sun badge")
        XCTAssertEqual(l.feedMarkers([p("bed", end)])[0].degrees, end - dotClear, accuracy: 1e-9, "and one at bedtime just before the sunset badge")
        // two feeds near the start are pushed to the same place first, so they merge; the … marker is wider, so it sits a little further on
        let m = l.feedMarkers([p("a", st + 1), p("b", st + 6)])
        XCTAssertEqual(m.map(\.ids), [["a", "b"]])
        XCTAssertEqual(m[0].degrees, st + clusterClear, accuracy: 1e-9)
        // a feed well away from the ends does not move
        XCTAssertEqual(l.feedMarkers([p("mid", st + 30)])[0].degrees, st + 30, accuracy: 1e-9)
    }

    // MARK: The model

    func sleep(_ id: String, _ s: Date, _ e: Date?) -> EventDTO { EventDTO(id: id, type: EventKind.sleep, start: s, end: e, updatedAt: s) }
    func bottle(_ id: String, _ at: Date, ml: Double? = 120, end: Bool = true) -> EventDTO {
        EventDTO(id: id, type: EventKind.bottle, start: at, end: end ? at : nil, payload: ml.map { ["takenMl": .number($0)] } ?? [:], updatedAt: at)
    }
    func breast(_ id: String, _ s: Date, _ e: Date?) -> EventDTO { EventDTO(id: id, type: EventKind.breast, start: s, end: e, payload: ["sides": ["left"]], updatedAt: s) }
    func plan() -> PlanDTO {
        PlanDTO(rows: [PlanRow(id: "bed", kind: PlanKind.bedtime, earliest: t(19), likely: t(19), latest: t(19, 20))], dayStart: t(7, 5), createdAt: t(7))
    }
    func ring(_ ev: [EventDTO], now: Date) -> DayRingModel {
        DayRingModel.make(events: ev, plan: plan(), now: now, calendar: cal, home: HomeModel.make(events: ev, plan: plan(), now: now, calendar: cal),
                          feedPaused: false, planIsStale: false)
    }

    /// The bug: the server stores a bottle logged in chat (or by the planner) with no end (`endAt: null`, as in its own README). The newest
    /// one was taken for a running feed, so its mark was hidden and a mint "running" arc was drawn from it to now instead.
    func testABottleWithNoEndIsAFinishedFeedWithItsOwnMark() {
        let ev = [sleep("s1", t(8, 56), t(9, 50)), bottle("b1", t(10, 20), end: false), bottle("b2", t(12, 55), end: false)]
        let h = HomeModel.make(events: ev, plan: plan(), now: t(13, 20), calendar: cal)
        XCTAssertNil(h.openFeed, "a bottle is never running")
        let m = ring(ev, now: t(13, 20))
        XCTAssertEqual(m.feeds.map(\.id), ["b1", "b2"], "one mark for every feed")
        XCTAssertNil(m.runningFeed)
    }

    func testAFeedThatStartedBeforeTheDayIsNotOnTheRingButOneAtWakeUpIs() {
        let m = ring([bottle("early", t(6, 30)), bottle("wake", t(7, 5))], now: t(9))
        XCTAssertEqual(m.feeds.map(\.id), ["wake"])
    }

    func testTheRunningFeedIsNotAMarkerAndDoesNotJoinACluster() {
        // a bottle at 2:30 and a breast feed running since 2:33: the running one is the mint arc, the bottle keeps its own dot
        let m = ring([bottle("b", t(14, 30)), breast("run", t(14, 33), nil)], now: t(14, 50))
        XCTAssertEqual(m.runningFeed?.start, t(14, 33))
        XCTAssertEqual(m.feedMarkers(layout: l).map(\.ids), [["b"]])
    }

    func testTheModelsMarkersMergeFeedsMinutesApart() {
        // at the sample day's scale (0.41 degrees a minute) 7.85 degrees is about 19 minutes
        let m = ring([bottle("a", t(10, 5)), breast("b", t(10, 15), t(10, 30)), bottle("c", t(12, 0))], now: t(13))
        XCTAssertEqual(m.feedMarkers(layout: l).map(\.ids), [["a", "b"], ["c"]])
        XCTAssertEqual(m.feeds[1].end, t(10, 30)); XCTAssertFalse(m.feeds[1].isBottle); XCTAssertEqual(m.feeds[0].ml, 120)
    }

    func testClusterFeedingForTwoHoursIsSeveralMarkersEachAtMost45Minutes() {
        // a feed every 15 minutes from 4:00 to 6:00 PM: one far-off marker in the middle of two hours would be misleading
        let ev = stride(from: 0, through: 120, by: 15).map { bottle("cf\($0)", t(16).addingTimeInterval(Double($0) * 60)) }
        let m = ring(ev, now: t(18, 30))
        let markers = m.feedMarkers(layout: l)
        XCTAssertGreaterThan(markers.count, 1)
        XCTAssertEqual(markers.flatMap(\.ids), ev.map(\.id), "every feed in exactly one marker, in order")
        let at = Dictionary(uniqueKeysWithValues: ev.map { ($0.id, $0.start) })
        for mk in markers {
            let span = at[mk.ids.last!]!.timeIntervalSince(at[mk.ids.first!]!)
            XCTAssertLessThanOrEqual(span, DayRingModel.maxFeedClusterMinutes * 60, mk.ids.joined(separator: ","))
        }
        XCTAssertEqual(DayRingModel.maxFeedClusterMinutes, 45)
    }

    func testTheNightRingHasFeedMarkersToo() {
        let bed = PlanRow(id: "nb", kind: PlanKind.bedtime, earliest: t(19, 10), likely: t(19, 10), latest: t(19, 30),
                          gradient: Lull.Gradient(canWakeFrom: t(30, 30), shouldWakeBy: t(30, 50), mustWakeBy: t(31, 0)), sleepEventId: "n1")
        let p = PlanDTO(rows: [bed], dayStart: t(7, 5), createdAt: t(19, 0))
        let ev = [sleep("n1", t(19, 10), t(23, 40)), bottle("nf", t(23, 52), end: false), sleep("n2", t(24, 5), nil)]
        let now = t(26, 14)
        let m = DayRingModel.make(events: ev, plan: p, now: now, calendar: cal, home: HomeModel.make(events: ev, plan: p, now: now, calendar: cal),
                                  feedPaused: false, planIsStale: false)
        XCTAssertTrue(m.isNight)
        XCTAssertEqual(m.feedMarkers(layout: l).map(\.ids), [["nf"]])
    }

    // MARK: Words

    func feed(_ e: EventDTO) -> DayRingModel.Feed { DayRingModel.Feed(event: e) }

    func testAFeedsVoiceOverLabelSaysWhatWhenAndHowMuch() {
        XCTAssertEqual(RingFeedText.label(feed(bottle("b", t(14, 15))), calendar: cal), "Bottle 120 ml at 2:15 PM")
        XCTAssertEqual(RingFeedText.label(feed(bottle("b", t(14, 15), ml: nil)), calendar: cal), "Bottle at 2:15 PM")
        XCTAssertEqual(RingFeedText.label(feed(breast("f", t(14, 0), t(14, 15))), calendar: cal), "Breast feed 15 min at 2:00 PM")
        XCTAssertEqual(RingFeedText.label(feed(breast("f", t(9, 0), nil)), calendar: cal), "Breast feed at 9:00 AM")
        Fmt.use24hOverride = true
        XCTAssertEqual(RingFeedText.label(feed(bottle("b", t(14, 15))), calendar: cal), "Bottle 120 ml at 14:15")
    }

    func testAClustersVoiceOverLabelSaysHowManyAndTheirSpan() {
        let fs = [feed(bottle("a", t(14, 5))), feed(bottle("b", t(14, 20))), feed(breast("c", t(14, 40), t(14, 50)))]
        XCTAssertEqual(RingFeedText.clusterLabel(fs, calendar: cal), "3 feeds, 2:05–2:40 PM")
        XCTAssertEqual(RingFeedText.clusterLabel([feed(bottle("a", t(11, 50))), feed(bottle("b", t(12, 10)))], calendar: cal), "2 feeds, 11:50 AM–12:10 PM")
        Fmt.use24hOverride = true
        XCTAssertEqual(RingFeedText.clusterLabel(fs, calendar: cal), "3 feeds, 14:05–14:40")
    }

    func testTheFeedsSheetRowsGiveTimeTypeAndAmountOrLength() {
        let b = RingFeedText.row(feed(bottle("b", t(14, 15))), calendar: cal)
        XCTAssertEqual(b.time, "2:15 PM"); XCTAssertEqual(b.title, "Bottle"); XCTAssertEqual(b.detail, "120 ml")
        let f = RingFeedText.row(feed(breast("f", t(14, 0), t(14, 15))), calendar: cal)
        XCTAssertEqual(f.title, "Breast feed"); XCTAssertEqual(f.detail, "15 min")
        XCTAssertEqual(RingFeedText.row(feed(bottle("n", t(9), ml: nil)), calendar: cal).detail, "", "no amount: nothing made up")
    }
}
