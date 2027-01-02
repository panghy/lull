import SwiftUI
import UIKit
import XCTest
@testable import Lull

/// LUL-193: regression tests for Home `QuestionCard` and Chat `ChatQuestion` answer layout,
/// wrapping/stacking behavior, footer `Skip`, step counter, and founder options-only policy.
///
/// Pins `TintState.shared` (`.asleep`) in `setUp`/`tearDown` for deterministic rendering.
@MainActor final class Lul193QuestionCardLayoutTests: XCTestCase {
    private var harness: LayoutHarness?
    private var priorTint: StateTint = .asleep

    private static let fixedNow = Date(timeIntervalSince1970: 1_796_739_000)

    private static let wetDiaperOptions = [
        "Yes, as usual",
        "Fewer than usual",
        "None since waking",
        "Not sure",
    ]

    private static let temperatureOptions = [
        "No fever",
        "Under 38 °C / 100.4 °F",
        "38 °C / 100.4 °F or higher",
        "Not checked",
    ]

    private static let twoAnswerOptions = [
        "Yes, all of it",
        "Some of it",
    ]

    private static let chatTeethingOptions = [
        "Drooling",
        "Chewing hands",
        "Waking more",
        "Not yet",
    ]

    override func setUp() async throws {
        priorTint = TintState.shared.current
        TintState.shared.set(.asleep, animated: false)
    }

    override func tearDown() async throws {
        await closeHarness()
        TintState.shared.set(priorTint, animated: false)
    }

    private func closeHarness() async {
        if let h = harness { await h.close() }
        harness = nil
    }

    // MARK: - Helpers

    private static func iosSource(_ relativePath: String) throws -> String {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent(relativePath)
        return try String(contentsOf: url, encoding: .utf8)
    }

    private static func slice(of source: String, from startMarker: String, to endMarker: String) -> String? {
        guard let startRange = source.range(of: startMarker),
              let endRange = source.range(of: endMarker, range: startRange.upperBound..<source.endIndex) else {
            return nil
        }
        return String(source[startRange.lowerBound..<endRange.lowerBound])
    }

    private func makeQuestion(id: String = "q1", text: String, options: [String], allowText: Bool = false) -> QuestionDTO {
        QuestionDTO(
            id: id,
            items: [QuestionItem(id: "\(id)-1", text: text, options: options, allowText: allowText)],
            askedAt: Self.fixedNow.addingTimeInterval(-240),
            expiresAt: Self.fixedNow.addingTimeInterval(660)
        )
    }

    private func measureSingleLineText(_ text: String, size: CGFloat = 15, weight: Font.Weight = .medium, typeSize: DynamicTypeSize = .large) -> CGSize {
        UIHostingController(
            rootView: Text(text)
                .font(Theme.ui(size, weight: weight))
                .fixedSize()
                .environment(\.dynamicTypeSize, typeSize)
        ).sizeThatFits(in: CGSize(width: 2_000, height: 400))
    }

    private func assertNoOverlaps(_ frames: [CGRect], context: String, file: StaticString = #filePath, line: UInt = #line) {
        for i in frames.indices {
            for j in (i + 1)..<frames.count {
                let inter = frames[i].intersection(frames[j])
                let overlaps = !inter.isNull && inter.width > 0.5 && inter.height > 0.5
                XCTAssertFalse(
                    overlaps,
                    "\(context): pills \(i) and \(j) overlap: \(frames[i]) vs \(frames[j])",
                    file: file,
                    line: line
                )
            }
        }
    }

    // MARK: - 1. Home QuestionCard uses shared QuestionOptions and footer Skip

    func testHomeQuestionCardUsesSharedQuestionOptionsAndFooterSkip() async throws {
        let homeSource = try Self.iosSource("Lull/Home/HomeView.swift")
        let cardBlock = try XCTUnwrap(
            Self.slice(of: homeSource, from: "struct QuestionCard: View {", to: "struct CardSwipe: UIViewRepresentable {"),
            "QuestionCard definition in HomeView.swift"
        )
        XCTAssertTrue(cardBlock.contains("QuestionOptions("), "QuestionCard must adopt shared QuestionOptions")
        XCTAssertTrue(cardBlock.contains("QuestionSkipFooter("), "QuestionCard must put Skip in its own footer row")
        XCTAssertFalse(cardBlock.contains("frame(minHeight: 40)"), "QuestionCard must not use 40 pt answer pills")
        XCTAssertFalse(cardBlock.contains("AnyView"), "QuestionCard must never introduce AnyView")

        let q = makeQuestion(
            text: "Has Arden had wet diapers as usual this morning?",
            options: Self.wetDiaperOptions
        )
        let cardWidth: CGFloat = 343
        let innerRowWidth: CGFloat = cardWidth - 32 // 16 pt padding on each side = 311 pt
        let view = VStack(spacing: 0) {
            QuestionCard(question: q, now: Self.fixedNow) { _ in }
                .frame(width: cardWidth)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Theme.bg)
        .preferredColorScheme(.dark)

        let device = LayoutHarness.Device(name: "Width 343", size: CGSize(width: 402, height: 874), safeArea: .zero)
        let h = try LayoutHarness(view, device: device, typeSize: .large)
        harness = h
        let probeIDs = Self.wetDiaperOptions.map { "question.option.\($0)" } + ["question.skip", "questionCard"]
        let settled = await h.settle(probeIDs, quiet: 0.4, timeout: 4)
        XCTAssertTrue(settled, "QuestionCard must expose layout probes for options and Skip: saw \(h.frames.keys.sorted())")
        guard settled else { return }

        let pillFrames = Self.wetDiaperOptions.map { h.frame("question.option.\($0)") }
        let skipFrame = h.frame("question.skip")
        let cardFrame = h.frame("questionCard")

        assertNoOverlaps(pillFrames, context: "wet diapers at 343 pt")

        for (option, frame) in zip(Self.wetDiaperOptions, pillFrames) {
            let textSize = measureSingleLineText(option, typeSize: .large)
            XCTAssertGreaterThanOrEqual(frame.height, 43.5, "pill '\(option)' height >= 44 pt: \(frame)")
            XCTAssertGreaterThanOrEqual(frame.width, textSize.width + 31, "pill '\(option)' never shrinks below text + 32 pt padding: \(frame) vs text \(textSize)")
            XCTAssertLessThanOrEqual(frame.width, innerRowWidth + 1, "pill '\(option)' stays within row width: \(frame)")
            XCTAssertLessThanOrEqual(frame.maxX, cardFrame.maxX - 15, "pill '\(option)' stays inside card padding: \(frame) vs card \(cardFrame)")
        }

        let answersMaxY = pillFrames.map(\.maxY).max() ?? 0
        XCTAssertGreaterThanOrEqual(skipFrame.minY, answersMaxY - 0.5, "Skip sits strictly below the last answer pill: skip=\(skipFrame), answersMaxY=\(answersMaxY)")
        XCTAssertGreaterThanOrEqual(skipFrame.height, 43.5, "Skip tap target >= 44 pt tall: \(skipFrame)")
        XCTAssertGreaterThanOrEqual(skipFrame.width, 43.5, "Skip tap target >= 44 pt wide: \(skipFrame)")
    }

    // MARK: - 2. Long temperature labels stack full-width on Home QuestionCard

    func testHomeQuestionCardTemperatureQuestionStacksFullWidthWithoutClipping() async throws {
        let q = makeQuestion(text: "Temperature?", options: Self.temperatureOptions)
        let cardWidth: CGFloat = 343
        let innerRowWidth: CGFloat = cardWidth - 32
        let view = VStack(spacing: 0) {
            QuestionCard(question: q, now: Self.fixedNow) { _ in }
                .frame(width: cardWidth)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Theme.bg)
        .preferredColorScheme(.dark)

        let device = LayoutHarness.Device(name: "Temp 343", size: CGSize(width: 402, height: 874), safeArea: .zero)
        let h = try LayoutHarness(view, device: device, typeSize: .large)
        harness = h
        let probeIDs = Self.temperatureOptions.map { "question.option.\($0)" } + ["question.skip"]
        let settled = await h.settle(probeIDs, quiet: 0.4, timeout: 4)
        XCTAssertTrue(settled, "Temperature QuestionCard probes settled: saw \(h.frames.keys.sorted())")
        guard settled else { return }

        let pillFrames = Self.temperatureOptions.map { h.frame("question.option.\($0)") }
        let skipFrame = h.frame("question.skip")

        assertNoOverlaps(pillFrames, context: "temperature stack at 343 pt")

        for (i, frame) in pillFrames.enumerated() {
            XCTAssertGreaterThanOrEqual(frame.height, 43.5, "stacked pill \(i) >= 44 pt tall: \(frame)")
            XCTAssertEqual(frame.width, innerRowWidth, accuracy: 1.5, "stacked pill \(i) fills full row width: \(frame)")
            if i > 0 {
                XCTAssertGreaterThanOrEqual(frame.minY, pillFrames[i - 1].maxY + 9, "stacked pills separated by 10 pt vertical gap: \(pillFrames[i - 1]) -> \(frame)")
            }
        }
        let lastMaxY = pillFrames.map(\.maxY).max() ?? 0
        XCTAssertGreaterThanOrEqual(skipFrame.minY, lastMaxY - 0.5, "Skip sits strictly below stacked pills")
        XCTAssertGreaterThanOrEqual(skipFrame.height, 43.5, "Skip >= 44 pt tall")
    }

    // MARK: - 3. Chat ChatQuestion adopts shared QuestionOptions, keeps allowText above footer Skip

    func testChatQuestionUsesSharedQuestionOptionsAndFooterSkip() async throws {
        let chatSource = try Self.iosSource("Lull/Chat/ChatView.swift")
        let chatBlock = try XCTUnwrap(
            Self.slice(of: chatSource, from: "struct ChatQuestion: View {", to: "/// A simple wrapping row."),
            "ChatQuestion definition in ChatView.swift"
        )
        XCTAssertTrue(chatBlock.contains("QuestionOptions("), "ChatQuestion must use shared QuestionOptions")
        XCTAssertTrue(chatBlock.contains("QuestionSkipFooter("), "ChatQuestion must use footer Skip outside the answer row")
        XCTAssertFalse(chatBlock.contains("FlowRow("), "ChatQuestion must no longer place answers and Skip inside FlowRow")
        XCTAssertTrue(chatSource.contains("struct FlowRow: Layout"), "FlowRow must remain intact for RingCards and StirDetails")

        let q = makeQuestion(
            id: "tq",
            text: "What signs are you seeing?",
            options: Self.chatTeethingOptions,
            allowText: true
        )
        let cardWidth: CGFloat = 343
        let view = VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                ChatQuestion(question: q, answered: false) { _ in }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .background(ChatView.bubble(mine: false).fill(Theme.lavenderSolid))
            .foregroundStyle(.white)
            .frame(width: cardWidth, alignment: .leading)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Theme.bg)
        .preferredColorScheme(.dark)

        let device = LayoutHarness.Device(name: "Chat 343", size: CGSize(width: 402, height: 874), safeArea: .zero)
        let h = try LayoutHarness(view, device: device, typeSize: .large)
        harness = h
        let probeIDs = Self.chatTeethingOptions.map { "chatOption.\($0)" } + ["chatQuestion.textRow", "chatQuestion.skip"]
        let settled = await h.settle(probeIDs, quiet: 0.4, timeout: 4)
        XCTAssertTrue(settled, "ChatQuestion probes settled: saw \(h.frames.keys.sorted())")
        guard settled else { return }

        let pillFrames = Self.chatTeethingOptions.map { h.frame("chatOption.\($0)") }
        let textRowFrame = h.frame("chatQuestion.textRow")
        let skipFrame = h.frame("chatQuestion.skip")

        assertNoOverlaps(pillFrames, context: "ChatQuestion teething options")
        for (option, frame) in zip(Self.chatTeethingOptions, pillFrames) {
            XCTAssertGreaterThanOrEqual(frame.height, 43.5, "Chat pill '\(option)' height >= 44 pt: \(frame)")
        }
        let answersMaxY = pillFrames.map(\.maxY).max() ?? 0
        XCTAssertGreaterThanOrEqual(textRowFrame.minY, answersMaxY - 0.5, "Chat free-text row sits below answers")
        XCTAssertGreaterThanOrEqual(skipFrame.minY, textRowFrame.maxY - 0.5, "Chat Skip footer sits strictly below free-text row")
        XCTAssertGreaterThanOrEqual(skipFrame.height, 43.5, "Chat Skip tap target >= 44 pt tall")
    }

    // MARK: - 4. Header step count (lowercase 'of') and Founder Decision: Home stays options-only

    func testHomeQuestionCardHeaderStepCountAndOptionsOnlyPolicy() throws {
        let homeSource = try Self.iosSource("Lull/Home/HomeView.swift")
        let cardBlock = try XCTUnwrap(
            Self.slice(of: homeSource, from: "struct QuestionCard: View {", to: "struct CardSwipe: UIViewRepresentable {"),
            "QuestionCard definition in HomeView.swift"
        )
        XCTAssertTrue(cardBlock.contains("QuestionOptionsLayout.stepText("), "QuestionCard header delegates multi-item step count to QuestionOptionsLayout.stepText")
        XCTAssertTrue(cardBlock.contains("accessibilityIdentifier(\"question.step\")"), "Step counter exposes question.step identifier")
        XCTAssertFalse(cardBlock.contains("TextField("), "Locked Founder Decision: Home QuestionCard stays options-only (no TextField)")
        XCTAssertTrue(cardBlock.contains(".padding(16)"), "QuestionCard uses 16 pt card padding")
        XCTAssertTrue(cardBlock.contains("cornerRadius: 20"), "QuestionCard uses 20 pt card corner radius")
    }
}
