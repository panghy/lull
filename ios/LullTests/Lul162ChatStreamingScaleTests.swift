import Observation
import SwiftData
import SwiftUI
import UIKit
import XCTest
@testable import Lull

private nonisolated final class Lul162ObservationFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var triggered = false
    func mark() { lock.withLock { triggered = true } }
    var value: Bool { lock.withLock { triggered } }
}

@MainActor private final class Lul162Counter {
    var count = 0
}

@MainActor private final class Lul162MidStreamGate {
    private var reached = false
    private var released = false
    private var enteredCont: CheckedContinuation<Void, Never>?
    private var releaseCont: CheckedContinuation<Void, Never>?

    func pauseAtMidStream() async {
        reached = true
        enteredCont?.resume()
        enteredCont = nil
        if released { return }
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            if released {
                cont.resume()
            } else {
                releaseCont = cont
            }
        }
    }

    func waitUntilMidStream() async {
        if reached { return }
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            if reached {
                cont.resume()
            } else {
                enteredCont = cont
            }
        }
    }

    func release() {
        released = true
        releaseCont?.resume()
        releaseCont = nil
    }
}

/// LUL-162: regression guards for Chat streaming CPU scaling at 300 rows, per-token scroll isolation,
/// completed-paragraph slice isolation, VoiceOver single-read parity, and 0 pt visual drift captures.
@MainActor final class Lul162ChatStreamingScaleTests: XCTestCase {
    static var containers: [ModelContainer] = []
    var harness: LayoutHarness?

    static let maxChatViewBodyDepth = 55
    static let maxChatViewBodyBytes = 40_960

    private static let sampleSafetyLine =
        "Call your pediatrician if his fever rises above 100.4°F or he seems hard to wake."

    private static let samplePrompt = "What is the evening plan?"

    private static let sampleCompletedParagraphs: [String] = [
        "**Nap plan:** Keep the last nap near 3:45 PM so bedtime stays smooth.",
        "- Dim the nursery 20 minutes before sleep\n- Aim for bedtime near 7:00 PM",
        "Safe sleep checklist: [AAP Safe Sleep Guide](https://www.healthychildren.org/sleep)"
    ]

    private static let sampleMidStreamTail = "Watch for early sleepy cues and shift bedtime earlier by 15"
    private static let sampleFinishedTail = "Watch for early sleepy cues and shift bedtime earlier by 15 minutes if the last nap runs short."

    private static var sampleMidStreamReply: String {
        (sampleCompletedParagraphs + [sampleMidStreamTail]).joined(separator: "\n\n")
    }

    private static var sampleFinishedReply: String {
        (sampleCompletedParagraphs + [sampleFinishedTail]).joined(separator: "\n\n")
    }

    override func tearDown() async throws {
        await closeHarness()
    }

    private func closeHarness() async {
        if let h = harness { await h.close() }
        harness = nil
    }

    private static func iosSourceURL(_ relativePath: String) -> URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent(relativePath)
    }

    private static func genericNestingDepth(_ reflectedTypeName: String) -> Int {
        let chars = Array(reflectedTypeName)
        var depth = 0
        var maxDepth = 0
        for i in chars.indices {
            let ch = chars[i]
            if ch == "<" {
                depth += 1
                if depth > maxDepth { maxDepth = depth }
            } else if ch == ">" {
                let isFunctionArrow = i > 0 && chars[i - 1] == "-"
                if !isFunctionArrow { depth = max(0, depth - 1) }
            }
        }
        return maxDepth
    }

    private func mockDate(_ stamp: String = "2026-12-08T14:10") throws -> Date {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd'T'HH:mm"
        f.locale = Locale(identifier: "en_US_POSIX")
        return try XCTUnwrap(f.date(from: stamp))
    }

    private func makeStore(seededRows: Int = 0, now stamp: String = "2026-12-08T14:10") async throws -> (AppStore, MockAPIClient, Date) {
        let base = try mockDate(stamp)
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Europe/Amsterdam")!
        let mock = MockAPIClient(clock: { base }, seed: false)
        mock.calendar = cal
        if seededRows > 0 {
            for i in 0..<seededRows {
                let mine = i % 2 == 0
                let n = i / 2 + 1
                let text = mine
                    ? "Question \(n): is the afternoon nap still on track?"
                    : "Answer \(n): yes, the next nap is planned near 3:45, a little after the usual window."
                mock.addChatRow(ChatMessageDTO(
                    id: "seed-\(i)",
                    kind: mine ? "parent" : "model",
                    text: text,
                    createdAt: base.addingTimeInterval(-Double((seededRows - i) * 60))
                ))
            }
        }
        let c = try LullSchema.container(inMemory: true)
        Self.containers.append(c)
        let session = SessionStore(useKeychain: false)
        session.token = "lul162-token"
        let store = AppStore(api: mock, context: c.mainContext, session: session, clock: { base }, calendar: cal)
        store.streamRecoveryDelays = [0, 0]
        await store.refreshChat()
        return (store, mock, base)
    }

    private func allScrollViews(in root: UIView) -> [UIScrollView] {
        var result: [UIScrollView] = []
        var stack: [UIView] = [root]
        while let v = stack.popLast() {
            if let sv = v as? UIScrollView { result.append(sv) }
            stack.append(contentsOf: v.subviews)
        }
        return result
    }

    private func renderWindow(_ harness: LayoutHarness, scale: CGFloat = 2) throws -> UIImage {
        let root = try XCTUnwrap(harness.rootView, "rendered rootView")
        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        return UIGraphicsImageRenderer(size: harness.device.size, format: format).image { _ in
            _ = root.drawHierarchy(in: root.bounds, afterScreenUpdates: true)
        }
    }

    private func writeSnapshotIfRequested(_ harness: LayoutHarness, filename: String, to dirURL: URL?) throws {
        guard let dirURL else { return }
        let image = try renderWindow(harness, scale: 2)
        let png = try XCTUnwrap(image.pngData(), "PNG encoding for \(filename)")
        XCTAssertGreaterThan(png.count, 1_000, "\(filename) rendered non-empty PNG")
        try png.write(to: dirURL.appendingPathComponent(filename))
    }

    // MARK: 1. RED on 03371516 — 500 tokens on a 300-row thread: 0 store.chat mutations, 0 history invalidations, 0 per-token scroll callbacks

    func testStreaming500TokensOn300RowThreadHasZeroHistoryMutationsAndZeroPerTokenScrollCallbacks() async throws {
        let (store, mock, _) = try await makeStore(seededRows: 300)
        XCTAssertEqual(store.chat.count, 300)

        let words = (1...500).map { i in i % 25 == 0 ? "word\(i).\n\n" : "word\(i) " }
        mock.streamScript = words.map { .delta($0) }
        mock.streamDelayMs = 1
        mock.streamFirstDelayMs = 10
        mock.chatReplyOverride = words.joined()

        let scrollCallbacks = Lul162Counter()
        let observerView = ChatStreamScrollObserver(store: store) {
            scrollCallbacks.count += 1
        }
        let h = try LayoutHarness(observerView, device: .iPhone17Pro, typeSize: .large)
        harness = h
        try await Task.sleep(for: .milliseconds(80))

        let historyInvalidated = Lul162ObservationFlag()
        var historyBefore: ChatHistoryList?
        var historyDuring: ChatHistoryList?
        var chatCountsDuringStream: [Int] = []
        var invalidatedAtCheckpoints: [Bool] = []

        mock.onStreamStep = { i in
            switch i {
            case 1:
                chatCountsDuringStream.append(store.chat.count)
                historyBefore = withObservationTracking {
                    let rows = ChatView.collapsed(store.chat)
                    _ = ChatScroll.key(rows, busy: store.chatBusy)
                    return ChatHistoryList.make(store: store, rows: rows, answeredHere: [], isFree: false)
                } onChange: {
                    historyInvalidated.mark()
                }
            case 100, 250, 499:
                chatCountsDuringStream.append(store.chat.count)
                invalidatedAtCheckpoints.append(historyInvalidated.value)
                if i == 250 {
                    let rows = ChatView.collapsed(store.chat)
                    historyDuring = ChatHistoryList.make(store: store, rows: rows, answeredHere: [], isFree: false)
                }
            default:
                break
            }
        }

        await store.send("how is the day going?")
        try await Task.sleep(for: .milliseconds(80))

        XCTAssertEqual(chatCountsDuringStream, [301, 301, 301, 301], "store.chat must have 0 mutations across all 500 streamed tokens")
        XCTAssertEqual(invalidatedAtCheckpoints, [false, false, false], "300 finished history rows must experience 0 invalidations across 500 tokens")
        XCTAssertEqual(historyBefore, historyDuring, "300-row ChatHistoryList must remain equal across streaming tokens")
        XCTAssertGreaterThanOrEqual(
            scrollCallbacks.count,
            1,
            "ChatStreamScrollObserver must mount and fire on structural stream transitions"
        )
        XCTAssertLessThanOrEqual(
            scrollCallbacks.count,
            4,
            "ChatStreamScrollObserver must fire only on structural stream transitions (nil/waiting/streaming/reset), never once per word token (saw \(scrollCallbacks.count) callbacks for 500 tokens)"
        )
        await closeHarness()
    }

    // MARK: 2. RED on 03371516 — Source-level architectural isolation & O(1) windowing contract

    func testChatStreamingArchitectureIsolatesHistoryWindowScrollPositionComposerAndCompletedParagraphs() throws {
        let chatViewURL = Self.iosSourceURL("Lull/Chat/ChatView.swift")
        let streamViewsURL = Self.iosSourceURL("Lull/Chat/ChatStreamViews.swift")
        let chatLayoutURL = Self.iosSourceURL("Lull/Chat/ChatLayout.swift")
        try XCTSkipUnless(
            FileManager.default.fileExists(atPath: chatViewURL.path) &&
                FileManager.default.fileExists(atPath: streamViewsURL.path) &&
                FileManager.default.fileExists(atPath: chatLayoutURL.path),
            "source tree not available on this runner"
        )

        let chatViewSrc = try String(contentsOf: chatViewURL, encoding: .utf8)
        let streamViewsSrc = try String(contentsOf: streamViewsURL, encoding: .utf8)
        let chatLayoutSrc = try String(contentsOf: chatLayoutURL, encoding: .utf8)

        // 1. O(1) history window: keep eager VStack (no LazyVStack freeze) bounded to a constant recent window with on-demand earlier-page loading.
        XCTAssertTrue(
            chatLayoutSrc.contains("enum ChatHistoryWindow"),
            "ChatLayout must define ChatHistoryWindow to bound materialized eager VStack rows in O(1) at 300+ rows"
        )
        XCTAssertTrue(
            chatLayoutSrc.contains("readerScrolling: Bool"),
            "ChatHistoryWindow.shouldAutoLoadEarlier must guard against active reader scrolling"
        )
        XCTAssertTrue(
            chatViewSrc.contains("ChatHistoryWindow.slice("),
            "ChatView must slice rows via ChatHistoryWindow.slice so 300-row threads materialize the same O(1) window as 24-row threads while streaming"
        )
        XCTAssertTrue(
            chatViewSrc.contains("ChatHistoryWindow.shouldAutoLoadEarlier("),
            "ChatScrollArea must auto-load earlier history pages when scrolled near the top"
        )
        XCTAssertTrue(
            chatViewSrc.contains("struct ChatLoadEarlierButton: View"),
            "ChatView must provide an accessible >= 44 pt ChatLoadEarlierButton"
        )
        XCTAssertTrue(
            chatViewSrc.contains(".onChange(of: store.currentEpoch)"),
            "ChatView must reset historyLimit on baby/account switch"
        )

        // 2. ChatScrollArea must NOT mutate @State ScrollPosition per token (use ScrollViewReader so 0 ChatScrollArea.body re-evals during streaming).
        XCTAssertFalse(
            chatViewSrc.contains("@State private var position = ScrollPosition"),
            "ChatScrollArea must not own @State ScrollPosition that invalidates ChatScrollArea.body on streaming scroll updates"
        )
        XCTAssertTrue(
            chatViewSrc.contains("ScrollViewReader"),
            "ChatScrollArea must scroll imperatively via ScrollViewReader without invalidating its own body"
        )

        // 3. ChatHistoryList must isolate its subtree in .geometryGroup(), chunk into Equatable pages, and drop redundant per-row .id(m.id).
        XCTAssertTrue(
            chatViewSrc.contains(".geometryGroup()"),
            "ChatHistoryList must wrap finished rows in .geometryGroup() so SwiftUI DisplayList skips finished rows in O(1)"
        )
        XCTAssertTrue(
            chatViewSrc.contains("ChatHistoryChunk"),
            "ChatHistoryList must chunk history rows into Equatable pages so appends do not re-diff earlier pages"
        )
        XCTAssertFalse(
            chatViewSrc.contains("row(m, retry: retries[m.id]).id(m.id)"),
            "ChatHistoryList must not register redundant .id(m.id) scroll targets when ForEach already identifies ChatMessageDTO"
        )

        // 4. Composer input must be extracted so typing into store.chatInput never invalidates ChatView.body / history inputs.
        XCTAssertTrue(
            chatViewSrc.contains("ChatComposerArea"),
            "ChatView must extract ChatComposerArea so typing into store.chatInput never invalidates ChatView.body or history inputs"
        )

        // 5. StreamingBubble must split completed paragraphs into an Equatable CompletedReplySlices container separate from the trailing active ReplySlice.
        XCTAssertTrue(
            streamViewsSrc.contains("StreamingReplyBubble("),
            "StreamingBubble must render via StreamingReplyBubble so completed paragraphs are isolated from the trailing active slice"
        )
        XCTAssertTrue(
            chatLayoutSrc.contains("struct CompletedReplySlices: View, Equatable"),
            "ChatLayout must define Equatable CompletedReplySlices for immutable completed streaming paragraphs"
        )
        XCTAssertTrue(
            chatLayoutSrc.contains("struct StreamingReplyBubble: View"),
            "ChatLayout must define StreamingReplyBubble pairing CompletedReplySlices with a single trailing ReplySlice"
        )

        // 6. ChatStreamScrollObserver must observe a lightweight structural FollowKey, never hashing the full text on every token.
        XCTAssertTrue(
            streamViewsSrc.contains("FollowKey"),
            "ChatStreamScrollObserver must gate scroll callbacks on a lightweight structural FollowKey"
        )

        // 7. LUL-63, LUL-189 & VoiceOver single-read parity guards.
        XCTAssertFalse(chatViewSrc.contains("LazyVStack("), "ChatView must not reintroduce LazyVStack (LUL-63 iOS 26.5 freeze)")
        XCTAssertFalse(chatViewSrc.contains("AnyView("), "ChatView must not add AnyView type erasure")
        XCTAssertFalse(streamViewsSrc.contains("AnyView("), "ChatStreamViews must not add AnyView type erasure")
        XCTAssertFalse(chatLayoutSrc.contains("AnyView("), "ChatLayout must not add AnyView type erasure")
        XCTAssertTrue(chatLayoutSrc.contains(".accessibilityElement(children: .ignore)"), "ReplyMessage must combine all paragraph slices into one VoiceOver element")
        XCTAssertTrue(chatLayoutSrc.contains(".accessibilityHidden(true)"), "ReplyBubble / ReplySlice must hide per-slice Text and contextMenu hosts from UIAccessibility so iOS 27.3 never leaks duplicate child StaticTexts")
        XCTAssertTrue(chatLayoutSrc.contains(".accessibilityLabel(whole)"), "ReplyMessage must speak the entire joined reply once")
        XCTAssertTrue(chatLayoutSrc.contains(".accessibilityAddTraits(.isStaticText)"), "ReplyMessage must preserve staticText trait")
        XCTAssertTrue(chatLayoutSrc.contains(#".accessibilityAction(named: "Copy")"#), "ReplyMessage must keep its VoiceOver Copy action")
        XCTAssertTrue(streamViewsSrc.contains(#".accessibilityLabel("Lull is replying")"#), "StreamingBubble must keep its single streaming VoiceOver label")
    }

    // MARK: 3. 0 pt drift & single-read spoken text parity for multi-paragraph streaming vs finished reply

    func testStreamingMultiParagraphBubbleMatchesFinishedReplyZeroPtDrift() {
        var streamState = ChatStreamState()
        streamState.apply(.delta(Self.sampleFinishedReply))

        let columnWidth: CGFloat = 370
        for typeSize in [DynamicTypeSize.large, .accessibility5] {
            let streamingHost = UIHostingController(
                rootView: StreamingBubble(state: streamState)
                    .environment(\.dynamicTypeSize, typeSize)
            )
            let finishedHost = UIHostingController(
                rootView: ReplyMessage(text: Self.sampleFinishedReply)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.trailing, 56)
                    .environment(\.dynamicTypeSize, typeSize)
            )
            let proposal = CGSize(width: columnWidth, height: CGFloat.greatestFiniteMagnitude)
            let streamingSize = streamingHost.sizeThatFits(in: proposal)
            let finishedSize = finishedHost.sizeThatFits(in: proposal)

            XCTAssertGreaterThan(streamingSize.height, 80, "multi-paragraph reply has non-trivial height at \(typeSize)")
            XCTAssertEqual(streamingSize.width, finishedSize.width, accuracy: 0.5, "0 pt width drift at \(typeSize)")
            XCTAssertEqual(streamingSize.height, finishedSize.height, accuracy: 0.5, "0 pt height drift at \(typeSize)")
        }

        // Single-read spoken text includes all 4 paragraphs (bold, bulleted list, link, trailing paragraph) intact.
        // Live UIAccessibility single-element tree verification runs in ChatStreamUITests.testMultiParagraphMarkdownReplyIsSingleVoiceOverElement.
        let spoken = ChatParagraphs.spoken(Self.sampleFinishedReply)
        XCTAssertEqual(spoken, Self.sampleFinishedReply)
        XCTAssertTrue(spoken.contains("**Nap plan:**"))
        XCTAssertTrue(spoken.contains("- Dim the nursery"))
        XCTAssertTrue(spoken.contains("[AAP Safe Sleep Guide]"))
        XCTAssertTrue(spoken.contains(Self.sampleFinishedTail))
    }

    // MARK: 4. LUL-189 ChatView.Body generic type-depth ceiling guard

    func testChatViewBodyTypeDepthStaysWellUnderLul189Ceiling() {
        let reflected = String(reflecting: ChatView.Body.self)
        let depth = Self.genericNestingDepth(reflected)
        let bytes = reflected.utf8.count
        print("LUL162_DEPTH ChatView.Body depth=\(depth) bytes=\(bytes)")
        XCTAssertLessThanOrEqual(depth, Self.maxChatViewBodyDepth, "ChatView.Body depth (\(depth)) exceeds ceiling (\(Self.maxChatViewBodyDepth))")
        XCTAssertLessThanOrEqual(bytes, Self.maxChatViewBodyBytes, "ChatView.Body reflected bytes (\(bytes)) exceeds ceiling (\(Self.maxChatViewBodyBytes))")
        XCTAssertFalse(reflected.contains("AnyView"), "ChatView.Body must not contain AnyView")
    }

    // MARK: 5. Live 300-row ChatView end-to-end streaming smoke in LayoutHarness

    func testChat300RowThreadStreamsAndFinishesCleanlyInLayoutHarness() async throws {
        let (store, mock, _) = try await makeStore(seededRows: 300)
        mock.streamScript = [
            .delta(Self.sampleCompletedParagraphs[0] + "\n\n"),
            .delta(Self.sampleCompletedParagraphs[1] + "\n\n"),
            .delta(Self.sampleCompletedParagraphs[2] + "\n\n"),
            .delta("Watch for "),
            .delta("early sleepy "),
            .delta("cues tonight.")
        ]
        mock.streamDelayMs = 15
        mock.streamFirstDelayMs = 15
        mock.chatReplyOverride = Self.sampleFinishedReply

        let device = LayoutHarness.Device.iPhone17Pro
        let view = ChatView(store: store)
            .environment(\.layoutMode, .compact)
            .environment(\.headerTop, EdgeMargins.top(safeTop: device.safeArea.top, mode: .compact))
            .environment(\.inTab, true)
            .environment(\.tabActive, true)
            .preferredColorScheme(.dark)

        let h = try LayoutHarness(view, device: device, typeSize: .large)
        harness = h
        h.window.overrideUserInterfaceStyle = .dark
        _ = await h.settle(["chatTitle"], quiet: 0.3, timeout: 6)

        await store.send(Self.samplePrompt)
        _ = await h.settle(["chatTitle"], quiet: 0.3, timeout: 6)

        XCTAssertNil(store.chatStream, "streaming bubble clears after final reply lands")
        XCTAssertEqual(store.chat.count, 303, "300 seeded rows + parent prompt + work row + finished reply")
        XCTAssertEqual(store.chat.last?.kind, "model", "final appended row is the model reply")
        XCTAssertEqual(store.chat.last?.text, Self.sampleFinishedReply)

        let root = try XCTUnwrap(h.rootView)
        let scrollViews = allScrollViews(in: root).filter { !$0.isHidden && $0.bounds.height > 100 }
        XCTAssertFalse(scrollViews.isEmpty, "ChatView renders a non-empty scroll view at 300 rows")
        await closeHarness()
    }

    // MARK: 6. P&D Visual Review 4-capture harness (LULL_LUL162_SHOT_DIR-gated)

    func testLul162ChatVisualDriftOptionalSnapshots() async throws {
        let env = ProcessInfo.processInfo.environment
        let shotDirURL: URL?
        if let dirPath = env["LULL_LUL162_SHOT_DIR"], !dirPath.isEmpty {
            let url = URL(fileURLWithPath: dirPath, isDirectory: true)
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            shotDirURL = url
        } else {
            shotDirURL = nil
        }

        try await captureMidStreamAndFinished(
            typeSize: .large,
            midStreamFilename: "1-chat-default-midstream.png",
            finishedFilename: "2-chat-default-finished.png",
            to: shotDirURL
        )
        try await captureMidStreamAndFinished(
            typeSize: .accessibility5,
            midStreamFilename: "3-chat-ax5-midstream.png",
            finishedFilename: "4-chat-ax5-finished.png",
            to: shotDirURL
        )
    }

    private func captureMidStreamAndFinished(
        typeSize: DynamicTypeSize,
        midStreamFilename: String,
        finishedFilename: String,
        to dirURL: URL?
    ) async throws {
        let (store, mock, base) = try await makeStore(seededRows: 0)
        mock.addChatRow(ChatMessageDTO(
            id: "lul162-safety",
            kind: "model",
            text: Self.sampleSafetyLine,
            createdAt: base.addingTimeInterval(-120),
            safety: "doctor",
            safetyOrigin: DoctorLineOrigin.chat.rawValue
        ))
        await store.refreshChat()

        mock.streamScript = [
            .delta(Self.sampleCompletedParagraphs[0] + "\n\n"),
            .delta(Self.sampleCompletedParagraphs[1] + "\n\n"),
            .delta(Self.sampleCompletedParagraphs[2] + "\n\n"),
            .delta(Self.sampleMidStreamTail)
        ]
        mock.streamDelayMs = 10
        mock.streamFirstDelayMs = 10
        mock.chatReplyOverride = Self.sampleFinishedReply

        let device = LayoutHarness.Device.iPhone17Pro
        let view = ChatView(store: store)
            .environment(\.layoutMode, .compact)
            .environment(\.headerTop, EdgeMargins.top(safeTop: device.safeArea.top, mode: .compact))
            .environment(\.inTab, true)
            .environment(\.tabActive, true)
            .preferredColorScheme(.dark)

        let h = try LayoutHarness(view, device: device, typeSize: typeSize)
        harness = h
        h.window.overrideUserInterfaceStyle = .dark
        _ = await h.settle(["chatTitle"], quiet: 0.3, timeout: 6)
        XCTAssertTrue(store.chat.contains { $0.isDoctorLine }, "safety line seeded before streaming")

        let gate = Lul162MidStreamGate()
        let targetStep = mock.streamScript.count
        mock.onStreamStep = { step in
            guard step == targetStep else { return }
            await gate.pauseAtMidStream()
        }

        let sendTask = Task { await store.send(Self.samplePrompt) }
        defer {
            gate.release()
            sendTask.cancel()
        }

        await gate.waitUntilMidStream()

        // Wait for the mid-stream state to render & settle in ChatView.
        let deadline = Date().addingTimeInterval(4)
        while store.shownReply?.text != Self.sampleMidStreamReply && Date() < deadline {
            try? await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(store.shownReply?.phase, .streaming, "paused mid-stream at \(typeSize)")
        XCTAssertEqual(store.shownReply?.text, Self.sampleMidStreamReply, "mid-stream text rendered at \(typeSize)")
        h.window.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(350))
        h.window.layoutIfNeeded()
        try writeSnapshotIfRequested(h, filename: midStreamFilename, to: dirURL)

        // Release stream so the finished reply replaces the streaming bubble.
        gate.release()
        await sendTask.value

        XCTAssertNil(store.shownReply, "streaming bubble cleared when finished at \(typeSize)")
        XCTAssertEqual(store.chat.last?.text, Self.sampleFinishedReply, "finished reply saved at \(typeSize)")
        h.window.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(350))
        h.window.layoutIfNeeded()
        try writeSnapshotIfRequested(h, filename: finishedFilename, to: dirURL)

        await closeHarness()
    }

    // MARK: 7. Direct unit tests for Commit 2 pure helpers (ChatHistoryWindow, ChatLoadEarlierButton, needsStreamingFollow, splitStreaming, followKey)

    func testChatHistoryWindowBoundsVisibleRowsToConstantSizeAndExpandsOnDemand() {
        let base = Date(timeIntervalSince1970: 1_800_000_000)
        func makeRows(_ count: Int) -> [ChatMessageDTO] {
            (0..<count).map { i in
                ChatMessageDTO(id: "row-\(i)", kind: i % 2 == 0 ? "parent" : "model", text: "Message \(i)", createdAt: base.addingTimeInterval(Double(i)))
            }
        }

        let empty = ChatHistoryWindow.slice([], limit: ChatHistoryWindow.initialLimit)
        XCTAssertTrue(empty.visible.isEmpty)
        XCTAssertEqual(empty.hiddenCount, 0)

        let short = ChatHistoryWindow.slice(makeRows(24), limit: ChatHistoryWindow.initialLimit)
        XCTAssertEqual(short.visible.count, 24)
        XCTAssertEqual(short.hiddenCount, 0)

        let full300 = ChatHistoryWindow.slice(makeRows(300), limit: ChatHistoryWindow.initialLimit)
        XCTAssertEqual(full300.visible.count, ChatHistoryWindow.initialLimit, "300-row thread materializes the exact same O(1) window as a 24-row thread")
        XCTAssertEqual(full300.hiddenCount, 300 - ChatHistoryWindow.initialLimit)
        XCTAssertEqual(full300.visible.first?.id, "row-\(300 - ChatHistoryWindow.initialLimit)")
        XCTAssertEqual(full300.visible.last?.id, "row-299")

        let expandedOnce = ChatHistoryWindow.expanded(limit: ChatHistoryWindow.initialLimit, total: 300)
        XCTAssertEqual(expandedOnce, ChatHistoryWindow.initialLimit + ChatHistoryWindow.pageSize)
        XCTAssertEqual(ChatHistoryWindow.expanded(limit: 290, total: 300), 300, "expansion clamps cleanly at total row count")

        let topGeo = ChatPin.Geo(contentHeight: 2400, containerHeight: 600, offsetY: 80, maxOffsetY: 1800)
        let midGeo = ChatPin.Geo(contentHeight: 2400, containerHeight: 600, offsetY: 500, maxOffsetY: 1800)
        let shortGeo = ChatPin.Geo(contentHeight: 400, containerHeight: 600, offsetY: 0, maxOffsetY: -200)

        XCTAssertTrue(ChatHistoryWindow.shouldAutoLoadEarlier(hiddenCount: 276, pinned: false, readerScrolling: false, busy: false, geo: topGeo))
        XCTAssertFalse(ChatHistoryWindow.shouldAutoLoadEarlier(hiddenCount: 0, pinned: false, readerScrolling: false, busy: false, geo: topGeo))
        XCTAssertFalse(ChatHistoryWindow.shouldAutoLoadEarlier(hiddenCount: 276, pinned: true, readerScrolling: false, busy: false, geo: topGeo))
        XCTAssertFalse(ChatHistoryWindow.shouldAutoLoadEarlier(hiddenCount: 276, pinned: false, readerScrolling: true, busy: false, geo: topGeo), "never auto-load mid-drag/deceleration")
        XCTAssertFalse(ChatHistoryWindow.shouldAutoLoadEarlier(hiddenCount: 276, pinned: false, readerScrolling: false, busy: true, geo: topGeo), "never prepend while actively streaming")
        XCTAssertFalse(ChatHistoryWindow.shouldAutoLoadEarlier(hiddenCount: 276, pinned: false, readerScrolling: false, busy: false, geo: midGeo))
        XCTAssertFalse(ChatHistoryWindow.shouldAutoLoadEarlier(hiddenCount: 276, pinned: false, readerScrolling: false, busy: false, geo: shortGeo))
    }

    func testLoadEarlierButtonMeetsMinimumTapTargetAndWrapsCleanlyAtAX5() {
        let columnWidth: CGFloat = 370
        let proposal = CGSize(width: columnWidth, height: CGFloat.greatestFiniteMagnitude)

        let defaultSize = UIHostingController(
            rootView: ChatLoadEarlierButton(action: {})
                .environment(\.dynamicTypeSize, .large)
        ).sizeThatFits(in: proposal)
        XCTAssertGreaterThanOrEqual(defaultSize.height, 44, "chatLoadEarlier must meet >= 44 pt HIG touch target at default type size (got \(defaultSize.height))")
        XCTAssertLessThanOrEqual(defaultSize.width, columnWidth + 0.5)

        let ax5Size = UIHostingController(
            rootView: ChatLoadEarlierButton(action: {})
                .environment(\.dynamicTypeSize, .accessibility5)
        ).sizeThatFits(in: proposal)
        XCTAssertGreaterThanOrEqual(ax5Size.height, 44, "chatLoadEarlier must remain >= 44 pt at AX5 (got \(ax5Size.height))")
        XCTAssertLessThanOrEqual(ax5Size.width, columnWidth + 0.5, "chatLoadEarlier must wrap cleanly inside column width at AX5 (got \(ax5Size.width))")
    }

    func testNeedsStreamingFollowGuardsPinnedDraggingHeightDeltaAndBottomThreshold() {
        let base = ChatPin.Geo(contentHeight: 2000, containerHeight: 600, offsetY: 1400, maxOffsetY: 1400)
        let grownLagging = ChatPin.Geo(contentHeight: 2022, containerHeight: 600, offsetY: 1400, maxOffsetY: 1422)
        let grownBarelyLagging = ChatPin.Geo(contentHeight: 2022, containerHeight: 600, offsetY: 1420.5, maxOffsetY: 1422)
        let grownAtThreshold = ChatPin.Geo(contentHeight: 2022, containerHeight: 600, offsetY: 1421, maxOffsetY: 1422)
        let grownFlush = ChatPin.Geo(contentHeight: 2022, containerHeight: 600, offsetY: 1422, maxOffsetY: 1422)
        let tinyHeightDelta = ChatPin.Geo(contentHeight: 2000.4, containerHeight: 600, offsetY: 1380, maxOffsetY: 1400.4)
        let shrankLagging = ChatPin.Geo(contentHeight: 1960, containerHeight: 600, offsetY: 1340, maxOffsetY: 1360)

        XCTAssertTrue(
            ChatScroll.needsStreamingFollow(pinned: true, readerScrolling: false, old: base, new: grownLagging),
            "pinned + idle + content grew + offset lagged > 1 pt must follow"
        )
        XCTAssertTrue(
            ChatScroll.needsStreamingFollow(pinned: true, readerScrolling: false, old: base, new: grownBarelyLagging),
            "lagging by 1.5 pt (> 1 pt threshold) must follow"
        )
        XCTAssertTrue(
            ChatScroll.needsStreamingFollow(pinned: true, readerScrolling: false, old: base, new: shrankLagging),
            "pinned + idle + content shrank >= 0.5 pt + offset lagged > 1 pt must follow"
        )
        XCTAssertFalse(
            ChatScroll.needsStreamingFollow(pinned: false, readerScrolling: false, old: base, new: grownLagging),
            "unpinned thread must not follow"
        )
        XCTAssertFalse(
            ChatScroll.needsStreamingFollow(pinned: true, readerScrolling: true, old: base, new: grownLagging),
            "active reader drag/glide must never be overridden by streaming follow"
        )
        XCTAssertFalse(
            ChatScroll.needsStreamingFollow(pinned: true, readerScrolling: false, old: base, new: tinyHeightDelta),
            "height delta < 0.5 pt must not trigger scroll follow"
        )
        XCTAssertFalse(
            ChatScroll.needsStreamingFollow(pinned: true, readerScrolling: false, old: base, new: grownAtThreshold),
            "within 1 pt of maxOffsetY must not trigger redundant scroll"
        )
        XCTAssertFalse(
            ChatScroll.needsStreamingFollow(pinned: true, readerScrolling: false, old: base, new: grownFlush),
            "already flush at bottom via defaultScrollAnchor must not trigger redundant scroll"
        )
    }

    func testSplitStreamingSeparatesCompletedParagraphsFromTrailingActiveParagraph() {
        let empty = ChatParagraphs.splitStreaming("")
        XCTAssertTrue(empty.completed.isEmpty)
        XCTAssertNil(empty.active)

        let whitespaceOnly = ChatParagraphs.splitStreaming("   \n\n  \t \n ")
        XCTAssertTrue(whitespaceOnly.completed.isEmpty)
        XCTAssertNil(whitespaceOnly.active)

        let single = ChatParagraphs.splitStreaming("Just one paragraph.")
        XCTAssertTrue(single.completed.isEmpty)
        XCTAssertEqual(single.active, ChatParagraphs.Part(id: 0, text: "Just one paragraph."))

        let singleTrailingBreak = ChatParagraphs.splitStreaming("Just one paragraph.\n\n")
        XCTAssertTrue(singleTrailingBreak.completed.isEmpty)
        XCTAssertEqual(singleTrailingBreak.active, ChatParagraphs.Part(id: 0, text: "Just one paragraph."))

        let transition = ChatParagraphs.splitStreaming("First.\n\nSec")
        XCTAssertEqual(transition.completed, [ChatParagraphs.Part(id: 0, text: "First.")])
        XCTAssertEqual(transition.active, ChatParagraphs.Part(id: 1, text: "Sec"))

        let growingSecond = ChatParagraphs.splitStreaming("First.\n\nSecond paragraph grows.")
        XCTAssertEqual(growingSecond.completed, transition.completed, "completed paragraphs stay identical as trailing paragraph grows")
        XCTAssertEqual(growingSecond.active, ChatParagraphs.Part(id: 1, text: "Second paragraph grows."))

        let multiTrailingBreak = ChatParagraphs.splitStreaming("First.\n\nSecond.\n\n")
        XCTAssertEqual(multiTrailingBreak.completed, [ChatParagraphs.Part(id: 0, text: "First.")])
        XCTAssertEqual(multiTrailingBreak.active, ChatParagraphs.Part(id: 1, text: "Second."))

        let third = ChatParagraphs.splitStreaming("First.\n\nSecond.\n\nThird")
        XCTAssertEqual(third.completed, [
            ChatParagraphs.Part(id: 0, text: "First."),
            ChatParagraphs.Part(id: 1, text: "Second.")
        ])
        XCTAssertEqual(third.active, ChatParagraphs.Part(id: 2, text: "Third"))
    }

    func testStreamScrollObserverFollowKeyTracksStructuralTransitionsOnly() async throws {
        let (store, mock, _) = try await makeStore(seededRows: 0)
        XCTAssertNil(ChatStreamScrollObserver.followKey(in: store), "nil before send")

        mock.streamScript = [
            .delta("One "),
            .delta("two "),
            .delta("three"),
            .work("Lull updated the plan"),
            .reset,
            .delta("Fresh start")
        ]
        mock.streamDelayMs = 5
        mock.streamFirstDelayMs = 5
        mock.chatReplyOverride = "Fresh start"

        var seen: [ChatStreamScrollObserver.FollowKey?] = []
        mock.onStreamStep = { _ in
            seen.append(ChatStreamScrollObserver.followKey(in: store))
        }

        await store.send("how is the day going?")

        XCTAssertNil(ChatStreamScrollObserver.followKey(in: store), "nil after stream finishes")
        XCTAssertEqual(seen.count, 7, "observed before each of the 6 events + once before done")
        XCTAssertEqual(seen[0], ChatStreamScrollObserver.FollowKey(phase: .waiting, activity: nil, hasText: false))
        XCTAssertEqual(seen[1], ChatStreamScrollObserver.FollowKey(phase: .streaming, activity: nil, hasText: true))
        XCTAssertEqual(seen[2], seen[1], "plain word delta keeps FollowKey unchanged")
        XCTAssertEqual(seen[3], seen[1], "subsequent plain word delta keeps FollowKey unchanged")
        XCTAssertEqual(seen[4], ChatStreamScrollObserver.FollowKey(phase: .streaming, activity: "Lull updated the plan", hasText: true))
        XCTAssertEqual(seen[5], ChatStreamScrollObserver.FollowKey(phase: .waiting, activity: "Lull updated the plan", hasText: false))
        XCTAssertEqual(seen[6], ChatStreamScrollObserver.FollowKey(phase: .streaming, activity: "Lull updated the plan", hasText: true))
    }
}
