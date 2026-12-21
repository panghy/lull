import XCTest
@testable import Lull

/// The chat's UI-test traces (debug builds only). LUL-80: the LUL-62 focus steps (tap, scroll, focus, keyboard, send) are recorded only
/// in a fold diagnosis (LULL_FOLD_DIAG=1); the bubble's steps and the LUL-60 composer probe's result stay under LULL_CHAT_TRACE=1,
/// which tests read every run.
@MainActor final class ChatTraceTests: XCTestCase {
    func testTheFocusStepsNeedTheFoldDiagnosis() {
        let t = ChatTrace(enabled: true, foldDiag: false)
        t.mark("focus=true")
        t.mark("kb-show")
        XCTAssertEqual(t.focusText, "", "a plain traced run records no focus steps")
        t.probe("composer1:0/60 early 0 first 16ms gap 17ms skip 1")
        XCTAssertTrue(t.focusText.hasPrefix("composer1:0/60 early 0 "), "the probe's result still reaches the test: \(t.focusText)")
        t.note("dots"); t.note("words")
        XCTAssertEqual(t.text, "dots,words", "the bubble's steps are unchanged")
    }

    func testAFoldDiagnosisRecordsTheFocusSteps() {
        let t = ChatTrace(enabled: true, foldDiag: true)
        t.mark("focus=true")
        t.probe("composer1:0/60")
        XCTAssertEqual(t.focusSteps.count, 2)
        XCTAssertTrue(t.focusSteps[0].hasPrefix("focus=true@"))
        XCTAssertTrue(t.focusSteps[1].hasPrefix("composer1:0/60@"))
    }

    func testNothingIsRecordedWhenTracingIsOff() {
        let t = ChatTrace(enabled: false, foldDiag: true)
        t.mark("focus=true"); t.probe("composer1:0/60"); t.note("dots")
        XCTAssertEqual(t.focusText, "")
        XCTAssertEqual(t.text, "")
    }
}
