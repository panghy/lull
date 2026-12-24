import SwiftData
import SwiftUI
import XCTest
@testable import Lull

/// LUL-84 step 6, batch 6a (the pilots): Home's layout checks, moved from UI tests. The app's own root (RootView, with its tab bar and
/// safe area) is rendered by LayoutHarness in a window of the 17 Pro's size, on the mock data the UI tests launch with (LULL_MOCK=1,
/// LULL_NOW 2026-12-08T14:10, the clock standing still), and each check reads the same frames the UI test read, by the same names.
/// Each prints the frames it measured ("LUL-84 layout:"). Checked against the UI tests' frames on the same simulator before they went
/// (NoMac verifier, iPhone 17 Pro, iOS 27.2, Dec 21): homeScroll, undoCapsule and babyChip the same; dayRing x and width the same, y 0.09 pt.
@MainActor final class HomeLayoutTests: XCTestCase {
    /// Every hosted store's SwiftData container, kept for the whole test process (in memory, small): work a rendered view started may
    /// outlive it and still write to its store, and a write into a released container crashes the host (NoMac verifier, Dec 21).
    static var containers: [ModelContainer] = []
    var harness: LayoutHarness?

    /// The window comes down, and the rendered view is gone, before the next test renders.
    override func tearDown() async throws {
        if let h = harness { await h.close() }
        harness = nil
    }

    /// The app's mock store as `LULL_MOCK=1 LULL_NOW=<now>` builds it (AppEnvironment), with `LULL_BABIES=2` when `babies` is 2 and
    /// `LULL_DECISION=<decision>` ("1", "putdown") when set, pulled.
    func mockStore(now: String = "2026-12-08T14:10", babies: Int = 1, decision: String? = nil, noPronoun: Bool = false) async throws -> AppStore {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd'T'HH:mm"
        f.locale = Locale(identifier: "en_US_POSIX")
        let base = try XCTUnwrap(f.date(from: now))
        let clock: () -> Date = { base }
        let mock = MockAPIClient(clock: clock, decision: decision == "1" || decision == "putdown")
        mock.decisionIsPutDown = decision == "putdown"
        // LULL_BABY=1: a baby with no pronoun yet, so Home asks "Lull says they for now. Which fits?"
        if noPronoun { mock.baby = BabyDTO(id: mock.baby.id, name: "Mika", birthDate: "2026-09-16", dueDate: nil, feedingTypes: ["breast"]) }
        if babies == 2 {
            mock.baby = BabyDTO(id: mock.baby.id, name: "Theo", birthDate: "2026-05-12", dueDate: nil, feedingTypes: ["breast", "formula"], pronoun: "he")
            mock.addBaby(BabyDTO(id: MockAPIClient.secondBabyID, name: "Mia", birthDate: "2026-02-14", dueDate: "2026-03-08",
                                 feedingTypes: ["formula", "solids"], pronoun: "she"), awakeDay: true)
        }
        let c = try LullSchema.container(inMemory: true)
        Self.containers.append(c)
        let session = SessionStore(useKeychain: false)
        session.token = "mock-token"
        let store = AppStore(api: mock, context: c.mainContext, session: session, clock: clock)
        store.prefs = LogPrefs(defaults: try XCTUnwrap(UserDefaults(suiteName: "lull.layout.\(UUID().uuidString)")))
        await store.refresh()
        return store
    }

    /// The app's root on `store`, rendered and settled with `ids` measured: on `device`, starting on `tab` (nil: Home) with `toast`
    /// showing on Home (nil: none).
    /// RootView keeps Home alive behind the other tabs: started on Chat, Home's probes (babyChip, dayRing, ...) may still report, and
    /// babyChip can have two writers (Home's chip and Chat's). A Chat-tab test must not read Home probes or babyChip; gate the probes on
    /// tabActive first if one ever needs to.
    func render(_ store: AppStore, settled ids: [String], device: LayoutHarness.Device = .iPhone17Pro, typeSize: DynamicTypeSize? = nil,
                tab: RootView.Tab? = nil, toast: BabySwitcher.Toast? = nil, hint: RemindersHintModel? = nil,
                file: StaticString = #filePath, line: UInt = #line)
        async throws -> LayoutHarness {
        let root = RootView(store: store) { _, _ in .done }.environment(\.layoutInitialTab, tab).environment(\.layoutInitialBabyToast, toast)
            .environment(\.remindersHint, hint)
        let h = try LayoutHarness(root, device: device, typeSize: typeSize)
        harness = h
        let settled = await h.settle(ids)
        XCTAssertTrue(settled, "the layout settled with \(ids) measured: \(h.frames)", file: file, line: line)
        return h
    }

    // MARK: HomeFitUITests

    /// Was HomeFitUITests.testTheRingIsCentredWhenThereIsNoZoneBar. With no zone bar (14:10 on the mock's day) the leftover space is
    /// split evenly above and below the ring: the page's content starts 6 pt below the scroll area's top and ends `HomeView.fade`
    /// (18 pt) above its bottom, so the ring's box is centred when the gaps differ by exactly that (to 1 pt).
    /// The ring is its box (`dayRing`'s layout frame, every drawn layer sized to it). The UI test read the accessibility frame instead, the
    /// union of the ring's VoiceOver children, and checked it to 30 pt: one child, with no identifier or label, ends 12.67 pt below the
    /// box (NoMac verifier: box 275.33 tall, the child at (20, 222.33, 362, 288.0)).
    func testTheRingIsCentredWhenThereIsNoZoneBar() async throws {
        let store = try await mockStore()
        let h = try await render(store, settled: ["homeScroll", "dayRing"])
        let scroll = h.frame("homeScroll"), ring = h.frame("dayRing")
        let above = ring.minY - scroll.minY, below = scroll.maxY - ring.maxY
        print("LUL-84 layout: testTheRingIsCentredWhenThereIsNoZoneBar homeScroll=\(scroll) dayRing=\(ring) above=\(above) below=\(below)")
        XCTAssertEqual(above - 6, below - HomeView.fade, accuracy: 1, "the ring's box centred in the page: gaps above \(above) and below \(below)")
        XCTAssertGreaterThan(below, 0)
    }

    /// Two renders one after the other in one process: the first Home is gone once its window is down (close() checks), and the second
    /// renders (the NoMac verifier's first crash, Dec 21: the first test's Home kept drawing during the second test).
    func testTwoRendersOneAfterTheOther() async throws {
        let first = try await render(try await mockStore(), settled: ["dayRing"])
        await first.close()
        harness = nil
        let second = try await render(try await mockStore(), settled: ["dayRing", "homeScroll"])
        XCTAssertNotNil(second.frames["dayRing"])
    }

    /// The harness renders the app's pages, not its launch: in the unit-test host the app is not the mock (AppEnvironment.isMock is
    /// false), so RootView's launch work (Live Activities, the manifest, the family, billing, then the push prompt, which writes to the
    /// store) would reach the real services and, ~20 s later, a store the test had finished with (the NoMac verifier's second crash,
    /// Dec 21). Rendered by the harness, RootView only pulls its store, and says so.
    func testTheHarnessRendersThePagesNotTheAppsLaunch() async throws {
        let store = try await mockStore()
        let h = try await render(store, settled: ["dayRing", RootView.harnessLaunchProbe])
        XCTAssertNotNil(h.frames[RootView.harnessLaunchProbe], "RootView skipped the app's launch work under the harness")
        XCTAssertFalse(store.notificationPromptDone, "no push prompt from a rendered page")
    }

    // MARK: UndoCapsuleUITests

    /// Was the layout half of UndoCapsuleUITests.testOnTheIPhoneTheSavedCapsuleSitsRightOfTheChipAndUndoWorks (its Undo is
    /// UndoCapsuleUITests.testOnTheIPhoneTheSavedCapsulesUndoWorks, and FeedUITests.testDiaperIsOneTapWithUndo in the smoke set). "Diaper saved · Undo" is one hugging capsule, 44 pt tall and at most
    /// 360 wide, in the chip's row: right of the chip with a gap, at the row's trailing edge, over nothing under the row.
    func testOnTheIPhoneTheSavedCapsuleSitsRightOfTheChip() async throws {
        let store = try await mockStore(babies: 2)
        store.lastSaved = SavedLine(text: "Diaper saved", eventIDs: ["lul84-layout"], at: store.now)
        let h = try await render(store, settled: ["undoCapsule", "babyChip", "dayRing"])
        let capsule = h.frame("undoCapsule"), chip = h.frame("babyChip"), ring = h.frame("dayRing")
        let width = h.device.size.width
        print("LUL-84 layout: testOnTheIPhoneTheSavedCapsuleSitsRightOfTheChip undoCapsule=\(capsule) babyChip=\(chip) dayRing=\(ring)")
        XCTAssertGreaterThanOrEqual(capsule.height, 43.5, "44 pt tall: \(capsule)")
        XCTAssertLessThanOrEqual(capsule.width, 360.5, "at most 360 wide: \(capsule)")
        XCTAssertLessThan(capsule.width, width - 40, "it hugs, not full width")
        XCTAssertEqual(capsule.midY, chip.midY, accuracy: 4, "in the chip's row")
        XCTAssertGreaterThanOrEqual(capsule.minX, chip.maxX + 7, "right of the chip, with a gap")
        XCTAssertEqual(capsule.maxX, width - 20, accuracy: 2, "at the row's trailing edge")
        XCTAssertGreaterThan(ring.minY, capsule.maxY - 1, "it covers nothing under the row")
    }

    /// Was HomeUITests.testWithoutTheBarTheRingKeepsItsSizeAndTheStatusBoxStaysAboveTheButtons. The status box is the decision banner
    /// (LULL_DECISION=1: the same text at both times; the big buttons are hidden while it asks). At 14:40, 55 minutes before the nap's
    /// ideal 3:35, the zone bar shows; at 14:10, 85 minutes before, it does not, above or below the fold. Without the bar its room is
    /// not kept: the ring is centred in the space there is, so it sits lower or grows (the UI test's comment said so; this checks it), is
    /// never smaller and never higher, and stays centred across the page; the banner stays under it and does not move.
    /// The ring is its box (as in testTheRingIsCentredWhenThereIsNoZoneBar); the UI test read the accessibility frame. "No bar" is no
    /// zoneBar probe: a probe reports any view that is laid out, scrolled into view or not, as Home's page stack is not lazy.
    func testWithoutTheBarTheRingKeepsItsSizeAndTheStatusBoxStays() async throws {
        let near = try await render(try await mockStore(now: "2026-12-08T14:40", decision: "1"), settled: ["dayRing", "zoneBar", "decisionBanner"])
        XCTAssertNil(near.frames["btn.asleep"], "the big buttons are hidden while the decision asks")
        let withBar = near.frame("dayRing"), boxBottom = near.frame("decisionBanner").maxY
        print("LUL-84 layout: testWithoutTheBarTheRingKeepsItsSizeAndTheStatusBoxStays 14:40 dayRing=\(withBar) zoneBar=\(near.frame("zoneBar")) decisionBanner=\(near.frame("decisionBanner"))")
        await near.close()
        harness = nil
        let far = try await render(try await mockStore(decision: "1"), settled: ["dayRing", "decisionBanner"])
        let f = far.frame("dayRing"), box = far.frame("decisionBanner")
        print("LUL-84 layout: testWithoutTheBarTheRingKeepsItsSizeAndTheStatusBoxStays 14:10 dayRing=\(f) decisionBanner=\(box)")
        XCTAssertNil(far.frames["zoneBar"], "no bar, on the page or below the fold")
        XCTAssertEqual(f.midX, withBar.midX, accuracy: 0.5)
        XCTAssertGreaterThanOrEqual(f.width, withBar.width - 0.5, "no smaller without the bar")
        XCTAssertGreaterThanOrEqual(f.minY, withBar.minY - 0.5, "the ring moves down, not up, when the bar goes")
        XCTAssertTrue(f.minY > withBar.minY + 1 || f.width > withBar.width + 1, "the bar's room is used: \(withBar) -> \(f)")
        XCTAssertGreaterThanOrEqual(box.minY, f.maxY, "under the ring, not over it")
        XCTAssertEqual(box.maxY, boxBottom, accuracy: 0.5, "the status box does not move")
    }

    /// Was HomeUITests.testTheCountdownHeadlineIsOneLineAndTheRingDoesNotShrinkForIt. At 14:40 (55 minutes before the nap's ideal 3:35)
    /// the headline is the countdown, one line; at 14:30 (65 minutes) it is the line beyond the hour, "Next nap around 3:35 PM for ~45
    /// minutes.", which LUL-100's "PM" may wrap onto a second line (the card allows two). The status box is `.fixedSize(vertical:)`, so
    /// the ring must not change size for that second line (LUL-84: "the status box never grows and the ring never shrinks for it"):
    /// on the 17 Pro (402) and on the SE (375) the ring at 65 minutes is at its widest (the screen less the side margins) with the two-line headline;
    /// at 55 minutes the zone bar may narrow it (never below 230 pt, never wider than at 65), and on the 17 Pro it costs no width at all.
    /// VoiceOver's sentence, which the UI test read from the label, is the model's: the same call HomeView makes, on the same mock day.
    /// That the label reaches VoiceOver stays a UI test: HomeUITests.testWithinAnHourOfTheNextNapTheCentreCountsDownAndVoiceOverReadsIt.
    func testTheRingKeepsItsSizeWhenTheFarHeadlineWrapsAndTheCountdownIsOneLine() async throws {
        for device in [LayoutHarness.Device.iPhone17Pro, .iPhoneSE] {
            let farStore = try await mockStore(now: "2026-12-08T14:30")
            let far = try await render(farStore, settled: ["dayRing", "headline"], device: device)
            let farRing = far.frame("dayRing"), farHeadline = far.frame("headline"), farBar = far.frames["zoneBar"] != nil
            await far.close()
            harness = nil
            let store = try await mockStore(now: "2026-12-08T14:40")
            let spoken = store.home.headlineLine(now: store.now, calendar: store.calendar, baby: store.ref, plan: store.plan, feeds: store.feedPredictions)?.spoken
            XCTAssertTrue(spoken?.hasPrefix("Next nap in 55 minutes, around 3:35") == true, "VoiceOver reads the sentence: \(spoken ?? "none")")
            let near = try await render(store, settled: ["dayRing", "headline"], device: device)
            let ring = near.frame("dayRing"), headline = near.frame("headline"), nearBar = near.frames["zoneBar"] != nil
            print("LUL-100 ring: \(device.name) 65min dayRing=\(farRing) headline=\(farHeadline) bar=\(farBar) | 55min dayRing=\(ring) headline=\(headline) bar=\(nearBar)")
            XCTAssertLessThan(farHeadline.height, 50, "\(device.name): at most two lines: \(farHeadline.height)")
            XCTAssertLessThan(headline.height, 30, "\(device.name): the countdown is one line")
            // The zone bar comes at the 60-minute mark with the countdown, so the two rings differ for the bar (LUL-84 allowed it:
            // never below 230 pt); the second headline line must cost the ring nothing. At 65 minutes, no bar, a two-line headline,
            // the ring is at its widest: the screen's width less the side margins, so nothing the box needs has shrunk it
            XCTAssertFalse(farBar, "\(device.name): no zone bar at 65 minutes")
            XCTAssertTrue(nearBar, "\(device.name): the bar is there at 55")
            XCTAssertEqual(farRing.width, device.size.width - 40, accuracy: 0.5, "\(device.name): the ring is not smaller for the wrapped headline: \(farRing)")
            XCTAssertGreaterThanOrEqual(ring.width, 230 - 0.5, "\(device.name): only the bar may shrink it, never below 230 pt: \(ring)")
            XCTAssertLessThanOrEqual(ring.width, farRing.width + 0.5, "\(device.name): and never larger at 55 than at 65")
            if device.size.width > 390 { XCTAssertEqual(ring.width, farRing.width, accuracy: 0.5, "\(device.name): on the 17 Pro the bar costs the ring no width") }
            await near.close()
            harness = nil
        }
    }

    /// Was the iPhone run of MarginAuditUITests.testHomeAndChatStartClearOfTheStatusBarAtOneSideMargin (LUL-2; its iPad run stays a UI
    /// test). On the phone Home's chip and Chat's "Ask Lull" start at least 12 pt below the safe area's top (the UI test's debug probe;
    /// here the rendered view's safe area) and 24 pt from the screen's edge, at one side margin: the chip, the big buttons and Chat's
    /// title share one left edge (+-1). The 2-baby mock, as the UI test launched it.
    func testOnThePhoneHomeAndChatStartClearOfTheStatusBarAtOneSideMargin() async throws {
        let home = try await render(try await mockStore(babies: 2), settled: ["babyChip", "btn.asleep"])
        let safeTop = home.safeArea.top, chip = home.frame("babyChip"), buttons = home.frame("btn.asleep")
        await home.close()
        harness = nil
        let chat = try await render(try await mockStore(babies: 2), settled: ["chatTitle"], tab: .chat)
        let title = chat.frame("chatTitle")
        print("LUL-84 layout: testOnThePhoneHomeAndChatStartClearOfTheStatusBarAtOneSideMargin safeTop=\(safeTop) babyChip=\(chip) btn.asleep=\(buttons) chatTitle=\(title)")
        XCTAssertGreaterThan(safeTop, 0, "the phone's safe area")
        XCTAssertGreaterThanOrEqual(chip.minY - safeTop, 11.5, "the chip clears the status bar: \(chip) vs \(safeTop)")
        XCTAssertGreaterThanOrEqual(chip.minY, 23.5, "and the screen's edge")
        XCTAssertEqual(buttons.minX, chip.minX, accuracy: 1, "the status card and buttons start where the chip does")
        XCTAssertGreaterThanOrEqual(title.minY - safeTop, 11.5, "Ask Lull clears the status bar: \(title)")
        XCTAssertEqual(title.minX, chip.minX, accuracy: 1, "the same side margin as Home's chip")
    }

    /// Was the layout of UndoCapsuleUITests.testTheBabyToastIsTheSameCapsuleInTheSamePlace (its Undo, tapped, stays a UI test:
    /// testTheBabyToastsUndoSwitchesBack; BabySwitchTests pins Toast.undo). "Now showing Mia · Undo" is the saved line's capsule: 44 pt,
    /// at most 360, hugging. On the 17 Pro it fits beside the chip ("Mia"): in its row, right of it with a gap, over nothing under the
    /// row. On the SE (375) the chip and the toast are too wide together: just below the chip row, centred, Undo in the window. The UI
    /// test took whichever branch its phone gave (the gate's 17 Pro: beside); here each phone must give its own.
    func testTheBabyToastIsTheSameCapsuleInTheSamePlace() async throws {
        for device in [LayoutHarness.Device.iPhone17Pro, .iPhoneSE] {
            let store = try await mockStore(babies: 2)
            let toast = try XCTUnwrap(BabySwitcher.switchTo(MockAPIClient.secondBabyID, store: store), "Theo to Mia")
            XCTAssertEqual(toast.text, "Now showing Mia")
            let h = try await render(store, settled: ["undoCapsule", "babyChip", "babyToastUndo", "dayRing"], device: device, toast: toast)
            let capsule = h.frame("undoCapsule"), chip = h.frame("babyChip"), ring = h.frame("dayRing"), undo = h.frame("babyToastUndo")
            let window = CGRect(origin: .zero, size: device.size)
            print("LUL-84 layout: testTheBabyToastIsTheSameCapsuleInTheSamePlace \(device.name) undoCapsule=\(capsule) babyChip=\(chip) dayRing=\(ring) babyToastUndo=\(undo)")
            XCTAssertGreaterThanOrEqual(capsule.height, 43.5, "\(device.name): 44 pt tall: \(capsule)")
            XCTAssertLessThanOrEqual(capsule.width, 360.5, "\(device.name): at most 360 wide: \(capsule)")
            XCTAssertLessThan(capsule.width, window.width - 40, "\(device.name): it hugs, not full width")
            if device.size.width >= 400 {
                XCTAssertEqual(capsule.midY, chip.midY, accuracy: 4, "\(device.name): in the chip's row, not rising from the bottom")
                XCTAssertGreaterThanOrEqual(capsule.minX, chip.maxX + 7, "\(device.name): right of the chip")
                XCTAssertGreaterThan(ring.minY, capsule.maxY - 1, "\(device.name): beside the chip it covers nothing under the row")
            } else {
                XCTAssertGreaterThanOrEqual(capsule.minY, chip.maxY, "\(device.name): below the chip row: \(capsule) \(chip)")
                XCTAssertLessThan(capsule.minY, chip.maxY + 20, "\(device.name): just below the chip row, not rising from the bottom")
                XCTAssertEqual(capsule.midX, window.midX, accuracy: 2, "\(device.name): centred")
                XCTAssertTrue(window.contains(undo) && capsule.insetBy(dx: -0.5, dy: -0.5).contains(undo), "\(device.name): Undo takes taps where it floats")
            }
            await h.close()
            harness = nil
        }
    }

    /// Was HomeUITests.testWithATallBannerTheRingsTimesShowAndAScrolledZoneBarHasNoTimeLeft. P&D decided (Dec 21) that the zone bar is
    /// pinned on every phone; the UI test's SE branch (the bar scrolled under the ring, no time left) never ran in the gate, and the app
    /// pins it there too. So, with a two-line banner (LULL_DECISION=putdown at 14:35) on the 17 Pro and the SE: the bar sits whole
    /// between the ring and the banner, overlapping neither; "opens in" (zoneLeft) is whole, inside the bar and the window; nothing is
    /// half-faded (the bar is below the ring's scroll area, whose foot fades); and the ring's side (its box's width, HomeFit's measure)
    /// is at least 240 (P&D's floor here; HomeFit's own is 230).
    func testWithATallBannerTheZoneBarIsPinnedBetweenTheRingAndTheBanner() async throws {
        for device in [LayoutHarness.Device.iPhone17Pro, .iPhoneSE] {
            let store = try await mockStore(now: "2026-12-08T14:35", decision: "putdown")
            let h = try await render(store, settled: ["decisionBanner", "dayRing", "zoneBar", "homeScroll"], device: device)
            let ring = h.frame("dayRing"), banner = h.frame("decisionBanner"), bar = h.frame("zoneBar")
            let scroll = h.frame("homeScroll"), left = h.frames["zoneLeft"]
            let window = CGRect(origin: .zero, size: device.size)
            print("LUL-84 layout: testWithATallBannerTheZoneBarIsPinnedBetweenTheRingAndTheBanner \(device.name) dayRing=\(ring) homeScroll=\(scroll) zoneBar=\(bar) zoneLeft=\(left.map { "\($0)" } ?? "none") decisionBanner=\(banner)")
            XCTAssertLessThanOrEqual(ring.maxY, bar.minY + 0.5, "\(device.name): the bar under the ring, not over it: \(ring) \(bar)")
            XCTAssertLessThanOrEqual(bar.maxY, banner.minY + 0.5, "\(device.name): the bar above the banner, not over it: \(bar) \(banner)")
            XCTAssertGreaterThanOrEqual(bar.minY, scroll.maxY - 0.5, "\(device.name): pinned, below the ring's scroll and its fade: \(bar) \(scroll)")
            if let left {
                XCTAssertTrue(bar.insetBy(dx: -0.5, dy: -0.5).contains(left) && window.contains(left), "\(device.name): \"opens in\" whole, in the bar: \(left) \(bar)")
            } else {
                XCTFail("\(device.name): the pinned bar says the time left (\"opens in\")")
            }
            XCTAssertGreaterThanOrEqual(ring.width, 240 - 0.5, "\(device.name): the ring's side at least 240: \(ring)")
            await h.close()
            harness = nil
        }
    }

    /// Was UndoCapsuleUITests.testAtALargeTextSizeItDropsBelowTheChipRowCentred. At a large text size (AX-L, the UI test's
    /// UICTContentSizeCategoryAccessibilityL, .accessibility2) "Diaper saved · Undo" does not fit beside the chip: it floats just below the chip row,
    /// centred, at most 360 wide, and Home does not move for it (the ring's top and height as before it showed). Undo is in the window,
    /// inside its capsule. The same Home before and after the save, as the UI test measured one running app. That Undo takes taps there
    /// (nothing drawn over it: the header's zIndex) frames cannot show: UndoCapsuleUITests.testTheBabyToastsUndoSwitchesBack checks it
    /// at AX-L, where its capsule floats below the chip row the same way.
    func testAtALargeTextSizeTheCapsuleDropsBelowTheChipRowCentred() async throws {
        let store = try await mockStore(babies: 2)
        let h = try await render(store, settled: ["dayRing", "babyChip"], typeSize: .accessibility2)
        let before = h.frame("dayRing")
        store.lastSaved = SavedLine(text: "Diaper saved", eventIDs: ["lul84-layout"], at: store.now)
        let shown = await h.settle(["undoCapsule", "undo"])
        XCTAssertTrue(shown, "the capsule showed: \(h.frames.keys.sorted())")
        let ring = h.frame("dayRing"), capsule = h.frame("undoCapsule"), chip = h.frame("babyChip"), undo = h.frame("undo")
        let window = CGRect(origin: .zero, size: h.device.size)
        print("LUL-84 layout: testAtALargeTextSizeTheCapsuleDropsBelowTheChipRowCentred before=\(before) dayRing=\(ring) undoCapsule=\(capsule) babyChip=\(chip) undo=\(undo)")
        XCTAssertEqual(ring.minY, before.minY, accuracy: 0.5, "the capsule floats below the chip: Home does not move for it")
        XCTAssertEqual(ring.height, before.height, accuracy: 0.5)
        XCTAssertGreaterThanOrEqual(capsule.minY, chip.maxY, "below the chip row: \(capsule) \(chip)")
        XCTAssertEqual(capsule.midX, window.midX, accuracy: 2, "centred")
        XCTAssertLessThanOrEqual(capsule.width, 360.5)
        XCTAssertTrue(window.contains(undo) && capsule.insetBy(dx: -0.5, dy: -0.5).contains(undo), "Undo in the window, in its capsule: \(undo) in \(capsule)")
    }

    // MARK: LUL-110 (r2): the unlogged-sleep line

    /// The line on its own, in Home's margins (20 pt), at the default and the largest text size, on the 17 Pro and the SE.
    /// The whole line is the hit target: at least 44 pt tall and as wide as the page's content. The chevron is inside the line's text
    /// (a Text with an image), so the harness cannot frame it: it sits on the line's last row exactly when the line is no taller than the
    /// same sentence without the chevron plus nothing (the word joiner keeps "Log a nap" and the chevron together).
    func testTheUnloggedSleepLineIsAFullWidthHitTargetOf44() async throws {
        for size in [DynamicTypeSize?.none, .accessibility5] {
            for device in [LayoutHarness.Device.iPhone17Pro, .iPhoneSE] {
                let n = PlanNotice.unloggedSleep(since: Date(timeIntervalSince1970: 1_800_000_000))
                let view = UnloggedSleepLine(notice: n, calendar: .current, now: Date(timeIntervalSince1970: 1_800_000_000 + 3600)).padding(.horizontal, 20)
                let control = Text(n.text(calendar: .current, now: Date(timeIntervalSince1970: 1_800_000_000 + 3600))).font(Theme.ui(13)).fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 20).layoutProbe("control")
                let h = try LayoutHarness(VStack(spacing: 0) { view; control }, device: device, typeSize: size)
                harness = h
                let at = "\(device.name), \(size.map { "\($0)" } ?? "default size")"
                let settled = await h.settle(["unloggedSleepLine", "unloggedSleepText", "control"])
                XCTAssertTrue(settled, "\(at): measured: \(h.frames.keys.sorted())")
                let line = h.frame("unloggedSleepLine"), plain = h.frame("control")
                print("LUL-84 layout: testTheUnloggedSleepLineIsAFullWidthHitTargetOf44 \(at) line=\(line) withoutChevron=\(plain)")
                XCTAssertGreaterThanOrEqual(line.height, 43.5, "\(at): 44 pt tall: \(line)")
                XCTAssertEqual(line.width, device.size.width - 40, accuracy: 0.5, "\(at): the full width of the content: \(line)")
                XCTAssertEqual(line.minX, 20, accuracy: 0.5, "\(at)")
                let text = h.frame("unloggedSleepText")
                XCTAssertLessThanOrEqual(text.height, plain.height + 0.5, "\(at): the chevron adds no row of its own: \(text) vs \(plain)")
                XCTAssertGreaterThanOrEqual(text.height, plain.height - 0.5, "\(at)")
                await h.close()
                harness = nil
            }
        }
    }

    /// P&D r3: the label and hint sit on the Button itself; `.accessibilityElement(children: .ignore)` no longer stands in for it. (SwiftUI builds
    /// its accessibility tree only while an assistive technology runs, so a unit test cannot walk it: the words are checked on the model
    /// (Lul110UnloggedSleepTests), where they are attached on the view here, and the UI test reads the live button's label and traits.)
    func testTheLabelAndHintAreOnTheButtonItself() throws {
        let src = try String(contentsOfFile: Self.sourceRoot + "Lull/Home/PlanNotice.swift", encoding: .utf8)
        let lo = try XCTUnwrap(src.range(of: "struct UnloggedSleepLine"))
        let view = String(src[lo.lowerBound...])
        XCTAssertFalse(view.contains(".accessibilityElement("), "no element wrapper replacing the button")
        let button = try XCTUnwrap(view.range(of: "Button {")), end = try XCTUnwrap(view.range(of: ".layoutProbe(\"unloggedSleepLine\")"))
        let chain = String(view[button.lowerBound..<end.upperBound])
        for needle in [".accessibilityLabel(notice.accessibilityLabel(", ".accessibilityHint(notice.accessibilityHint", ".accessibilityIdentifier(\"unloggedSleepLine\")"] {
            XCTAssertTrue(chain.contains(needle), needle)
        }
    }
    private static let sourceRoot: String = {
        var u = URL(fileURLWithPath: #filePath); u.deleteLastPathComponent(); u.deleteLastPathComponent()
        return u.path + "/"
    }()

    // MARK: HomeUITests (LUL-71)

    /// Was HomeUITests.testTheEarlierTodaySummarySitsUnderItsHeadingOnEveryWidth, on the real page: Home's feed page (HomeFeedPage, the
    /// same view HomeView shows) with the mock day the UI test launched with (LULL_MOCK=1, LULL_NOW 14:10). The day's summary is there,
    /// under its heading, at its left, clear of it: on the 17 Pro Max (440, where LUL-71 showed) and the 17 Pro, at the default and the
    /// largest text size.
    func testOnTheRealFeedPageTheEarlierTodaySummarySitsUnderItsHeading() async throws {
        for size in [DynamicTypeSize?.none, .accessibility5] {
            for device in [LayoutHarness.Device.iPhone17ProMax, .iPhone17Pro] {
                let store = try await mockStore()
                let h = try LayoutHarness(HomeFeedPage(store: store), device: device, typeSize: size)
                harness = h
                let settled = await h.settle(["timeline.heading.earlier", "timeline.summary"])
                let at = "\(device.name), \(size.map { "\($0)" } ?? "default size")"
                XCTAssertTrue(settled, "\(at): the day's summary and its heading on the page: \(h.frames.keys.sorted())")
                let heading = h.frame("timeline.heading.earlier"), line = h.frame("timeline.summary")
                print("LUL-84 layout: testOnTheRealFeedPageTheEarlierTodaySummarySitsUnderItsHeading \(at) safe=\(h.safeArea) heading=\(heading) summary=\(line)")
                XCTAssertGreaterThan(line.height, 0, "\(at): the day's summary")
                XCTAssertGreaterThanOrEqual(line.minY, heading.maxY - 1, "\(at): under the heading: \(heading) \(line)")
                XCTAssertEqual(line.minX, heading.minX, accuracy: 2, "\(at): at the heading's left: \(heading) \(line)")
                XCTAssertLessThan(line.intersection(heading).height, 0.5, "\(at): clear of the heading: \(heading) \(line)")
                XCTAssertLessThanOrEqual(line.maxX, device.size.width - 20 + 0.5, "\(at): inside the page's margin: \(line)")
                await h.close()
                harness = nil
            }
        }
    }

    /// LUL-150: HomeFeedPage's top inset clears the compact daytime sun disc so the first section header and its summary
    /// (free-tier "Earlier today", or paid "Coming up") never cross the ambient sun in the upper-right sky.
    func testFeedPageTopInsetClearsCompactDaytimeSunDisc() async throws {
        XCTAssertGreaterThan(HomeFeedPage.topInset, HomeView.fade, "LUL-150: HomeFeedPage.topInset must exceed HomeView.fade")
        for device in [LayoutHarness.Device.iPhone17Pro, .iPhone17ProMax, .iPhoneSE] {
            let sky = AmbientSkyMetrics(size: device.size, layoutMode: .compact, safeTop: Double(device.safeArea.top))
            let sun = AmbientOrbPlacement.sun(AmbientState.dayAwake.scene, sky)
            // AmbientPainter.drawSun shifts the sun vertically by +5 * cos(w) (+5 pt in still/screenshot phase w = 0).
            let sunDiscBottom = sun.y + 5 + AmbientOrbPlacement.sunRadius
            let topBarMinBottom = Double(device.safeArea.top + EdgeMargins.top(safeTop: device.safeArea.top, mode: .compact) + 40)
            XCTAssertGreaterThan(
                topBarMinBottom + Double(HomeFeedPage.topInset),
                sunDiscBottom,
                "\(device.name): topBarMinBottom (\(topBarMinBottom)) + HomeFeedPage.topInset (\(HomeFeedPage.topInset)) must clear still-phase daytime sun disc bottom (\(sunDiscBottom))"
            )
        }
        for device in [LayoutHarness.Device.iPhone17Pro, .iPhone17ProMax] {
            let store = try await mockStore()
            let h = try LayoutHarness(HomeFeedPage(store: store), device: device)
            harness = h
            let settled = await h.settle(["timeline.heading.now", "timeline.heading.comingUp", "timeline.heading.earlier"])
            XCTAssertTrue(settled, "\(device.name): timeline headings settled: \(h.frames.keys.sorted())")
            let firstTop = min(h.frame("timeline.heading.now").minY, min(h.frame("timeline.heading.comingUp").minY, h.frame("timeline.heading.earlier").minY))
            XCTAssertGreaterThanOrEqual(
                firstTop - h.safeArea.top,
                HomeFeedPage.topInset - 1,
                "\(device.name): first section heading (\(firstTop)) must start at least HomeFeedPage.topInset (\(HomeFeedPage.topInset)) below safeArea.top (\(h.safeArea.top))"
            )
            await h.close()
            harness = nil
        }
    }

    /// LUL-150 (P&D Must-Fix #2): in Home's compact pager (`pinned == false`), StatsView's top scroll inset matches `HomeFeedPage.topInset`
    /// so the `Day / Week / Month` segmented control clears the compact daytime sun disc (including `+5 pt` still-phase offset),
    /// while beside the rail (`pinned == true`, plain backdrop) it keeps its 12 pt scroll inset.
    func testStatsCompactScrollTopInsetClearsDaytimeSunDisc() async throws {
        XCTAssertEqual(StatsLayout.scrollTopInset(pinned: false), HomeFeedPage.topInset)
        XCTAssertEqual(StatsLayout.scrollTopInset(pinned: true), 12)
        for device in [LayoutHarness.Device.iPhone17Pro, .iPhone17ProMax, .iPhoneSE] {
            let sky = AmbientSkyMetrics(size: device.size, layoutMode: .compact, safeTop: Double(device.safeArea.top))
            let sun = AmbientOrbPlacement.sun(AmbientState.dayAwake.scene, sky)
            // AmbientPainter.drawSun shifts the sun vertically by +5 * cos(w) (+5 pt in still/screenshot phase w = 0).
            let sunDiscBottom = sun.y + 5 + AmbientOrbPlacement.sunRadius
            let topBarMinBottom = Double(device.safeArea.top + EdgeMargins.top(safeTop: device.safeArea.top, mode: .compact) + 40)
            XCTAssertGreaterThan(
                topBarMinBottom + Double(StatsLayout.scrollTopInset(pinned: false)),
                sunDiscBottom,
                "\(device.name): topBarMinBottom (\(topBarMinBottom)) + StatsLayout.scrollTopInset(pinned: false) must clear still-phase daytime sun disc bottom (\(sunDiscBottom))"
            )
        }
        for device in [LayoutHarness.Device.iPhone17Pro, .iPhone17ProMax] {
            let store = try await mockStore()
            let h = try LayoutHarness(StatsView(store: store), device: device)
            harness = h
            let settled = await h.settle(["stats.rangePicker"])
            XCTAssertTrue(settled, "\(device.name): stats.rangePicker settled: \(h.frames.keys.sorted())")
            let picker = h.frame("stats.rangePicker")
            XCTAssertGreaterThanOrEqual(
                picker.minY - h.safeArea.top,
                StatsLayout.scrollTopInset(pinned: false) - 1,
                "\(device.name): Stats rangePicker (\(picker.minY)) must start at least StatsLayout.scrollTopInset(pinned: false) (\(StatsLayout.scrollTopInset(pinned: false))) below safeArea.top (\(h.safeArea.top))"
            )
            await h.close()
            harness = nil
        }
    }

    /// LUL-71, the header alone, with set summaries (the real page's is the mock day's): the summary on its own line under the heading
    /// on every width, even a short one that would fit beside it. The page is 20 pt in from each side, the header 6 pt more (HomeView,
    /// TodayTimelineView). At the largest text size too (P&D, when the UI test's design shot went): the summary whole (as tall as its
    /// text needs at that width, so no line is cut) and clear of the heading. TodayTimelineTests checks its height on more widths.
    func testTheEarlierTodaySummarySitsUnderItsHeadingOnEveryWidth() async throws {
        for size in [DynamicTypeSize?.none, .accessibility5] {
            for summary in ["230 ml taken · breast 16 min · 3 diapers", "3 diapers"] {
                let section = TodayTimeline.Section(id: .earlier, title: "Earlier today", summary: summary, entries: [])
                for device in [LayoutHarness.Device.iPhone17ProMax, .iPhone17Pro] {
                    let width = device.size.width - 52
                    let header = TimelineSectionHeader(section: section) { EmptyView() }
                        .padding(.horizontal, 6).padding(.horizontal, 20)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    let h = try LayoutHarness(header, device: device, typeSize: size)
                    harness = h
                    let settled = await h.settle(["timeline.heading.earlier", "timeline.summary"])
                    let at = "\(device.name), \(size.map { "\($0)" } ?? "default size"), \"\(summary)\""
                    XCTAssertTrue(settled, "\(at): settled \(h.frames)")
                    let heading = h.frame("timeline.heading.earlier"), line = h.frame("timeline.summary")
                    print("LUL-84 layout: testTheEarlierTodaySummarySitsUnderItsHeadingOnEveryWidth \(at) heading=\(heading) summary=\(line)")
                    XCTAssertGreaterThanOrEqual(line.minY, heading.maxY - 1, "\(at): under the heading: \(heading) \(line)")
                    XCTAssertEqual(line.minX, heading.minX, accuracy: 2, "\(at): at the heading's left: \(heading) \(line)")
                    XCTAssertLessThan(line.intersection(heading).height, 0.5, "\(at): clear of the heading: \(heading) \(line)")
                    if let size {
                        let needs = summaryHeight(summary, width: width, size: size)
                        XCTAssertGreaterThanOrEqual(line.height, needs - 1, "\(at): the whole summary, \(needs) pt of text: \(line)")
                        XCTAssertLessThanOrEqual(line.width, width + 0.5, "\(at): inside the page: \(line)")
                    }
                    await h.close()
                    harness = nil
                }
            }
        }
    }

    /// The height the summary's text needs, uncut, at `width` and `size` (the header's own text and font, laid out on its own).
    func summaryHeight(_ summary: String, width: CGFloat, size: DynamicTypeSize) -> CGFloat {
        let text = Text(TimelineSectionHeader<EmptyView>.summaryLine(summary, accessibilitySize: size.isAccessibilitySize)).font(Theme.ui(13))
            .environment(\.dynamicTypeSize, size)
        return UIHostingController(rootView: text).sizeThatFits(in: CGSize(width: width, height: .greatestFiniteMagnitude)).height
    }

    // MARK: Where the harness starts (6b)

    /// The hosted RootView can start on another tab (`\.layoutInitialTab`, debug builds, set only here): Chat, with its title on screen.
    func testTheHarnessCanStartOnTheChatTab() async throws {
        let store = try await mockStore(babies: 2)
        let h = try await render(store, settled: ["chatTitle"], tab: .chat)
        let title = h.frame("chatTitle")
        XCTAssertTrue(title.minX >= 0 && title.maxX <= h.device.size.width && title.minY >= 0, "Chat's title on screen: \(title)")
    }

    /// Home can start with the baby toast showing (`\.layoutInitialBabyToast`, debug builds, set only here), as if Mia had just been
    /// chosen: the capsule is measured, and the chip shows Mia.
    func testTheHarnessCanStartWithTheBabyToastShowing() async throws {
        let store = try await mockStore(babies: 2)
        let toast = try XCTUnwrap(BabySwitcher.switchTo(MockAPIClient.secondBabyID, store: store), "Theo to Mia")
        XCTAssertEqual(toast.text, "Now showing Mia")
        let h = try await render(store, settled: ["undoCapsule", "babyChip"], toast: toast)
        XCTAssertGreaterThan(h.frame("undoCapsule").height, 0)
        XCTAssertEqual(store.currentBabyID, MockAPIClient.secondBabyID)
    }

    /// The SE in the harness: Home renders in its 375 x 667 window with the SE's safe area (20 pt at the top, none at the bottom), not
    /// the host 17 Pro's.
    func testHomeRendersOnTheSE() async throws {
        let h = try await render(try await mockStore(), settled: ["dayRing", "babyChip"], device: .iPhoneSE)
        let safe = h.safeArea
        XCTAssertEqual(safe.top, 20, accuracy: 0.5, "the SE's status bar: \(safe)")
        XCTAssertEqual(safe.bottom, 0, accuracy: 0.5, "no home indicator: \(safe)")
        XCTAssertEqual(h.viewSize, CGSize(width: 375, height: 667))
        let chip = h.frame("babyChip"), ring = h.frame("dayRing")
        print("LUL-84 layout: testHomeRendersOnTheSE window=\(h.window.frame) view=\(h.viewSize) safe=\(safe) babyChip=\(chip) dayRing=\(ring)")
        // the chip starts a margin below the SE's status bar (20 + 12), not the host's island (62 + 12 = 74, NoMac's first run)
        XCTAssertGreaterThanOrEqual(chip.minY, 20, "below the status bar: \(chip)")
        XCTAssertLessThanOrEqual(chip.minY, 20 + 40, "under the SE's status bar, not the host's island: \(chip)")
        XCTAssertLessThanOrEqual(ring.maxX, 375, "in the 375 pt window: \(ring)")
    }

    /// A view laid out again under the same probe name is a new instance; SwiftUI may deliver the old one's "gone" after the new one's
    /// first frame (NoMac, Dec 21: the SE's pinned zone bar and banner were forgotten that way). The new frame stays; a "gone" from the
    /// instance that reported last forgets it; a frame from an instance that has gone is ignored (the 6b review's hardening).
    func testAnOldInstancesGoneDoesNotForgetANewOnesFrame() throws {
        let h = try LayoutHarness(EmptyView())
        harness = h
        let old = UUID(), new = UUID(), frame = CGRect(x: 20, y: 300, width: 335, height: 66)
        h.record("zoneBar", CGRect(x: 20, y: 280, width: 335, height: 66), old)
        h.record("zoneBar", frame, new)
        h.record("zoneBar", .null, old)
        XCTAssertEqual(h.frames["zoneBar"], frame, "the old instance's gone, after the new one's frame, forgets nothing")
        // a late frame from an instance that has already gone (its last layout pass delivered after its onDisappear) is ignored
        h.record("zoneBar", CGRect(x: 20, y: 280, width: 335, height: 66), old)
        XCTAssertEqual(h.frames["zoneBar"], frame, "a frame from an instance that has gone does not replace the new one's")
        h.record("zoneBar", .null, new)
        XCTAssertNil(h.frames["zoneBar"], "the last reporter's gone forgets the frame")
    }

    // MARK: LUL-108 r2: the reminders hint under the ring

    /// A phone with notifications off, the hint's model on the mock clock (14:10 on the mock's day: a limit is within three hours).
    func hintModel() async -> RemindersHintModel {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd'T'HH:mm"; f.locale = Locale(identifier: "en_US_POSIX")
        let base = f.date(from: "2026-12-08T14:10")!
        let m = RemindersHintModel(defaults: UserDefaults(suiteName: "lull.layout.hint.\(UUID().uuidString)")!, clock: { base },
                                   authStatus: { .denied }, requestPermission: { false }, registerForPush: {}, openSettings: {})
        await m.refresh()
        return m
    }
    /// The ring with no hint, then with the hint model on, on `device`: (ring without, ring with, the hint's probe that reported).
    func ringWithAndWithoutHint(device: LayoutHarness.Device, typeSize: DynamicTypeSize? = nil, babyWithoutPronoun: Bool = false,
                                file: StaticString = #filePath, line: UInt = #line) async throws -> (CGRect, CGRect, String?, LayoutHarness) {
        let store = try await mockStore(noPronoun: babyWithoutPronoun)
        if babyWithoutPronoun { XCTAssertTrue(store.shouldAskPronoun) }
        let plain = try await render(store, settled: ["dayRing", "homeScroll"], device: device, typeSize: typeSize, file: file, line: line)
        let without = plain.frame("dayRing", file: file, line: line)
        await plain.close(); harness = nil
        let m = await hintModel()
        let shown = try await render(store, settled: ["dayRing", "homeScroll"], device: device, typeSize: typeSize, hint: m, file: file, line: line)
        let probe = ["remindersHint.full", "remindersHint.compact"].first { shown.frames[$0] != nil }
        print("LUL-108 layout: \(device.name) frames \(shown.frames.filter { $0.key != LayoutHarness.safeAreaProbe }.sorted { $0.key < $1.key })")
        return (without, shown.frame("dayRing", file: file, line: line), probe, shown)
    }
    func assertRingUnmoved(_ a: CGRect, _ b: CGRect, _ what: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(a.minX, b.minX, accuracy: 0.5, "\(what): x", file: file, line: line)
        XCTAssertEqual(a.minY, b.minY, accuracy: 0.5, "\(what): y", file: file, line: line)
        XCTAssertEqual(a.width, b.width, accuracy: 0.5, "\(what): width", file: file, line: line)
        XCTAssertEqual(a.height, b.height, accuracy: 0.5, "\(what): height", file: file, line: line)
    }

    /// P&D (N1): the form follows the horizontal size class, never the room or the device. A phone-width page 1100 pt tall (more room than
    /// any iPhone has) still gets the one line, which sits directly under the ring.
    func testAPhoneWithRoomToSpareStillGetsTheOneLine() async throws {
        let tall = LayoutHarness.Device(name: "tall phone", size: CGSize(width: 402, height: 1100), safeArea: LayoutHarness.Device.iPhone17Pro.safeArea)
        let (without, with, probe, h) = try await ringWithAndWithoutHint(device: tall)
        XCTAssertEqual(probe, "remindersHint.compact", "compact width: the one line, whatever the room")
        assertRingUnmoved(without, with, "a tall phone with the one line")
        if let p = probe, let f = h.frames[p] { XCTAssertEqual(f.minY, with.maxY + RemindersHint.gapBelowRing, accuracy: 0.5, "directly under the ring") }
    }
    /// The hint card alone, at a horizontal size class and text size: which form drew.
    func formDrawn(_ sizeClass: UserInterfaceSizeClass, typeSize: DynamicTypeSize?) async throws -> String? {
        let store = try await mockStore()
        await store.refresh(showPlanning: true)
        let m = await hintModel()
        let card = RemindersHintCard(store: store, hint: m).environment(\.horizontalSizeClass, sizeClass).frame(width: 700)
        let h = try LayoutHarness(card, device: .iPadPro13, typeSize: typeSize)
        harness = h
        _ = await h.settle([])
        for _ in 0..<40 where h.frames["remindersHint.full"] == nil && h.frames["remindersHint.compact"] == nil { try await Task.sleep(for: .milliseconds(50)) }
        return ["remindersHint.full", "remindersHint.compact"].first { h.frames[$0] != nil }
    }
    func testRegularWidthGetsTheFullCardAtDefaultAndAX5() async throws {
        for size in [nil, DynamicTypeSize.accessibility5] as [DynamicTypeSize?] {
            let drawn = try await formDrawn(.regular, typeSize: size)
            XCTAssertEqual(drawn, "remindersHint.full", "regular width, \(String(describing: size)): the card, not changed by the text size")
            await harness?.close(); harness = nil
        }
    }
    func testCompactWidthGetsTheOneLineAtDefaultAndAX5() async throws {
        for size in [nil, DynamicTypeSize.accessibility5] as [DynamicTypeSize?] {
            let drawn = try await formDrawn(.compact, typeSize: size)
            XCTAssertEqual(drawn, "remindersHint.compact", "compact width, \(String(describing: size)): the line, even with all this room")
            await harness?.close(); harness = nil
        }
    }
    func testTheHintOn17ProDefaultIsOneLineAndKeepsTheRing() async throws {
        let (without, with, probe, h) = try await ringWithAndWithoutHint(device: .iPhone17Pro)
        print("LUL-108 layout: 17 Pro default ring without=\(without) with=\(with) hint=\(probe ?? "none") \(probe.flatMap { h.frames[$0] }.map { "\($0)" } ?? "")")
        XCTAssertEqual(probe, "remindersHint.compact", "86.6 pt under the ring: not room for the 132 pt card")
        assertRingUnmoved(without, with, "17 Pro with the compact hint")
        if let p = probe, let f = h.frames[p] { XCTAssertEqual(f.minY, with.maxY + RemindersHint.gapBelowRing, accuracy: 0.5, "directly under the ring") }
    }
    func testTheCompactHintOnTheSEKeepsTheRing() async throws {
        let (without, with, probe, h) = try await ringWithAndWithoutHint(device: .iPhoneSE)
        print("LUL-108 layout: SE default ring without=\(without) with=\(with) hint=\(probe ?? "none") \(probe.flatMap { h.frames[$0] }.map { "\($0)" } ?? "")")
        XCTAssertEqual(probe, "remindersHint.compact", "the SE default shows the one-line form")
        assertRingUnmoved(without, with, "SE with the compact hint")
    }
    func testTheCompactHintAtAX5KeepsTheRing() async throws {
        let (without, with, probe, h) = try await ringWithAndWithoutHint(device: .iPhone17Pro, typeSize: .accessibility5)
        print("LUL-108 layout: 17 Pro AX5 ring without=\(without) with=\(with) hint=\(probe ?? "none") \(probe.flatMap { h.frames[$0] }.map { "\($0)" } ?? "")")
        XCTAssertEqual(probe, "remindersHint.compact", "AX5 shows the one-line form")
        assertRingUnmoved(without, with, "17 Pro AX5 with the compact hint")
        if let p = probe, let f = h.frames[p] { XCTAssertLessThanOrEqual(f.maxX, h.device.size.width + 0.5, "the wrapped line stays on the screen: \(f)") }
    }
    func testTheHintYieldsToTheQuestionCardAndTheRingKeepsItsSize() async throws {
        for device in [LayoutHarness.Device.iPhone17Pro, .iPhoneSE] {
            let (without, with, probe, _) = try await ringWithAndWithoutHint(device: device, babyWithoutPronoun: true)
            print("LUL-108 layout: \(device.name) question card ring without=\(without) with=\(with) hint=\(probe ?? "none")")
            XCTAssertNil(probe, "\(device.name): the pronoun question shows, the hint does not")
            assertRingUnmoved(without, with, "\(device.name) with the question card")
            await harness?.close(); harness = nil
        }
    }

    // MARK: LUL-108 r4, S5: what the card knew of the screen goes when its content goes

    @MainActor @Observable final class GoneHost {
        var hint: RemindersHintModel
        var spacer: Double = 0
        init(_ hint: RemindersHintModel) { self.hint = hint }
    }
    struct GoneHostView: View {
        @Bindable var host: GoneHost
        let store: AppStore
        var body: some View {
            ScrollView {
                VStack(spacing: 0) {
                    Color.clear.frame(height: host.spacer)
                    RemindersHintCard(store: store, hint: host.hint).environment(\.horizontalSizeClass, .regular)
                }
            }
        }
    }
    /// A hint model that has had one Not now a day ago, reading the clock `at`: the missed wording is due for any limit that went unanswered since.
    func missedHint(at: Date, notNow: Date) async -> RemindersHintModel {
        let d = UserDefaults(suiteName: "lull.layout.gone.\(UUID().uuidString)")!
        d.set(try? JSONEncoder().encode(RemindersHint.State(notNowCount: 1, lastNotNow: notNow)), forKey: RemindersHintModel.defaultsKey)
        let m = RemindersHintModel(defaults: d, clock: { at }, authStatus: { .denied }, requestPermission: { false }, registerForPush: {}, openSettings: {})
        await m.refresh()
        return m
    }
    /// The card is on the iPad, shows the missed wording (recorded: it is on screen), then another card takes its place (it goes: the
    /// card's own state outlives it). When the missed wording comes back below the fold, it is NOT on screen and must not be recorded as shown.
    /// (Before r4 a Group that is empty while the card is hidden never ran its modifiers, so `onScreen` stayed true.)
    func testAHiddenCardForgetsItWasOnScreen() async throws {
        let store = try await mockStore()
        await store.refresh(showPlanning: true)
        let plan = try XCTUnwrap(store.plan)
        // a limit of the mock's plan that really went unanswered, as seen a minute after it
        var found: (Date, Date)?
        for d in RemindersHint.limits(plan).sorted() where found == nil {
            let at = d.addingTimeInterval(60), last = at.addingTimeInterval(-25 * 3600)
            if RemindersHint.missedLimits(plan, events: store.events, since: last.addingTimeInterval(24 * 3600), now: at).contains(where: { $0.date == d }) { found = (at, last) }
        }
        let (at, last) = try XCTUnwrap(found, "the mock's plan has a limit that can be missed: \(RemindersHint.limits(plan))")
        let a = await missedHint(at: at, notNow: last)
        let host = GoneHost(a)
        let h = try LayoutHarness(GoneHostView(host: host, store: store), device: .iPadPro13)
        harness = h
        for _ in 0..<60 where a.state.missedShownFor == nil { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertNotNil(a.state.missedShownFor, "the missed card, on screen, was recorded as shown")
        store.lastError = "another card"
        for _ in 0..<60 where h.frames["remindersHint.full"] != nil { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertNil(h.frames["remindersHint.full"], "the hint yielded")
        host.spacer = 3000                                 // when it comes back it is far below the fold
        let b = await missedHint(at: at, notNow: last)    // a fresh memory of what was shown
        host.hint = b
        store.lastError = nil
        for _ in 0..<40 where h.frames["remindersHint.full"] == nil { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertNotNil(h.frames["remindersHint.full"], "the missed card is back")
        try await Task.sleep(for: .milliseconds(600))
        XCTAssertNil(b.state.missedShownFor, "below the fold, off screen: not recorded as shown until it really is")
    }

    // MARK: LUL-153: timeline header, Show-less toggle, and Now card clear sun/moon art

    /// Builds an in-memory store at `now` seeded with exact events and plan for timeline sky-clearance tests.
    private func feedStore(now: String, events: [EventDTO], plan: PlanDTO) async throws -> AppStore {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd'T'HH:mm"
        f.locale = Locale(identifier: "en_US_POSIX")
        let base = try XCTUnwrap(f.date(from: now))
        let mock = MockAPIClient(clock: { base }, seed: false)
        for e in events { mock.seedServerEvent(e) }
        mock.usePlan(plan)
        let c = try LullSchema.container(inMemory: true)
        Self.containers.append(c)
        let session = SessionStore(useKeychain: false)
        session.token = "mock-token"
        let store = AppStore(api: mock, context: c.mainContext, session: session, clock: { base })
        store.prefs = LogPrefs(defaults: try XCTUnwrap(UserDefaults(suiteName: "lull.layout.lul153.\(UUID().uuidString)")))
        await store.refresh()
        return store
    }

    private func localTime(_ dayString: String, _ hour: Int, _ minute: Int) throws -> Date {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        f.locale = Locale(identifier: "en_US_POSIX")
        let day = try XCTUnwrap(f.date(from: dayString))
        return try XCTUnwrap(Calendar.current.date(bySettingHour: hour, minute: minute, second: 0, of: day))
    }

    /// LUL-153: `HomeFeedPage.topInset(for:)` clears the full sun/moon art footprint (disc + rays + vertical oscillation) and the
    /// 44 pt `comingUp.toggle` upward overhang on every compact phone across all ambient states, without moving or shrinking the art.
    func testHomeFeedPageTopInsetClearsSunAndMoonArtOnEveryCompactDevice() {
        XCTAssertEqual(HomeFeedPage.topInset, 68, "baseline floor stays 68 pt for compact Stats")
        XCTAssertEqual(AmbientOrbPlacement.sunRadius, 34, "sun art must not be shrunk")
        XCTAssertEqual(AmbientOrbPlacement.moonRadius, 24, "moon art must not be shrunk")
        let devices = [
            LayoutHarness.Device.iPhoneSE,
            .iPhone17Pro,
            .iPhone17ProMax,
            LayoutHarness.Device(name: "Folded Duo short", size: CGSize(width: 382, height: 644), safeArea: .zero),
            LayoutHarness.Device(name: "Folded Duo tall", size: CGSize(width: 382, height: 1020), safeArea: .zero),
        ]
        for state in AmbientState.allCases {
            let inset = HomeFeedPage.topInset(for: state)
            XCTAssertGreaterThanOrEqual(inset, HomeFeedPage.topInset, "\(state): topInset(for:) must never shrink below baseline")
            for device in devices {
                let sky = AmbientSkyMetrics(size: device.size, layoutMode: .compact, safeTop: Double(device.safeArea.top))
                let orb = HomeFeedPage.orbArtFrame(state: state, sky: sky)
                let topBarMinBottom = Double(device.safeArea.top + EdgeMargins.top(safeTop: device.safeArea.top, mode: .compact) + 40)
                let headerMinY = topBarMinBottom + Double(inset)
                // comingUp.toggle extends 12 pt above the header row via .frame(minHeight: 44).padding(.vertical, -12)
                let toggleMinY = headerMinY - 12
                XCTAssertGreaterThan(
                    toggleMinY,
                    Double(orb.maxY),
                    "\(device.name) [\(state)]: toggle 44 pt target top (\(toggleMinY)) and header (\(headerMinY)) must clear orb art bottom (\(orb.maxY))"
                )
            }
        }
    }

    /// LUL-153: rendered on iPhone SE and iPhone 17 Pro, the first timeline section header, the expanded `Show less` 44 pt toggle
    /// button, and the first `NOW` card never intersect the sun/moon art footprint across day awake, daytime nap, and night asleep
    /// (plus AX5 largest text on 17 Pro).
    func testTimelineHeaderToggleAndNowCardDoNotIntersectSunOrMoonArtOnSEAnd17Pro() async throws {
        let savedExpanded = UserDefaults.standard.string(forKey: ComingUp.storageKey)
        defer {
            if let savedExpanded { UserDefaults.standard.set(savedExpanded, forKey: ComingUp.storageKey) }
            else { UserDefaults.standard.removeObject(forKey: ComingUp.storageKey) }
        }

        let day = "2026-12-08"
        let nap2 = PlanRow(id: "p-n2", kind: PlanKind.nap, earliest: try localTime(day, 14, 50), likely: try localTime(day, 14, 55),
                           latest: try localTime(day, 15, 10),
                           gradient: Gradient(idealDown: try localTime(day, 14, 55), shouldWakeBy: try localTime(day, 15, 45)))
        let nap3 = PlanRow(id: "p-n3", kind: PlanKind.nap, earliest: try localTime(day, 17, 10), likely: try localTime(day, 17, 15),
                           latest: try localTime(day, 17, 30),
                           gradient: Gradient(idealDown: try localTime(day, 17, 15), shouldWakeBy: try localTime(day, 17, 50)))
        let bed = PlanRow(id: "p-bed", kind: PlanKind.bedtime, earliest: try localTime(day, 19, 0), likely: try localTime(day, 19, 0),
                          latest: try localTime(day, 19, 20))

        func screenRect(_ probeFrame: CGRect, device: LayoutHarness.Device, safeTop: CGFloat) -> CGRect {
            let topBarMinBottom = device.safeArea.top + EdgeMargins.top(safeTop: device.safeArea.top, mode: .compact) + 40
            return probeFrame.offsetBy(dx: 0, dy: topBarMinBottom - safeTop)
        }

        for device in [LayoutHarness.Device.iPhoneSE, .iPhone17Pro] {
            let sky = AmbientSkyMetrics(size: device.size, layoutMode: .compact, safeTop: Double(device.safeArea.top))

            // 1. Day awake — Coming up expanded ("Show less") as the VERY FIRST section (no prior wake / no Now row)
            let comingUpFirstPlan = PlanDTO(rows: [nap2, nap3, bed], dayStart: nil, createdAt: try localTime(day, 14, 0))
            let comingUpFirstStore = try await feedStore(now: "\(day)T14:10", events: [], plan: comingUpFirstPlan)
            XCTAssertEqual(AmbientState.of(comingUpFirstStore.home), .dayAwake)
            UserDefaults.standard.set(
                ComingUp.dayKey(plan: comingUpFirstStore.plan, now: comingUpFirstStore.now, calendar: comingUpFirstStore.calendar),
                forKey: ComingUp.storageKey
            )
            let h1 = try LayoutHarness(HomeFeedPage(store: comingUpFirstStore), device: device)
            harness = h1
            let settledH1 = await h1.settle(["timeline.heading.comingUp", "comingUp.toggle", "timeline.card.comingUp"])
            XCTAssertTrue(settledH1,
                          "\(device.name) day Coming up first settled: \(h1.frames.keys.sorted())")
            let daySun = HomeFeedPage.orbArtFrame(state: .dayAwake, sky: sky)
            let upHeading = screenRect(h1.frame("timeline.heading.comingUp"), device: device, safeTop: h1.safeArea.top)
            let toggle = screenRect(h1.frame("comingUp.toggle"), device: device, safeTop: h1.safeArea.top)
            let upCard = screenRect(h1.frame("timeline.card.comingUp"), device: device, safeTop: h1.safeArea.top)
            XCTAssertGreaterThanOrEqual(toggle.height, 43.5, "\(device.name): Show less tap target must stay >= 44 pt: \(toggle)")
            XCTAssertFalse(upHeading.intersects(daySun), "\(device.name) day: COMING UP heading \(upHeading) must not intersect sun \(daySun)")
            XCTAssertFalse(toggle.intersects(daySun), "\(device.name) day: Show less button \(toggle) must not intersect sun \(daySun)")
            XCTAssertFalse(upCard.intersects(daySun), "\(device.name) day: Coming up card \(upCard) must not intersect sun \(daySun)")
            await h1.close(); harness = nil

            // 2. Day awake — NOW card first + Coming up expanded ("Show less")
            let awakePlan = PlanDTO(rows: [nap2, nap3, bed], dayStart: try localTime(day, 7, 5), createdAt: try localTime(day, 7, 5))
            let pastNap = EventDTO(id: "nap-1", type: EventKind.sleep, start: try localTime(day, 12, 5), end: try localTime(day, 13, 25),
                                   payload: ["location": "crib"], updatedAt: try localTime(day, 13, 25))
            let awakeStore = try await feedStore(now: "\(day)T14:10", events: [pastNap], plan: awakePlan)
            XCTAssertEqual(AmbientState.of(awakeStore.home), .dayAwake)
            UserDefaults.standard.set(
                ComingUp.dayKey(plan: awakeStore.plan, now: awakeStore.now, calendar: awakeStore.calendar),
                forKey: ComingUp.storageKey
            )
            let h2 = try LayoutHarness(HomeFeedPage(store: awakeStore), device: device)
            harness = h2
            let settledH2 = await h2.settle(["timeline.heading.now", "timeline.card.now", "timeline.heading.comingUp", "comingUp.toggle"])
            XCTAssertTrue(settledH2,
                          "\(device.name) day Now+ComingUp settled: \(h2.frames.keys.sorted())")
            let dayNowHeading = screenRect(h2.frame("timeline.heading.now"), device: device, safeTop: h2.safeArea.top)
            let dayNowCard = screenRect(h2.frame("timeline.card.now"), device: device, safeTop: h2.safeArea.top)
            let dayToggle = screenRect(h2.frame("comingUp.toggle"), device: device, safeTop: h2.safeArea.top)
            XCTAssertGreaterThanOrEqual(dayToggle.height, 43.5, "\(device.name): Show less tap target >= 44 pt: \(dayToggle)")
            XCTAssertFalse(dayNowHeading.intersects(daySun), "\(device.name) day: NOW heading \(dayNowHeading) intersects sun \(daySun)")
            XCTAssertFalse(dayNowCard.intersects(daySun), "\(device.name) day: NOW card \(dayNowCard) intersects sun \(daySun)")
            XCTAssertFalse(dayToggle.intersects(daySun), "\(device.name) day: Show less \(dayToggle) intersects sun \(daySun)")
            await h2.close(); harness = nil

            // 3. Daytime nap — Napping now card first, clear of the lower daytime nap orb
            let openNap = EventDTO(id: "nap-open", type: EventKind.sleep, start: try localTime(day, 13, 20), end: nil,
                                   payload: ["location": "crib"], updatedAt: try localTime(day, 13, 20))
            let napStore = try await feedStore(now: "\(day)T14:10", events: [openNap], plan: awakePlan)
            XCTAssertEqual(AmbientState.of(napStore.home), .dayNap)
            let h3 = try LayoutHarness(HomeFeedPage(store: napStore), device: device)
            harness = h3
            let settledH3 = await h3.settle(["timeline.heading.now", "timeline.card.now"])
            XCTAssertTrue(settledH3,
                          "\(device.name) dayNap Now settled: \(h3.frames.keys.sorted())")
            let napOrb = HomeFeedPage.orbArtFrame(state: .dayNap, sky: sky)
            let napHeading = screenRect(h3.frame("timeline.heading.now"), device: device, safeTop: h3.safeArea.top)
            let napCard = screenRect(h3.frame("timeline.card.now"), device: device, safeTop: h3.safeArea.top)
            XCTAssertFalse(napHeading.intersects(napOrb), "\(device.name) dayNap: NOW heading \(napHeading) intersects nap orb \(napOrb)")
            XCTAssertFalse(napCard.intersects(napOrb), "\(device.name) dayNap: Napping now card \(napCard) intersects nap orb \(napOrb)")
            await h3.close(); harness = nil

            // 4. Night asleep — Asleep now card first, clear of the night moon
            let openNight = EventDTO(id: "night-open", type: EventKind.sleep, start: try localTime(day, 19, 27), end: nil,
                                     payload: ["location": "crib"], updatedAt: try localTime(day, 19, 27))
            let nightPlan = PlanDTO(rows: [], dayStart: try localTime(day, 7, 5), createdAt: try localTime(day, 7, 5))
            let nightStore = try await feedStore(now: "\(day)T21:00", events: [openNight], plan: nightPlan)
            XCTAssertEqual(AmbientState.of(nightStore.home), .nightAsleep)
            let h4 = try LayoutHarness(HomeFeedPage(store: nightStore), device: device)
            harness = h4
            let settledH4 = await h4.settle(["timeline.heading.now", "timeline.card.now"])
            XCTAssertTrue(settledH4,
                          "\(device.name) nightAsleep Now settled: \(h4.frames.keys.sorted())")
            let nightMoon = HomeFeedPage.orbArtFrame(state: .nightAsleep, sky: sky)
            let nightHeading = screenRect(h4.frame("timeline.heading.now"), device: device, safeTop: h4.safeArea.top)
            let nightCard = screenRect(h4.frame("timeline.card.now"), device: device, safeTop: h4.safeArea.top)
            XCTAssertFalse(nightHeading.intersects(nightMoon), "\(device.name) night: NOW heading \(nightHeading) intersects moon \(nightMoon)")
            XCTAssertFalse(nightCard.intersects(nightMoon), "\(device.name) night: Asleep now card \(nightCard) intersects moon \(nightMoon)")
            await h4.close(); harness = nil
        }

        // 5. AX5 largest text on iPhone 17 Pro — day awake and night asleep stay clear of sun/moon art
        let pro = LayoutHarness.Device.iPhone17Pro
        let proSky = AmbientSkyMetrics(size: pro.size, layoutMode: .compact, safeTop: Double(pro.safeArea.top))
        let axDayStore = try await mockStore(now: "\(day)T14:10")
        let hAxDay = try LayoutHarness(HomeFeedPage(store: axDayStore), device: pro, typeSize: .accessibility5)
        harness = hAxDay
        let settledAxDay = await hAxDay.settle(["timeline.heading.now", "timeline.card.now"])
        XCTAssertTrue(settledAxDay)
        let axDaySun = HomeFeedPage.orbArtFrame(state: .dayAwake, sky: proSky)
        XCTAssertFalse(screenRect(hAxDay.frame("timeline.heading.now"), device: pro, safeTop: hAxDay.safeArea.top).intersects(axDaySun))
        XCTAssertFalse(screenRect(hAxDay.frame("timeline.card.now"), device: pro, safeTop: hAxDay.safeArea.top).intersects(axDaySun))
        await hAxDay.close(); harness = nil

        let axOpenNight = EventDTO(id: "night-ax5", type: EventKind.sleep, start: try localTime(day, 19, 27), end: nil,
                                   payload: ["location": "crib"], updatedAt: try localTime(day, 19, 27))
        let axNightStore = try await feedStore(now: "\(day)T21:00", events: [axOpenNight],
                                               plan: PlanDTO(rows: [], dayStart: try localTime(day, 7, 5), createdAt: try localTime(day, 7, 5)))
        let hAxNight = try LayoutHarness(HomeFeedPage(store: axNightStore), device: pro, typeSize: .accessibility5)
        harness = hAxNight
        let settledAxNight = await hAxNight.settle(["timeline.heading.now", "timeline.card.now"])
        XCTAssertTrue(settledAxNight)
        let axNightMoon = HomeFeedPage.orbArtFrame(state: .nightAsleep, sky: proSky)
        XCTAssertFalse(screenRect(hAxNight.frame("timeline.heading.now"), device: pro, safeTop: hAxNight.safeArea.top).intersects(axNightMoon))
        XCTAssertFalse(screenRect(hAxNight.frame("timeline.card.now"), device: pro, safeTop: hAxNight.safeArea.top).intersects(axNightMoon))
        await hAxNight.close(); harness = nil
    }
}
