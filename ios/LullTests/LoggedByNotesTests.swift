import XCTest
import SwiftData
@testable import Lull

/// "Logged by" (from the event's memberId and the family's members) and the note on feeds, diapers and sleeps.
@MainActor final class LoggedByNotesTests: XCTestCase {
    var cal: Calendar = {
        var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c
    }()
    var clockNow: Date!
    var containers: [ModelContainer] = []

    override func setUp() async throws {
        clockNow = cal.date(from: DateComponents(year: 2026, month: 12, day: 11, hour: 14, minute: 50))!
    }

    func makeStore(mock: MockAPIClient? = nil) throws -> (AppStore, MockAPIClient) {
        let mock = mock ?? MockAPIClient(clock: { self.clockNow }, seed: false)
        mock.calendar = cal
        let c = try LullSchema.container(inMemory: true)
        containers.append(c)
        let session = SessionStore(useKeychain: false); session.token = "t1"
        let store = AppStore(api: mock, context: c.mainContext, session: session, clock: { self.clockNow }, calendar: cal)
        store.prefs = LogPrefs(defaults: UserDefaults(suiteName: "lull.notes.\(UUID().uuidString)")!)
        return (store, mock)
    }

    // MARK: The note

    func testANoteIsOneLineTrimmedAndAtMost280Characters() {
        XCTAssertEqual(NoteText.clean("  fussy\nafter the\tbottle  "), "fussy after the bottle", "no control characters: the server refuses them")
        XCTAssertNil(NoteText.clean("   \n "))
        XCTAssertNil(NoteText.clean(nil))
        XCTAssertEqual(NoteText.clean(String(repeating: "a", count: 300))?.count, 280)
        let emoji = String(repeating: "👶", count: 150)   // 300 UTF-16 units: the server counts those
        let cut = NoteText.clean(emoji)!
        XCTAssertLessThanOrEqual(cut.utf16.count, 280)
        XCTAssertTrue(cut.allSatisfy { $0 == "👶" }, "no half emoji")
        XCTAssertEqual(NoteText.limit("abc\ndef"), "abc def", "typing a return in the field gives a space")
    }

    func testTheEditorReadsAndWritesTheNote() {
        let s = clockNow.addingTimeInterval(-3600)
        let bottle = EventDTO(id: "b0000000-0000-4000-8000-000000000001", type: EventKind.bottle, start: s, end: s,
                              payload: ["milk": "formula", "takenMl": 120, "offeredMl": 120, "note": "spat up a little"], updatedAt: s)
        var d = EventDraft(event: bottle)
        XCTAssertEqual(d.note, "spat up a little")
        d.note = "  spat up\na lot "
        XCTAssertEqual(d.event(id: bottle.id).payload["note"], "spat up a lot")
        d.note = "  "
        XCTAssertNil(d.event(id: bottle.id).payload["note"], "an empty note is removed")
        for type in [EventKind.breast, EventKind.diaper, EventKind.sleep] {
            var x = EventDraft(now: s); x.type = type; x.note = "ok"
            XCTAssertEqual(x.payload["note"], "ok", type)
        }
        XCTAssertTrue(EventDraft.takesNote(EventKind.bottle) && EventDraft.takesNote(EventKind.diaper) && EventDraft.takesNote(EventKind.breast))
        XCTAssertFalse(EventDraft.takesNote(EventKind.stir))
    }

    func testTheLogSheetsSendTheNote() throws {
        let (store, _) = try makeStore()
        let b = store.logBottle(ml: 90, milk: "formula", offered: nil, at: clockNow, note: " hungry again\n")
        XCTAssertEqual(b.payload["note"], "hungry again")
        let d = store.logDiaper(kind: "wet", at: clockNow, note: "rash")
        XCTAssertEqual(d.payload["note"], "rash")
        let n = store.logDiaper(kind: "wet", at: clockNow, note: "  ")
        XCTAssertNil(n.payload["note"])
        let f = store.startFeed(side: "left", at: clockNow, note: "latched well")
        XCTAssertEqual(f.payload["note"], "latched well")
        XCTAssertEqual(store.finishFeed()?.payload["note"], "latched well", "the note stays when the feed ends")
    }

    func testANoteReadsOnOneLine() {
        let e = EventDTO(type: EventKind.diaper, start: clockNow, payload: ["kind": "wet", "note": "rash on the left"])
        XCTAssertEqual(EventText.note(e), "rash on the left")
        XCTAssertNil(EventText.note(EventDTO(type: EventKind.diaper, start: clockNow, payload: ["kind": "wet", "note": "  "])))
    }

    // MARK: Logged by

    let me = MemberDTO(id: "m1", displayName: "Clement", role: .owner)
    let sam = MemberDTO(id: "m2", displayName: "Sam", role: .caregiver)
    let unnamed = MemberDTO(id: "m3", displayName: nil, role: .caregiver)
    var account: AccountDTO { AccountDTO(member: me, members: [me, sam, unnamed]) }

    func testLoggedByIsTheOtherMembersNameOrNothing() {
        XCTAssertNil(LoggedBy.text(memberId: "m1", account: account), "your own entry: nothing")
        XCTAssertEqual(LoggedBy.text(memberId: "M2", account: account), "Sam", "ids are compared lower-cased")
        XCTAssertNil(LoggedBy.text(memberId: "m3", account: account), "a member without a name: nothing")
        XCTAssertNil(LoggedBy.text(memberId: "m9", account: account), "unknown: nothing")
        XCTAssertNil(LoggedBy.text(memberId: nil, account: account))
        XCTAssertNil(LoggedBy.text(memberId: "m2", account: nil), "before the members are known")
        let blank = AccountDTO(member: me, members: [me, MemberDTO(id: "m4", displayName: "  ", role: .caregiver)])
        XCTAssertNil(LoggedBy.text(memberId: "m4", account: blank))
        let upper = AccountDTO(member: MemberDTO(id: "M1", displayName: "Clement", role: .owner),
                               members: [MemberDTO(id: "M1", displayName: "Clement", role: .owner), MemberDTO(id: "M2", displayName: "Sam", role: .caregiver)])
        XCTAssertNil(LoggedBy.text(memberId: "m1", account: upper), "the account's ids may be upper-case")
        XCTAssertEqual(LoggedBy.text(memberId: "m2", account: upper), "Sam")
    }

    func testTheEventCarriesItsMemberButNeverSendsIt() throws {
        let json = #"{"id":"A1","type":"diaper","startAt":"2026-12-11T10:00:00Z","payload":{"kind":"wet"},"memberId":"M2","updatedAt":"2026-12-11T10:00:00Z"}"#
        let e = try LullJSON.decoder.decode(EventDTO.self, from: Data(json.utf8))
        XCTAssertEqual(e.memberId, "m2")
        let sent = String(data: try LullJSON.encoder.encode(e), encoding: .utf8)!
        XCTAssertFalse(sent.contains("memberId"), "PATCH is strict on the server: the app never sends it")
    }

    func testTheCacheKeepsTheMemberAcrossALocalEdit() throws {
        let (store, mock) = try makeStore()
        mock.memberForWrites = "m2"
        let e = store.logDiaper(kind: "wet", at: clockNow)
        let exp = expectation(description: "flush")
        Task { await store.flush(); exp.fulfill() }
        wait(for: [exp], timeout: 5)
        XCTAssertEqual(store.event(id: e.id)?.memberId, "m2", "the server's answer says who logged it")
        var edit = store.event(id: e.id)!
        edit.memberId = nil; edit.payload["kind"] = "dirty"
        store.update(edit)
        XCTAssertEqual(store.event(id: e.id)?.memberId, "m2", "a local edit does not know the member: it keeps it")
        XCTAssertEqual(store.event(id: e.id)?.payload["kind"], "dirty")
    }

    func testTheIPadGroupRowsCarryTheNoteAndWhoLoggedIt() {
        let a = EventDTO(type: EventKind.bottle, start: clockNow, end: clockNow, payload: ["milk": "formula", "takenMl": 60, "offeredMl": 60, "note": "slow"], memberId: "m2")
        let b = EventDTO(type: EventKind.diaper, start: clockNow.addingTimeInterval(60), end: clockNow.addingTimeInterval(60), payload: ["kind": "wet"], memberId: "m1")
        let g = PadEntryGroup(entries: [a, b], events: [a, b], isNight: false, calendar: cal, account: account)
        XCTAssertEqual(g.rows.map(\.note), ["slow", nil])
        XCTAssertEqual(g.rows.map(\.loggedBy), ["Sam", nil])
        XCTAssertEqual(PadEntryGroup(entries: [a], events: [a], isNight: false, calendar: cal).rows.first?.loggedBy, nil, "no members known")
    }

    // MARK: The account

    func testLoggedByReadsTheFamilysMembersAndYourNameSavesThroughIt() async throws {
        let (store, mock) = try makeStore()
        let family = FamilyModel(api: mock, defaults: UserDefaults(suiteName: "lull.notes.family.\(UUID().uuidString)")!, clock: { self.clockNow }, calendar: cal)
        store.familyAccount = { family.account }
        let event = EventDTO(type: EventKind.diaper, start: clockNow, payload: ["kind": "wet"], memberId: "m-sam")
        XCTAssertNil(store.loggedBy(event), "before the members are known")
        mock.addPartner()
        await family.load()
        XCTAssertEqual(store.loggedBy(event), "Sam")
        XCTAssertNil(store.loggedBy(EventDTO(type: EventKind.diaper, start: clockNow, payload: ["kind": "wet"], memberId: "M-ME")))
        XCTAssertEqual(DisplayName.problem(""), "Add your name.")
        XCTAssertEqual(DisplayName.problem(String(repeating: "a", count: 41)), "At most 40 characters.")
        XCTAssertNil(DisplayName.problem("  Alex  "))
        // Your name goes through the family model, the one owner of PATCH /api/account
        let saved = await family.setName(DisplayName.clean("  Alex "))
        XCTAssertTrue(saved)
        XCTAssertEqual(mock.members.first { $0.id == "m-me" }?.displayName, "Alex", "trimmed")
        XCTAssertEqual(family.account?.member.displayName, "Alex")
    }

    func testANameIsCountedAsTheServerCountsIt() {
        XCTAssertNil(DisplayName.problem(String(repeating: "a", count: 40)))
        XCTAssertNotNil(DisplayName.problem(String(repeating: "👶", count: 21)), "21 emoji are 42 UTF-16 units")
    }
}

/// LUL-35: the sender on an Ask Lull message.
@MainActor final class ChatSenderTests: XCTestCase {
    private func decode(_ json: String) throws -> ChatMessageDTO {
        let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601
        return try d.decode(ChatMessageDTO.self, from: Data(json.utf8))
    }

    func testMemberIdDecodesLowerCased() throws {
        let m = try decode(#"{"id":"1","kind":"parent","text":"hi","createdAt":"2026-12-11T14:50:00Z","memberId":"ABC-DEF"}"#)
        XCTAssertEqual(m.memberId, "abc-def")
    }

    func testMemberIdAbsentStaysNil() throws {
        let m = try decode(#"{"id":"1","kind":"parent","text":"hi","createdAt":"2026-12-11T14:50:00Z"}"#)
        XCTAssertNil(m.memberId)
    }

    func testCachedMessageKeepsMemberIdThroughEncodeAndDecode() throws {
        let m = ChatMessageDTO(id: "1", kind: "parent", text: "hi", createdAt: Date(timeIntervalSince1970: 1_800_000_000), memberId: "m2")
        let e = JSONEncoder(); e.dateEncodingStrategy = .iso8601
        let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601
        let back = try d.decode(ChatMessageDTO.self, from: try e.encode(m))
        XCTAssertEqual(back.memberId, "m2")
        XCTAssertEqual(back.text, "hi")
    }

    func testSenderOnAChatMessageIsTheOtherMembersNameOrNothing() {
        let me = MemberDTO(id: "m1", displayName: "Clement", role: .owner)
        let sam = MemberDTO(id: "m2", displayName: "Sam", role: .caregiver)
        let blank = MemberDTO(id: "m3", displayName: "  ", role: .caregiver)
        let account = AccountDTO(member: me, members: [me, sam, blank])
        func sender(_ id: String?) -> String? {
            LoggedBy.text(memberId: ChatMessageDTO(kind: "parent", text: "x", memberId: id).memberId, account: account)
        }
        XCTAssertEqual(sender("m2"), "Sam")
        XCTAssertNil(sender("m1")); XCTAssertNil(sender(nil)); XCTAssertNil(sender("m9")); XCTAssertNil(sender("m3"))
    }

    func testSpokenParentMessageHasNoDoubledPunctuation() {
        XCTAssertEqual(ChatView.spokenParent("hi", sender: "Sam"), "hi. Sent by Sam")
        XCTAssertEqual(ChatView.spokenParent("hi.", sender: "Sam"), "hi. Sent by Sam")
        XCTAssertEqual(ChatView.spokenParent("really?", sender: "Sam"), "really? Sent by Sam")
        XCTAssertEqual(ChatView.spokenParent("hi", sender: nil), "hi")
    }
}
