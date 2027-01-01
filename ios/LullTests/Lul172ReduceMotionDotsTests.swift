import SwiftUI
import UIKit
import XCTest
@testable import Lull

/// LUL-172: regression guards for exercising the Chat `ThinkingDots` Reduce Motion path on iOS 27 simulators
/// via a DEBUG-only `LULL_REDUCE_MOTION=1` hook (zero Release behavior change or env lookup).
///
/// - Pins `TintState.shared` (`.asleep`) in `setUp`/`tearDown` so rendering checks and snapshots are test-order-independent.
/// - Enable side-by-side P&D PNG capture via `TEST_RUNNER_LULL_LUL172_SHOTS=/path/to/dir`:
///   - `1-thinking-dots-default.png`
///   - `2-thinking-dots-reduce-motion.png`
@MainActor final class Lul172ReduceMotionDotsTests: XCTestCase {
    private var priorTint: StateTint = .asleep

    private static let maxChatViewBodyDepth = 55
    private static let maxChatViewBodyBytes = 40_960

    override func setUp() async throws {
        priorTint = TintState.shared.current
        TintState.shared.set(.asleep, animated: false)
    }

    override func tearDown() async throws {
        TintState.shared.set(priorTint, animated: false)
    }

    // MARK: - Helpers

    private static func iosSourceURL(_ relativePath: String) -> URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent(relativePath)
    }

    private static func slice(of source: String, from startMarker: String, to endMarker: String) -> String? {
        guard let startRange = source.range(of: startMarker),
              let endRange = source.range(of: endMarker, range: startRange.upperBound..<source.endIndex) else {
            return nil
        }
        return String(source[startRange.lowerBound..<endRange.lowerBound])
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

    private struct SnapshotCard<Dots: View>: View {
        let caption: String
        let dots: Dots

        var body: some View {
            VStack(alignment: .leading, spacing: 10) {
                Text(caption)
                    .font(Theme.ui(12, weight: .medium))
                    .foregroundStyle(Theme.textDim)
                VStack(alignment: .leading, spacing: 6) {
                    dots
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 11)
                .background(ChatView.bubble(mine: false).fill(Theme.card))
                .overlay(ChatView.bubble(mine: false).stroke(Theme.line))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .padding(20)
            .background(Theme.bg)
            .preferredColorScheme(.dark)
        }
    }

    private func renderPNG<V: View>(
        _ view: V,
        size: CGSize,
        scale: CGFloat = 3,
        opaque: Bool = true
    ) async throws -> Data {
        let host = UIHostingController(rootView: view)
        host.view.backgroundColor = opaque ? UIColor(Theme.bg) : .clear
        host.safeAreaRegions = []

        let scene = try XCTUnwrap(
            UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first,
            "the test host's window scene"
        )
        let window = UIWindow(windowScene: scene)
        window.overrideUserInterfaceStyle = .dark
        window.frame = CGRect(origin: .zero, size: size)
        window.rootViewController = host
        window.isHidden = false
        defer {
            window.isHidden = true
            window.rootViewController = nil
            window.windowScene = nil
        }
        host.view.frame = window.bounds
        window.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(100))

        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        format.opaque = opaque
        let image = UIGraphicsImageRenderer(size: size, format: format).image { _ in
            _ = host.view.drawHierarchy(in: host.view.bounds, afterScreenUpdates: true)
        }
        return try XCTUnwrap(image.pngData(), "PNG encoding for ThinkingDots snapshot")
    }

    // MARK: 1. RED guard — DEBUG-only LULL_REDUCE_MOTION hook, Release isolation & chatDots identifier placement

    func testReduceMotionHookExistsInDebugOnlyAndIsolatesChatDotsIdentifier() throws {
        let streamViewsURL = Self.iosSourceURL("Lull/Chat/ChatStreamViews.swift")
        let uiTestsURL = Self.iosSourceURL("LullUITests/ChatStreamUITests.swift")
        try XCTSkipUnless(
            FileManager.default.fileExists(atPath: streamViewsURL.path) &&
                FileManager.default.fileExists(atPath: uiTestsURL.path),
            "source tree not available on this runner"
        )

        let streamViewsSrc = try String(contentsOf: streamViewsURL, encoding: .utf8)
        let uiTestsSrc = try String(contentsOf: uiTestsURL, encoding: .utf8)

        let thinkingDotsSrc = try XCTUnwrap(
            Self.slice(of: streamViewsSrc, from: "struct ThinkingDots: View", to: "struct StreamingBubble: View"),
            "ThinkingDots declaration must exist in ChatStreamViews.swift"
        )
        let streamingBubbleSrc = try XCTUnwrap(
            Self.slice(of: streamViewsSrc, from: "struct StreamingBubble: View", to: "struct ChatStreamingSlot: View"),
            "StreamingBubble declaration must exist in ChatStreamViews.swift"
        )

        XCTAssertTrue(
            thinkingDotsSrc.contains("static func resolveReduceMotion("),
            "ThinkingDots must define a pure resolveReduceMotion helper for the DEBUG-only LULL_REDUCE_MOTION hook (LUL-172)"
        )
        let resolveBlock = try XCTUnwrap(
            Self.slice(of: thinkingDotsSrc, from: "static func resolveReduceMotion(", to: "var body: some View"),
            "ThinkingDots.resolveReduceMotion must sit above body"
        )
        XCTAssertTrue(resolveBlock.contains("#if DEBUG"), "resolveReduceMotion must gate the env hook strictly under #if DEBUG")
        XCTAssertTrue(resolveBlock.contains(#""LULL_REDUCE_MOTION""#), "resolveReduceMotion must read LULL_REDUCE_MOTION under #if DEBUG")
        XCTAssertTrue(resolveBlock.contains("#else"), "resolveReduceMotion must have an explicit #else Release branch")
        let releaseBranch = try XCTUnwrap(
            Self.slice(of: resolveBlock, from: "#else", to: "#endif"),
            "resolveReduceMotion must close its #else Release branch with #endif"
        )
        XCTAssertTrue(releaseBranch.contains("return system"), "Release branch must return system accessibilityReduceMotion unchanged")
        XCTAssertFalse(releaseBranch.contains("LULL_REDUCE_MOTION"), "Release branch must never read LULL_REDUCE_MOTION")
        XCTAssertFalse(releaseBranch.contains("ProcessInfo"), "Release branch must perform zero ProcessInfo environment lookups")

        XCTAssertTrue(
            thinkingDotsSrc.contains("Self.resolveReduceMotion(system: reduceMotion"),
            "ThinkingDots.body must resolve Reduce Motion through Self.resolveReduceMotion(system: reduceMotion...)"
        )
        XCTAssertTrue(
            thinkingDotsSrc.contains("if reduceMotionActive"),
            "ThinkingDots.body must branch on reduceMotionActive"
        )
        XCTAssertFalse(
            thinkingDotsSrc.contains("if reduceMotion {"),
            "ThinkingDots.body must not bypass resolveReduceMotion with raw `if reduceMotion`"
        )

        // Prove-on-revert guarantee: `chatDots` must live inside the rendered dots view, never on the outer
        // `ThinkingDots()` container in `StreamingBubble`, so replacing the reduce-motion branch with `EmptyView()`
        // removes `chatDots` and reliably fails `testReduceMotionKeepsTheDotsStillButShown`.
        XCTAssertTrue(
            thinkingDotsSrc.contains(#".accessibilityIdentifier("chatDots")"#),
            "ThinkingDots must attach .accessibilityIdentifier(\"chatDots\") inside its rendered dots view"
        )
        XCTAssertFalse(
            streamingBubbleSrc.contains(#".accessibilityIdentifier("chatDots")"#),
            "StreamingBubble must not attach .accessibilityIdentifier(\"chatDots\") on the outer ThinkingDots() container"
        )

        // LUL-162 & LUL-189 invariants remain intact.
        XCTAssertFalse(streamViewsSrc.contains("AnyView("), "ChatStreamViews.swift must not add AnyView type erasure")
        XCTAssertTrue(streamViewsSrc.contains("StreamingReplyBubble("), "StreamingBubble must preserve LUL-162 StreamingReplyBubble")
        XCTAssertTrue(streamViewsSrc.contains("FollowKey"), "ChatStreamScrollObserver must preserve LUL-162 FollowKey")
        XCTAssertTrue(
            streamViewsSrc.contains(#".accessibilityLabel("Lull is replying")"#),
            "StreamingBubble must preserve its single VoiceOver label"
        )

        let reduceMotionTestSrc = try XCTUnwrap(
            Self.slice(of: uiTestsSrc, from: "func testReduceMotionKeepsTheDotsStillButShown()", to: "// MARK: Following a long reply"),
            "ChatStreamUITests.testReduceMotionKeepsTheDotsStillButShown must exist"
        )
        XCTAssertTrue(
            reduceMotionTestSrc.contains(#""LULL_REDUCE_MOTION": "1""#),
            "testReduceMotionKeepsTheDotsStillButShown must pass LULL_REDUCE_MOTION=1 in launchEnvironment"
        )
        XCTAssertTrue(
            reduceMotionTestSrc.contains(#"el(app, "chatDots")"#),
            "testReduceMotionKeepsTheDotsStillButShown must assert on chatDots"
        )
        XCTAssertTrue(
            reduceMotionTestSrc.contains(#"el(app, "chatReplyWaiting")"#),
            "testReduceMotionKeepsTheDotsStillButShown must assert on chatReplyWaiting"
        )
    }

    // MARK: 2. LUL-189 type-depth & no-AnyView guard

    func testThinkingDotsAndChatViewBodyDepthStayUnderCeiling() {
        let dotsReflected = String(reflecting: ThinkingDots.Body.self)
        XCTAssertFalse(dotsReflected.contains("AnyView"), "ThinkingDots.Body must not contain AnyView")

        let chatReflected = String(reflecting: ChatView.Body.self)
        let depth = Self.genericNestingDepth(chatReflected)
        let bytes = chatReflected.utf8.count
        XCTAssertLessThanOrEqual(depth, Self.maxChatViewBodyDepth, "ChatView.Body depth (\(depth)) exceeds ceiling (\(Self.maxChatViewBodyDepth))")
        XCTAssertLessThanOrEqual(bytes, Self.maxChatViewBodyBytes, "ChatView.Body reflected bytes (\(bytes)) exceeds ceiling (\(Self.maxChatViewBodyBytes))")
        XCTAssertFalse(chatReflected.contains("AnyView"), "ChatView.Body must not contain AnyView")
    }

    // MARK: 3. Env-gated P&D visual review snapshots (LULL_LUL172_SHOTS)

    func testRenderLul172ThinkingDotsSnapshots() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let dirPath = env["LULL_LUL172_SHOTS"], !dirPath.isEmpty else {
            throw XCTSkip("LULL_LUL172_SHOTS not set")
        }
        let dirURL = URL(fileURLWithPath: dirPath, isDirectory: true)
        try FileManager.default.createDirectory(at: dirURL, withIntermediateDirectories: true)

        let savedTint = TintState.shared.current
        TintState.shared.set(.asleep, animated: false)
        defer { TintState.shared.set(savedTint, animated: false) }

        let cardSize = CGSize(width: 260, height: 120)

        let defaultPNG = try await renderPNG(
            SnapshotCard(caption: "Default (animated)", dots: ThinkingDots()),
            size: cardSize
        )
        XCTAssertGreaterThan(defaultPNG.count, 1_000, "1-thinking-dots-default.png must be non-empty")
        try defaultPNG.write(to: dirURL.appendingPathComponent("1-thinking-dots-default.png"))

        let reduceMotionPNG = try await renderPNG(
            SnapshotCard(caption: "Reduce Motion (still)", dots: ThinkingDots()),
            size: cardSize
        )
        XCTAssertGreaterThan(reduceMotionPNG.count, 1_000, "2-thinking-dots-reduce-motion.png must be non-empty")
        try reduceMotionPNG.write(to: dirURL.appendingPathComponent("2-thinking-dots-reduce-motion.png"))
    }
}
