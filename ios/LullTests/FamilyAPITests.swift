import XCTest
@testable import Lull

/// The family routes (ios/API.md): the account and its members, invites, joining, leaving, and the roles.
@MainActor final class FamilyAPITests: XCTestCase {
    func mock() -> MockAPIClient { MockAPIClient(clock: { Date(timeIntervalSince1970: 1_800_000_000) }) }

    // MARK: Decoding

    func testTheAccountDecodesMembersWithRoles() throws {
        let json = #"{"member":{"id":"m1","displayName":"Clement","role":"owner"},"members":[{"id":"m1","displayName":"Clement","role":"owner"},{"id":"m2","role":"caregiver"}]}"#
        let a = try LullJSON.decoder.decode(AccountDTO.self, from: Data(json.utf8))
        XCTAssertEqual(a.member.id, "m1")
        XCTAssertEqual(a.members.map(\.role), [.owner, .caregiver])
        XCTAssertNil(a.members[1].displayName, "a member without a name yet")
    }

    func testAnUnknownRoleIsACaregiver() throws {
        let json = #"{"id":"m3","role":"guest"}"#
        XCTAssertEqual(try LullJSON.decoder.decode(MemberDTO.self, from: Data(json.utf8)).role, .caregiver)
    }

    func testTheInviteAndItsPreviewDecode() throws {
        let inv = try LullJSON.decoder.decode(InviteResponse.self, from: Data(#"{"invite":{"id":"i1","token":"tok","url":"https://lull.family/join/tok","expiresAt":"2026-12-14T08:00:00.000Z"}}"#.utf8)).invite
        XCTAssertEqual(inv.url.absoluteString, "https://lull.family/join/tok")
        let p = try LullJSON.decoder.decode(InvitePreviewDTO.self, from: Data(#"{"inviterName":"Clement","babyNames":["Theo","Mia"]}"#.utf8))
        XCTAssertEqual(p.babyNames, ["Theo", "Mia"])
    }

    func testTheAcceptAnswerHasTheFamilyMembersAndBabies() throws {
        let json = #"{"family":{"id":"f1"},"member":{"id":"m9","displayName":"Sam","role":"caregiver"},"members":[{"id":"m1","role":"owner"},{"id":"m9","displayName":"Sam","role":"caregiver"}],"babies":[{"id":"b1","name":"Theo","feedingTypes":[]}]}"#
        let a = try LullJSON.decoder.decode(AcceptInviteResponse.self, from: Data(json.utf8))
        XCTAssertEqual(a.member.role, .caregiver); XCTAssertEqual(a.babies.map(\.name), ["Theo"])
    }

    func testTheUniversalLinkIsRecognisedAndYieldsTheToken() {
        XCTAssertEqual(InviteLink.token(from: URL(string: "https://lull.family/join/abc123")!), "abc123")
        XCTAssertEqual(InviteLink.token(from: URL(string: "https://lull.family/join/abc123/")!), "abc123")
        XCTAssertNil(InviteLink.token(from: URL(string: "https://lull.family/openrouter/callback?code=x")!))
        XCTAssertNil(InviteLink.token(from: URL(string: "https://evil.example/join/abc123")!), "only lull.family")
        XCTAssertNil(InviteLink.token(from: URL(string: "https://lull.family/join/")!))
    }

    func testAScannedCodeIsTheInviteURLOrABareToken() {
        XCTAssertEqual(InviteLink.token(fromScan: "https://lull.family/join/abc123"), "abc123")
        XCTAssertNil(InviteLink.token(fromScan: "https://example.com/other"), "a code that is not an invite")
        XCTAssertNil(InviteLink.token(fromScan: "hello"))
    }

    // MARK: The mock server

    func testYouStartAsTheOnlyOwner() async throws {
        let a = try await mock().account()
        XCTAssertEqual(a.members.count, 1); XCTAssertEqual(a.member.role, .owner)
    }

    func testAnOwnerMakesAnInviteThatExpiresInADay() async throws {
        let m = mock()
        let inv = try await m.createInvite()
        XCTAssertEqual(inv.expiresAt.timeIntervalSince(Date(timeIntervalSince1970: 1_800_000_000)), 86_400, accuracy: 1)
        XCTAssertTrue(inv.url.absoluteString.hasSuffix("/join/" + inv.token))
        let p = try await m.previewInvite(token: inv.token)
        XCTAssertEqual(p.inviterName, "Clement"); XCTAssertFalse(p.babyNames.isEmpty)
    }

    func testACaregiverCannotInviteOrRemoveOrPromote() async throws {
        let m = mock(); m.becomeCaregiver()
        for call: () async throws -> Void in [{ _ = try await m.createInvite() }, { try await m.cancelInvite(id: "x") }, { try await m.removeMember(id: "m-owner") }, { _ = try await m.makeOwner(memberID: "m-owner") }] {
            do { try await call(); XCTFail("refused") } catch let e as APIError { XCTAssertEqual(e.code, "owner_required") }
        }
    }

    func testSomeoneJoiningMyInviteUsesItUp() async throws {
        let m = mock(); let inv = try await m.createInvite()
        m.simulateJoin(name: "Sam")
        let a = try await m.account()
        XCTAssertEqual(a.members.map(\.displayName), ["Clement", "Sam"]); XCTAssertEqual(a.members.last?.role, .caregiver)
        do { _ = try await m.previewInvite(token: inv.token); XCTFail("used") } catch let e as APIError { XCTAssertEqual(e.code, "invite_used") }
        do { try await m.cancelInvite(id: inv.id); XCTFail("used") } catch let e as APIError { XCTAssertEqual(e.code, "invite_used") }
    }

    func testJoiningAnotherFamilyNeedsAConfirmationWhenYouHaveData() async throws {
        let m = mock(); m.prepareInvite(token: "tok", inviter: "Jordan", babies: ["Theo", "Mia"])
        do { _ = try await m.acceptInvite(token: "tok", leaveAndDelete: false); XCTFail("needs confirmation") }
        catch let e as APIError { XCTAssertEqual(e.code, "leave_confirmation_required") }
        let r = try await m.acceptInvite(token: "tok", leaveAndDelete: true)
        XCTAssertEqual(r.member.role, .caregiver); XCTAssertEqual(r.babies.map(\.name), ["Theo", "Mia"])
        XCTAssertEqual(r.members.map(\.displayName), ["Jordan", "Clement"])
        let a = try await m.account()
        XCTAssertEqual(a.member.role, .caregiver)
    }

    func testAnExpiredInviteIsRefused() async throws {
        let m = mock(); let inv = try await m.createInvite()
        m.advance(by: 86_400 + 5)
        do { _ = try await m.previewInvite(token: inv.token); XCTFail("expired") } catch let e as APIError { XCTAssertEqual(e.code, "invite_expired") }
    }

    func testTheLastOwnerCannotLeaveWhileOthersRemain() async throws {
        let m = mock(); _ = try await m.createInvite(); m.simulateJoin(name: "Sam")
        do { try await m.leaveFamily(); XCTFail("blocked") } catch let e as APIError { XCTAssertEqual(e.code, "owner_must_transfer") }
        let sam = try await m.account().members.first { $0.displayName == "Sam" }!
        _ = try await m.makeOwner(memberID: sam.id)
        try await m.leaveFamily()
        XCTAssertTrue(m.leftFamily)
    }

    func testRemovingACaregiverAndYourselfNot() async throws {
        let m = mock(); _ = try await m.createInvite(); m.simulateJoin(name: "Sam")
        let a = try await m.account()
        do { try await m.removeMember(id: a.member.id); XCTFail("self") } catch let e as APIError { XCTAssertEqual(e.code, "cannot_remove_self") }
        let sam = a.members.first { $0.displayName == "Sam" }!
        try await m.removeMember(id: sam.id)
        let after = try await m.account()
        XCTAssertEqual(after.members.count, 1)
    }

    func testTheDisplayNameIsPatched() async throws {
        let m = mock()
        let a = try await m.setDisplayName("Clem")
        XCTAssertEqual(a.member.displayName, "Clem")
    }
}
