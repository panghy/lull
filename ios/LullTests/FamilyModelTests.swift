import XCTest
@testable import Lull

/// Settings → Caregivers and the Home notices, as a model over the family routes.
@MainActor final class FamilyModelTests: XCTestCase {
    var defaults = UserDefaults(suiteName: "lull.test.family.\(UUID().uuidString)")!
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)   // 2027-01-15 08:00 UTC

    func make(_ api: MockAPIClient? = nil) -> (FamilyModel, MockAPIClient) {
        let m = api ?? MockAPIClient(clock: { Date(timeIntervalSince1970: 1_800_000_000) })
        var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(identifier: "UTC")!
        return (FamilyModel(api: m, defaults: defaults, clock: { [t0] in t0 }, calendar: cal), m)
    }

    // MARK: Rows and roles

    func testYouAreFirstAndAnOwnerCanAddAndRemoveAndPromote() async throws {
        let (f, api) = make(); api.simulateJoin(name: "Sam")
        await f.load()
        XCTAssertTrue(f.isOwner); XCTAssertTrue(f.canAddCaregiver)
        XCTAssertEqual(f.rows.map(\.title), ["Clement (you)", "Sam"])
        XCTAssertEqual(f.rows.map(\.canRemove), [false, true], "not yourself")
        XCTAssertEqual(f.rows.map(\.canMakeOwner), [false, true])
    }

    func testACaregiverSeesTheListButNoOwnerControls() async throws {
        let (f, api) = make(); api.becomeCaregiver(owner: "Jordan")
        await f.load()
        XCTAssertFalse(f.isOwner); XCTAssertFalse(f.canAddCaregiver)
        XCTAssertEqual(f.rows.map(\.title), ["Clement (you)", "Jordan"], "you first")
        XCTAssertTrue(f.rows.allSatisfy { !$0.canRemove && !$0.canMakeOwner })
        XCTAssertTrue(f.pendingInvite == nil)
    }

    func testAMemberWithoutANameIsACaregiver() async throws {
        let (f, api) = make(); api.simulateJoin(name: nil)
        await f.load()
        XCTAssertEqual(f.rows.last?.title, "Caregiver")
    }

    // MARK: Invites

    func testAddingACaregiverMakesAnInviteAndReopeningShowsTheSameOne() async throws {
        let (f, _) = make(); await f.load()
        let a = await f.invitationToShow()
        let b = await f.invitationToShow()
        XCTAssertNotNil(a); XCTAssertEqual(a, b, "the same pending invite, not a new one")
        XCTAssertEqual(f.pendingInvite, a)
        XCTAssertEqual(f.pendingExpiry, a?.expiresAt)
    }

    func testThePendingInviteSurvivesARestartAndAnExpiredOneIsReplaced() async throws {
        let (f, api) = make(); await f.load()
        let a = await f.invitationToShow()
        let (g, _) = make(api); await g.load()
        XCTAssertTrue(g.hasPending, "the waiting invite is remembered across a restart")
        XCTAssertEqual(g.pendingExpiry, a?.expiresAt)
        XCTAssertNil(g.pendingInvite, "but not its token: that is only in memory")
        api.advance(by: 86_400 + 5)
        var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(identifier: "UTC")!
        let later = FamilyModel(api: api, defaults: defaults, clock: { [t0] in t0.addingTimeInterval(86_405) }, calendar: cal)
        await later.load()
        XCTAssertFalse(later.hasPending, "expired")
        let b = await later.invitationToShow()
        XCTAssertNotEqual(a, b)
    }

    func testAfterARestartAFreshInviteReplacesTheOneWhoseTokenWasNotKept() async throws {
        let (f, api) = make(); await f.load()
        let a0 = await f.invitationToShow(); let a = try XCTUnwrap(a0)
        let (g, _) = make(api); await g.load()
        let b0 = await g.invitationToShow(); let b = try XCTUnwrap(b0)
        XCTAssertNotEqual(a.token, b.token)
        do { _ = try await api.previewInvite(token: a.token); XCTFail("the old invite was cancelled") } catch let e as APIError { XCTAssertEqual(e.code, "invite_not_found") }
        XCTAssertEqual(g.pendingInvite, b)
    }

    // MARK: Nothing of one account stays for the next

    func testNoInviteTokenOrUrlIsWrittenToTheDefaults() async throws {
        let (f, _) = make(); await f.load()
        let inv0 = await f.invitationToShow(); let inv = try XCTUnwrap(inv0)
        let stored = String(data: defaults.data(forKey: "family.pendingInvite") ?? Data(), encoding: .utf8) ?? ""
        let all = stored + String(describing: defaults.dictionaryRepresentation().filter { $0.key.hasPrefix("family.") })
        XCTAssertFalse(all.contains(inv.token), "the token is a live credential")
        XCTAssertFalse(all.contains(inv.url.absoluteString))
        XCTAssertTrue(all.contains(inv.id), "the id stays, for Cancel")
    }

    func testSigningOutClearsTheInviteTheMembersAndTheNotices() async throws {
        let (f, api) = make(); await f.load()
        _ = await f.invitationToShow()
        api.simulateJoin(name: "Sam"); await f.load()
        XCTAssertNotNil(f.joinNotice)
        f.reset()
        XCTAssertNil(f.pendingInvite); XCTAssertFalse(f.hasPending); XCTAssertNil(f.account); XCTAssertNil(f.joinNotice)
        XCTAssertTrue(defaults.dictionaryRepresentation().keys.filter { $0.hasPrefix("family.") }.isEmpty, "no key is left")
        let (g, _) = make(api); XCTAssertFalse(g.hasPending, "the next person to sign in starts clean")
    }

    func testStateOfAnotherAccountIsDroppedAtTheFirstLoad() async throws {
        defaults.set("m-someone-else", forKey: "family.account")
        defaults.set(["m-someone-else", "m-x"], forKey: "family.knownMembers")
        defaults.set(["m-x"], forKey: "family.noticeSeen")
        let stub = #"{"id":"inv-old","expiresAt":"2027-01-16T08:00:00Z"}"#
        defaults.set(Data(stub.utf8), forKey: "family.pendingInvite")
        let (f, _) = make(); await f.load()
        XCTAssertFalse(f.hasPending)
        XCTAssertNil(f.joinNotice)
        XCTAssertEqual(defaults.string(forKey: "family.account"), "m-me")
        XCTAssertEqual(Set(defaults.stringArray(forKey: "family.knownMembers") ?? []), ["m-me"])
    }

    func testCancellingThePendingInviteEndsItAtOnce() async throws {
        let (f, api) = make(); await f.load()
        let inv = await f.invitationToShow()!
        await f.cancelPending()
        XCTAssertNil(f.pendingInvite)
        do { _ = try await api.previewInvite(token: inv.token); XCTFail("gone") } catch let e as APIError { XCTAssertEqual(e.code, "invite_not_found") }
    }

    func testTheExpiryReadsTodayTomorrowOrTheDate() {
        let (f, _) = make()
        XCTAssertEqual(f.expiryText(t0.addingTimeInterval(3 * 3600)), "Expires today at 11:00 AM")
        XCTAssertEqual(f.expiryText(t0.addingTimeInterval(24 * 3600)), "Expires tomorrow at 8:00 AM")
        XCTAssertTrue(f.expiryText(t0.addingTimeInterval(72 * 3600)).hasPrefix("Expires Mon"))
    }

    func testAnInviteIsRefusedForACaregiverAndWhenTheFamilyIsFull() async throws {
        let (f, api) = make(); api.becomeCaregiver()
        await f.load()
        let none = await f.invitationToShow()
        XCTAssertNil(none); XCTAssertEqual(f.errorMessage, "Only an owner can do that.")
        let (g, api2) = make(); for i in 0..<6 { api2.simulateJoin(name: "C\(i)") }
        await g.load()
        let full = await g.invitationToShow()
        XCTAssertNil(full); XCTAssertEqual(g.errorMessage, "A family can have up to 6 caregivers.")
    }

    // MARK: Joined notices

    func testTheFirstLoadSetsTheBaselineWithoutANotice() async throws {
        let (f, api) = make(); api.simulateJoin(name: "Sam")
        await f.load()
        XCTAssertNil(f.joinNotice, "members already there are not news")
    }

    func testSomeoneJoiningLaterIsAOneTimeNoticeAndClearsThePendingInvite() async throws {
        let (f, api) = make(); await f.load()
        _ = await f.invitationToShow()
        api.simulateJoin(name: "Sam")
        await f.load()
        XCTAssertEqual(f.joinNotice?.title, "Sam joined"); XCTAssertEqual(f.joinNotice?.detail, "Can see and log for every baby")
        XCTAssertNil(f.pendingInvite, "the invite was used")
        f.dismissJoinNotice()
        await f.load()
        XCTAssertNil(f.joinNotice, "shown once")
        api.simulateJoin(name: "Alex"); await f.load()
        XCTAssertEqual(f.joinNotice?.title, "Alex joined")
    }

    func testTheNoticeNamesTheBabies() async throws {
        let (f, api) = make(); await f.load(); api.simulateJoin(name: "Sam")
        f.babyNames = { ["Theo", "Mia"] }
        await f.load()
        XCTAssertEqual(f.joinNotice?.detail, "Can see and log for Theo and Mia")
    }

    // MARK: Changing the family

    func testRemovingAndMakingAnOwner() async throws {
        let (f, api) = make(); api.simulateJoin(name: "Sam"); await f.load()
        let sam = f.rows[1].member
        await f.makeOwner(sam); XCTAssertEqual(f.rows[1].member.role, .owner)
        await f.remove(sam)
        XCTAssertEqual(f.rows.map(\.title), ["Clement (you)"])
    }

    func testTheLastOwnerLeavingMustHandOverFirst() async throws {
        let (f, api) = make(); api.simulateJoin(name: "Sam"); api.simulateJoin(name: "Alex"); await f.load()
        let outcome = await f.leave()
        guard case .needsOwner(let suggested) = outcome else { return XCTFail("\(outcome)") }
        XCTAssertEqual(suggested.displayName, "Sam", "the longest-standing member")
        XCTAssertEqual(f.errorMessage, "Make someone else an owner first.")
        await f.makeOwner(suggested)
        let again = await f.leave()
        XCTAssertEqual(again, .left)
    }

    // MARK: Delete account copy

    func testTheDeleteWordsFollowWhetherTheFamilyIsShared() async throws {
        let (alone, _) = make(); await alone.load()
        XCTAssertEqual(alone.deleteFooter, "Deleting removes every baby, plan, log and chat.")
        XCTAssertEqual(alone.deleteConfirmation, "Delete your account and all baby data? This cannot be undone.")
        let (shared, api) = make(); api.simulateJoin(name: "Sam"); await shared.load()
        XCTAssertEqual(shared.deleteFooter, "Deleting removes only you. The babies, plans, logs and chats stay with the family.")
        XCTAssertEqual(shared.deleteConfirmation, "Delete your account? Only you are removed; the babies, plans, logs and chats stay with the family, and Sam becomes the owner. This cannot be undone.")
    }

    func testACaregiverDeletingJustLeaves() async throws {
        let (f, api) = make(); api.becomeCaregiver(owner: "Jordan"); await f.load()
        XCTAssertEqual(f.deleteConfirmation, "Delete your account? Only you are removed; the babies, plans, logs and chats stay with the family. This cannot be undone.")
    }

    func testWithTwoOwnersNobodyIsPromotedOnDelete() async throws {
        let (f, api) = make(); api.simulateJoin(name: "Sam"); await f.load()
        await f.makeOwner(f.rows[1].member)
        XCTAssertFalse(f.deleteConfirmation.contains("becomes the owner"))
    }
}
