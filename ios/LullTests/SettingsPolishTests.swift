import XCTest
@testable import Lull

/// The one-line key row's status.
@MainActor final class SettingsPolishTests: XCTestCase {
    func model(_ masked: String?) -> SettingsModel {
        let m = SettingsModel(api: MockAPIClient(clock: { Date() }, seed: false))
        m.settings = SettingsDTO(keyMasked: masked, creditLeftUsd: nil, model: "m", reasoning: "medium", todayCostUsd: nil, toolSupport: nil, shortlist: [])
        return m
    }

    func testTheRowShowsTheEndOfTheKeyShort() {
        XCTAssertEqual(model("sk-or-…7e2b").keyStatusShort, "Connected · ··7e2b")
        XCTAssertEqual(model("sk-or-...7e2b").keyStatusShort, "Connected · ··7e2b")
    }

    func testWithoutAnEndItIsJustConnectedAndWithoutAKeyNotSet() {
        XCTAssertEqual(model("sk-or-v1-secret").keyStatusShort, "Connected")
        XCTAssertEqual(model(nil).keyStatusShort, "Not set")
    }

    func testAKeyWaitingToBeSavedShowsOnTheRow() {
        let m = model("sk-or-…7e2b")
        m.pendingConnectedKey = "sk-or-new"
        XCTAssertEqual(m.keyStatusShort, "Not saved")
    }
}
