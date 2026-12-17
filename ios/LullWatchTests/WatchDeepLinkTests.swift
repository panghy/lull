import XCTest
@testable import LullWatch

final class WatchDeepLinkTests: XCTestCase {
    @MainActor func testBabyLinkSwitchesBabyAndRoutesToNow() {
        let store = Fixture.store(snapshot: Fixture.snapshot(babies: [Fixture.baby(Fixture.baby1, "Arden"), Fixture.baby(Fixture.baby2, "Mia", color: 1)]))
        store.page = .history
        store.open(LullDeepLink.baby(Fixture.baby2).url)
        XCTAssertEqual(store.activeBabyId, Fixture.baby2)
        XCTAssertEqual(store.page, .now)
    }

    @MainActor func testUnknownBabyFallsBackToTheFirstBaby() {
        let store = Fixture.store(snapshot: Fixture.snapshot(babies: [Fixture.baby(Fixture.baby1, "Arden"), Fixture.baby(Fixture.baby2, "Mia")]))
        store.selectBaby(Fixture.baby2)
        store.open(URL(string: "lull://baby/9b1d2c3e-0000-4000-8000-0000000000ff")!)
        XCTAssertEqual(store.activeBabyId, Fixture.baby1)
        XCTAssertEqual(store.page, .now)
    }

    @MainActor func testLinksThatAreNotBabyLinksAreIgnored() {
        let store = Fixture.store()
        store.page = .history
        store.open(URL(string: "https://lull.family/i/abc")!)
        XCTAssertEqual(store.page, .history)
    }

    func testInfoPlistRegistersTheLullScheme() throws {
        let types = Bundle.main.object(forInfoDictionaryKey: "CFBundleURLTypes") as? [[String: Any]]
        let schemes = types?.flatMap { $0["CFBundleURLSchemes"] as? [String] ?? [] } ?? []
        XCTAssertTrue(schemes.contains("lull"))
    }
}
