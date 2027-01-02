import XCTest

/// The reply streams: the dots, then the words as they arrive, then the final message (the mock streams by LULL_CHAT_STREAM).
final class ChatStreamUITests: XCTestCase {
    @MainActor func launch(_ mode: String, extra: [String: String] = [:]) -> XCUIApplication {
        let app = XCUIApplication()
        // a text size for the whole class (TEST_RUNNER_CHAT_TEXT_SIZE=UICTContentSizeCategoryAccessibilityXL on the SE)
        if let size = ProcessInfo.processInfo.environment["CHAT_TEXT_SIZE"] { app.launchArguments = ["-UIPreferredContentSizeCategoryName", size] }
        app.launchEnvironment = ["LULL_MOCK": "1", "LULL_NOW": "2026-12-08T14:10", "LULL_SHEET": "chat", "LULL_CHAT_STREAM": mode, "LULL_CHAT_TRACE": "1"].merging(extra) { $1 }
        app.launch()
        return app
    }
    @MainActor func el(_ app: XCUIApplication, _ id: String) -> XCUIElement { app.descendants(matching: .any)[id].firstMatch }
    @MainActor func send(_ app: XCUIApplication, _ text: String) {
        let input = app.textFields["chatInput"]
        XCTAssertTrue(input.waitForExistence(timeout: 10))
        input.tap(); input.typeText(text)
        app.buttons["chatSend"].tap()
        // the tap can land before the field has taken the last letters: once more if nothing was sent
        if !el(app, "parentText").waitForExistence(timeout: 4) { app.buttons["chatSend"].tap() }
    }
    /// What the reply bubble showed, in order ("dots,words"): `ChatTrace`, in the demo mode.
    @MainActor func trace(_ app: XCUIApplication) -> String { (el(app, "chatTrace").value as? String) ?? "" }
    @MainActor func streamedText(_ app: XCUIApplication) -> String? {
        // the element's own value (a snapshot's value is cut short on a long reply)
        let e = el(app, "chatReplyStreaming")
        return e.exists ? (e.value as? String) : nil
    }

    @MainActor func testDotsThenGrowingTextThenTheFinalMessage() {
        let app = launch("1")
        send(app, "how is the day going")
        // the text appears and grows
        let deadline = Date().addingTimeInterval(20)
        var first: String?
        while first == nil && Date() < deadline { first = streamedText(app); usleep(50_000) }
        let a = try? XCTUnwrap(first, "words arrive")
        XCTAssertFalse((a ?? "").isEmpty)
        XCTAssertFalse(el(app, "chatReplyWaiting").exists, "the dots are gone once there are words")
        var grown = false
        let d2 = Date().addingTimeInterval(20)
        while !grown && Date() < d2 { if let t = streamedText(app), t.count > (a ?? "").count { grown = true }; usleep(50_000) }
        XCTAssertTrue(grown, "the text grows")
        // the final message replaces the streamed bubble
        XCTAssertTrue(app.staticTexts["modelText"].waitForExistence(timeout: 40), "the final reply")
        // the dots showed first: read from what the bubble recorded, not caught mid-flight (a busy machine can miss a short phase)
        XCTAssertTrue(trace(app).hasPrefix("dots,words"), "the dots, then the words: \(trace(app))")
        XCTAssertTrue((app.staticTexts["modelText"].label).hasPrefix("Today he is on track. His next nap"), "the server's own text, not the streamed words")
        XCTAssertFalse(el(app, "chatReplyStreaming").exists)
        XCTAssertFalse(el(app, "chatReplyWaiting").exists)
        XCTAssertEqual(app.descendants(matching: .any).matching(identifier: "modelText").count, 1, "one reply, not the streamed one and the final one")
    }

    @MainActor func testADroppedConnectionStillEndsWithTheSavedReplyAndOneSentMessage() {
        let app = launch("drop", extra: ["LULL_CHAT_STREAM_SPEED": "3"])   // LUL-84: it waits only for the end
        send(app, "how is the day going")
        XCTAssertTrue(app.staticTexts["modelText"].waitForExistence(timeout: 60), "the saved reply is pulled")
        if let d = ProcessInfo.processInfo.environment["LULL_SHOT_DIR"] { try? FileManager.default.createDirectory(atPath: d, withIntermediateDirectories: true); try? app.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: d + "/drop.png")) }
        XCTAssertEqual(app.descendants(matching: .any).matching(identifier: "parentText").count, 1, "the message was sent once")
        XCTAssertFalse(el(app, "chatReplyWaiting").exists)
    }

    @MainActor func testReduceMotionKeepsTheDotsStillButShown() {
        let app = XCUIApplication()
        // Keep `-UIAccessibilityReduceMotionEnabled YES` for UIKit/iOS 26 coverage, and pass the DEBUG-only
        // `LULL_REDUCE_MOTION=1` hook because iOS 27 simulators do not propagate that launch argument into
        // SwiftUI's read-only `\.accessibilityReduceMotion` environment (LUL-172).
        app.launchArguments = ["-UIAccessibilityReduceMotionEnabled", "YES"]
        app.launchEnvironment = [
            "LULL_MOCK": "1",
            "LULL_NOW": "2026-12-08T14:10",
            "LULL_SHEET": "chat",
            "LULL_CHAT_STREAM": "slow",
            "LULL_REDUCE_MOTION": "1"
        ]
        app.launch()
        send(app, "hello")
        let dots = el(app, "chatDots")
        XCTAssertTrue(dots.waitForExistence(timeout: 5), "thinking dots must exist in Reduce Motion")
        let waiting = el(app, "chatReplyWaiting")
        XCTAssertTrue(waiting.waitForExistence(timeout: 5), "waiting reply bubble must exist in Reduce Motion")
        // Allow initial autoscroll after send() to settle before sampling static frames.
        usleep(200_000)
        let settledDotsFrame = dots.frame
        let settledWaitingFrame = waiting.frame
        XCTAssertGreaterThan(settledDotsFrame.width, 0, "dots must render non-zero width in Reduce Motion: \(settledDotsFrame)")
        XCTAssertGreaterThan(settledDotsFrame.height, 0, "dots must render non-zero height in Reduce Motion: \(settledDotsFrame)")
        XCTAssertGreaterThanOrEqual(settledWaitingFrame.height, 36, "dots must add visible height inside the waiting bubble, not collapse to EmptyView padding")
        // Stay in the 12 s slow-stream waiting phase and verify the still dots remain visibly shown with a static frame.
        usleep(300_000)
        XCTAssertTrue(dots.exists, "thinking dots must stay shown while waiting in Reduce Motion")
        XCTAssertEqual(dots.frame.width, settledDotsFrame.width, accuracy: 0.5, "still dots keep static width")
        XCTAssertEqual(dots.frame.height, settledDotsFrame.height, accuracy: 0.5, "still dots keep static height")
        XCTAssertEqual(dots.frame.minY, settledDotsFrame.minY, accuracy: 0.5, "still dots stay vertically stationary")
        XCTAssertEqual(waiting.frame.height, settledWaitingFrame.height, accuracy: 0.5, "waiting bubble keeps static height")
    }

    // MARK: Following a long reply

    /// The bottom of `e` is inside the thread's visible area (a reply taller than the screen: its last line shows).
    @MainActor func bottomShows(_ app: XCUIApplication, _ e: XCUIElement) -> Bool {
        guard let f = (try? e.snapshot())?.frame else { return false }   // one snapshot: the bubble can go between two reads
        let scroll = el(app, "chatScroll").frame
        return f.maxY <= scroll.maxY + 2 && f.maxY > scroll.minY + 20
    }
    /// The bottom of `e` shows within a moment (at the accessibility sizes on the SE the thread can draw nothing for a frame or two).
    @MainActor func bottomShowsSoon(_ app: XCUIApplication, _ e: XCUIElement, timeout: TimeInterval = 2) -> Bool {
        let end = Date().addingTimeInterval(timeout)
        repeat { if bottomShows(app, e) { return true }; usleep(50_000) } while Date() < end
        return false
    }
    @MainActor func waitForText(_ app: XCUIApplication, containing s: String, timeout: TimeInterval = 30) -> Bool {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end { if (streamedText(app) ?? "").contains(s) { return true }; usleep(50_000) }
        return false
    }

    /// A reply several screens long: the thread follows it as it streams, and its last line shows at the end.
    @MainActor func testALongReplyStaysInViewAsItStreams() {
        let app = launch("long", extra: ["LULL_SEED_CHAT": "long"])
        send(app, "how is the day going")
        let bubble = el(app, "chatReplyStreaming")
        XCTAssertTrue(waitForText(app, containing: "Paragraph 3"), "the reply streams")
        var checks = 0
        for p in [8, 14, 20, 26] {
            XCTAssertTrue(waitForText(app, containing: "Paragraph \(p):"))
            XCTAssertTrue(bottomShowsSoon(app, bubble), "following the reply at paragraph \(p)")
            checks += 1
        }
        XCTAssertEqual(checks, 4)
        let final = app.staticTexts.matching(NSPredicate(format: "identifier == 'modelText' AND label CONTAINS 'end of the reply'")).firstMatch
        XCTAssertTrue(final.waitForExistence(timeout: 30), "the final message")
        XCTAssertTrue(bottomShowsSoon(app, final, timeout: 3), "its last line shows")
    }

    /// A full thread (the server keeps 300 messages) opens on its newest, and a long reply still streams, followed, in the same time:
    /// the thread lays out every row, not only the visible ones, since a lazy stack re-anchored itself into a freeze (LUL-63).
    @MainActor func testAFullThreadOpensOnTheNewestAndStillFollowsALongReply() {
        let opened = Date()
        let app = launch("long", extra: ["LULL_SEED_CHAT": "long", "LULL_SEED_CHAT_COUNT": "300"])
        let newest = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Answer 150:'")).firstMatch
        XCTAssertTrue(newest.waitForExistence(timeout: 10), "the newest of 300")
        // on it: hittable, as ChatUITests checks the opening (a frame check against the scroll view misread a full thread on the iPad)
        let end = Date().addingTimeInterval(5)
        while !(newest.exists && newest.isHittable) && Date() < end { usleep(50_000) }
        XCTAssertTrue(newest.isHittable, "the page opens on it")
        XCTAssertLessThan(Date().timeIntervalSince(opened), 25, "and promptly")
        let sent = Date()
        send(app, "how is the day going")
        // the thread already has 150 messages of yours, so look for this one: on the iPad the keyboard's rise can move Send under the tap
        let mine = app.descendants(matching: .any).matching(NSPredicate(format: "identifier == 'parentText' AND label BEGINSWITH 'how is the day going'")).firstMatch
        if !mine.waitForExistence(timeout: 4) { app.buttons["chatSend"].tap() }
        XCTAssertTrue(mine.waitForExistence(timeout: 8), "the message is sent")
        let bubble = el(app, "chatReplyStreaming")
        for p in [3, 14, 26] {
            XCTAssertTrue(waitForText(app, containing: "Paragraph \(p):"), "the reply streams to paragraph \(p)")
            XCTAssertTrue(bottomShowsSoon(app, bubble), "following the reply at paragraph \(p)")
        }
        let final = app.staticTexts.matching(NSPredicate(format: "identifier == 'modelText' AND label CONTAINS 'end of the reply'")).firstMatch
        XCTAssertTrue(final.waitForExistence(timeout: 30), "the final message")
        XCTAssertLessThan(Date().timeIntervalSince(sent), 60, "as quickly as in a short thread")
    }

    /// Scrolling up while the reply streams stops the following; scrolling back to the bottom starts it again.
    @MainActor func testScrollingUpDuringTheStreamStopsFollowing() {
        let app = launch("long", extra: ["LULL_SEED_CHAT": "long"])
        send(app, "how is the day going")
        let bubble = el(app, "chatReplyStreaming"), scroll = el(app, "chatScroll")
        XCTAssertTrue(waitForText(app, containing: "Paragraph 5"))
        scroll.swipeDown(); scroll.swipeDown()
        // a few paragraphs later (scrolled up, the bubble may leave the loaded rows, so its text is not there to read): still where the
        // reader left it
        sleep(4)
        XCTAssertFalse(bottomShows(app, bubble), "left where the reader scrolled")
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "identifier == 'modelText' AND label CONTAINS 'end of the reply'")).firstMatch.exists,
                       "the reply was still streaming")
        // back to the bottom: followed again (the reply may have finished meanwhile: then its final message is what follows)
        let final = app.staticTexts.matching(NSPredicate(format: "identifier == 'modelText' AND label CONTAINS 'end of the reply'")).firstMatch
        // (a very tall reply at the accessibility sizes takes more flings)
        for _ in 0..<20 where !bottomShows(app, bubble) && !bottomShows(app, final) { scroll.swipeUp(velocity: .fast) }
        XCTAssertTrue(bottomShowsSoon(app, bubble) || bottomShowsSoon(app, final), "back at the bottom")
        // a little later: still in view, the streaming reply or (if it has finished) its final message
        sleep(2)
        XCTAssertTrue(bottomShowsSoon(app, bubble) || bottomShowsSoon(app, final), "following again")
        XCTAssertTrue(final.waitForExistence(timeout: 30))
        XCTAssertTrue(bottomShowsSoon(app, final, timeout: 3), "the final message's last line shows")
    }

    /// The long reply, drawn a paragraph at a time, is still one message: one element VoiceOver reads whole, from its first paragraph to
    /// its last, with Copy on it.
    @MainActor func testALongReplyIsOneMessageWithCopy() {
        let app = launch("long", extra: ["LULL_SEED_CHAT": "long", "LULL_CHAT_STREAM_SPEED": "3"])   // LUL-84: it waits only for the end
        send(app, "how is the day going")
        let final = app.staticTexts.matching(NSPredicate(format: "identifier == 'modelText' AND label CONTAINS 'end of the reply'")).firstMatch
        XCTAssertTrue(final.waitForExistence(timeout: 60))
        XCTAssertTrue(final.label.hasPrefix("Paragraph 1:"), "read whole, from the first paragraph: \(final.label.prefix(40))")
        XCTAssertEqual(app.staticTexts.matching(NSPredicate(format: "identifier == 'modelText' AND label CONTAINS 'Paragraph 12:'")).count, 1,
                       "one element for the whole reply")
        // VoiceOver's Copy on the message: neither XCUITest nor a hosted view lists SwiftUI's custom actions without VoiceOver running, so it is checked by hand
        // a long-press on a paragraph in view (the reply is taller than the screen)
        el(app, "chatScroll").coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: 0.7)).press(forDuration: 1.0)
        XCTAssertTrue(app.buttons["Copy"].waitForExistence(timeout: 5), "Copy on the reply")
        el(app, "chatScroll").coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.05)).tap()   // closes the menu
    }

    /// LUL-162: a finished multi-paragraph reply containing bold text, a bulleted list, and a markdown link is exposed
    /// to VoiceOver as a single accessible element (single-read parity on iOS 27.3).
    @MainActor func testMultiParagraphMarkdownReplyIsSingleVoiceOverElement() {
        let reply = "**Nap plan:** Keep the last nap near 3:45 PM.\\n\\n- Dim the nursery\\n- Aim for bedtime near 7:00 PM\\n\\nGuide: [AAP Safe Sleep](https://www.healthychildren.org/sleep)\\n\\nWatch for early cues tonight."
        let app = launch("1", extra: ["LULL_CHAT_STREAM_SPEED": "3", "LULL_CHAT_REPLY": reply])
        send(app, "What is the evening plan?")
        let final = app.staticTexts["modelText"]
        XCTAssertTrue(final.waitForExistence(timeout: 40), "finished multi-paragraph reply appears")
        XCTAssertEqual(app.descendants(matching: .any).matching(identifier: "modelText").count, 1, "one VoiceOver element for the finished reply")
        XCTAssertTrue(final.label.contains("**Nap plan:**"), "single read includes bold paragraph: \(final.label)")
        XCTAssertTrue(final.label.contains("- Dim the nursery"), "single read includes bulleted list: \(final.label)")
        XCTAssertTrue(final.label.contains("[AAP Safe Sleep]"), "single read includes link paragraph: \(final.label)")
        XCTAssertTrue(final.label.contains("Watch for early cues tonight."), "single read includes trailing paragraph: \(final.label)")
        // On iOS 27.3, XCUITest's recursive `staticTexts` includes nested unidentified child nodes inside `isAccessibilityElement` containers (even `parentText` & `modelText`); subtracting descendants of `modelText` proves zero separate sibling paragraph elements exist.
        let slicePred = NSPredicate(format: "label CONTAINS 'Dim the nursery'")
        let allSliceHits = app.staticTexts.matching(slicePred).count
        let nestedInsideModelText = final.descendants(matching: .staticText).matching(slicePred).count
        XCTAssertEqual(allSliceHits - nestedInsideModelText, 1, "only the single combined modelText element (no separate sibling paragraph elements) exposes the reply text")
    }

    /// LUL-67, measuring only (not in the gate): the app's CPU time while a long reply streams a word at a time, into a thread of
    /// LULL_PERF_COUNT seeded messages (default 300). Run it at 300 and at 24: the difference per token is what each row costs a redraw.
    /// TEST_RUNNER_LULL_PERF=1 runs it.
    @MainActor func testPerfStreamingCostPerTokenInAFullThread() throws {
        let env = ProcessInfo.processInfo.environment
        try XCTSkipUnless(env["LULL_PERF"] == "1", "measuring only: TEST_RUNNER_LULL_PERF=1 runs it")
        let count = env["LULL_PERF_COUNT"] ?? "300"
        let app = launch("longtokens", extra: ["LULL_SEED_CHAT": "long", "LULL_SEED_CHAT_COUNT": count, "LULL_UITEST_NO_ANIM": "1"])
        let input = app.textFields["chatInput"]
        XCTAssertTrue(input.waitForExistence(timeout: 15))
        input.tap()
        let finals = app.staticTexts.matching(NSPredicate(format: "identifier == 'modelText' AND label CONTAINS 'end of the reply'"))
        var turn = 0
        let options = XCTMeasureOptions(); options.iterationCount = 3
        measure(metrics: [XCTCPUMetric(application: app), XCTClockMetric()], options: options) {
            turn += 1
            input.typeText("how is the day going \(turn)")
            app.buttons["chatSend"].tap()
            let mine = app.descendants(matching: .any).matching(NSPredicate(format: "identifier == 'parentText' AND label == %@", "how is the day going \(turn)")).firstMatch
            if !mine.waitForExistence(timeout: 4) { app.buttons["chatSend"].tap() }
            XCTAssertTrue(mine.waitForExistence(timeout: 8), "sent \(turn)")
            // no polling while it streams: each query snapshots the app's accessibility tree (every row), which would be measured too
            sleep(30)
            let done = NSPredicate { _, _ in finals.count >= turn }
            XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: done, object: nil)], timeout: 60), .completed, "reply \(turn) streamed in full")
        }
    }
}
