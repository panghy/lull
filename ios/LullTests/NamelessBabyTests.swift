import XCTest
@testable import Lull

/// A baby can have no name on the server (the column is nullable), or a blank one. Nothing the parent reads may then show an
/// empty gap ("’s plan keeps running", "Stay with ", "Show ") or a placeholder.
@MainActor final class NamelessBabyTests: XCTestCase {
    func testABlankNameIsNoName() {
        XCTAssertNil(BabyLook.name(nil))
        XCTAssertNil(BabyLook.name(""))
        XCTAssertNil(BabyLook.name("   \n"))
        XCTAssertEqual(BabyLook.name(" Mia "), "Mia")
        XCTAssertEqual(BabyLook.label(""), "Baby")
        XCTAssertEqual(BabyLook.label(nil), "Baby")
        XCTAssertEqual(BabyLook.label("Mia"), "Mia")
    }

    func testTheAddFlowEndingReadsWithNames() {
        let theo = BabyRef(name: "Theo", pronoun: .he)
        XCTAssertEqual(AddBabyText.title(newName: "Ava", planReady: true), "Ava’s first plan is ready")
        XCTAssertEqual(AddBabyText.title(newName: "Ava", planReady: false), "Ava is added")
        XCTAssertEqual(AddBabyText.message(newName: "Ava", current: theo), "Show Ava on Home now? Theo’s plan keeps running, and his alerts still come.")
        XCTAssertEqual(AddBabyText.show(newName: "Ava"), "Show Ava")
        XCTAssertEqual(AddBabyText.stay(current: theo), "Stay with Theo")
    }

    func testTheAddFlowEndingReadsWithoutTheCurrentBabysName() {
        for blank in [nil, "", "  "] as [String?] {
            let cur = BabyRef(name: blank, pronoun: .she)
            XCTAssertEqual(AddBabyText.message(newName: "Ava", current: cur),
                           "Show Ava on Home now? The other baby’s plan keeps running, and her alerts still come.", "name \(String(describing: blank))")
            XCTAssertEqual(AddBabyText.stay(current: cur), "Stay with the other baby")
        }
    }

    func testTheAddFlowEndingReadsWithoutTheNewBabysName() {
        let theo = BabyRef(name: "Theo", pronoun: .he)
        for blank in [nil, "", "  "] as [String?] {
            XCTAssertEqual(AddBabyText.title(newName: blank, planReady: true), "The new baby’s first plan is ready")
            XCTAssertEqual(AddBabyText.title(newName: blank, planReady: false), "The new baby is added")
            XCTAssertEqual(AddBabyText.message(newName: blank, current: theo),
                           "Show the new baby on Home now? Theo’s plan keeps running, and his alerts still come.")
            XCTAssertEqual(AddBabyText.show(newName: blank), "Show the new baby")
        }
    }

    func testNoAddFlowStringHasAGapOrAPlaceholder() {
        for new in [nil, "", " ", "Ava"] as [String?] {
            for cur in [nil, "", " ", "Theo"] as [String?] {
                for p in [Pronoun.he, .she, .they] {
                    let ref = BabyRef(name: cur, pronoun: p)
                    let all = [AddBabyText.title(newName: new, planReady: true), AddBabyText.title(newName: new, planReady: false),
                               AddBabyText.message(newName: new, current: ref), AddBabyText.show(newName: new), AddBabyText.stay(current: ref)]
                    for s in all {
                        XCTAssertFalse(s.contains("  ") || s.hasPrefix("’") || s.contains(" ’") || s.hasSuffix(" ") || s.contains("<") || s.contains("? ’"), s)
                        XCTAssertEqual(s.first.map { String($0) }, s.first.map { String($0).uppercased() }, "starts with a capital: \(s)")
                    }
                }
            }
        }
    }

    func testTheRemovedElsewhereNoticeHasNoGap() {
        XCTAssertEqual(AddBabyText.removedElsewhere(name: "Mia", next: "Theo"), "Mia was removed on another phone. Now showing Theo.")
        XCTAssertEqual(AddBabyText.removedElsewhere(name: " ", next: ""), "That baby was removed on another phone. Now showing your other baby.")
        XCTAssertEqual(AddBabyText.removedElsewhere(name: nil, next: nil), "That baby was removed on another phone. Now showing your other baby.")
    }

    func testTheSwitchToastNamesTheBabyOrSaysYourOtherBaby() {
        XCTAssertEqual(BabySwitcher.toastText(to: "Mia"), "Now showing Mia")
        XCTAssertEqual(BabySwitcher.toastText(to: nil), "Now showing your other baby")
        XCTAssertEqual(BabySwitcher.toastText(to: " "), "Now showing your other baby")
    }
}
