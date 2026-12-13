import XCTest
import SwiftData
@testable import Lull

/// A sleep's `plannedRow`: the plan row in force when it started, kept by the server after later plans drop it. Read from the server,
/// kept in the cache, and never sent back in a write.
@MainActor final class PlannedRowTests: XCTestCase {
    static var containers: [ModelContainer] = []
    let json = """
    {"id":"S1","type":"sleep","startAt":"2026-12-11T11:04:00Z","endAt":"2026-12-11T12:38:00Z","payload":{},"source":"tap",
     "updatedAt":"2026-12-11T12:38:00Z","rev":7,
     "plannedRow":{"id":"n2","kind":"nap","earliest":"2026-12-11T10:45:00Z","likely":"2026-12-11T11:00:00Z","latest":"2026-12-11T11:10:00Z",
       "why":"Nap 1 was short.","gradient":{"cueFrom":"2026-12-11T10:45:00Z","idealDown":"2026-12-11T11:00:00Z","mustDownBy":"2026-12-11T11:10:00Z",
       "shouldWakeBy":"2026-12-11T12:30:00Z"}}}
    """
    func decoder() -> JSONDecoder { LullJSON.decoder }

    func testASleepDecodesThePlanRowItWasPlannedWith() throws {
        let e = try decoder().decode(EventDTO.self, from: Data(json.utf8))
        let r = try XCTUnwrap(e.plannedRow)
        XCTAssertEqual(r.id, "n2"); XCTAssertEqual(r.kind, PlanKind.nap); XCTAssertEqual(r.why, "Nap 1 was short.")
        XCTAssertNotNil(r.gradient?.shouldWakeBy)
        // absent, or not a row: the event still decodes, without one
        let plain = try decoder().decode(EventDTO.self, from: Data(json.replacingOccurrences(of: "\"plannedRow\"", with: "\"other\"").utf8))
        XCTAssertNil(plain.plannedRow)
        let bad = try decoder().decode(EventDTO.self, from: Data(#"{"id":"s2","type":"sleep","startAt":"2026-12-11T11:04:00Z","plannedRow":{"id":3}}"#.utf8))
        XCTAssertNil(bad.plannedRow)
    }

    func testAWriteNeverSendsIt() throws {
        let e = try decoder().decode(EventDTO.self, from: Data(json.utf8))
        let body = String(decoding: try LullJSON.encoder.encode(e), as: UTF8.self)
        XCTAssertFalse(body.contains("plannedRow"), "the server's field: not part of a write")
    }

    func testTheCacheKeepsItAndALocalEditDoesNotDropIt() throws {
        let c = try LullSchema.container(inMemory: true); Self.containers.append(c)
        let e = try decoder().decode(EventDTO.self, from: Data(json.utf8))
        let row = CachedEvent(e)
        c.mainContext.insert(row)
        XCTAssertEqual(row.dto.plannedRow?.id, "n2")
        // an edit made on this phone carries no snapshot: the cached one stays (the server keeps it too)
        var edited = row.dto; edited.plannedRow = nil; edited.end = edited.end?.addingTimeInterval(300)
        row.apply(edited)
        XCTAssertEqual(row.dto.plannedRow?.id, "n2")
        XCTAssertEqual(row.dto.end, e.end?.addingTimeInterval(300))
    }

    // MARK: The mock server keeps it, as the server does

    func testTheMocksPastNapsCarryTheirPlanRowAndAnEditKeepsIt() async throws {
        // the mock seeds its day as it is made, in the phone's calendar: the test's times are in it too
        let cal = Calendar.current
        let now = cal.date(from: DateComponents(year: 2026, month: 12, day: 11, hour: 16, minute: 0))!
        let mock = MockAPIClient(clock: { now }, seed: true)
        let nap = try XCTUnwrap(mock.events["seed-nap0"])
        XCTAssertEqual(nap.plannedRow?.kind, PlanKind.nap, "the morning nap's row, though today's plan has dropped it")
        XCTAssertNil(mock.plan.rows.first { $0.id == nap.plannedRow?.id }, "not in the plan any more")
        // a new sleep gets the plan's row for it when stored (the 3:45 nap), and an edit from the phone (which never sends the field) keeps it
        let sleep = EventDTO(type: EventKind.sleep, start: cal.date(bySettingHour: 15, minute: 40, second: 0, of: now)!,
                             end: cal.date(bySettingHour: 15, minute: 55, second: 0, of: now)!, payload: ["location": "crib"], updatedAt: now)
        let pushed = try await mock.pushEvents([sleep])
        let stored = try XCTUnwrap(pushed.results.first?.event, "\(mock.rejectedByValidation)")
        XCTAssertEqual(stored.plannedRow?.id, "p-n3")
        var edit = stored; edit.plannedRow = nil; edit.end = edit.end?.addingTimeInterval(300); edit.updatedAt = now.addingTimeInterval(60)
        let r = try await mock.patchEvent(edit)
        XCTAssertEqual(r.event.plannedRow?.id, "p-n3")
        XCTAssertEqual(mock.events[stored.id]?.plannedRow?.id, "p-n3")
    }
}
