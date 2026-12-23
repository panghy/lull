import XCTest
import SwiftData
@testable import Lull

/// LUL-10, Home Screen and Lock Screen widgets. The widget extension has no token, no network and no database: everything it draws comes
/// from `widget-snapshot.json`, which the app writes. These tests keep that file small and secret-free, keep it out of the real App Group
/// while testing, wipe it the moment the account goes, and keep the widgets' words equal to the Live Activity's (LUL-20).
@MainActor final class WidgetSnapshotTests: XCTestCase {
    var cal: Calendar = { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }()
    var dirs: [URL] = []
    var containers: [ModelContainer] = []
    let theo = "9b1d2c3e-0000-4000-8000-0000000000b1"
    let mia = "9b1d2c3e-0000-4000-8000-0000000000b2"

    override func setUp() async throws { Fmt.use24hOverride = false }
    override func tearDown() async throws {
        Fmt.use24hOverride = nil
        for d in dirs { try? FileManager.default.removeItem(at: d) }
        dirs = []
    }

    func t(_ h: Int, _ m: Int = 0) -> Date { cal.date(from: DateComponents(year: 2026, month: 12, day: 11, hour: h, minute: m))! }
    func sec(_ d: Date) -> Double { floor(d.timeIntervalSince1970) }

    func store() -> WidgetSnapshotStore {
        let s = WidgetSnapshotStore.isolated()
        if let d = s.directory { dirs.append(d) }
        return s
    }

    /// An awake baby with a nap to come at 15:35: cue zone from 15:20, ideal 15:35, down by 16:00.
    func awake(id: String = "9b1d2c3e-0000-4000-8000-0000000000b1", name: String = "Theo", bedtime: Bool = false) -> WidgetBabySnapshot {
        WidgetBabySnapshot(id: id, name: name, colorIndex: 2, phase: "awake", isBedtime: bedtime, startedAt: sec(t(13, 30)), cueFromAt: sec(t(15, 20)),
                           idealAt: sec(t(15, 35)), downByAt: sec(t(16, 0)), windowStartAt: sec(t(14, 35)), windowEndAt: sec(t(15, 35)),
                           lastFeedLabel: "Bottle 120 ml", lastFeedTime: "1:10p", nextFeedLabel: "Next ~4:30p", daySummary: "1 nap today · 1h 20m")
    }
    func asleep(id: String = "9b1d2c3e-0000-4000-8000-0000000000b2", name: String = "Mia") -> WidgetBabySnapshot {
        WidgetBabySnapshot(id: id, name: name, colorIndex: 1, phase: "asleep", startedAt: sec(t(14, 10)), idealAt: sec(t(15, 15)), wakeByAt: sec(t(15, 45)),
                           windowStartAt: sec(t(14, 10)), windowEndAt: sec(t(15, 45)), daySummary: "Nap 2 of 3")
    }
    func snapshot(_ babies: [WidgetBabySnapshot], active: String? = nil, updated: Date? = nil) -> WidgetSnapshot {
        WidgetSnapshot(updatedAt: sec(updated ?? t(14, 0)), activeBabyId: active ?? babies.first?.id, babies: babies)
    }
    func display(_ b: WidgetBabySnapshot, at now: Date, updated: Date? = nil) -> WidgetDisplay {
        WidgetDisplay(baby: b, updatedAt: updated ?? t(14, 0), now: now, calendar: cal)
    }

    // MARK: 1. Zero-secret, exact keys and file protection

    func testSerializedSnapshotHoldsExactlyTheAllowedKeys() throws {
        var full = awake(); full.wakeByAt = 1; full.isNight = false; full.nextFeedAt = 1; full.nextFeedWindowEndAt = 2; full.nextFeedIsDream = true; full.nextFeedDueAt = 3
        var snap = snapshot([full]); snap.volumeUnit = "oz"   // LUL-34
        let data = try XCTUnwrap(WidgetSnapshotStore.encode(snap))
        let top = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(Set(top.keys), WidgetSnapshot.allowedTopKeys)
        XCTAssertEqual(WidgetSnapshot.allowedTopKeys, ["schemaVersion", "updatedAt", "activeBabyId", "babies", "volumeUnit"])
        let baby = try XCTUnwrap((top["babies"] as? [[String: Any]])?.first)
        XCTAssertEqual(Set(baby.keys), WidgetSnapshot.allowedBabyKeys, "a fully filled baby writes every allowed key and no other")
        XCTAssertEqual(WidgetSnapshot.allowedBabyKeys, [
            "id", "name", "colorIndex", "phase", "inCueZone", "isBedtime", "isNight", "startedAt", "cueFromAt", "idealAt", "downByAt", "wakeByAt",
            "windowStartAt", "windowEndAt", "lastFeedLabel", "lastFeedTime", "nextFeedLabel", "nextFeedAt", "nextFeedWindowEndAt", "nextFeedIsDream", "nextFeedDueAt", "daySummary"])
    }

    func testNoAllowedKeyNamesASecret() {
        let forbidden = ["token", "key", "email", "birth", "note", "displayname", "message", "password", "secret", "member", "caregiver", "openrouter"]
        for k in WidgetSnapshot.allowedBabyKeys.union(WidgetSnapshot.allowedTopKeys) {
            for f in forbidden { XCTAssertFalse(k.lowercased().contains(f), "\(k) must not name \(f)") }
        }
    }

    func testLoadRefusesAnyKeyOutsideTheAllowLists() throws {
        let s = store()
        let good = try XCTUnwrap(WidgetSnapshotStore.encode(snapshot([awake()])))
        var top = try XCTUnwrap(JSONSerialization.jsonObject(with: good) as? [String: Any])
        top["authToken"] = "lull_dt_abc"
        try write(top, to: s)
        XCTAssertNil(s.load(), "an extra top-level key makes the whole file unreadable")

        var top2 = try XCTUnwrap(JSONSerialization.jsonObject(with: good) as? [String: Any])
        var babies = try XCTUnwrap(top2["babies"] as? [[String: Any]])
        babies[0]["birthDate"] = "2026-05-12"
        top2["babies"] = babies
        try write(top2, to: s)
        XCTAssertNil(s.load(), "a birth date (or any key outside the baby list) is never read")

        try write(try XCTUnwrap(JSONSerialization.jsonObject(with: good) as? [String: Any]), to: s)
        XCTAssertEqual(s.load()?.babies.first?.name, "Theo", "the clean file reads")
    }

    func testLoadRefusesASchemaItDoesNotKnow() throws {
        let s = store()
        var snap = snapshot([awake()]); snap.schemaVersion = 99
        XCTAssertTrue(s.save(snap))
        XCTAssertNil(s.load())
    }

    /// The file's protection class. Lives here, not in `ProtectedFile`: `attributesOfItem` is a required-reason (file timestamp) API that no
    /// production target declares.
    func protectionClass(of url: URL) -> FileProtectionType? {
        (try? FileManager.default.attributesOfItem(atPath: url.path))?[.protectionKey] as? FileProtectionType
    }

    /// Every .swift file under `root`.
    func swiftFiles(in root: URL) -> [URL] {
        guard let e = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil) else { return [] }
        return e.compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
    }

    func write(_ object: [String: Any], to s: WidgetSnapshotStore) throws {
        let url = try XCTUnwrap(s.fileURL)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: object).write(to: url)
    }

    func testFeedLabelsAndDaySummaryAreMadeOnlyFromStructuredValues() throws {
        let secret = "SECRET-NOTE-Dr Patel said 555-0100"
        let day = t(14, 20)
        let bottle = EventDTO(id: "e1", type: EventKind.bottle, start: t(13, 10), end: t(13, 10),
                              payload: ["takenMl": .number(118), "offeredMl": .number(120), "note": .string(secret), "caregiverName": .string("Grandma Ruth")],
                              updatedAt: t(13, 10), memberId: "6a1d2c3e-0000-4000-8000-0000000000c1")
        let nap = EventDTO(id: "s1", type: EventKind.sleep, start: t(9, 30), end: t(10, 50), payload: ["note": .string(secret)], updatedAt: t(10, 50))
        let info = BabyDTO(id: theo, name: "Theo", birthDate: "2026-05-12", dueDate: "2026-05-01", feedingTypes: ["bottle"])
        let b = WidgetSnapshotBuilder.baby(info: info, colorIndex: 2, events: [bottle, nap], plan: nil, now: day, calendar: cal)
        XCTAssertEqual(b.lastFeedLabel, "Bottle 118 ml", "the amount taken")
        XCTAssertEqual(b.lastFeedTime, "1:10p")
        XCTAssertEqual(b.daySummary, "1 nap today · 1h 20m")
        let json = try XCTUnwrap(String(data: try XCTUnwrap(WidgetSnapshotStore.encode(snapshot([b]))), encoding: .utf8))
        for leak in [secret, "Patel", "555-0100", "Grandma", "Ruth", "2026-05-12", "2026-05-01", "6a1d2c3e", "lull_dt_"] {
            XCTAssertFalse(json.contains(leak), "the file must not hold \(leak)")
        }
    }

    func testBreastFeedLabelNamesNoCaregiverAndNoNote() throws {
        let feed = EventDTO(id: "b1", type: EventKind.breast, start: t(12, 40), end: t(12, 58),
                            payload: ["sides": .array([.string("left")]), "note": .string("latch was sore, called Dr Lee")], updatedAt: t(12, 58))
        let b = WidgetSnapshotBuilder.baby(info: BabyDTO(id: theo, name: "Theo", birthDate: nil, dueDate: nil, feedingTypes: ["breast"]), colorIndex: 0,
                                           events: [feed], plan: nil, now: t(13, 30), calendar: cal)
        XCTAssertEqual(b.lastFeedLabel, "Breast feed")
        XCTAssertEqual(b.lastFeedTime, "12:58p")
        XCTAssertFalse([b.lastFeedLabel, b.lastFeedTime, b.daySummary, b.nextFeedLabel].compactMap { $0 }.joined().contains("Lee"))
    }

    func testBuilderTurnsAnOpenSleepOpenFeedAndPlanIntoPhases() throws {
        let row = PlanRow(id: "n2", kind: PlanKind.nap, earliest: t(15, 25), likely: t(15, 35), latest: t(15, 50),
                          gradient: Gradient(cueFrom: t(15, 20), idealDown: t(15, 35), mustDownBy: t(16, 0)))
        let plan = PlanDTO(rows: [row], dayStart: t(7), createdAt: t(13))
        let info = BabyDTO(id: theo, name: "Theo", birthDate: nil, dueDate: nil, feedingTypes: [])
        let woke = EventDTO(id: "w", type: EventKind.sleep, start: t(12, 0), end: t(13, 30), updatedAt: t(13, 30))
        let a = WidgetSnapshotBuilder.baby(info: info, colorIndex: 2, events: [woke], plan: plan, now: t(14, 0), calendar: cal)
        XCTAssertEqual(a.phaseKind, .awake)
        XCTAssertEqual(a.cueFromAt, sec(t(15, 20)))
        XCTAssertEqual(a.idealAt, sec(t(15, 35)))
        XCTAssertEqual(a.downByAt, sec(t(16, 0)))
        XCTAssertEqual(a.startedAt, sec(t(13, 30)))
        XCTAssertFalse(a.isBedtime)

        let open = EventDTO(id: "o", type: EventKind.sleep, start: t(13, 40), end: nil, updatedAt: t(13, 40))
        let s = WidgetSnapshotBuilder.baby(info: info, colorIndex: 2, events: [open], plan: plan, now: t(14, 0), calendar: cal)
        XCTAssertEqual(s.phaseKind, .asleep)
        XCTAssertEqual(s.startedAt, sec(t(13, 40)))

        let feed = EventDTO(id: "f", type: EventKind.breast, start: t(13, 50), end: nil, updatedAt: t(13, 50))
        let f = WidgetSnapshotBuilder.baby(info: info, colorIndex: 2, events: [woke, feed], plan: plan, now: t(14, 0), calendar: cal)
        XCTAssertEqual(f.phaseKind, .feeding)
        XCTAssertEqual(f.startedAt, sec(t(13, 50)))
    }

    func testFreeFamiliesGetNoPlanFromTheBuilder() {
        let row = PlanRow(id: "n2", kind: PlanKind.nap, earliest: t(15, 25), likely: t(15, 35), latest: t(15, 50),
                          gradient: Gradient(cueFrom: t(15, 20), idealDown: t(15, 35), mustDownBy: t(16, 0)))
        let info = BabyDTO(id: theo, name: "Theo", birthDate: nil, dueDate: nil, feedingTypes: [])
        let b = WidgetSnapshotBuilder.baby(info: info, colorIndex: 2, events: [], plan: PlanDTO(rows: [row], dayStart: t(7), createdAt: t(13)),
                                           now: t(14, 0), calendar: cal, isFree: true)
        XCTAssertNil(b.cueFromAt); XCTAssertNil(b.idealAt); XCTAssertNil(b.downByAt); XCTAssertNil(b.wakeByAt); XCTAssertNil(b.nextFeedLabel)
    }

    func testNamelessBabyIsCalledBaby() {
        let b = WidgetSnapshotBuilder.baby(info: BabyDTO(id: theo, name: nil, birthDate: nil, dueDate: nil, feedingTypes: []), colorIndex: 0, events: [],
                                           plan: nil, now: t(14), calendar: cal)
        XCTAssertEqual(b.name, "Baby")
    }

    func testProtectedFileWritesProtectedAndOutOfBackups() throws {
        let s = store()
        XCTAssertTrue(s.save(snapshot([awake()])))
        let url = try XCTUnwrap(s.fileURL)
        XCTAssertEqual(url.lastPathComponent, "widget-snapshot.json")
        XCTAssertTrue(ProtectedFile.isExcludedFromBackup(url))
        // the Simulator keeps no protection class; a device must say completeUntilFirstUserAuthentication
        if let p = protectionClass(of: url) { XCTAssertEqual(p, .completeUntilFirstUserAuthentication) }
        XCTAssertEqual(s.load()?.babies.count, 1)
    }

    func testProtectedFileSourceStaysTheStrictOneAndOnlyCopy() throws {
        let ios = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: ios.appendingPathComponent("LullProtectedStorage/ProtectedFile.swift"), encoding: .utf8)
        XCTAssertTrue(source.contains(".completeFileProtectionUntilFirstUserAuthentication"))
        XCTAssertTrue(source.contains(".atomic"))
        XCTAssertTrue(source.contains("isExcludedFromBackup = true"))
        var copies: [String] = []
        for dir in ["Lull", "LullWidgets", "LullWidgetShared", "LullLiveActivityShared", "LullWatch", "LullWatchShared", "LullWatchWidgets", "LullProtectedStorage"] {
            let root = ios.appendingPathComponent(dir)
            for f in swiftFiles(in: root) {
                if (try? String(contentsOf: f, encoding: .utf8))?.contains("enum ProtectedFile") == true { copies.append(f.lastPathComponent) }
            }
        }
        XCTAssertEqual(copies, ["ProtectedFile.swift"], "one shared ProtectedFile: LullWatchShared must not keep its own copy")
        let project = try String(contentsOf: ios.appendingPathComponent("project.yml"), encoding: .utf8)
        XCTAssertEqual(project.components(separatedBy: "- path: LullProtectedStorage").count - 1, 4, "Lull, LullWidgets, LullWatch and LullWatchWidgets compile it")
    }

    // MARK: Test isolation

    func testMockAndTestRunsNeverUseTheRealAppGroup() throws {
        let tmp = FileManager.default.temporaryDirectory.standardizedFileURL.path
        for (mock, test) in [(true, false), (false, true), (true, true)] {
            let dir = try XCTUnwrap(WidgetSnapshotStore.forRun(isMock: mock, underTest: test).directory)
            XCTAssertTrue(dir.standardizedFileURL.path.hasPrefix(tmp), "isMock=\(mock) underTest=\(test) must use a private temporary directory")
            XCTAssertFalse(dir.path.contains("group.baby.lull.app"))
        }
        let a = WidgetSnapshotStore.forRun(isMock: true, underTest: false).directory, b = WidgetSnapshotStore.forRun(isMock: true, underTest: false).directory
        XCTAssertNotEqual(a, b, "each run gets its own directory")
        let real = WidgetSnapshotStore.forRun(isMock: false, underTest: false).directory
        XCTAssertFalse(real?.standardizedFileURL.path.hasPrefix(tmp) ?? false)
    }

    func testTheTestHostsEnvironmentKeepsItsSnapshotInATemporaryDirectory() throws {
        let dir = try XCTUnwrap(AppEnvironment.shared.widgets.store.directory)
        XCTAssertTrue(dir.standardizedFileURL.path.hasPrefix(FileManager.default.temporaryDirectory.standardizedFileURL.path))
    }

    // MARK: Publisher: wipe, rewrite, debounce, skip unchanged

    final class Spy {
        var reloads: [WidgetSnapshotPublisher.Reload] = []
        var waits: [TimeInterval] = []
        var builds = 0
        var current: WidgetSnapshot?
    }

    func publisher(_ spy: Spy, store s: WidgetSnapshotStore? = nil) -> WidgetSnapshotPublisher {
        WidgetSnapshotPublisher(store: s ?? store(), build: { spy.builds += 1; return spy.current }, reload: { spy.reloads.append($0) },
                                wait: { spy.waits.append($0) })
    }

    func testSignOutDeletesTheFileAtOnceAndReloadsEverythingWithoutTheDebounce() {
        let spy = Spy(); spy.current = snapshot([awake()])
        let p = publisher(spy)
        p.publishNow()
        XCTAssertNotNil(p.store.load())
        spy.reloads = []; spy.waits = []
        p.signedOut()
        XCTAssertNil(p.store.load(), "gone before signedOut returns")
        XCTAssertFalse(FileManager.default.fileExists(atPath: p.store.fileURL!.path))
        XCTAssertEqual(spy.reloads, [.all])
        XCTAssertTrue(spy.waits.isEmpty, "the wipe never waits")
    }

    func testARoutinePublishWhileSignedOutWipesToo() {
        let spy = Spy(); spy.current = snapshot([awake()])
        let p = publisher(spy)
        p.publishNow()
        spy.current = nil
        p.publishNow()
        XCTAssertNil(p.store.load())
    }

    func testRemovingABabyRewritesAtOnceAndBypassesTheDebounce() {
        let spy = Spy(); spy.current = snapshot([awake(), asleep()])
        let p = publisher(spy)
        p.publishNow()
        spy.reloads = []; spy.waits = []
        spy.current = snapshot([asleep()], active: mia)
        p.babyRemoved()
        XCTAssertEqual(p.store.load()?.babies.map(\.id), [mia])
        XCTAssertEqual(p.store.load()?.activeBabyId, mia)
        XCTAssertEqual(spy.reloads, [.all])
        XCTAssertTrue(spy.waits.isEmpty)
    }

    func testRemovingTheLastBabyWipesTheFile() {
        let spy = Spy(); spy.current = snapshot([awake()])
        let p = publisher(spy)
        p.publishNow()
        spy.current = snapshot([])
        p.babyRemoved()
        XCTAssertNil(p.store.load())
        XCTAssertFalse(FileManager.default.fileExists(atPath: p.store.fileURL!.path))
        XCTAssertEqual(spy.reloads.last, .all)
    }

    func testBecomingFreeClearsEveryPlanDerivedDateAndLabel() throws {
        var theoNap = awake(); theoNap.wakeByAt = sec(t(17)); theoNap.inCueZone = true
        let spy = Spy(); spy.current = snapshot([theoNap, asleep()])
        let p = publisher(spy)
        p.publishNow()
        spy.reloads = []; spy.waits = []
        p.becameFree()
        let babies = try XCTUnwrap(p.store.load()?.babies)
        XCTAssertEqual(babies.count, 2)
        for b in babies {
            XCTAssertNil(b.cueFromAt); XCTAssertNil(b.idealAt); XCTAssertNil(b.downByAt); XCTAssertNil(b.wakeByAt); XCTAssertNil(b.nextFeedLabel)
            XCTAssertFalse(b.inCueZone)
        }
        XCTAssertEqual(babies.first?.lastFeedLabel, "Bottle 120 ml", "logged facts stay")
        XCTAssertEqual(babies.first?.name, "Theo")
        XCTAssertEqual(spy.reloads, [.all])
        XCTAssertTrue(spy.waits.isEmpty)
    }

    func testBurstsOfChangesWaitOneAndAHalfSecondsAndWriteOnce() async {
        let spy = Spy(); spy.current = snapshot([awake()])
        let p = publisher(spy)
        for _ in 0..<5 { p.schedule() }
        XCTAssertEqual(spy.builds, 0, "nothing is built until the burst is over")
        await p.settle()
        XCTAssertEqual(spy.builds, 1)
        XCTAssertEqual(spy.reloads, [.widgets])
        XCTAssertEqual(WidgetSnapshotPublisher.debounce, 1.5)
        XCTAssertEqual(spy.waits.last, 1.5)
        XCTAssertGreaterThanOrEqual(WidgetSnapshotPublisher.debounce, 1.5)
    }

    func testAnUnchangedSnapshotSkipsTheReload() {
        let spy = Spy(); spy.current = snapshot([awake()], updated: t(14, 0))
        let p = publisher(spy)
        p.publishNow()
        XCTAssertEqual(spy.reloads, [.widgets])
        spy.current = snapshot([awake()], updated: t(14, 5))   // only the write time moved
        p.publishNow()
        XCTAssertEqual(spy.reloads, [.widgets], "same payload: no second reload")
        var changed = awake(); changed.inCueZone = true
        spy.current = snapshot([changed], updated: t(14, 6))
        p.publishNow()
        XCTAssertEqual(spy.reloads, [.widgets, .widgets])
    }

    func testAChangeAfterAWipeIsWrittenAgain() {
        let spy = Spy(); spy.current = snapshot([awake()])
        let p = publisher(spy)
        p.publishNow(); p.signedOut()
        spy.current = snapshot([awake()])
        p.publishNow()
        XCTAssertNotNil(p.store.load(), "the skip-unchanged memory is cleared by the wipe")
    }

    // MARK: 2. Entity sanitisation and the UUID guard

    func testASignedOutWidgetIgnoresAnyCachedBabyAndSaysOpenLull() {
        XCTAssertNil(WidgetBabyResolver.resolve(snapshot: nil, configuredId: theo), "no snapshot: the configured baby is ignored")
        XCTAssertNil(WidgetBabyResolver.resolve(snapshot: snapshot([]), configuredId: theo))
        let d = WidgetDisplay.openLull
        XCTAssertEqual(d.kind, .empty)
        XCTAssertEqual(d.phaseLabel, "Open Lull")
        XCTAssertNil(d.babyName)
    }

    func testTheWidgetNeverShowsTheNameWidgetKitRemembers() {
        // the configuration only has an id: whatever name WidgetKit cached is not an input at all
        let renamed = awake(name: "Theodore")
        let b = WidgetBabyResolver.resolve(snapshot: snapshot([renamed]), configuredId: theo.uppercased())
        XCTAssertEqual(b?.name, "Theodore", "the id (any case) is looked up in the live snapshot and its name is the snapshot's")
        let source = try? String(contentsOf: widgetsSource("WidgetBabyEntity.swift"), encoding: .utf8)
        let provider = try? String(contentsOf: widgetsSource("LullHomeWidgets.swift"), encoding: .utf8)
        let lock = try? String(contentsOf: widgetsSource("LullLockScreenWidgets.swift"), encoding: .utf8)
        for s in [source, provider, lock] { XCTAssertNotNil(s) }
        for s in [provider, lock].compactMap({ $0 }) {
            XCTAssertFalse(s.contains("baby?.name"), "a provider never reads configuration.baby?.name")
            XCTAssertFalse(s.contains("baby.name"))
        }
        XCTAssertTrue(provider?.contains("WidgetBabyResolver.resolve(snapshot: snapshot, configuredId: configuration.baby?.id)") == true)
        XCTAssertTrue(lock?.contains("provider: LullHomeProvider()") == true, "the Lock Screen widget shares the one sanitising provider")
    }

    func widgetsSource(_ name: String) -> URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("LullWidgets/\(name)")
    }

    func testTheBabyChoiceIsNotDiscoverableNorSpotlightIndexed() throws {
        let source = try String(contentsOf: widgetsSource("WidgetBabyEntity.swift"), encoding: .utf8)
        XCTAssertTrue(source.contains("static var isDiscoverable = false") || source.contains("static let isDiscoverable = false"))
        XCTAssertFalse(source.contains("IndexedEntity"), "baby names must never reach Spotlight")
        XCTAssertTrue(source.contains("WidgetBabyDirectory"), "the query only offers the snapshot's babies")
    }

    func testTheBabyChoiceOffersNothingWhenSignedOutAndNeverMakesUpABaby() {
        XCTAssertEqual(WidgetBabyDirectory.all(nil), [])
        XCTAssertEqual(WidgetBabyDirectory.entries(for: [theo, mia], in: nil), [])
        let snap = snapshot([awake(), asleep()])
        XCTAssertEqual(WidgetBabyDirectory.all(snap).map(\.name), ["Theo", "Mia"])
        XCTAssertEqual(WidgetBabyDirectory.entries(for: [mia.uppercased()], in: snap), [.init(id: mia, name: "Mia")])
        XCTAssertEqual(WidgetBabyDirectory.entries(for: ["00000000-0000-4000-8000-000000000999"], in: snap), [], "an unknown id gives no stub")
        XCTAssertEqual(WidgetBabyDirectory.entries(for: [mia, theo], in: snap).map(\.id), [theo, mia], "the snapshot's order")
    }

    func testACorruptedBabyIdGetsNoLinkAndNeverCrashes() {
        for bad in ["", "not-a-uuid", "lull://baby/evil", "9b1d2c3e-0000-4000-8000-0000000000b1/../x", "%00", "😀", " 9b1d2c3e-0000-4000-8000-0000000000b1"] {
            let links = WidgetLinks(babyId: bad)
            XCTAssertNil(links.baby, bad); XCTAssertNil(links.feed, bad); XCTAssertNil(links.sleep, bad)
            XCTAssertFalse(WidgetLinks.isValid(bad))
        }
        let ok = WidgetLinks(babyId: theo.uppercased())
        XCTAssertEqual(ok.baby, LullDeepLink.baby(theo).url)
        XCTAssertEqual(ok.feed, LullDeepLink.feed(baby: theo, rowId: nil).url)
        XCTAssertEqual(ok.sleep, LullDeepLink.sleep(baby: theo).url)
        XCTAssertEqual(ok.baby?.absoluteString, "lull://baby/\(theo)")
    }

    func testTheWidgetsOnlyBuildLinksThroughTheGuard() throws {
        let ios = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        for file in ["LullWidgets/LullHomeWidgets.swift", "LullWidgets/LullLockScreenWidgets.swift", "LullWidgets/WidgetBabyEntity.swift",
                     "LullWidgetShared/LullWidgetViews.swift"] {
            let text = try String(contentsOf: ios.appendingPathComponent(file), encoding: .utf8)
            XCTAssertFalse(text.contains("LullDeepLink"), "\(file) must build links with WidgetLinks, which checks the id first")
            XCTAssertFalse(text.contains("URL(string"), "\(file)")
        }
    }

    // MARK: 3. Deterministic timeline and LUL-20 copy parity

    func testWordsFlipAtEachBoundaryLikeTheLiveActivity() {
        let b = awake()
        // LUL-79: the countdown says "Nap in" either side of cueFrom; the cue zone shows in the tint, not the words
        XCTAssertEqual(display(b, at: t(14, 0)).phaseLabel, "Nap in")
        XCTAssertEqual(display(b, at: t(15, 19)).phaseLabel, "Nap in"); XCTAssertEqual(display(b, at: t(15, 19)).tint, .sun)
        XCTAssertEqual(display(b, at: t(15, 20)).phaseLabel, "Nap in", "at cueFromAt"); XCTAssertEqual(display(b, at: t(15, 20)).tint, .sand)
        XCTAssertEqual(display(b, at: t(15, 34)).phaseLabel, "Nap in")
        XCTAssertEqual(display(b, at: t(15, 35)).phaseLabel, "Nap now", "at idealAt")
        XCTAssertEqual(display(b, at: t(15, 59)).phaseLabel, "Nap now")
        XCTAssertEqual(display(b, at: t(16, 0)).phaseLabel, "Nap overdue", "at downByAt")
    }

    func testBedtimeUsesTheBedtimeWords() {
        let b = awake(bedtime: true)
        XCTAssertEqual(display(b, at: t(14, 0)).phaseLabel, "Bedtime in")
        XCTAssertEqual(display(b, at: t(15, 25)).phaseLabel, "Bedtime in")
        XCTAssertEqual(display(b, at: t(15, 40)).phaseLabel, "Bedtime now")
        XCTAssertEqual(display(b, at: t(16, 5)).phaseLabel, "Bedtime overdue")
    }

    func testWithoutADownByOverdueComesFifteenMinutesAfterIdeal() {
        var b = awake(); b.downByAt = nil
        XCTAssertEqual(display(b, at: t(15, 49)).phaseLabel, "Nap now")
        XCTAssertEqual(display(b, at: t(15, 50)).phaseLabel, "Nap overdue")
    }

    func testTheWidgetsWordsEqualTheLiveActivitysForEveryPutDownPhase() {
        let b = awake()
        let cases: [(Date, LullActivityPhase, Bool)] = [(t(14, 0), .putDownSoon, false), (t(15, 25), .putDownSoon, true),
                                                         (t(15, 40), .putDownIdeal, true), (t(16, 5), .putDownOverdue, true)]
        for (now, phase, cue) in cases {
            let state = LullActivityAttributes.ContentState(babyName: "Theo", babyColorIndex: 0, showBabyName: false, phase: phase, inCueZone: cue)
            let live = LullActivityPresentation(babyId: theo, style: .full, state: state, now: now, calendar: cal)
            let shown = display(b, at: now)
            // LUL-79: parity is on the phase; the "… in" / "… soon" wording follows whether that surface shows a number
            XCTAssertEqual(LullActivityPresentation.withoutNumber(shown.phaseLabel), LullActivityPresentation.withoutNumber(live.phaseLabel), "phase \(phase)")
            if live.clock == .none { XCTAssertFalse(live.phaseLabel.hasSuffix(" in"), "no number on the Live Activity: \(live.phaseLabel)") }
            if shown.clock != .none, phase == .putDownSoon { XCTAssertTrue(shown.phaseLabel.hasSuffix(" in"), "a countdown on the widget: \(shown.phaseLabel)") }
        }
        let noCue = LullActivityPresentation(babyId: theo, style: .full, state: LullActivityAttributes.ContentState(babyName: "Theo", babyColorIndex: 0, showBabyName: false, phase: .putDownSoon, inCueZone: false), now: t(14, 0), calendar: cal)
        XCTAssertEqual(noCue.clock, .none); XCTAssertEqual(noCue.phaseLabel, "Nap soon", "the Live Activity shows no number before the cue zone")
        XCTAssertEqual(display(b, at: t(14, 0)).phaseLabel, "Nap in")
        XCTAssertEqual(display(b, at: t(15, 25)).phaseLabel, "Nap in")
        XCTAssertEqual(display(b, at: t(15, 40)).phaseLabel, "Nap now")
        XCTAssertEqual(display(b, at: t(16, 5)).phaseLabel, "Nap overdue")
    }

    func testTimersCountDownToIdealThenUpFromItWhenOverdue() {
        let b = awake()
        XCTAssertEqual(display(b, at: t(14, 0)).clock, .countDown(to: t(15, 35)))
        XCTAssertEqual(display(b, at: t(15, 40)).clock, .countDown(to: t(16, 0)), "ideal with a down-by counts down to it")
        XCTAssertEqual(display(b, at: t(16, 5)).clock, .countUp(from: t(15, 35)))
        XCTAssertEqual(display(b, at: t(16, 5)).targetLabel, "Was due 3:35p")
        XCTAssertEqual(display(b, at: t(14, 0)).targetLabel, "Ideal 3:35p")
    }

    func testAsleepAndFeedingWords() {
        let a = display(asleep(), at: t(14, 40))
        XCTAssertEqual(a.kind, .asleep); XCTAssertEqual(a.phaseLabel, "Asleep"); XCTAssertEqual(a.clock, .countUp(from: t(14, 10)))
        XCTAssertEqual(a.targetLabel, "Wake by 3:45p")
        var f = awake(); f.phase = "feeding"; f.startedAt = sec(t(14, 20))
        let d = display(f, at: t(14, 30))
        XCTAssertEqual(d.phaseLabel, "Feeding"); XCTAssertEqual(d.kind, .feeding)
    }

    func test24HourPhonesGetTwentyFourHourTimes() {
        Fmt.use24hOverride = true
        XCTAssertEqual(display(awake(), at: t(14, 0)).targetLabel, "Ideal 15:35")
    }

    func testStaleDateFormula() {
        let up = t(14, 0)
        XCTAssertEqual(WidgetDisplay.staleDate(awake(), updatedAt: up), t(16, 0).addingTimeInterval(2 * 3600), "min(updatedAt + 6h, downBy + 2h)")
        var far = awake(); far.downByAt = sec(t(23, 0)); far.idealAt = sec(t(22, 40))
        XCTAssertEqual(WidgetDisplay.staleDate(far, updatedAt: up), up.addingTimeInterval(6 * 3600))
        var night = asleep(); night.isNight = true
        XCTAssertEqual(WidgetDisplay.staleDate(night, updatedAt: up), up.addingTimeInterval(14 * 3600))
        XCTAssertEqual(WidgetDisplay.staleDate(asleep(), updatedAt: up), up.addingTimeInterval(6 * 3600))
    }

    func testAStaleSnapshotFallsBackToACalmOpenLullAndNeverShowsAbsurdOverdue() {
        let b = awake()
        let d = display(b, at: t(18, 1))
        XCTAssertEqual(d.kind, .stale)
        XCTAssertEqual(d.phaseLabel, "Open Lull")
        XCTAssertEqual(d.targetLabel, "Tap to refresh")
        XCTAssertEqual(d.clock, .none)
        XCTAssertNil(d.feedLine); XCTAssertNil(d.daySummary)
        let long = display(b, at: t(14, 0).addingTimeInterval(18 * 3600))
        XCTAssertEqual(long.kind, .stale, "never \"+18h overdue\"")
        XCTAssertEqual(display(b, at: t(17, 59)).phaseLabel, "Nap overdue")
    }

    func testTimelineEntriesFollowTheBoundariesWithNoNetwork() {
        let b = awake()
        let tl = WidgetDisplay.timeline(baby: b, updatedAt: t(14, 0), now: t(14, 0), calendar: cal)
        XCTAssertEqual(tl.entries.map(\.date), [t(14, 0), t(15, 20), t(15, 35), t(16, 0), t(18, 0)])
        XCTAssertEqual(tl.entries.map(\.display.phaseLabel), ["Nap in", "Nap in", "Nap now", "Nap overdue", "Open Lull"])
        XCTAssertEqual(tl.policy, .never, "once stale there is nothing left to reload")
    }

    func testTimelineSkipsBoundariesAlreadyPassedAndEndsAtStale() {
        let b = awake()
        let tl = WidgetDisplay.timeline(baby: b, updatedAt: t(15, 30), now: t(15, 36), calendar: cal)
        XCTAssertEqual(tl.entries.first?.display.phaseLabel, "Nap now")
        XCTAssertEqual(tl.entries.map(\.display.phaseLabel), ["Nap now", "Nap overdue", "Open Lull"])
        let asleepTl = WidgetDisplay.timeline(baby: asleep(), updatedAt: t(14, 0), now: t(14, 30), calendar: cal)
        XCTAssertEqual(asleepTl.entries.map(\.date), [t(14, 30), t(14, 45), t(15, 45), t(17, 45), t(20, 0)], "wake in, wake now, the 2 h overrun end, stale")
        XCTAssertEqual(asleepTl.entries.last?.display.kind, .stale)
        let fresh = WidgetDisplay.timeline(baby: asleep(), updatedAt: t(14, 0), now: t(14, 30), calendar: cal)
        XCTAssertEqual(fresh.policy, .never)
    }

    func testAStaleBabyGetsOneEntryAndNeverReloads() {
        let tl = WidgetDisplay.timeline(baby: awake(), updatedAt: t(1, 0), now: t(20, 0), calendar: cal)
        XCTAssertEqual(tl.entries.count, 1)
        XCTAssertEqual(tl.entries[0].display.kind, .stale)
        XCTAssertEqual(tl.policy, .never)
    }

    func testABabyWithNothingAheadRunsStraightToStaleAndNeverReloads() {
        var b = awake(); b.cueFromAt = nil; b.idealAt = nil; b.downByAt = nil
        let now = t(14, 0)
        let tl = WidgetDisplay.timeline(baby: b, updatedAt: now, now: now, calendar: cal)
        XCTAssertEqual(tl.entries.first?.display.phaseLabel, "Awake")
        XCTAssertEqual(tl.entries.last?.display.kind, .stale)
    }

    func testTheGaugeMovesAlongTheWindowAndGetsFreeEntriesBetweenBoundaries() {
        let b = awake()
        let d = display(b, at: t(14, 35))
        XCTAssertEqual(d.progress(at: t(14, 35)), 0, accuracy: 0.001)
        XCTAssertEqual(d.progress(at: t(15, 5)), 0.5, accuracy: 0.001)
        XCTAssertEqual(d.progress(at: t(16, 0)), 1, accuracy: 0.001)
        XCTAssertEqual(WidgetDisplay.openLull.progress(at: t(15)), 0)
        let tl = WidgetDisplay.timeline(baby: b, updatedAt: t(14, 0), now: t(15, 0), calendar: cal)
        let ticked = WidgetDisplay.ticked(tl.entries, baby: b, updatedAt: t(14, 0), every: 10 * 60, calendar: cal)
        XCTAssertEqual(ticked.map(\.date).prefix(4), [t(15, 0), t(15, 10), t(15, 20), t(15, 30)])
        XCTAssertEqual(ticked.map(\.display.phaseLabel).prefix(4), ["Nap in", "Nap in", "Nap in", "Nap in"])
        XCTAssertEqual(ticked.last?.display.kind, .stale)
        XCTAssertLessThanOrEqual(ticked.count, 60)
    }

    // MARK: Review fixes (PR #260)

    func testProductionProtectedFileCallsNoRequiredReasonFileAPI() throws {
        let ios = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: ios.appendingPathComponent("LullProtectedStorage/ProtectedFile.swift"), encoding: .utf8)
        XCTAssertFalse(source.contains("attributesOfItem"), "NSPrivacyAccessedAPICategoryFileTimestamp is declared by no production target")
        XCTAssertFalse(source.contains("protection(of"))
    }

    func testCountdownsNeverStartAfterTheMomentTheyAreDrawn() throws {
        for minutes in [95.0, 240.0, 30.0] {
            let now = t(10, 0)
            var b = awake()
            b.idealAt = sec(now.addingTimeInterval(minutes * 60)); b.cueFromAt = sec(now.addingTimeInterval((minutes - 15) * 60)); b.downByAt = nil
            b.windowStartAt = sec(now.addingTimeInterval((minutes - 60) * 60)); b.windowEndAt = b.idealAt
            let d = WidgetDisplay(baby: b, updatedAt: now, now: now, calendar: cal)
            let ideal = now.addingTimeInterval(minutes * 60)
            XCTAssertEqual(d.clock, .countDown(to: ideal))
            let start = try XCTUnwrap(d.countdownStart)
            XCTAssertLessThanOrEqual(start, now, "\(minutes) min away: a timer range that starts later sits at its full length")
            XCTAssertLessThan(start, ideal)
            let inline = d.inlineRange(end: ideal)
            XCTAssertLessThanOrEqual(inline.lowerBound, now)
            XCTAssertEqual(inline.upperBound, ideal)
            if case .progress(let bar) = d.track { XCTAssertEqual(bar.upperBound, ideal, "the bar keeps its own window") }
        }
    }

    func testTheClockRangeCoversEveryEntryOfATimeline() {
        let now = t(10, 0)
        var b = awake()
        b.idealAt = sec(now.addingTimeInterval(4 * 3600)); b.cueFromAt = sec(now.addingTimeInterval(3 * 3600 + 45 * 60)); b.downByAt = nil
        b.windowStartAt = sec(now.addingTimeInterval(3 * 3600)); b.windowEndAt = b.idealAt
        for e in WidgetDisplay.timeline(baby: b, updatedAt: now, now: now, calendar: cal).entries {
            if let start = e.display.countdownStart, e.display.countsDown { XCTAssertLessThanOrEqual(start, e.date) }
        }
    }

    func testTheCircularTimerIsCentredInTheRing() throws {
        let ios = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let views = try String(contentsOf: ios.appendingPathComponent("LullWidgetShared/LullWidgetViews.swift"), encoding: .utf8)
        let start = try XCTUnwrap(views.range(of: "struct LullLockCircularView"))
        let end = try XCTUnwrap(views.range(of: "struct LullLockRectangularView"))
        let circular = String(views[start.lowerBound..<end.lowerBound])
        XCTAssertTrue(circular.contains(".multilineTextAlignment(.center)"))
        XCTAssertTrue(circular.contains(".frame(maxWidth: .infinity, alignment: .center)"))
        XCTAssertTrue(circular.contains(".padding(.horizontal, 4)"))
        let rectangular = String(views[end.lowerBound...])
        XCTAssertFalse(rectangular.contains(".multilineTextAlignment(.center)"), "the other faces stay leading-aligned")
    }

    func testInlineAndLockViewsShowHoursInsteadOfRawMinutes() throws {
        let ios = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let views = try String(contentsOf: ios.appendingPathComponent("LullWidgetShared/LullWidgetViews.swift"), encoding: .utf8)
        XCTAssertFalse(views.contains("showsHours: false"), "135:00 and 480:00 would read as minutes")
        XCTAssertFalse(views.contains("countdownFrom: display.track.lowerBound"))
    }

    func testDeletingTheLastBabyWipesTheFileThroughTheRealStore() async throws {
        let mock = MockAPIClient(clock: { self.t(14, 0) })
        mock.calendar = cal
        mock.baby = BabyDTO(id: theo, name: "Theo", birthDate: "2026-05-12", dueDate: nil, feedingTypes: ["bottle"])
        let c = try LullSchema.container(inMemory: true)
        containers.append(c)
        let session = SessionStore(useKeychain: false); session.token = "t1"
        let store = AppStore(api: mock, context: c.mainContext, session: session, clock: { self.t(14, 0) }, calendar: cal)
        store.prefs = LogPrefs(defaults: UserDefaults(suiteName: "lull.widget.\(UUID().uuidString)")!)
        await store.refresh()
        XCTAssertEqual(store.currentBabyID, theo)
        let spy = Spy()
        let p = WidgetSnapshotPublisher(store: self.store(), build: { WidgetSnapshotBuilder.make(store: store, isFree: false) }, reload: { spy.reloads.append($0) }, wait: { _ in })
        store.onBabyRemoved = { p.babyRemoved() }
        p.publishNow()
        XCTAssertEqual(p.store.load()?.babies.map(\.id), [theo])
        store.forgetBaby(theo, name: "Theo")
        XCTAssertNil(WidgetSnapshotBuilder.make(store: store, isFree: false), "a removed baby is not resurrected from store.baby")
        XCTAssertNil(p.store.load())
        XCTAssertFalse(FileManager.default.fileExists(atPath: p.store.fileURL!.path))
        XCTAssertEqual(spy.reloads.last, .all)
    }

    func testBabyEditsAndAddsScheduleAWidgetUpdate() async throws {
        let mock = MockAPIClient(clock: { self.t(14, 0) })
        mock.calendar = cal
        mock.baby = BabyDTO(id: theo, name: "Theo", birthDate: nil, dueDate: nil, feedingTypes: [])
        let c = try LullSchema.container(inMemory: true)
        containers.append(c)
        let session = SessionStore(useKeychain: false); session.token = "t1"
        let store = AppStore(api: mock, context: c.mainContext, session: session, clock: { self.t(14, 0) }, calendar: cal)
        await store.refresh()
        var calls = 0
        store.onBabyEdited = { calls += 1 }
        store.babyEdited(BabyDTO(id: theo, name: "Theodore", birthDate: nil, dueDate: nil, feedingTypes: []))
        store.babyAdded(BabyDTO(id: mia, name: "Mia", birthDate: nil, dueDate: nil, feedingTypes: []))
        XCTAssertEqual(calls, 2)
    }

    func testAnAgedSnapshotWithTheSameContentIsRewrittenSoAStaleWidgetRecovers() {
        var plain = awake(); plain.cueFromAt = nil; plain.idealAt = nil; plain.downByAt = nil; plain.windowStartAt = nil; plain.windowEndAt = nil   // stale 6 h after the write
        let spy = Spy(); spy.current = snapshot([plain], updated: t(14, 0))
        let p = publisher(spy)
        p.publishNow()
        XCTAssertEqual(spy.reloads, [.widgets])
        spy.current = snapshot([plain], updated: t(14, 0).addingTimeInterval(7 * 3600))   // past the 6 h stale date, same content
        p.publishNow()
        XCTAssertEqual(spy.reloads, [.widgets, .widgets], "not skipped: the file's updatedAt moves, so the widget leaves \"Tap to refresh\"")
        XCTAssertEqual(p.store.load()?.updatedAt, sec(t(14, 0).addingTimeInterval(7 * 3600)))
        spy.current = snapshot([plain], updated: t(14, 0).addingTimeInterval(7 * 3600 + 120))
        p.publishNow()
        XCTAssertEqual(spy.reloads.count, 2, "fresh and unchanged: still skipped")
    }

    func testAnOldButNotStaleSnapshotIsAlsoRefreshedAfterAnHour() {
        var far = awake(); far.idealAt = sec(t(22, 0)); far.downByAt = sec(t(22, 30)); far.cueFromAt = sec(t(21, 45))
        let spy = Spy(); spy.current = snapshot([far], updated: t(14, 0))
        let p = publisher(spy)
        p.publishNow()
        spy.current = snapshot([far], updated: t(15, 30))
        p.publishNow()
        XCTAssertEqual(spy.reloads.count, 2)
    }

    func testGoingToTheBackgroundFlushesAPendingWriteAtOnce() async {
        let spy = Spy(); spy.current = snapshot([awake()])
        let p = publisher(spy)
        p.schedule()
        p.publishNow()   // what LullApp does on .background
        XCTAssertNotNil(p.store.load(), "written before publishNow returns")
        XCTAssertEqual(spy.reloads, [.widgets])
        await p.settle()
        XCTAssertEqual(spy.builds, 1, "the cancelled debounce does not build again")
        XCTAssertEqual(spy.reloads, [.widgets])
        let app = try? String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Lull/App/LullApp.swift"), encoding: .utf8)
        XCTAssertTrue(app?.contains("if p == .background { env.widgets.publishNow() }") == true)
    }

    func testTheKeyAllowListIsEnforcedOnWriteToo() throws {
        let good = try XCTUnwrap(WidgetSnapshotStore.encode(snapshot([awake()])))
        XCTAssertTrue(WidgetSnapshotStore.hasOnlyAllowedKeys(good))
        var top = try XCTUnwrap(JSONSerialization.jsonObject(with: good) as? [String: Any])
        top["authToken"] = "x"
        XCTAssertFalse(WidgetSnapshotStore.hasOnlyAllowedKeys(try JSONSerialization.data(withJSONObject: top)))
        var babies = try XCTUnwrap((JSONSerialization.jsonObject(with: good) as? [String: Any])?["babies"] as? [[String: Any]])
        babies[0]["email"] = "a@b.c"
        var top2 = try XCTUnwrap(JSONSerialization.jsonObject(with: good) as? [String: Any]); top2["babies"] = babies
        XCTAssertFalse(WidgetSnapshotStore.hasOnlyAllowedKeys(try JSONSerialization.data(withJSONObject: top2)))
        XCTAssertFalse(WidgetSnapshotStore.hasOnlyAllowedKeys(Data("[]".utf8)))
        let source = try String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("LullWidgetShared/WidgetSnapshot.swift"), encoding: .utf8)
        XCTAssertTrue(source.contains("hasOnlyAllowedKeys(data) else { return nil }"), "encode refuses a file with a key outside the allow-lists")
    }

    func testVoiceOverDropsTheNameAndTimesWhenPrivate() {
        let d = display(awake(), at: t(15, 25))
        // LUL-79: VoiceOver reads no number here, so the label is the "soon" form ("Nap in" on screen sits beside the timer)
        XCTAssertEqual(d.phaseLabel, "Nap in")
        XCTAssertEqual(d.spoken(includingName: true), "Theo. Nap soon. Ideal 3:35p")
        XCTAssertEqual(d.spoken(includingName: false, includingTarget: false), "Nap soon")
        let ios = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let views = (try? String(contentsOf: ios.appendingPathComponent("LullWidgetShared/LullWidgetViews.swift"), encoding: .utf8)) ?? ""
        XCTAssertTrue(views.contains("@Environment(\\.redactionReasons)"))
        XCTAssertFalse(views.contains("spoken(includingName: true)"), "no view speaks the name regardless of redaction")
    }

    func testAnOverdueNapStaysOverdueWhenTheSnapshotIsRebuilt() {
        let row = PlanRow(id: "n2", kind: PlanKind.nap, earliest: t(15, 25), likely: t(15, 35), latest: t(15, 50),
                          gradient: Gradient(cueFrom: t(15, 20), idealDown: t(15, 35), mustDownBy: t(16, 0)))
        let plan = PlanDTO(rows: [row], dayStart: t(7), createdAt: t(13))
        let info = BabyDTO(id: theo, name: "Theo", birthDate: nil, dueDate: nil, feedingTypes: [])
        let woke = EventDTO(id: "w", type: EventKind.sleep, start: t(12, 0), end: t(13, 30), updatedAt: t(13, 30))
        let now = t(16, 30)
        let b = WidgetSnapshotBuilder.baby(info: info, colorIndex: 0, events: [woke], plan: plan, now: now, calendar: cal)
        XCTAssertEqual(b.idealAt, sec(t(15, 35)), "the overdue row is kept, as on Home")
        XCTAssertEqual(display(b, at: now, updated: now).phaseLabel, "Nap overdue")
    }

    func testBoundariesPastTheStaleDateAreDroppedSoThereIsOneStaleEntry() {
        var b = awake(); b.cueFromAt = sec(t(23, 0)); b.idealAt = sec(t(23, 30)); b.downByAt = sec(t(23, 59))
        let tl = WidgetDisplay.timeline(baby: b, updatedAt: t(14, 0), now: t(14, 0), calendar: cal)
        XCTAssertEqual(tl.entries.count, 2, "now, then stale: the later boundaries would only draw Open Lull again")
        XCTAssertEqual(tl.entries.filter { $0.display.kind == .stale }.count, 1)
        XCTAssertEqual(tl.entries.last?.date, WidgetDisplay.staleDate(b, updatedAt: t(14, 0)))
    }

    func testTickedNeverExceedsItsLimit() {
        var night = asleep(); night.isNight = true
        let tl = WidgetDisplay.timeline(baby: night, updatedAt: t(14, 0), now: t(14, 30), calendar: cal)
        let ticked = WidgetDisplay.ticked(tl.entries, baby: night, updatedAt: t(14, 0), every: 60, limit: 60, calendar: cal)
        XCTAssertEqual(ticked.count, 60)
        XCTAssertEqual(ticked.last?.display.kind, .stale, "the stale entry always stays")
        XCTAssertEqual(ticked.first?.date, t(14, 30))
        let small = WidgetDisplay.ticked(tl.entries, baby: night, updatedAt: t(14, 0), every: 60, limit: 1, calendar: cal)
        XCTAssertEqual(small.count, tl.entries.count, "no room for ticks: the boundaries stay")
    }

    // MARK: 4. Multi-baby selection, and the privacy manifest

    func testNoConfiguredBabyFollowsTheActiveBaby() {
        let snap = snapshot([awake(), asleep()], active: mia)
        XCTAssertEqual(WidgetBabyResolver.resolve(snapshot: snap, configuredId: nil)?.id, mia)
        XCTAssertEqual(WidgetBabyResolver.resolve(snapshot: snapshot([awake(), asleep()], active: theo), configuredId: nil)?.id, theo)
    }

    func testAPinnedBabyResolvesOnItsOwn() {
        let snap = snapshot([awake(), asleep()], active: theo)
        XCTAssertEqual(WidgetBabyResolver.resolve(snapshot: snap, configuredId: mia)?.name, "Mia")
        XCTAssertEqual(WidgetBabyResolver.resolve(snapshot: snap, configuredId: mia.uppercased())?.name, "Mia")
    }

    func testADeletedPinnedBabyFallsBackToTheActiveBaby() {
        let snap = snapshot([awake()], active: theo)
        XCTAssertEqual(WidgetBabyResolver.resolve(snapshot: snap, configuredId: mia)?.id, theo)
        var noActive = snap; noActive.activeBabyId = nil
        XCTAssertEqual(WidgetBabyResolver.resolve(snapshot: noActive, configuredId: mia)?.id, theo, "then the first baby")
    }

    func testTheWidgetsPrivacyManifestTracksNothingAndCollectsNothing() throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("LullWidgets/Resources/PrivacyInfo.xcprivacy")
        let data = try Data(contentsOf: url)
        let plist = try XCTUnwrap(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
        XCTAssertEqual(plist["NSPrivacyTracking"] as? Bool, false)
        XCTAssertEqual((plist["NSPrivacyTrackingDomains"] as? [Any])?.count, 0)
        XCTAssertEqual((plist["NSPrivacyCollectedDataTypes"] as? [Any])?.count, 0)
        XCTAssertEqual((plist["NSPrivacyAccessedAPITypes"] as? [Any])?.count, 0, "LullWidgets calls no required-reason API (no UserDefaults)")
        XCTAssertEqual(Set(plist.keys), ["NSPrivacyTracking", "NSPrivacyTrackingDomains", "NSPrivacyCollectedDataTypes", "NSPrivacyAccessedAPITypes"])
        let ios = url.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        for f in swiftFiles(in: ios.appendingPathComponent("LullWidgets")) {
            XCTAssertFalse(try String(contentsOf: f, encoding: .utf8).contains("UserDefaults"), "\(f.lastPathComponent): a UserDefaults call needs a declared reason")
        }
    }

    func testTheWidgetExtensionKeepsOnlyTheAppGroup() throws {
        let ios = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let data = try Data(contentsOf: ios.appendingPathComponent("LullWidgets/Resources/LullWidgets.entitlements"))
        let plist = try XCTUnwrap(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
        XCTAssertEqual(plist["com.apple.security.application-groups"] as? [String], ["group.baby.lull.app"])
        XCTAssertEqual(plist.keys.count, 1, "no HealthKit, iCloud or Keychain sharing")
    }

    func testTheReleaseIPACheckLooksAtTheWidgetExtension() throws {
        let ios = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let fastfile = try String(contentsOf: ios.appendingPathComponent("fastlane/Fastfile"), encoding: .utf8)
        XCTAssertTrue(fastfile.contains("verify_widget_extension!(app_path)"))
        XCTAssertTrue(fastfile.contains("PlugIns\", \"LullWidgets.appex"))
        XCTAssertTrue(fastfile.contains("WidgetExtensionVerify.manifest_error"))
        XCTAssertTrue(fastfile.contains("WidgetExtensionVerify.forbidden_entitlements"))
    }

    func testTheBundleRegistersTheTwoNewWidgets() throws {
        let ios = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let bundle = try String(contentsOf: ios.appendingPathComponent("LullWidgets/LullWidgets.swift"), encoding: .utf8)
        XCTAssertTrue(bundle.contains("LullLiveActivityWidget()"))
        XCTAssertTrue(bundle.contains("LullHomeStatusWidget()"))
        XCTAssertTrue(bundle.contains("LullLockScreenWidget()"))
        let home = try String(contentsOf: ios.appendingPathComponent("LullWidgets/LullHomeWidgets.swift"), encoding: .utf8)
        XCTAssertTrue(home.contains(".supportedFamilies([.systemSmall, .systemMedium])"))
        XCTAssertFalse(home.contains(".systemLarge"), "systemLarge waits for v1.2")
        let lock = try String(contentsOf: ios.appendingPathComponent("LullWidgets/LullLockScreenWidgets.swift"), encoding: .utf8)
        XCTAssertTrue(lock.contains(".supportedFamilies([.accessoryCircular, .accessoryRectangular, .accessoryInline])"))
    }

    // MARK: LUL-156: Free-tier Widget & Live Activity parity

    func testLul156WidgetAndLiveActivityMatchFreeTierNightRule() {
        let info = BabyDTO(id: theo, name: "Theo", birthDate: "2026-05-12", dueDate: "2026-05-01", feedingTypes: ["bottle"])
        func sleep(_ id: String, _ start: Date, _ end: Date?) -> EventDTO {
            EventDTO(id: id, type: EventKind.sleep, start: start, end: end, updatedAt: start)
        }
        func widget(_ events: [EventDTO], at now: Date) -> WidgetBabySnapshot {
            WidgetSnapshotBuilder.baby(info: info, colorIndex: 0, events: events, plan: nil, now: now, calendar: cal, isFree: true)
        }
        func liveActivity(_ events: [EventDTO], at now: Date) -> LullActivityAttributes.ContentState? {
            let home = HomeModel.make(events: events, plan: nil, now: now, calendar: cal)
            return LiveActivityProjection.project(.init(babyName: info.name, colorIndex: 0, babyCount: 1, dreamFeedOn: false,
                                                        plan: nil, events: events, now: now, isNight: home.isNight))
        }

        // 1) 18:40-19:15 catnap -> Widget is day mode with "1 nap today · 35m"
        let catnap = [sleep("c", t(18, 40), t(19, 15))]
        let wCatnap = widget(catnap, at: t(19, 15))
        XCTAssertFalse(wCatnap.isNight)
        XCTAssertEqual(wCatnap.phase, WidgetBabySnapshot.Phase.awake.rawValue)
        XCTAssertEqual(wCatnap.daySummary, "1 nap today · 35m")

        // 2) Open from 18:45 -> day at 19:00 (Widget day + Live Activity nap), night at 20:00 (Widget night + Live Activity calm nil)
        let open1845 = [sleep("o", t(18, 45), nil)]
        let w1900 = widget(open1845, at: t(19, 0))
        XCTAssertFalse(w1900.isNight)
        XCTAssertEqual(w1900.daySummary, "1 nap today · 15m")
        XCTAssertEqual(liveActivity(open1845, at: t(19, 0))?.phaseKind, .nap)

        let w2000 = widget(open1845, at: t(20, 0))
        XCTAssertTrue(w2000.isNight)
        XCTAssertNil(w2000.daySummary, "provisional night is not counted as a nap")
        XCTAssertNil(liveActivity(open1845, at: t(20, 0)), "calm night has no nap Live Activity")

        // 3) Open from 19:15 -> provisional night at 20:00, then ended at 20:15 -> back to day + 1 nap today
        let open1915 = [sleep("o2", t(19, 15), nil)]
        XCTAssertTrue(widget(open1915, at: t(20, 0)).isNight)
        XCTAssertNil(liveActivity(open1915, at: t(20, 0)))
        let ended1915 = [sleep("o2", t(19, 15), t(20, 15))]
        let wEnded = widget(ended1915, at: t(20, 15))
        XCTAssertFalse(wEnded.isNight)
        XCTAssertEqual(wEnded.daySummary, "1 nap today · 1h")

        // 4) Open from 17:30 -> day at 21:59 (nap card), night at 22:01 (calm night)
        let open1730 = [sleep("o3", t(17, 30), nil)]
        XCTAssertFalse(widget(open1730, at: t(21, 59)).isNight)
        XCTAssertEqual(liveActivity(open1730, at: t(21, 59))?.phaseKind, .nap)
        XCTAssertTrue(widget(open1730, at: t(22, 1)).isNight)
        XCTAssertNil(widget(open1730, at: t(22, 1)).daySummary)
        XCTAssertNil(liveActivity(open1730, at: t(22, 1)))

        // 5) Continuation: 19:00-20:40 + 21:00-21:45 -> both night, 0 naps today
        let cont = [sleep("n1", t(19, 0), t(20, 40)), sleep("n2", t(21, 0), t(21, 45))]
        let wCont = widget(cont, at: t(22, 30))
        XCTAssertTrue(wCont.isNight)
        XCTAssertNil(wCont.daySummary)
    }

    // MARK: LUL-124: Widget daySummary parity for post-pre-5:00-waking night sleep (free + paid)

    func testLul124WidgetDaySummaryCountsPostPreFiveWakingAsNightBothTiers() {
        func d10(_ h: Int, _ m: Int) -> Date { cal.date(from: DateComponents(year: 2026, month: 12, day: 10, hour: h, minute: m))! }
        func d11(_ h: Int, _ m: Int) -> Date { cal.date(from: DateComponents(year: 2026, month: 12, day: 11, hour: h, minute: m))! }
        func sl(_ id: String, _ start: Date, _ end: Date, deleted: Bool = false) -> EventDTO {
            EventDTO(id: id, type: EventKind.sleep, start: start, end: end, updatedAt: start, deleted: deleted)
        }
        let paidPlan = PlanDTO(
            rows: [PlanRow(id: "bed", kind: PlanKind.bedtime, earliest: d10(19, 15), likely: d10(19, 30), latest: d10(19, 45))],
            dayStart: nil,
            createdAt: d10(14, 0)
        )
        let evalNow = d11(9, 0)

        for (label, p) in [("free", nil as PlanDTO?), ("paid", paidPlan)] {
            // 04:50 -> 05:05-07:00 (15 min) -> night (0 naps today)
            let e15 = [sl("s1", d10(20, 0), d11(4, 50)), sl("s2", d11(5, 5), d11(7, 0))]
            XCTAssertNil(WidgetSnapshotBuilder.daySummary(events: e15, plan: p, now: evalNow, calendar: cal), "\(label): 15 min gap is night")

            // 04:50 -> 05:20-06:45 (30 min) -> night (0 naps today)
            let e30 = [sl("s1", d10(20, 0), d11(4, 50)), sl("s2", d11(5, 20), d11(6, 45))]
            XCTAssertNil(WidgetSnapshotBuilder.daySummary(events: e30, plan: p, now: evalNow, calendar: cal), "\(label): 30 min gap is night")

            // 04:50 -> 05:25-06:45 (35 min) -> 1 nap today · 1h 20m
            let e35 = [sl("s1", d10(20, 0), d11(4, 50)), sl("s2", d11(5, 25), d11(6, 45))]
            XCTAssertEqual(WidgetSnapshotBuilder.daySummary(events: e35, plan: p, now: evalNow, calendar: cal), "1 nap today · 1h 20m", "\(label): 35 min gap is nap")

            // 05:10 -> 05:15-06:30 -> 1 nap today · 1h 15m
            let eLate = [sl("s1", d10(20, 0), d11(5, 10)), sl("s2", d11(5, 15), d11(6, 30))]
            XCTAssertEqual(WidgetSnapshotBuilder.daySummary(events: eLate, plan: p, now: evalNow, calendar: cal), "1 nap today · 1h 15m", "\(label): 05:10 waking -> nap")

            // Deleted 04:50 waking -> 05:05-07:00 -> 1 nap today · 1h 55m
            let eDel = [sl("s1", d10(20, 0), d11(4, 50), deleted: true), sl("s2", d11(5, 5), d11(7, 0))]
            XCTAssertEqual(WidgetSnapshotBuilder.daySummary(events: eDel, plan: p, now: evalNow, calendar: cal), "1 nap today · 1h 55m", "\(label): deleted waking ignored")

            // day_start at 04:55 -> 05:05-07:00 -> 1 nap today · 1h 55m
            let ds = EventDTO(id: "ds1", type: EventKind.dayStart, start: d11(4, 55), updatedAt: d11(4, 55))
            let eDs = [sl("s1", d10(20, 0), d11(4, 50)), ds, sl("s2", d11(5, 5), d11(7, 0))]
            XCTAssertEqual(WidgetSnapshotBuilder.daySummary(events: eDs, plan: p, now: evalNow, calendar: cal), "1 nap today · 1h 55m", "\(label): day_start breaks continuation")
        }
    }
}
