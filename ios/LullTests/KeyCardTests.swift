import XCTest
@testable import Lull

/// Settings has one key card, the same view onboarding's key step uses.
@MainActor final class KeyCardTests: XCTestCase {
    func dto(_ masked: String?) -> SettingsDTO {
        SettingsDTO(keyMasked: masked, creditLeftUsd: nil, model: "m", reasoning: "medium", todayCostUsd: nil, toolSupport: nil, shortlist: [])
    }

    func testTheKeyStatusShowsConnectedWithTheLastFourOrNone() {
        let m = SettingsModel(api: MockAPIClient(clock: { Date() }, seed: false))
        XCTAssertEqual(m.keyStatus, "Not set")
        m.settings = dto("sk-or-…7e2b")
        XCTAssertEqual(m.keyStatus, "Connected, ends 7e2b")
        m.settings = dto("sk-or-v1")
        XCTAssertEqual(m.keyStatus, "Connected", "no last four known")
    }

    func testAPastedKeyIsCheckedWithTheSameRulesAsOnboarding() async {
        let m = SettingsModel(api: MockAPIClient(clock: { Date() }, seed: false))
        m.keyText = "   "
        await m.checkKey()
        XCTAssertEqual(m.keyError, "Paste your OpenRouter key.", "the same message as onboarding")
        XCTAssertEqual(m.keySavedCount, 0)
        m.keyText = " sk-or-v1-abcdef123456 "
        await m.checkKey()
        XCTAssertNil(m.keyError)
        XCTAssertEqual(m.keyText, "", "the key is not kept on the phone")
        XCTAssertEqual(m.keySavedCount, 1, "the card closes on a saved key")
        XCTAssertEqual(m.settings?.keyMasked, "sk-or-…3456")
    }

    func testARefusedKeyStaysInTheCardWithTheOnboardingMessage() async {
        let m = SettingsModel(api: MockAPIClient(clock: { Date() }, seed: false))
        m.keyText = "not-a-key"
        await m.checkKey()
        XCTAssertNotNil(m.keyError)
        XCTAssertEqual(m.keySavedCount, 0)
    }

    func testThePagesErrorsDoNotShowInTheCardAndTheCardStartsClean() async {
        let m = SettingsModel(api: MockAPIClient(clock: { Date() }, seed: false))
        m.error = "Could not load settings."
        XCTAssertNil(m.keyError, "a page error is not the card's")
        m.keyText = "not-a-key"
        await m.checkKey()
        XCTAssertNotNil(m.keyError)
        XCTAssertEqual(m.error, "Could not load settings.", "and the card's error is not the page's")
        m.beginKeyCard()
        XCTAssertNil(m.keyError, "the card opens with no old error")
        XCTAssertEqual(m.keyText, "")
    }

    func testASaveStartsByClearingTheOldKeyError() async {
        let mock = MockAPIClient(clock: { Date() }, seed: false)
        let m = SettingsModel(api: mock)
        m.keyText = "not-a-key"
        await m.checkKey()
        XCTAssertNotNil(m.keyError)
        m.keyText = "sk-or-v1-abcdef123456"
        await m.checkKey()
        XCTAssertNil(m.keyError)
    }
}
