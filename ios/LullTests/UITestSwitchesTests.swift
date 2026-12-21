import XCTest
@testable import Lull

#if DEBUG
/// LUL-84: the UI tests' speed switches. Each is off unless a test asks, on the mock server only, and none changes what is shown:
/// at speed 1 the mock stream keeps the waits it always had (pinned here), and the faster stream never shortens the waits tests rely on.
final class UITestSwitchesTests: XCTestCase {
    typealias T = UITestSwitches.StreamTiming

    func testAnimationsAreOffOnlyWhenATestAsksOnTheMockServer() {
        XCTAssertTrue(UITestSwitches.animationsOff(["LULL_UITEST_NO_ANIM": "1"], isMock: true))
        XCTAssertFalse(UITestSwitches.animationsOff(["LULL_UITEST_NO_ANIM": "1"], isMock: false), "never against the real server")
        XCTAssertFalse(UITestSwitches.animationsOff([:], isMock: true))
        XCTAssertFalse(UITestSwitches.animationsOff(["LULL_UITEST_NO_ANIM": "0"], isMock: true))
    }

    /// Without LULL_CHAT_STREAM_SPEED every mode keeps the waits it had before LUL-84.
    func testAtSpeedOneTheStreamKeepsItsWaits() {
        for mode in ["1", "reset", "drop"] {
            XCTAssertEqual(UITestSwitches.streamTiming(mode: mode, env: [:]), T(delayMs: 2500, firstDelayMs: 4000), mode)
        }
        XCTAssertEqual(UITestSwitches.streamTiming(mode: "slow", env: [:]), T(delayMs: 2500, firstDelayMs: 12_000))
        XCTAssertEqual(UITestSwitches.streamTiming(mode: "long", env: [:]), T(delayMs: 700, firstDelayMs: 1500))
        XCTAssertEqual(UITestSwitches.streamTiming(mode: "1", env: ["LULL_CHAT_FIRST_TOKEN_MS": "150"]), T(delayMs: 2500, firstDelayMs: 150))
        XCTAssertEqual(UITestSwitches.streamTiming(mode: "slow", env: ["LULL_CHAT_FIRST_TOKEN_MS": "300"]), T(delayMs: 2500, firstDelayMs: 300))
        // as before: the long reply sets its own first wait, whatever LULL_CHAT_FIRST_TOKEN_MS says
        XCTAssertEqual(UITestSwitches.streamTiming(mode: "long", env: ["LULL_CHAT_FIRST_TOKEN_MS": "150"]), T(delayMs: 700, firstDelayMs: 1500))
        XCTAssertEqual(UITestSwitches.streamTiming(mode: "1", env: ["LULL_CHAT_STREAM_SPEED": "1"]), T(delayMs: 2500, firstDelayMs: 4000))
        // LUL-67: the long reply a word at a time, at a fast model's pace, whatever the speed switch says
        XCTAssertEqual(UITestSwitches.streamTiming(mode: "longtokens", env: ["LULL_CHAT_STREAM_SPEED": "5"]), T(delayMs: 20, firstDelayMs: 1500))
    }

    func testASpeedDividesTheWaitsButNotTheSlowServersOrAnExplicitFirstWait() {
        let fast = ["LULL_CHAT_STREAM_SPEED": "3"]
        XCTAssertEqual(UITestSwitches.streamTiming(mode: "1", env: fast), T(delayMs: 833, firstDelayMs: 1333))
        XCTAssertEqual(UITestSwitches.streamTiming(mode: "long", env: fast), T(delayMs: 233, firstDelayMs: 500))
        // the slow server's 12 s of dots is the window a busy machine cannot miss: it stays
        XCTAssertEqual(UITestSwitches.streamTiming(mode: "slow", env: fast), T(delayMs: 833, firstDelayMs: 12_000))
        // a first wait a test chose is its own
        XCTAssertEqual(UITestSwitches.streamTiming(mode: "1", env: fast.merging(["LULL_CHAT_FIRST_TOKEN_MS": "150"]) { $1 }),
                       T(delayMs: 833, firstDelayMs: 150))
    }

    func testAnUnreadableSpeedIsOneAndAHugeOneIsCapped() {
        for bad in ["0", "-2", "abc", "", "2.5"] {
            XCTAssertEqual(UITestSwitches.streamTiming(mode: "1", env: ["LULL_CHAT_STREAM_SPEED": bad]), T(delayMs: 2500, firstDelayMs: 4000), bad)
        }
        XCTAssertEqual(UITestSwitches.streamTiming(mode: "1", env: ["LULL_CHAT_STREAM_SPEED": "50"]), T(delayMs: 250, firstDelayMs: 400))
    }

    func testOnboardingStartsOnTheTodayStepOnlyWhenATestAsksOnTheMockServer() {
        XCTAssertTrue(UITestSwitches.startsOnTodayStep(["LULL_ONBOARDING_STEP": "today"], isMock: true))
        XCTAssertFalse(UITestSwitches.startsOnTodayStep(["LULL_ONBOARDING_STEP": "today"], isMock: false))
        XCTAssertFalse(UITestSwitches.startsOnTodayStep([:], isMock: true))
        XCTAssertFalse(UITestSwitches.startsOnTodayStep(["LULL_ONBOARDING_STEP": "questions"], isMock: true), "only the step a test uses")
    }

    func testTheLiveActivityReadoutShowsOnlyWhenATestAsksOnTheMockServer() {
        XCTAssertTrue(UITestSwitches.liveActivityReadoutOn(["LULL_LA_READOUT": "1"], isMock: true))
        XCTAssertFalse(UITestSwitches.liveActivityReadoutOn(["LULL_LA_READOUT": "1"], isMock: false))
        XCTAssertFalse(UITestSwitches.liveActivityReadoutOn([:], isMock: true))
    }

    /// What FeedUITests reads: the running cards' phases, the switches that can stop a card, and the last request's error.
    func testTheLiveActivityReadout() {
        XCTAssertEqual(UITestSwitches.liveActivityReadout(phases: ["feed_breast"], enabled: true, systemEnabled: true, error: nil),
                       "running=1 phases=feed_breast enabled=1 system=1 error=none")
        XCTAssertEqual(UITestSwitches.liveActivityReadout(phases: [], enabled: false, systemEnabled: true, error: "denied"),
                       "running=0 phases=none enabled=0 system=1 error=denied")
        XCTAssertEqual(UITestSwitches.liveActivityReadout(phases: ["nap", "feed_due"], enabled: true, systemEnabled: false, error: nil),
                       "running=2 phases=nap,feed_due enabled=1 system=0 error=none")
    }
}
#endif
