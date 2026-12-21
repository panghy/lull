import XCTest
@testable import LullWatch

/// LUL-70 (PR-b): the new rectangular complication: the phase and its timer, "Awake 2 hr, 5 min", and the baby's colour dot. No name (CEO
/// decision, Dec 20: "No names on the watch face" stays).
final class Lul70RectangularComplicationTests: XCTestCase {
    let now = Fixture.now
    let a = Fixture.baby1

    func widgetSource() throws -> String {
        try String(contentsOfFile: #filePath.replacingOccurrences(of: "LullWatchTests/Lul70RectangularComplicationTests.swift",
                                                                 with: "LullWatchWidgets/LullWatchWidgets.swift"), encoding: .utf8)
    }

    func testTheRectangularFamilyIsAddedAndTheOthersKept() throws {
        let src = try widgetSource()
        XCTAssertTrue(src.contains(".supportedFamilies([.accessoryCircular, .accessoryCorner, .accessoryRectangular])"))
        XCTAssertTrue(src.contains("case .accessoryRectangular: rectangular"))
        XCTAssertTrue(src.contains(".description(\"Asleep or awake, and for how long. No names on the watch face.\")"))
        let start = try XCTUnwrap(src.range(of: "private var rectangular: some View {"))
        let end = try XCTUnwrap(src.range(of: "\n    }\n", range: start.upperBound..<src.endIndex))
        let body = String(src[start.upperBound..<end.lowerBound])
        XCTAssertTrue(body.contains("babyColorIndex"), "the colour dot")
        XCTAssertTrue(body.contains("Fmt.elapsedText(since:"), "the system's self-updating elapsed time, one definition")
        XCTAssertFalse(body.lowercased().contains("name"), "nothing that names the baby")
    }

    func testTheFaceCarriesTheElapsedTimeAndTheColourSlotButNoName() throws {
        let woke = Fixture.sleep(open: false, start: now.addingTimeInterval(-7200))
        let soon = PlanRow(id: "n", kind: PlanKind.nap, earliest: now.addingTimeInterval(-180), likely: now.addingTimeInterval(720), latest: now.addingTimeInterval(1800))
        let baby = ComplicationPayloadBuilder.Baby(id: a, name: "Arden", events: [woke], plan: PlanDTO(rows: [soon]), colorIndex: 3)
        let entry = try XCTUnwrap(ComplicationPayloadBuilder.entry(baby, now: now, isFree: false))
        XCTAssertEqual(entry.snapshot.elapsedSince, now.addingTimeInterval(-6000))
        XCTAssertEqual(entry.snapshot.elapsedWord, "Awake")
        XCTAssertEqual(entry.snapshot.babyColorIndex, 3)
        XCTAssertEqual(entry.babyColorIndex, 3)
        let data = try XCTUnwrap(ComplicationStore.encodePayload(ComplicationPayload(activeBabyId: a, updatedAt: now, babies: [entry])))
        XCTAssertTrue(ComplicationStore.hasOnlyAllowedKeys(data))
        XCTAssertEqual(ComplicationStore.decodePayload(data)?.babies.first?.snapshot, entry.snapshot, "round trip")
        XCTAssertEqual(ComplicationAccessibility.label(entry.snapshot), "Lull, Nap soon", "VoiceOver: still the generic phase only")
        XCTAssertFalse(Mirror(reflecting: entry.snapshot).children.contains { ($0.label ?? "").lowercased().contains("name") })
        // no colour known (an older phone): no slot, no dot
        let plain = ComplicationPayloadBuilder.Baby(id: a, name: "Arden", events: [woke], plan: nil)
        XCTAssertNil(try XCTUnwrap(ComplicationPayloadBuilder.entry(plain, now: now, isFree: false)).snapshot.babyColorIndex)
    }

    func testAnOlderFileWithoutTheNewKeysStillDecodes() throws {
        let json = #"{"phaseIcon":"moon.zzz.fill","targetDate":1800000000,"phaseLabel":"Asleep","updatedAt":1800000000,"tint":"asleep"}"#
        let d = JSONDecoder(); d.dateDecodingStrategy = .secondsSince1970
        let c = try d.decode(ComplicationSnapshot.self, from: Data(json.utf8))
        XCTAssertNil(c.elapsedSince); XCTAssertNil(c.elapsedWord); XCTAssertNil(c.babyColorIndex)
    }

    /// A new elapsed time or colour redraws the face (and is written and pushed again).
    func testTheElapsedTimeAndColourCountAsContent() {
        let face = ComplicationSnapshot(phaseIcon: "sun.max.fill", targetDate: nil, phaseLabel: "Awake", updatedAt: now, tint: .awake,
                                        elapsedSince: now.addingTimeInterval(-600), elapsedWord: "Awake", babyColorIndex: 1)
        var later = face; later.updatedAt = now.addingTimeInterval(60)
        XCTAssertFalse(face.differsInContent(from: later))
        var woke = face; woke.elapsedSince = now
        XCTAssertTrue(face.differsInContent(from: woke))
        var word = face; word.elapsedWord = "Asleep"
        XCTAssertTrue(face.differsInContent(from: word))
        var colour = face; colour.babyColorIndex = 4
        XCTAssertTrue(face.differsInContent(from: colour))
    }

    @MainActor func testTheWatchPublishesEachBabysColourSlot() throws {
        let b = Fixture.baby2
        var s = Fixture.snapshot(babies: [Fixture.baby(a, "Arden"), Fixture.baby(b, "Mia", color: 5)])
        s.events[b] = [Fixture.sleep(open: true)]
        let store = Fixture.store(snapshot: s)
        store.publishComplication()
        let p = try XCTUnwrap(store.complication.loadPayload())
        XCTAssertEqual(p.babies.map(\.snapshot.babyColorIndex), [0, 5])
        XCTAssertNil(p.babies[1].snapshot.elapsedWord, "a plain nap: the timer already counts up from its start")
    }
}
