import XCTest
@testable import LullWatch

/// LUL-53 (TF43): the Watch Always-On ring. Wrist down, Now and the Breast card become one centred ring on pure black: the phase label,
/// a minute-cadence timer and the subline. The ring's arc is the same track decision as the Live Activity / Watch Now bar (P&D reconcile):
/// a bounded phase fills like the Lock Screen (`LullZoneBar.filled`); a phase with no end (`Track.solid`) is a still halo; overdue is a full
/// amber arc with the pip. Nursing reads "Feeding · Left" / "Feeding · Right" (else "Feeding") and "Started 4:40p".
/// CISO: the side only through `validatedSide`; the label and subline only from fixed strings and formatted times.
final class Lul53AODRingTests: XCTestCase {
    let now = Fixture.now
    private static let root = #filePath.replacingOccurrences(of: "LullWatchTests/Lul53AODRingTests.swift", with: "")
    private func source(_ path: String) throws -> String { try String(contentsOfFile: Self.root + path, encoding: .utf8) }
    private func section(_ s: String, from: String, to: String?) throws -> String {
        let lo = try XCTUnwrap(s.range(of: from), from)
        let rest = s[lo.lowerBound...]
        guard let to, let hi = rest.range(of: to) else { return String(rest) }
        return String(rest[..<hi.lowerBound])
    }
    private func at(_ minutes: Double) -> Date { now.addingTimeInterval(minutes * 60) }

    private func state(_ mode: WatchNowState.Mode, _ label: String, tint: LullActivityPresentation.Tint = .lavender, clock: LullActivityPresentation.Clock,
                       track: LullActivityPresentation.Track = .solid, subline: String? = nil, overdue: Bool = false, bedtime: Bool = false) -> WatchNowState {
        WatchNowState(mode: mode, phaseLabel: label, symbol: "moon", tint: tint, clock: clock, track: track, subline: subline, isOverdue: overdue,
                      openSleepId: nil, openFeedId: nil, isBedtime: bedtime)
    }
    private func model(_ s: WatchNowState) -> WatchAODRing.Model { WatchAODRing.Model.from(state: s, now: now) }
    private func feed(side: JSONValue?, start: Double = -8, extra: [String: JSONValue] = [:]) -> EventDTO {
        var payload = extra
        if let side { payload["sides"] = .array([side]) }
        return EventDTO(id: UUID().uuidString, type: EventKind.breast, start: at(start), end: nil, payload: payload, source: "tap", updatedAt: now)
    }

    // MARK: Every phase

    func testWakeInUnderAnHourCountsDownInMinutesAndFillsLikeTheLockScreen() {
        let range = at(-60)...at(24)
        let m = model(state(.asleep, "Wake in", clock: .countDown(to: at(24)), track: .progress(range), subline: "wake by 3:00p"))
        XCTAssertEqual(m.label, "Wake in")
        XCTAssertEqual(m.timer, "24:\u{2014}")
        XCTAssertEqual(m.subline, "Wake by 3:00p", "sentence case, as Watch Now")
        XCTAssertEqual(m.arc, .progress(LullZoneBar.filled(range, at: now)))
        XCTAssertFalse(m.overdue)
    }

    func testTimeToWakeCountsDownToTheMustWakeOverIdealToMust() {
        let track = WatchNowState.timeToWakeTrack(idealWake: at(-6), mustWake: at(24))
        let m = model(state(.asleep, "Time to wake", tint: .sand, clock: .countDown(to: at(24)), track: track, subline: "wake by 3:30p"))
        XCTAssertEqual(m.label, "Time to wake")
        XCTAssertEqual(m.timer, "24:\u{2014}")
        XCTAssertEqual(m.arc, .progress(LullZoneBar.filled(at(-6)...at(24), at: now)))
        XCTAssertEqual(m.tint, .sand)
    }

    func testNapInBedtimeInAndFeedInAreBoundedCountdowns() {
        for label in ["Nap in", "Bedtime in", "Feed in", "Dream feed in"] {
            let range = at(-90)...at(35)
            let m = model(state(.awake, label, tint: .sun, clock: .countDown(to: at(35)), track: .progress(range), subline: "ideal 3:35p"))
            XCTAssertEqual(m.label, label)
            XCTAssertEqual(m.timer, "35:\u{2014}")
            XCTAssertEqual(m.arc, .progress(LullZoneBar.filled(range, at: now)), label)
            XCTAssertFalse(m.label.hasSuffix("soon"), "the ring always shows a number: never \"… soon\" (LUL-79)")
        }
    }

    func testOverdueIsAFullAmberArcWithThePip() {
        for label in ["Nap overdue", "Bedtime overdue", "Overdue"] {
            let m = model(state(.awake, label, tint: .overdue, clock: .countUp(from: at(-12)), subline: "down by 2:48p", overdue: true,
                                bedtime: label == "Bedtime overdue"))
            XCTAssertEqual(m.label, label)
            XCTAssertEqual(m.arc, .progress(1), label)
            XCTAssertTrue(m.overdue, label)
            XCTAssertTrue(m.showsPip, label)
            XCTAssertEqual(m.tint, .overdue, label)
            XCTAssertEqual(m.timer, "12:\u{2014}", label)
            XCTAssertTrue(WatchAODRing.allowedLabels.contains(m.label), label)
            XCTAssertEqual(m.spoken, "\(label), 12 minutes, Down by 2:48p", label)
        }
        let wakeNow = model(state(.asleep, "Wake now", tint: .overdue, clock: .countUp(from: at(-3)), overdue: true))
        XCTAssertEqual(wakeNow.label, "Wake now", "the same string as Watch Now")
        XCTAssertEqual(wakeNow.arc, .progress(1)); XCTAssertTrue(wakeNow.showsPip)
    }

    func testAsleepForAnHourOrMoreShowsHoursAndMinutes() {
        // no wake target: no end, so a halo
        let open = model(state(.asleep, "Asleep for", clock: .countUp(from: at(-86))))
        XCTAssertEqual(open.label, "Asleep for")
        XCTAssertEqual(open.timer, "1h26m")
        XCTAssertEqual(open.arc, .halo)
        XCTAssertFalse(open.showsPip)
        // a wake target: bounded (put-down → wake-by, as the Lock Screen nap card), so the arc fills
        let range = at(-86)...at(75)
        let bounded = model(state(.asleep, "Asleep for", clock: .countUp(from: at(-86)), track: .progress(range), subline: "wake by 4:15p"))
        XCTAssertEqual(bounded.timer, "1h26m")
        XCTAssertEqual(bounded.arc, .progress(LullZoneBar.filled(range, at: now)))
    }

    func testOpenAwakeSaysAwakeForWithAHalo() {
        let m = model(state(.awake, "Awake", tint: .sun, clock: .countUp(from: at(-80))))
        XCTAssertEqual(m.label, "Awake for")
        XCTAssertEqual(m.timer, "1h20m")
        XCTAssertEqual(m.arc, .halo)
    }

    func testNursingLeftRightAndUnknownSide() {
        let left = WatchNowState.compute(events: [feed(side: "left")], plan: nil, now: now)
        XCTAssertEqual(left.phaseLabel, "Feeding · Left")
        XCTAssertEqual(left.subline, "Started " + WatchFmt.short(at(-8)))
        let m = model(left)
        XCTAssertEqual(m.label, "Feeding · Left")
        XCTAssertEqual(m.subline, "Started " + WatchFmt.short(at(-8)))
        XCTAssertEqual(m.timer, "8:\u{2014}")
        XCTAssertEqual(m.arc, .halo, "a feed has no end: the still halo, never a full arc that reads as done")
        XCTAssertEqual(m.tint, .mint)
        XCTAssertEqual(WatchNowState.compute(events: [feed(side: "right")], plan: nil, now: now).phaseLabel, "Feeding · Right")
        XCTAssertEqual(WatchNowState.compute(events: [feed(side: nil)], plan: nil, now: now).phaseLabel, "Feeding")
        XCTAssertEqual(WatchNowState.compute(events: [feed(side: "both")], plan: nil, now: now).phaseLabel, "Feeding")
    }

    func testPausedFeedingKeepsItsLabelAndShowsTheStillTime() {
        let m = model(state(.nursing, "Feeding · Left", tint: .mint, clock: .paused(seconds: 754), subline: "Started 4:40p"))
        XCTAssertEqual(m.label, "Feeding · Left")
        XCTAssertEqual(m.timer, "12:\u{2014}")
        XCTAssertEqual(m.arc, .halo)
    }

    func testEveryCaseWithNoEndIsTheHalo() {
        let cases = [state(.nursing, "Feeding", tint: .mint, clock: .countUp(from: at(-1))),
                     state(.awake, "Awake", tint: .sun, clock: .countUp(from: at(-30))),
                     state(.asleep, "Asleep for", clock: .countUp(from: at(-30))),
                     state(.awake, "Feed now", tint: .sand, clock: .countUp(from: at(-5)))]
        for s in cases {
            XCTAssertEqual(model(s).arc, .halo, s.phaseLabel)
            XCTAssertFalse(model(s).showsPip, s.phaseLabel)
        }
    }

    func testTheFractionIsTheLockScreensAndAZeroLengthRangeIsEmptyNotTheHalo() {
        for minutes in [-30.0, 0, 10, 45] {
            let range = at(-30)...at(30)
            let m = WatchAODRing.Model.from(state: state(.asleep, "Wake in", clock: .countDown(to: at(30)), track: .progress(range)), now: at(minutes))
            XCTAssertEqual(m.arc, .progress(LullZoneBar.filled(range, at: at(minutes))))
        }
        let empty = model(state(.asleep, "Time to wake", tint: .sand, clock: .countUp(from: at(-60)), track: WatchNowState.timeToWakeTrack(idealWake: at(10), mustWake: at(5))))
        XCTAssertEqual(empty.arc, .progress(0), "a reversed range is an empty track, not the halo")
    }

    func testTheReducedTimerBoundaryAtTheHour() {
        XCTAssertEqual(model(state(.asleep, "Asleep for", clock: .countUp(from: now.addingTimeInterval(-3599)))).timer, "59:\u{2014}")
        XCTAssertEqual(model(state(.asleep, "Asleep for", clock: .countUp(from: now.addingTimeInterval(-3600)))).timer, "1h00m")
        XCTAssertEqual(model(state(.asleep, "Wake in", clock: .countDown(to: now.addingTimeInterval(3599)))).timer, "59:\u{2014}")
        XCTAssertEqual(model(state(.asleep, "Wake in", clock: .countDown(to: now.addingTimeInterval(3600)))).timer, "1h00m")
    }

    // MARK: The elapsed line wrist down (LUL-70): whole minutes, no seconds

    func testTheElapsedLineUsesTheMinuteCadence() {
        var s = state(.awake, "Nap in", tint: .sun, clock: .countDown(to: at(20)), track: .progress(at(-80)...at(20)), subline: "ideal 3:35p")
        s.elapsedSince = at(-80.5); s.elapsedWord = "Awake"
        let m = model(s)
        XCTAssertEqual(m.subline, "Awake 1h 20m", "no seconds on AOD")
        XCTAssertFalse(m.subline?.contains(":") ?? true)
        XCTAssertEqual(m.spoken, "Nap in, 20 minutes, Awake 1 hour 20 minutes", "VoiceOver hears minutes, never \"m\" (metres)")
    }

    /// E&R decision on review H1: wrist down keeps the LUL-70 elapsed line, as Watch Now does (it shows what the big number doesn't). The
    /// states here come from `compute()`, as the screen gets them.
    func testComputedCountdownsKeepTheElapsedLineWristDown() {
        func ended(_ start: Double, _ end: Double) -> EventDTO {
            EventDTO(id: UUID().uuidString, type: EventKind.sleep, start: at(start), end: at(end), payload: ["location": "crib"], source: "tap", updatedAt: now)
        }
        func row(_ kind: String = PlanKind.nap, likely: Double, latest: Double, sleepId: String? = nil, gradient: Gradient? = nil) -> PlanRow {
            PlanRow(id: "r", kind: kind, earliest: at(likely - 15), likely: at(likely), latest: at(latest), hardLimit: nil, why: nil,
                    gradient: gradient ?? Gradient(idealDown: at(likely), mustDownBy: at(latest)), sleepEventId: sleepId, confidence: nil, volumeMl: nil)
        }
        let woke = ended(-120, -80)

        // nap (the demo's "nap"): asleep 38 minutes, the wake 52 minutes ahead
        let sleepId = UUID().uuidString.lowercased()
        let open = EventDTO(id: sleepId, type: EventKind.sleep, start: at(-38), end: nil, payload: ["location": "crib"], source: "tap", updatedAt: now)
        let napRow = row(likely: -38, latest: 52, sleepId: sleepId, gradient: Gradient(shouldWakeBy: at(52), mustWakeBy: at(82)))
        let nap = model(WatchNowState.compute(events: [woke, open], plan: PlanDTO(rows: [napRow]), now: now))
        XCTAssertEqual(nap.label, "Wake in"); XCTAssertEqual(nap.timer, "52:\u{2014}")
        XCTAssertEqual(nap.subline, "Asleep 38m")
        XCTAssertEqual(nap.spoken, "Wake in, 52 minutes, Asleep 38 minutes")

        // precue: awake 1 h 20 m, the nap in 50 minutes
        let precue = model(WatchNowState.compute(events: [woke], plan: PlanDTO(rows: [row(likely: 50, latest: 70)]), now: now))
        XCTAssertEqual(precue.label, "Nap in"); XCTAssertEqual(precue.subline, "Awake 1h 20m")
        XCTAssertEqual(precue.spoken, "Nap in, 50 minutes, Awake 1 hour 20 minutes")

        // bedtime in 40 minutes
        let bed = model(WatchNowState.compute(events: [woke], plan: PlanDTO(rows: [row(PlanKind.bedtime, likely: 40, latest: 60)]), now: now))
        XCTAssertEqual(bed.label, "Bedtime in"); XCTAssertEqual(bed.subline, "Awake 1h 20m")
        XCTAssertEqual(bed.spoken, "Bedtime in, 40 minutes, Awake 1 hour 20 minutes")

        // nap now: past the ideal time, counting down to the down-by
        let napNow = model(WatchNowState.compute(events: [woke], plan: PlanDTO(rows: [row(likely: -5, latest: 20)]), now: now))
        XCTAssertEqual(napNow.label, "Nap now"); XCTAssertEqual(napNow.timer, "20:\u{2014}"); XCTAssertEqual(napNow.subline, "Awake 1h 20m")
        XCTAssertEqual(napNow.spoken, "Nap now, 20 minutes, Awake 1 hour 20 minutes")

        // overdue: counting up from the down-by, so the time awake is still news
        let overdue = model(WatchNowState.compute(events: [woke], plan: PlanDTO(rows: [row(likely: -40, latest: -12)]), now: now))
        XCTAssertEqual(overdue.label, "Nap overdue"); XCTAssertTrue(overdue.overdue); XCTAssertEqual(overdue.timer, "12:\u{2014}")
        XCTAssertEqual(overdue.subline, "Awake 1h 20m")
        XCTAssertEqual(overdue.spoken, "Nap overdue, 12 minutes, Awake 1 hour 20 minutes")
        XCTAssertTrue(WatchAODRing.allowedLabels.contains(overdue.label))

        let bedOverdue = model(WatchNowState.compute(events: [woke], plan: PlanDTO(rows: [row(PlanKind.bedtime, likely: -40, latest: -12)]), now: now))
        XCTAssertEqual(bedOverdue.label, "Bedtime overdue"); XCTAssertTrue(bedOverdue.overdue); XCTAssertEqual(bedOverdue.timer, "12:\u{2014}")
        XCTAssertEqual(bedOverdue.subline, "Awake 1h 20m")
        XCTAssertEqual(bedOverdue.spoken, "Bedtime overdue, 12 minutes, Awake 1 hour 20 minutes")
        XCTAssertTrue(WatchAODRing.allowedLabels.contains(bedOverdue.label))
        for m in [nap, precue, bed, napNow, overdue, bedOverdue] { XCTAssertTrue(WatchAODRing.isAllowedSubline(m.subline ?? ""), m.subline ?? "nil") }
    }

    /// Review M1: the spoken elapsed line says the units in full; the shown one stays short.
    func testTheSpokenElapsedLineSaysTheUnits() {
        XCTAssertEqual(WatchAODRing.spokenElapsed(word: "Asleep", seconds: 38 * 60 + 59), "Asleep 38 minutes")
        XCTAssertEqual(WatchAODRing.spokenElapsed(word: "Awake", seconds: 80 * 60), "Awake 1 hour 20 minutes")
        XCTAssertEqual(WatchAODRing.spokenElapsed(word: "Awake", seconds: 60 * 60), "Awake 1 hour")
        XCTAssertEqual(WatchAODRing.spokenElapsed(word: "Awake", seconds: 30), "Awake under a minute")
    }

    /// Review L2: awake with no wake logged has no clock: plain "Awake", never "Awake for" over an empty timer.
    func testAwakeWithNoClockIsPlainAwake() {
        let m = model(state(.awake, "Awake", tint: .sun, clock: .none))
        XCTAssertEqual(m.label, "Awake")
        XCTAssertEqual(m.timer, "")
        XCTAssertEqual(m.spoken, "Awake")
        XCTAssertEqual(m.arc, .halo)
        XCTAssertEqual(model(WatchNowState.compute(events: [], plan: nil, now: now)).label, "Awake", "no events at all")
        XCTAssertTrue(WatchAODRing.allowedLabels.contains(m.label), "plain \"Awake\" is on the CISO allowlist")
    }

    // MARK: VoiceOver

    func testVoiceOverReadsTheLabelTheTimerAndTheSubline() {
        let m = model(state(.asleep, "Asleep for", clock: .countUp(from: at(-86)), track: .progress(at(-86)...at(75)), subline: "wake by 4:15p"))
        XCTAssertEqual(m.spoken, "Asleep for, 1 hour 26 minutes, Wake by 4:15p")
        let w = model(state(.asleep, "Wake in", clock: .countDown(to: at(12)), track: .progress(at(-60)...at(12)), subline: "wake by 3:00p"))
        XCTAssertEqual(w.spoken, "Wake in, 12 minutes, Wake by 3:00p")
        let f = model(state(.nursing, "Feeding · Left", tint: .mint, clock: .countUp(from: now.addingTimeInterval(-20)), subline: "Started 4:40p"))
        XCTAssertEqual(f.spoken, "Feeding, Left, under a minute, Started 4:40p", "the dot is not read")
    }

    // MARK: Privacy (CISO conditions 2 and 3)

    func testTheSideComesOnlyThroughTheAllowlist() {
        XCTAssertEqual(WatchNowState.validatedSide("left"), "left")
        XCTAssertEqual(WatchNowState.validatedSide("right"), "right")
        XCTAssertEqual(WatchNowState.validatedSide(" Left "), "left")
        XCTAssertNil(WatchNowState.validatedSide("both"))
        XCTAssertNil(WatchNowState.validatedSide("SENTINEL_SIDE Arden's note"))
        XCTAssertNil(WatchNowState.validatedSide(""))
        XCTAssertNil(WatchNowState.validatedSide(nil))
        let src = (try? source("LullWatch/Model/WatchNowState.swift")) ?? ""
        let nursing = (try? section(src, from: "if let f = openFeed {", to: "let elapsed:")) ?? ""
        // the same lookup as WatchQuickLog.currentSide, inlined (this file is also built into the iPhone app, where WatchQuickLog is not)
        XCTAssertTrue(nursing.contains("let side = validatedSide("), "the side only through the allowlist")
        XCTAssertTrue(nursing.contains("side.map { \"Feeding · \" + $0.capitalized } ?? \"Feeding\""), "the label only from the validated side")
        XCTAssertFalse(nursing.contains("WatchQuickLog.currentSide(of:"), "Watch-only code stays out of a file the iPhone app builds too")
    }

    /// Sentinel names, notes and payload text never reach the ring: the label and subline are fixed strings and formatted times only.
    func testTheRingCarriesNoNamesNotesOrPayloadText() {
        let sentinels = ["SENTINEL_NAME", "SENTINEL_NOTE", "SENTINEL_SIDE", "SENTINEL_WHY"]
        let sleepNote = EventDTO(id: UUID().uuidString, type: EventKind.sleep, start: at(-200), end: at(-150),
                                 payload: ["note": "SENTINEL_NOTE", "location": "SENTINEL_NAME"], source: "tap", updatedAt: now)
        let rawSide = feed(side: "SENTINEL_SIDE", extra: ["note": "SENTINEL_NOTE", "by": "SENTINEL_NAME"])
        var row = PlanRow(id: "n", kind: PlanKind.nap, earliest: at(10), likely: at(25), latest: at(52), hardLimit: nil, why: "SENTINEL_WHY", gradient: nil,
                          sleepEventId: nil, confidence: nil, volumeMl: nil)
        row.gradient = Gradient(idealDown: at(25), mustDownBy: at(52))
        let plan = PlanDTO(rows: [row])
        let states = [WatchNowState.compute(events: [sleepNote, rawSide], plan: plan, now: now),
                      WatchNowState.compute(events: [sleepNote], plan: plan, now: now),
                      WatchNowState.compute(events: [sleepNote], plan: plan, now: at(60)),
                      WatchNowState.compute(events: [sleepNote], plan: nil, now: now)]
        for s in states {
            let m = model(s)
            for text in [m.label, m.timer, m.subline ?? "", m.spoken] {
                for sentinel in sentinels { XCTAssertFalse(text.contains(sentinel), "\(sentinel) in \(text)") }
            }
            XCTAssertTrue(WatchAODRing.allowedLabels.contains(m.label), m.label)
            if let sub = m.subline { XCTAssertTrue(WatchAODRing.isAllowedSubline(sub), sub) }
        }
        XCTAssertEqual(model(states[0]).label, "Feeding", "an unknown side is plain \"Feeding\"")
    }

    func testTheSublineAllowlistIsFixedPrefixesAndATime() {
        for ok in ["Wake by 3:00p", "Ideal 15:35", "Down by 8:00p", "Due 2:40p", "Feed 3:35p", "Dream feed 10:30p", "Nap 3:35p", "Bed 7:00p",
                   "Started 4:40p", "Awake 1h 20m", "Asleep 42m",
                   "10:49a", "10:49a · start R", "10:49a · ~120 ml", "14:35 · ~4.5 oz",
                   "Feed 10:30a · start R", "Due 10:30a · start L", "Feed 10:30a · ~115 ml", "Due 10:30a · ~4 oz", "Feed 10:30 · ~4.5 oz"] {
            XCTAssertTrue(WatchAODRing.isAllowedSubline(ok), ok)
        }
        for bad in ["Started Arden", "SENTINEL_NOTE", "Wake by soon", "Ideal 3:35p because tired",
                    "10:49a · Formula", "10:49a · Breast milk", "10:49a · start X",
                    "Feed 10:30a · Formula", "Feed 10:30a · Breast milk", "Feed 10:30a · start X"] {
            XCTAssertFalse(WatchAODRing.isAllowedSubline(bad), bad)
        }
    }

    // MARK: The views (CISO conditions 1 and 4; cadence; motion)

    func testTheRingViewTakesOnlyTheModel() throws {
        let src = try source("LullWatch/Views/WatchAODRingView.swift")
        let view = try section(src, from: "struct WatchAODRingView: View {", to: "var body: some View")
        XCTAssertFalse(view.contains("BabyDTO")); XCTAssertFalse(view.lowercased().contains("name"))
        XCTAssertFalse(view.contains("store"), "no store: nothing but the model's fixed strings")
        XCTAssertFalse(src.contains("timerInterval"), "no live seconds wrist down: Text(timerInterval:) freezes them")
        XCTAssertFalse(src.contains(".privacySensitive()"), "the label, timer and subline are not private (CISO)")
    }

    func testNowAndTheBreastCardSwapToTheRingWristDown() throws {
        let now = try source("LullWatch/Views/NowView.swift")
        XCTAssertTrue(now.contains("TimelineView(.everyMinute)"), "AOD: one redraw a minute")
        XCTAssertTrue(now.contains("TimelineView(.periodic(from: .now, by: 20))"), "wrist up: the 20 s timeline, as before")
        XCTAssertTrue(now.contains("WatchAODScreen(store: store"))
        let aod = try section(try source("LullWatch/Views/WatchAODRingView.swift"), from: "struct WatchAODScreen: View {", to: nil)
        XCTAssertFalse(aod.contains("tiles(") || aod.contains("HoldToConfirmButton") || aod.contains("UndoPillView"),
                       "the tiles and the pill are out of the hierarchy, not just dimmed")
        XCTAssertTrue(aod.contains("Color.black"), "pure #000")
        XCTAssertTrue(aod.contains("BabyHeader(store: store, interactive: false)"), "the baby stays top-left, with no hit target")
        let breast = try source("LullWatch/Views/BreastSheet.swift")
        XCTAssertTrue(breast.contains("WatchAODScreen(store: store"))
    }

    /// P&D should-fix: wrist down the breast card hides the sheet's close ✕ (its navigation bar). The scroll bar is the system sheet's own,
    /// which P&D accepted (TF45), so there is no indicator modifier to keep: it never reached that bar.
    func testTheBreastCardHidesItsCloseButtonWristDown() throws {
        let breast = try source("LullWatch/Views/BreastSheet.swift")
        XCTAssertTrue(breast.contains(".toolbar(dimmed ? .hidden : .automatic, for: .navigationBar)"), "no close ✕ wrist down")
        XCTAssertFalse(breast.contains(".scrollIndicators("), "no no-op indicator modifier: the bar is the system sheet's")
    }

    /// TF45: wrist down the breast sheet draws the AOD screen full size and in no ScrollView of ours (TF44 put it in one and the ring came
    /// out small and low); only the wrist-up card scrolls. The screen is a "breastAOD" container for the UI tests.
    func testTheBreastSheetsAODScreenIsInNoScrollViewAndTheWristUpCardIsTF43s() throws {
        let breast = try source("LullWatch/Views/BreastSheet.swift")
        let body = try section(breast, from: "var body: some View {", to: "private var idle: some View")
        let dimmedBranch = try section(body, from: "if dimmed {", to: "} else {")
        XCTAssertTrue(dimmedBranch.contains("WatchAODScreen(store: store"))
        XCTAssertFalse(dimmedBranch.contains("ScrollView"), "the AOD screen is in no ScrollView")
        XCTAssertFalse(dimmedBranch.contains("containerRelativeFrame"), "it needs no size fix-up: it is not in a ScrollView")
        XCTAssertTrue(dimmedBranch.contains(".accessibilityIdentifier(\"breastAOD\")"))
        let before = try XCTUnwrap(body.range(of: "if dimmed {"))
        XCTAssertFalse(body[..<before.lowerBound].contains("ScrollView"), "no ScrollView around the dimmed branch")
        // review W1: wrist up is TF43's tree: no ScrollView of ours (the sheet container scrolls, and TF43's card reached Done)
        let wristUp = try section(body, from: "} else {", to: ".animation(")
        XCTAssertFalse(wristUp.contains("ScrollView"), "the wrist-up card is in no ScrollView of ours")
        XCTAssertTrue(wristUp.contains("if let feed = openFeed { nursing(feed) } else { idle }"))
        XCTAssertTrue(wristUp.contains("\"breastCard\""))
        XCTAssertFalse(body.contains("ScrollView"), "no ScrollView anywhere in the sheet's body")
    }

    /// P&D (B): the one-line label may shrink up to 10% before it wraps (so "Feeding · Right" stays on one line at default text on 42 and
    /// 49 mm); the wrapped "Feeding" / "<side>" never shrinks. ViewThatFits judges a child by its ideal (full) width, so a bare
    /// minimumScaleFactor on the one-line Text would never be used: the line sits in a ShrinkableLine that offers 90% of its width.
    func testTheOneLineLabelMayShrinkTenPercentAndTheWrappedLabelNever() throws {
        XCTAssertEqual(WatchAODRing.oneLineMinimumScale, 0.9)
        let src = try source("LullWatch/Views/WatchAODRingView.swift")
        let label = try section(src, from: "struct WatchAODRingLabel: View {", to: "struct ShrinkableLine: Layout {")
        let oneLine = try section(label, from: "ViewThatFits(in: .horizontal)", to: "if let lines = WatchAODRing.wrappedLabel(label)")
        XCTAssertTrue(oneLine.contains("ShrinkableLine(minimumScale: WatchAODRing.oneLineMinimumScale)"))
        XCTAssertTrue(oneLine.contains("Text(WatchAODRing.fitReference(label)).lineLimit(1).hidden()"), "the fit is judged on the reference")
        XCTAssertTrue(oneLine.contains("Text(label).lineLimit(1).minimumScaleFactor(WatchAODRing.oneLineMinimumScale)"))
        let wrapped = try section(label, from: "if let lines = WatchAODRing.wrappedLabel(label)", to: "} else {")
        XCTAssertFalse(wrapped.contains("minimumScaleFactor"), "the wrapped Feeding / side never shrinks")
        let layout = try section(src, from: "struct ShrinkableLine: Layout {", to: nil)
        XCTAssertTrue(layout.contains("ideal.width * minimumScale"), "offers its reference's width scaled by the minimum")
        XCTAssertTrue(layout.contains("WatchAODRing.sharedLineScale("), "one scale, from the reference, for the shown label")
    }

    /// P&D (B, NoMac run 3): Switch never changes the ring's text. "Feeding · Left" and "Feeding · Right" choose one line or two, and their
    /// shrink, from the wider "Feeding · Right", so both render the same at every watch and text size. "Feeding" alone keeps its own fit.
    func testLeftAndRightShareOneFitAndOneScaleSoSwitchNeverChangesTheText() {
        XCTAssertEqual(WatchAODRing.fitReference("Feeding · Left"), "Feeding · Right")
        XCTAssertEqual(WatchAODRing.fitReference("Feeding · Right"), "Feeding · Right")
        XCTAssertEqual(WatchAODRing.fitReference("Feeding"), "Feeding", "no side: its own fit")
        XCTAssertEqual(WatchAODRing.fitReference("Nap in"), "Nap in")
        for label in WatchAODRing.allowedLabels { XCTAssertTrue(WatchAODRing.allowedLabels.contains(WatchAODRing.fitReference(label)), label) }
        // the shared scale: full size when the reference fits, down to the minimum, nil (two lines) past it
        XCTAssertEqual(WatchAODRing.sharedLineScale(available: 120, referenceWidth: 100, minimum: 0.9), 1)
        XCTAssertEqual(WatchAODRing.sharedLineScale(available: 94, referenceWidth: 100, minimum: 0.9)!, 0.94, accuracy: 1e-9)
        XCTAssertEqual(WatchAODRing.sharedLineScale(available: 90, referenceWidth: 100, minimum: 0.9)!, 0.9, accuracy: 1e-9)
        XCTAssertNil(WatchAODRing.sharedLineScale(available: 89.9, referenceWidth: 100, minimum: 0.9), "past 10%: two lines")
        XCTAssertNil(WatchAODRing.sharedLineScale(available: 50, referenceWidth: 0, minimum: 0.9).flatMap { $0 > 1 ? $0 : nil })
    }

    /// A right-side breast sheet to photograph next to the left one (made-up data, CISO).
    func testThereIsARightSideBreastSheetDemo() throws {
        let demo = try source("LullWatch/App/WatchDemo.swift")
        XCTAssertTrue(demo.contains("case \"breastrunright\""), "breastrunright: a right-side feed")
        let now = try source("LullWatch/Views/NowView.swift")
        XCTAssertTrue(now.contains("\"breastrunright\""), "and it opens the breast sheet")
        XCTAssertTrue(try source("LullWatchUITests/Lul53AODRingUITests.swift").contains("(\"breastrunright\", \"feeding-right-breast-card\")"))
    }

    /// Review M1: the drift check is keyed on exact screens (the Studio gate runs on Series 12 46 mm, which no nearest-width guess may map
    /// to 49 mm); an unknown screen skips only the drift check and prints its ring, and the Now == breast-sheet check runs on every screen.
    func testTheDriftCheckIsKeyedOnExactScreensAndTheRingCheckIsUnconditional() throws {
        let ui = try source("LullWatchUITests/Lul53AODRingUITests.swift")
        XCTAssertTrue(ui.contains("screen: CGSize(width: 187, height: 223), diameter: 153"))
        XCTAssertTrue(ui.contains("screen: CGSize(width: 211, height: 257), diameter: 172.5"))
        XCTAssertFalse(ui.contains("< 195") || ui.contains(">= 195") || ui.contains("screenWidth <"), "no nearest-width guess")
        XCTAssertTrue(ui.contains("print(\"LUL53 now.width="), "an unknown screen prints its ring for the table")
        let test = try section(ui, from: "func testTheBreastSheetsAODRingIsNowsRingSameSizeSamePlace", to: "static let fitTestRings")
        let skipped = try section(test, from: "} else {", to: "// unconditional")
        XCTAssertFalse(skipped.contains("XCTAssert"), "an unknown screen skips only the drift check")
        let always = try section(test, from: "// unconditional", to: nil)
        for check in ["breast.width, now.width", "breast.height, now.height", "breast.midX, now.midX", "breast.midY, now.midY"] {
            XCTAssertTrue(always.contains(check), check)
        }
    }

    /// Review nit 1: the UI size test and the fit test use the same measured ring sizes, so a drift fails the gate instead of the fit test
    /// quietly passing on old numbers.
    func testTheUISizeTestAndTheFitTestShareTheMeasuredRingSizes() throws {
        let ui = try source("LullWatchUITests/Lul53AODRingUITests.swift")
        let fit = try source("LullWatchTests/Lul53AODRingFitTests.swift")
        for d in ["153", "172.5"] {
            XCTAssertTrue(ui.contains("diameter: \(d)"), "UI test: \(d)"); XCTAssertTrue(fit.contains(", \(d), "), "fit test: \(d)")
        }
    }

    /// TF45: at the largest text size the label keeps its lines before the subline does (TF44's shot: "Feeding · L…"). The fit itself is
    /// measured in Lul53AODRingFitTests (it renders, so it runs on the Mac only).
    func testTheRingsLabelGoesFirstWhenTheTextIsLarge() throws {
        let src = try source("LullWatch/Views/WatchAODRingView.swift")
        let label = try section(src, from: "WatchAODRingLabel(label: model.label, compact: compact)", to: "Text(model.timer)")
        XCTAssertTrue(label.contains(".layoutPriority(1)"), "the label is never the line that truncates")
        XCTAssertTrue(try section(src, from: "struct WatchAODRingLabel: View {", to: "struct ShrinkableLine: Layout {").contains(".lineLimit(2)"),
                      "labels with no side still wrap at a space")
        XCTAssertTrue(src.contains("Self.textBlockSide(diameter: d, compact: compact)"), "the fit test measures the view's own text block")
    }

    /// TF45 (NoMac, largest text, Now and the sheet, 42 and 49 mm): the label wrapped "Feeding" / "· Left". P&D: when it has to wrap, the
    /// dot goes and the side takes its own line ("Feeding" / "Left"); on one line it stays "Feeding · Left". ViewThatFits picks the one-line
    /// form first. "Feeding" with no side never wraps. On screen only: the model, the allowlist and VoiceOver keep the plain label.
    func testWhenTheLabelWrapsTheDotGoesAndTheSideTakesTheSecondLine() throws {
        XCTAssertEqual(WatchAODRing.wrappedLabel("Feeding · Left"), ["Feeding", "Left"])
        XCTAssertEqual(WatchAODRing.wrappedLabel("Feeding · Right"), ["Feeding", "Right"])
        XCTAssertNil(WatchAODRing.wrappedLabel("Feeding"), "no side: one word, never wraps")
        XCTAssertNil(WatchAODRing.wrappedLabel("Nap in"), "labels with no dot wrap as before")
        for label in WatchAODRing.allowedLabels {
            for line in WatchAODRing.wrappedLabel(label) ?? [] { XCTAssertFalse(line.contains("·"), "\(label): the wrapped form has no dot") }
        }
        let src = try source("LullWatch/Views/WatchAODRingView.swift")
        let label = try section(src, from: "struct WatchAODRingLabel: View {", to: "struct ShrinkableLine: Layout {")
        XCTAssertTrue(label.contains("ViewThatFits(in: .horizontal)"))
        let oneLine = try XCTUnwrap(label.range(of: "Text(label).lineLimit(1)"))
        let wrapped = try XCTUnwrap(label.range(of: "WatchAODRing.wrappedLabel(label)"))
        XCTAssertLessThan(oneLine.lowerBound, wrapped.lowerBound, "the one-line \"Feeding · Left\" first, then the two-line stack")
        XCTAssertTrue(src.contains(".accessibilityLabel(model.spoken)"), "VoiceOver keeps the model's words")
        XCTAssertFalse(try source("LullWatch/Views/BreastSheet.swift").contains("ViewThatFits"), "one ring view for Now and the sheet: no copy")
    }

    func testOnlyTheSublineAndElapsedLinesLoseTheirPrivacyModifier() throws {
        let src = try source("LullWatch/Views/NowView.swift")
        let header = try section(src, from: "struct BabyHeader: View {", to: nil)
        XCTAssertTrue(header.contains(".privacySensitive()"), "the baby's name stays private")
        let hero = try section(src, from: "struct WatchHero: View {", to: "struct BabyHeader: View {")
        XCTAssertFalse(hero.contains(".privacySensitive()"), "the subline and the elapsed line are fixed strings and times (CISO)")
    }

    /// Review nit: the pill is never drawn wrist down any more, so it has no dimmed state of its own.
    func testThePillHasNoDimmedParameter() throws {
        let src = try source("LullWatch/Views/HoldToConfirmButton.swift")
        XCTAssertFalse(src.contains("let dimmed"))
        XCTAssertFalse(try source("LullWatch/Views/NowView.swift").contains("dimmed: dimmed) { store.perform(action) }"))
    }

    func testTheWristRaiseCrossFadesAndIsInstantUnderReduceMotion() throws {
        XCTAssertEqual(WatchAODRing.crossFade, 0.22)
        XCTAssertEqual(WatchAODRing.haloOpacity, 0.3)
        let src = try source("LullWatch/Views/NowView.swift")
        XCTAssertTrue(src.contains("reduceMotion ? nil : .easeInOut(duration: WatchAODRing.crossFade)"))
    }
}

// MARK: LUL-111: under-8w segmented night ring & countdown parity on Watch

final class Lul111WatchNewbornNightRingTests: XCTestCase {
    var cal: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }()

    override func setUp() {
        Fmt.use24hOverride = false
    }

    override func tearDown() {
        Fmt.use24hOverride = nil
    }

    private func at(day: Int, hour: Int, minute: Int = 0) -> Date {
        cal.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute))!
    }

    private func dayString(daysBefore anchor: Date, offset: Int) -> String {
        let d = cal.date(byAdding: .day, value: -offset, to: cal.startOfDay(for: anchor))!
        let c = cal.dateComponents([.year, .month, .day], from: d)
        return String(format: "%04d-%02d-%02d", c.year!, c.month!, c.day!)
    }

    private func sleep(_ id: String, _ start: Date, _ end: Date?) -> EventDTO {
        EventDTO(id: id, type: EventKind.sleep, start: start, end: end, payload: ["location": "crib"], source: "watch", updatedAt: end ?? start)
    }

    private func nightPlan(bedtimeDay: Int = 11, openSleepID: String = "n-tonight", feedHours: [(day: Int, hour: Int, minute: Int)] = [(12, 1, 30), (12, 4, 30)]) -> PlanDTO {
        let bedStart = at(day: bedtimeDay, hour: 19, minute: 30)
        let bed = PlanRow(id: "bed-\(bedtimeDay)", kind: PlanKind.bedtime,
                          earliest: at(day: bedtimeDay, hour: 19, minute: 15),
                          likely: bedStart,
                          latest: at(day: bedtimeDay, hour: 19, minute: 45),
                          hardLimit: nil, why: nil,
                          gradient: Gradient(cueFrom: at(day: bedtimeDay, hour: 19, minute: 0),
                                             idealDown: bedStart,
                                             mustDownBy: at(day: bedtimeDay, hour: 19, minute: 45),
                                             canWakeFrom: at(day: bedtimeDay + 1, hour: 6, minute: 30),
                                             shouldWakeBy: at(day: bedtimeDay + 1, hour: 6, minute: 50),
                                             mustWakeBy: at(day: bedtimeDay + 1, hour: 7, minute: 0)),
                          sleepEventId: openSleepID, confidence: nil, volumeMl: nil)
        var rows: [PlanRow] = [bed]
        for (idx, fh) in feedHours.enumerated() {
            let likely = at(day: fh.day, hour: fh.hour, minute: fh.minute)
            var row = PlanRow(id: "nf-\(idx + 1)", kind: PlanKind.feed,
                              earliest: likely.addingTimeInterval(-15 * 60),
                              likely: likely,
                              latest: likely.addingTimeInterval(15 * 60),
                              hardLimit: nil, why: nil, gradient: nil,
                              sleepEventId: nil, confidence: nil, volumeMl: nil)
            row.method = "breast"
            rows.append(row)
        }
        var plan = PlanDTO(rows: rows, dayStart: at(day: bedtimeDay, hour: 7, minute: 0), createdAt: bedStart)
        plan.night = NightDTO(sleepEventId: openSleepID, startedAt: bedStart)
        plan.nightKnown = true
        return plan
    }

    @MainActor private func watchStore(baby: BabyDTO, events: [EventDTO], plan: PlanDTO, now: Date) -> WatchStore {
        var snap = Fixture.snapshot(babies: [baby], events: [baby.id: events])
        snap.plans[baby.id] = PlanUpdate(plan: plan)
        snap.timeZone = "UTC"
        return Fixture.store(snapshot: snap, clock: { now })
    }

    @MainActor func testThreeWeeksOldWatchRingShowsSegmentedBandAndNextFeedText() {
        let bedtime = at(day: 11, hour: 19, minute: 30)
        let now = at(day: 11, hour: 23, minute: 0)
        let baby = BabyDTO(id: Fixture.baby1, name: "Milo", birthDate: dayString(daysBefore: bedtime, offset: 21), dueDate: nil, feedingTypes: ["breast"], pronoun: "he", colorIndex: 0)
        let store = watchStore(baby: baby, events: [sleep("n-tonight", bedtime, nil)], plan: nightPlan(), now: now)

        let state = store.nowState(at: now)
        XCTAssertEqual(state.subline, "Next feed ~1:30 AM")
        let ring = WatchAODRing.Model.from(state: state, now: now)
        XCTAssertEqual(ring.subline, "Next feed ~1:30 AM")
        XCTAssertFalse(ring.showsPip, "segmented night band has no solid-progress pip")
        XCTAssertTrue(WatchAODRing.isAllowedSubline("Next feed ~1:30 AM"))
        XCTAssertTrue(WatchAODRing.isAllowedSubline("Next feed ~01:30"))
        XCTAssertFalse(WatchAODRing.isAllowedSubline("Next feed ~soon"))
        XCTAssertFalse(WatchAODRing.isAllowedSubline("Next feed Arden"))

        Fmt.use24hOverride = true
        XCTAssertEqual(store.nowState(at: now).subline, "Next feed ~01:30")
    }

    @MainActor func testTenWeeksAgeSwitchPretermMidNightLockAndNoFeedFallbackOnWatch() {
        let bedtime = at(day: 11, hour: 19, minute: 30)
        let now = at(day: 11, hour: 23, minute: 0)
        let tenWeeks = BabyDTO(id: Fixture.baby1, name: "Milo", birthDate: dayString(daysBefore: bedtime, offset: 70), dueDate: nil, feedingTypes: ["breast"], pronoun: "he", colorIndex: 0)

        // 10w without >=4h stretch -> segmented
        let noLong = watchStore(baby: tenWeeks, events: [sleep("n-tonight", bedtime, nil)], plan: nightPlan(), now: now)
        XCTAssertEqual(noLong.nowState(at: now).subline, "Next feed ~1:30 AM")

        // 10w WITH >=4h stretch in prior 3 nights -> solid block
        let withLong = watchStore(baby: tenWeeks, events: [
            sleep("prior-4h", at(day: 10, hour: 20, minute: 0), at(day: 11, hour: 0, minute: 0)),
            sleep("n-tonight", bedtime, nil),
        ], plan: nightPlan(), now: now)
        let solidState = withLong.nowState(at: now)
        XCTAssertNotEqual(solidState.subline, "Next feed ~1:30 AM")
        XCTAssertTrue(WatchAODRing.Model.from(state: solidState, now: now).showsPip, "solid block keeps normal progress ring")

        // Preterm 12w (6w corrected) -> segmented even with 5h stretch
        let preterm = BabyDTO(id: Fixture.baby1, name: "Milo",
                              birthDate: dayString(daysBefore: bedtime, offset: 84),
                              dueDate: dayString(daysBefore: bedtime, offset: 42),
                              feedingTypes: ["breast"], pronoun: "he", colorIndex: 0)
        let pretermStore = watchStore(baby: preterm, events: [
            sleep("prior-5h", at(day: 10, hour: 20, minute: 0), at(day: 11, hour: 1, minute: 0)),
            sleep("n-tonight", bedtime, nil),
        ], plan: nightPlan(), now: now)
        XCTAssertEqual(pretermStore.nowState(at: now).subline, "Next feed ~1:30 AM")

        // Never flips mid-night: 4h 15m stretch ended tonight -> still segmented at 00:30
        let midNight = at(day: 12, hour: 0, minute: 30)
        let midStore = watchStore(baby: tenWeeks, events: [
            sleep("n-tonight", bedtime, at(day: 11, hour: 23, minute: 45)),
            sleep("n-tonight-2", at(day: 12, hour: 0, minute: 15), nil),
        ], plan: nightPlan(), now: midNight)
        XCTAssertEqual(midStore.nowState(at: midNight).subline, "Next feed ~1:30 AM")

        // No night feed rows -> segmented ring + fallback text
        let young = BabyDTO(id: Fixture.baby1, name: "Milo", birthDate: dayString(daysBefore: bedtime, offset: 21), dueDate: nil, feedingTypes: ["breast"], pronoun: "he", colorIndex: 0)
        let noFeeds = watchStore(baby: young, events: [sleep("n-tonight", bedtime, nil)], plan: nightPlan(feedHours: []), now: now)
        let fallbackState = noFeeds.nowState(at: now)
        XCTAssertFalse(fallbackState.subline?.hasPrefix("Next feed ~") == true)
        XCTAssertFalse(WatchAODRing.Model.from(state: fallbackState, now: now).showsPip)
    }

    @MainActor func testFortyTwoMillimetreWatchLayoutStaysWithinBudget() {
        XCTAssertLessThanOrEqual(NowLayout.totalHeight(screenHeight: 223, compact: true), 223)
        XCTAssertEqual(WatchAODRingView.textBlockSide(diameter: 153, compact: true), (153 - 14) * 0.68, accuracy: 0.001)
    }

    @MainActor func testWatchSegmentedNightBandSeparatesLoggedFilledAndPlannedHollowMarkers() throws {
        let bedtime = at(day: 11, hour: 19, minute: 30)
        let now = at(day: 12, hour: 0, minute: 30)
        let baby = BabyDTO(id: Fixture.baby1, name: "Milo", birthDate: dayString(daysBefore: bedtime, offset: 21), dueDate: nil, feedingTypes: ["breast"], pronoun: "he", colorIndex: 0)
        let loggedFeed = EventDTO(id: "f-1", type: EventKind.breast, start: at(day: 11, hour: 22, minute: 20), end: at(day: 11, hour: 22, minute: 35), payload: ["sides": ["left"]], source: "watch", updatedAt: at(day: 11, hour: 22, minute: 35))
        let events = [
            sleep("n-tonight", bedtime, at(day: 11, hour: 22, minute: 15)),
            loggedFeed,
            sleep("n-2", at(day: 11, hour: 22, minute: 45), nil),
        ]
        let store = watchStore(baby: baby, events: events, plan: nightPlan(), now: now)
        let state = store.nowState(at: now)
        let band = try XCTUnwrap(state.segmentedNightBand)
        XCTAssertEqual(band.sleepStretches.count, 2)
        XCTAssertEqual(band.loggedFeeds.count, 1, "logged night feed draws filled")
        XCTAssertEqual(band.loggedWakes.count, 1, "logged night wake draws filled")
        XCTAssertEqual(band.plannedFeeds.count, 2, "upcoming planned night feeds draw hollow")
        XCTAssertEqual(WatchAODRing.Model.from(state: state, now: now).arc, .segmentedNight(band))
    }

    /// SHOULD-2 regression: pre-bedtime naps ending before or at nightStart must not emit phantom 0.0...0.0 sleep stretches at bedtime.
    @MainActor func testWatchSegmentedNightExcludesPreBedtimeNapEndingAtOrBeforeBedtime() throws {
        let bedtime = at(day: 11, hour: 19, minute: 30)
        let now = at(day: 11, hour: 21, minute: 0)
        let baby = BabyDTO(id: Fixture.baby1, name: "Milo", birthDate: dayString(daysBefore: bedtime, offset: 21), dueDate: nil, feedingTypes: ["breast"], pronoun: "he", colorIndex: 0)
        let events = [
            // Ended 15 min before bedtime (within the -3600s pre-filter window)
            sleep("nap-before-bed", at(day: 11, hour: 18, minute: 35), at(day: 11, hour: 19, minute: 15)),
            // Ended exactly at bedtime
            sleep("nap-at-bed", at(day: 11, hour: 18, minute: 50), bedtime),
            // Real night sleep stretch
            sleep("n-tonight", bedtime, nil),
        ]
        let store = watchStore(baby: baby, events: events, plan: nightPlan(), now: now)
        let state = store.nowState(at: now)
        let band = try XCTUnwrap(state.segmentedNightBand)
        XCTAssertEqual(band.sleepStretches.count, 1, "pre-bedtime naps must not emit phantom 0.0...0.0 stretches")
        XCTAssertEqual(band.sleepStretches[0].lowerBound, 0, accuracy: 1e-9)
        XCTAssertGreaterThan(band.sleepStretches[0].upperBound, 0.1)
        XCTAssertTrue(band.loggedWakes.isEmpty)
    }
}
