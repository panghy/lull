import XCTest
@testable import Lull

/// Joining a family from an invite: the link, the preview, the confirmation, the leave question and the name.
@MainActor final class JoinModelTests: XCTestCase {
    func make(signedIn: Bool = true, data: Bool = false) -> (JoinModel, MockAPIClient, Box) {
        let api = MockAPIClient(clock: { Date(timeIntervalSince1970: 1_800_000_000) })
        api.hasFamilyData = data
        api.prepareInvite(token: "tok1", inviter: "Jordan", babies: ["Theo", "Mia"])
        let box = Box(); box.signedIn = signedIn
        let m = JoinModel(api: api, signedIn: { box.signedIn })
        m.onJoined = { box.joined = $0 }
        m.setName = { name in box.name = name; return true }
        m.onAbandon = { box.abandoned += 1 }
        return (m, api, box)
    }
    final class Box { var signedIn = true; var joined: AcceptInviteResponse?; var name: String?; var abandoned = 0 }

    // MARK: The link

    func testALinkAndAScanGiveTheSameToken() {
        XCTAssertEqual(InviteLink.token(from: URL(string: "https://lull.family/join/abc")!), "abc")
        XCTAssertNil(InviteLink.token(from: URL(string: "https://evil.example/join/abc")!))
        XCTAssertNil(InviteLink.token(fromScan: "hello"))
    }

    func testAPastedLinkIsAcceptedAndAnythingElseIsRefused() async {
        let (m, _, _) = make()
        m.start()
        await m.handleScan("not a link")
        XCTAssertEqual(m.phase, .scanning)
        XCTAssertEqual(m.scanError, "That is not a Lull invite.")
        await m.handleScan(" https://lull.family/join/tok1 \n")
        XCTAssertEqual(m.phase, .preview(InvitePreviewDTO(inviterName: "Jordan", babyNames: ["Theo", "Mia"])))
        XCTAssertNil(m.scanError)
    }

    /// LUL-84 step 5: replaces CaregiverUITests.testAnInvalidLinkSaysSo: an opened link to an unknown invite opens the join sheet
    /// and says the invite is not valid (the sheet's Close is the kept link tests' path).
    func testAnInvalidLinkOpensTheSheetAndSaysSo() async {
        let (m, _, _) = make()
        let opened = await m.open(url: URL(string: "https://lull.family/join/nope")!)
        XCTAssertTrue(opened, "a lull.family/join link is ours")
        XCTAssertTrue(m.presented, "the join sheet opens")
        XCTAssertEqual(m.phase, .failed(.init(message: "This invite is not valid. Ask for a new one.", canRetry: false)))
    }

    func testOpeningALinkShowsThePreviewWithoutSigningIn() async {
        let (m, _, _) = make(signedIn: false)
        let opened = await m.open(url: URL(string: "https://lull.family/join/tok1")!)
        XCTAssertTrue(opened)
        XCTAssertTrue(m.presented)
        XCTAssertEqual(m.preview?.babyNames, ["Theo", "Mia"])
        XCTAssertTrue(m.needsSignIn)
        let other = await m.open(url: URL(string: "https://lull.family/other")!)
        XCTAssertFalse(other, "another link is not ours")
    }

    // MARK: Joining

    func testJoiningMovesTheCallerAndAsksForTheirName() async throws {
        let (m, _, box) = make()
        await m.load(token: "tok1")
        await m.accept()
        guard case .naming(let me) = m.phase else { return XCTFail("\(m.phase)") }
        XCTAssertEqual(me.role, .caregiver)
        XCTAssertEqual(box.joined?.babies.map(\.name), ["Theo", "Mia"])
        let saved = await m.saveName("  Sam ")
        XCTAssertTrue(saved)
        XCTAssertEqual(box.name, "Sam")
        XCTAssertFalse(m.presented)
        XCTAssertEqual(box.abandoned, 0)
    }

    func testAnEmptyNameIsNotSent() async {
        let (m, _, box) = make()
        m.start(); await m.load(token: "tok1"); await m.accept()
        let saved = await m.saveName("   ")
        XCTAssertFalse(saved)
        XCTAssertNil(box.name)
        XCTAssertTrue(m.presented, "still asking")
    }

    func testSkippingTheNameStillFinishes() async {
        let (m, _, _) = make()
        await m.load(token: "tok1"); await m.accept()
        m.finish()
        XCTAssertFalse(m.presented)
    }

    func testAFamilyWithDataAsksBeforeLeavingIt() async {
        let (m, api, box) = make(data: true)
        await m.load(token: "tok1")
        await m.accept()
        XCTAssertEqual(m.phase, .confirmLeave(willDelete: true))
        XCTAssertNil(box.joined, "nothing moved yet")
        await m.accept(leaveAndDelete: true)
        guard case .naming = m.phase else { return XCTFail("\(m.phase)") }
        XCTAssertFalse(api.hasFamilyData)
    }

    func testGoingBackFromTheLeaveQuestionKeepsThePreview() async {
        let (m, _, _) = make(data: true)
        await m.load(token: "tok1"); await m.accept()
        m.backToPreview()
        XCTAssertEqual(m.preview?.inviterName, "Jordan")
    }

    // MARK: Refusals

    func testAnExpiredAnUsedAndAnUnknownInviteSayWhy() async {
        let (m, api, _) = make()
        api.expireForeignInvite(token: "tok1")
        await m.load(token: "tok1")
        XCTAssertEqual(m.phase, .failed(.init(message: "This invite has expired. Ask for a new one.", canRetry: false)))
        await m.load(token: "nope")
        XCTAssertEqual(m.phase, .failed(.init(message: "This invite is not valid. Ask for a new one.", canRetry: false)))
        api.prepareInvite(token: "tok2", inviter: "Jordan", babies: ["Theo"])
        let (m2, _, _) = (m, api, ())
        await m2.load(token: "tok2"); await m2.accept(leaveAndDelete: true)
        await m2.load(token: "tok2")
        XCTAssertEqual(m2.phase, .failed(.init(message: "This invite was already used. Ask for a new one.", canRetry: false)))
    }

    func testNoConnectionCanBeRetried() async {
        let (m, api, _) = make()
        api.failOnce["previewInvite"] = .offline
        await m.load(token: "tok1")
        XCTAssertEqual(m.phase, .failed(.init(message: "No connection. Try again.", canRetry: true)))
        await m.retry()
        XCTAssertNotNil(m.preview)
    }

    func testTheLastOwnerOfASharedFamilyMustHandOverFirst() {
        XCTAssertEqual(JoinModel.failure(for: MockAPIClient.familyError(409, "owner_must_transfer")).message,
                       "Make someone else an owner of your family first, then join.")
        XCTAssertEqual(JoinModel.failure(for: MockAPIClient.familyError(409, "already_in_family")).message, "You are already in this family.")
        XCTAssertEqual(JoinModel.failure(for: MockAPIClient.familyError(409, "family_full")).message, "This family has no room for another caregiver.")
        XCTAssertTrue(JoinModel.failure(for: MockAPIClient.familyError(429, "rate_limited")).canRetry)
    }

    // MARK: A new account that signed in only to join

    func testClosingAfterSigningInToJoinWithoutJoiningStartsOnboarding() async {
        let (m, _, box) = make(signedIn: false)
        await m.load(token: "tok1")
        box.signedIn = true; m.signedInToJoin()
        m.finish()
        XCTAssertEqual(box.abandoned, 1, "the account has no baby: onboarding takes over")
    }

    func testClosingAfterJoiningNeverStartsOnboarding() async {
        let (m, _, box) = make(signedIn: false)
        await m.load(token: "tok1")
        box.signedIn = true; m.signedInToJoin()
        await m.accept()
        m.finish()
        XCTAssertEqual(box.abandoned, 0)
    }
}
