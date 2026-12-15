import XCTest
import SwiftData
@testable import Lull

/// Owner-only settings and baby actions (server #190: `403 owner_required`): a caregiver sees the key, model and reasoning read-only
/// ("Only Jordan can change this."), has no Add baby or Remove baby, and a refusal is said calmly. The no_key planning note asks the owner.
@MainActor final class OwnerOnlyTests: XCTestCase {
    var cal: Calendar = { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }()
    var clockNow: Date!
    var containers: [ModelContainer] = []
    let theo = BabyDTO(id: "9b1d2c3e-0000-4000-8000-0000000000b1", name: "Theo", birthDate: "2026-05-12", dueDate: nil, feedingTypes: ["breast"], pronoun: "he")
    let mia = BabyDTO(id: MockAPIClient.secondBabyID, name: "Mia", birthDate: "2026-02-14", dueDate: nil, feedingTypes: ["formula"], pronoun: "she")
    let owner = MemberDTO(id: "m-owner", displayName: "Jordan", role: .owner)
    let me = MemberDTO(id: "m-me", displayName: "Clement", role: .caregiver)

    override func setUp() async throws { clockNow = cal.date(from: DateComponents(year: 2026, month: 12, day: 15, hour: 14, minute: 15))! }

    func make(caregiver: Bool) async throws -> (AppStore, MockAPIClient) {
        let mock = MockAPIClient(clock: { self.clockNow })
        mock.calendar = cal; mock.baby = theo
        mock.addBaby(mia, awakeDay: true)
        if caregiver { mock.becomeCaregiver(owner: "Jordan") }
        let c = try LullSchema.container(inMemory: true); containers.append(c)
        let session = SessionStore(useKeychain: false); session.token = "t1"
        let store = AppStore(api: mock, context: c.mainContext, session: session, clock: { self.clockNow }, calendar: cal)
        let account = caregiver ? AccountDTO(member: me, members: [owner, me]) : AccountDTO(member: MemberDTO(id: "m-me", displayName: "Clement", role: .owner),
                                                                                           members: [MemberDTO(id: "m-me", displayName: "Clement", role: .owner)])
        store.familyAccount = { account }
        await store.refresh()
        return (store, mock)
    }

    // MARK: Who may

    func testTheRoleAndTheOwnersName() {
        XCTAssertTrue(OwnerOnly.isOwner(nil), "not known yet: nothing is hidden")
        XCTAssertTrue(OwnerOnly.isOwner(AccountDTO(member: owner, members: [owner, me])))
        XCTAssertFalse(OwnerOnly.isOwner(AccountDTO(member: me, members: [owner, me])))
        XCTAssertEqual(OwnerOnly.ownerName(AccountDTO(member: me, members: [owner, me])), "Jordan")
        XCTAssertNil(OwnerOnly.ownerName(AccountDTO(member: me, members: [MemberDTO(id: "m-o", displayName: nil, role: .owner), me])))
        XCTAssertEqual(OwnerOnly.note(ownerName: "Jordan"), "Only Jordan can change this.")
        XCTAssertEqual(OwnerOnly.note(ownerName: nil), "Only the family's owner can change this.")
    }

    // MARK: The mock enforces it, as the server does

    func testACaregiverIsRefusedTheOwnerOnlyCalls() async throws {
        let (_, mock) = try await make(caregiver: true)
        func refused(_ op: () async throws -> Void) async -> Bool {
            do { try await op(); return false } catch { return OwnerOnly.isRefusal(error) }
        }
        let a = await refused { _ = try await mock.setKey("sk-or-new") }
        let b = await refused { _ = try await mock.updateSettings(model: "x/y", reasoning: nil) }
        let c = await refused { _ = try await mock.createBaby(NewBaby(id: UUID().uuidString.lowercased(), name: "Ava", pronoun: .she, birthDate: "2026-11-17", dueDate: nil, feedingTypes: [], dreamFeed: .off)) }
        let d = await refused { try await mock.deleteBaby(id: self.mia.id) }
        XCTAssertTrue(a); XCTAssertTrue(b); XCTAssertTrue(c); XCTAssertTrue(d)
    }

    // MARK: Settings

    func testSettingsSaysCalmlyWhoCanChangeIt() async throws {
        let (store, mock) = try await make(caregiver: true)
        let model = SettingsModel(api: mock, store: store)
        XCTAssertFalse(model.canChange)
        XCTAssertEqual(model.ownerNote, "Only Jordan can change this.")
        XCTAssertEqual(SettingsModel.reasoningTitle("medium"), "Medium", "read as text: 'How hard it thinks: Medium'")
        XCTAssertEqual(SettingsModel.reasoningTitle("off"), "Off")
        let m = await model.setModel("x/y")
        XCTAssertEqual(m, "Only Jordan can change this.", "a refusal (the row is read-only, but a stale screen may try)")
        await model.setKey("sk-or-new")
        XCTAssertEqual(model.keyError, "Only Jordan can change this.")
        let (ownerStore, ownerMock) = try await make(caregiver: false)
        let ownerModel = SettingsModel(api: ownerMock, store: ownerStore)
        XCTAssertTrue(ownerModel.canChange); XCTAssertNil(ownerModel.ownerNote)
    }

    // MARK: Babies

    func testACaregiverHasNoAddOrRemoveBaby() async throws {
        let (store, mock) = try await make(caregiver: true)
        XCTAssertFalse(BabiesModel.showsAdd(store))
        let card = BabyCardModel(baby: mia, store: store, api: mock, calendar: cal)
        XCTAssertFalse(card.canRemove)
        XCTAssertEqual(BabiesModel.footnote(store), "Only Jordan can add or remove a baby.")
        let (ownerStore, ownerMock) = try await make(caregiver: false)
        XCTAssertTrue(BabiesModel.showsAdd(ownerStore))
        XCTAssertTrue(BabyCardModel(baby: mia, store: ownerStore, api: ownerMock, calendar: cal).canRemove)
    }

    func testARefusedRemoveSaysWhoCan() async throws {
        let (store, mock) = try await make(caregiver: true)
        let card = BabyCardModel(baby: mia, store: store, api: mock, calendar: cal)
        let ok = await card.remove()   // past the hidden button (a stale screen): what a refusal says
        XCTAssertFalse(ok)
        XCTAssertEqual(card.error, "Only Jordan can remove a baby.")
        XCTAssertEqual(store.babies.count, 2)
    }

    /// The Add baby flow, past the hidden button (a role changed while it was open): the refusal says who can.
    func testARefusedAddSaysWhoCan() async throws {
        let (store, mock) = try await make(caregiver: true)
        let m = OnboardingModel(store: store, api: mock, calendar: cal, now: { self.clockNow }, requestNotifications: { true }, adding: true)
        m.baby.name = "Ava"; m.baby.pronoun = .she; m.baby.feeding = ["breast"]
        m.baby.birthDate = cal.date(from: DateComponents(year: 2026, month: 11, day: 17, hour: 12))!
        let ok = await m.saveBaby()
        XCTAssertFalse(ok)
        XCTAssertEqual(m.error, "Only Jordan can add a baby.")
        XCTAssertEqual(store.babies.count, 2)
    }

    // MARK: The no_key note

    func testTheNoKeyNoteAsksTheOwner() {
        XCTAssertEqual(AppStore.replanSetupNote(code: "no_key", message: nil, babyName: nil, isOwner: false, ownerName: "Jordan"),
                       "Setup isn't finished: ask Jordan to add an OpenRouter key.")
        XCTAssertEqual(AppStore.replanSetupNote(code: "no_key", message: nil, babyName: nil, isOwner: false, ownerName: nil),
                       "Setup isn't finished: ask the family's owner to add an OpenRouter key.")
        XCTAssertEqual(AppStore.replanSetupNote(code: "no_key", message: nil, babyName: nil, isOwner: true, ownerName: nil),
                       "Setup isn't finished: add your OpenRouter key in Settings, then try again.")
    }
}
