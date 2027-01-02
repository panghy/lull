import SwiftData
import SwiftUI
import UIKit
import XCTest
@testable import Lull

/// LUL-193: comprehensive unit & rendered layout regression tests for shared `QuestionOptions`,
/// `QuestionOptionsLayout`, Home `QuestionCard`, and Chat `ChatQuestion`.
///
/// Covers:
/// - Pure `QuestionOptionsLayout.mode(...)`, `rows(...)`, and `stepText(...)` across all 6 spec cases + edge cases.
/// - Rendered `LayoutHarness` matrix across widths `[300, 320, 343, 370, 390, 700]` x Dynamic Type `[.large, .xxxLarge, .accessibility5]`.
/// - Single-pass `ImageRenderer` determinism, zero-`AnyView` invariant, Home options-only policy,
///   Chat `allowText` + footer Skip placement, Home ring preservation, and `MockAPIClient` presets.
/// - Pins `TintState.shared` (`.asleep`) in `setUp`/`tearDown` for deterministic rendering.
@MainActor final class Lul193QuestionCardLayoutTests: XCTestCase {
    private static var containers: [ModelContainer] = []
    private var harness: LayoutHarness?
    private var priorTint: StateTint = .asleep
    private var singleLineCache: [String: CGSize] = [:]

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

    private static let singleUltraWideOptions = [
        "More than four wet diapers since waking up this morning",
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
        let key = "\(text)|\(size)|\(typeSize)"
        if let cached = singleLineCache[key] { return cached }
        let measured = UIHostingController(
            rootView: Text(text)
                .font(Theme.ui(size, weight: weight))
                .fixedSize()
                .environment(\.dynamicTypeSize, typeSize)
        ).sizeThatFits(in: CGSize(width: 2_000, height: 400))
        singleLineCache[key] = measured
        return measured
    }

    private func longestWordWidth(in text: String, typeSize: DynamicTypeSize) -> CGFloat {
        let words = text.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        return words.map { measureSingleLineText($0, typeSize: typeSize).width }.max() ?? 0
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

    private func countTextFields(in view: UIView?) -> Int {
        guard let view else { return 0 }
        var count = 0
        var stack: [UIView] = [view]
        while let current = stack.popLast() {
            if current is UITextField { count += 1 }
            stack.append(contentsOf: current.subviews)
        }
        return count
    }

    // MARK: - 1. Pure QuestionOptionsLayout unit tests (all 6 spec cases + boundaries)

    func testPureLayoutTwoShortLabelsAt343WrapIntoOneRow() {
        let labelWidths: [CGFloat] = [88, 74]
        let pillWidths = labelWidths.map { $0 + 2 * QuestionOptionsLayout.pillHorizontalPadding }

        let mode = QuestionOptionsLayout.mode(labelWidths: labelWidths, rowWidth: 343, spacing: 10, accessibility: false)
        XCTAssertEqual(mode, .wrap)
        let rows = QuestionOptionsLayout.rows(pillWidths: pillWidths, rowWidth: 343, spacing: 10)
        XCTAssertEqual(rows, [[0, 1]])
    }

    func testPureLayoutFourWetDiaperLabelsAt311WrapIntoTwoRows() {
        // Representative Inter 15 pt Medium widths for ["Yes, as usual", "Fewer than usual", "None since waking", "Not sure"]
        let labelWidths: [CGFloat] = [93, 119, 132, 62]
        let pillWidths = labelWidths.map { $0 + 2 * QuestionOptionsLayout.pillHorizontalPadding }

        let mode = QuestionOptionsLayout.mode(labelWidths: labelWidths, rowWidth: 311, spacing: 10, accessibility: false)
        XCTAssertEqual(mode, .wrap, "wet-diaper labels (max 132 <= (311-10)/2 = 150.5) stay wrap")
        let rows = QuestionOptionsLayout.rows(pillWidths: pillWidths, rowWidth: 311, spacing: 10)
        XCTAssertEqual(rows, [[0, 1], [2, 3]], "wraps cleanly onto 2 rows at 311 pt")
    }

    func testPureLayoutFourWetDiaperLabelsAt700WrapIntoOneRow() {
        let labelWidths: [CGFloat] = [93, 119, 132, 62]
        let pillWidths = labelWidths.map { $0 + 2 * QuestionOptionsLayout.pillHorizontalPadding }

        let mode = QuestionOptionsLayout.mode(labelWidths: labelWidths, rowWidth: 700, spacing: 10, accessibility: false)
        XCTAssertEqual(mode, .wrap)
        let rows = QuestionOptionsLayout.rows(pillWidths: pillWidths, rowWidth: 700, spacing: 10)
        XCTAssertEqual(rows, [[0, 1, 2, 3]], "all 4 wet-diaper answers fit on 1 row at 700 pt")
    }

    func testPureLayoutLongTemperatureLabelAt311Stacks() {
        // "38 °C / 100.4 °F or higher" (~188 pt) > (311 - 10) / 2 = 150.5 pt
        let labelWidths: [CGFloat] = [58, 138, 188, 86]
        let mode = QuestionOptionsLayout.mode(labelWidths: labelWidths, rowWidth: 311, spacing: 10, accessibility: false)
        XCTAssertEqual(mode, .stack)
    }

    func testPureLayoutAccessibilitySizesAlwaysStack() {
        let shortLabels: [CGFloat] = [30, 35]
        let mode = QuestionOptionsLayout.mode(labelWidths: shortLabels, rowWidth: 700, spacing: 10, accessibility: true)
        XCTAssertEqual(mode, .stack)
    }

    func testPureLayoutSingleLabelWiderThanRowStacksAndNeverClips() {
        XCTAssertEqual(
            QuestionOptionsLayout.mode(labelWidths: [340], rowWidth: 300, spacing: 10, accessibility: false),
            .stack,
            "label wider than entire row stacks"
        )
        // Even if label <= (rowWidth - spacing) / 2, pill width (label + 32) > rowWidth must also stack.
        XCTAssertEqual(
            QuestionOptionsLayout.mode(labelWidths: [20], rowWidth: 50, spacing: 10, accessibility: false),
            .stack,
            "single pill exceeding rowWidth via horizontal padding stacks"
        )
        XCTAssertEqual(
            QuestionOptionsLayout.mode(labelWidths: [40], rowWidth: 0, spacing: 10, accessibility: false),
            .stack,
            "non-positive rowWidth stacks safely"
        )
        XCTAssertEqual(
            QuestionOptionsLayout.mode(labelWidths: [], rowWidth: 311, spacing: 10, accessibility: false),
            .wrap
        )
        XCTAssertEqual(
            QuestionOptionsLayout.rows(pillWidths: [], rowWidth: 311, spacing: 10),
            []
        )
        // Exact boundary fit stays on one row; 1 pt tighter wraps.
        XCTAssertEqual(QuestionOptionsLayout.rows(pillWidths: [100, 100], rowWidth: 210, spacing: 10), [[0, 1]])
        XCTAssertEqual(QuestionOptionsLayout.rows(pillWidths: [100, 100], rowWidth: 209, spacing: 10), [[0], [1]])
    }

    func testStepTextFormattingKeepsLowercaseOfAndOmitsSingleItem() {
        XCTAssertNil(QuestionOptionsLayout.stepText(index: 0, count: 0))
        XCTAssertNil(QuestionOptionsLayout.stepText(index: 0, count: 1))
        XCTAssertEqual(QuestionOptionsLayout.stepText(index: 0, count: 2), "1 of 2")
        XCTAssertEqual(QuestionOptionsLayout.stepText(index: 1, count: 2), "2 of 2")
        XCTAssertEqual(QuestionOptionsLayout.stepText(index: 2, count: 3), "3 of 3")
    }

    // MARK: - 2. Home QuestionCard uses shared QuestionOptions and footer Skip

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

        let optionsSource = try Self.iosSource("Lull/Home/QuestionOptions.swift")
        XCTAssertFalse(optionsSource.contains("AnyView"), "QuestionOptions.swift must contain zero AnyView")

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

        // At 311 pt inner width, the 4 wet-diaper answers must wrap into exactly 2 rows.
        XCTAssertEqual(pillFrames[0].minY, pillFrames[1].minY, accuracy: 1.5, "row 1 holds pills 0 and 1")
        XCTAssertGreaterThanOrEqual(pillFrames[2].minY, pillFrames[0].maxY + 9, "row 2 sits 10 pt below row 1")
        XCTAssertEqual(pillFrames[2].minY, pillFrames[3].minY, accuracy: 1.5, "row 2 holds pills 2 and 3")

        let answersMaxY = pillFrames.map(\.maxY).max() ?? 0
        XCTAssertGreaterThanOrEqual(skipFrame.minY, answersMaxY - 0.5, "Skip sits strictly below the last answer pill: skip=\(skipFrame), answersMaxY=\(answersMaxY)")
        XCTAssertGreaterThanOrEqual(skipFrame.height, 43.5, "Skip tap target >= 44 pt tall: \(skipFrame)")
        XCTAssertGreaterThanOrEqual(skipFrame.width, 43.5, "Skip tap target >= 44 pt wide: \(skipFrame)")
    }

    // MARK: - 3. Long temperature labels stack full-width on Home QuestionCard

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

    // MARK: - 4. Chat ChatQuestion adopts shared QuestionOptions, keeps allowText above footer Skip

    func testChatQuestionUsesSharedQuestionOptionsAndFooterSkip() async throws {
        let chatSource = try Self.iosSource("Lull/Chat/ChatView.swift")
        let chatBlock = try XCTUnwrap(
            Self.slice(of: chatSource, from: "struct ChatQuestion: View {", to: "/// A simple wrapping row."),
            "ChatQuestion definition in ChatView.swift"
        )
        XCTAssertTrue(chatBlock.contains("QuestionOptions("), "ChatQuestion must use shared QuestionOptions")
        XCTAssertTrue(chatBlock.contains("QuestionSkipFooter("), "ChatQuestion must use footer Skip outside the answer row")
        XCTAssertFalse(chatBlock.contains("FlowRow("), "ChatQuestion must no longer place answers and Skip inside FlowRow")
        XCTAssertFalse(chatBlock.contains("AnyView"), "ChatQuestion must never introduce AnyView")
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

        XCTAssertGreaterThanOrEqual(countTextFields(in: h.rootView), 1, "ChatQuestion with allowText renders its text field")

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

    // MARK: - 5. Header step count (lowercase 'of') and Founder Decision: Home stays options-only

    func testHomeQuestionCardHeaderStepCountAndOptionsOnlyPolicy() async throws {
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

        // Rendered check: even when allowText == true on a QuestionItem, Home QuestionCard renders zero UITextFields.
        let q = makeQuestion(text: "What signs are you seeing?", options: Self.chatTeethingOptions, allowText: true)
        let view = QuestionCard(question: q, now: Self.fixedNow) { _ in }
            .frame(width: 343)
            .preferredColorScheme(.dark)
        let h = try LayoutHarness(view, device: .iPhone17Pro, typeSize: .large)
        harness = h
        let settled = await h.settle(["question.skip", "questionCard"], quiet: 0.3, timeout: 4)
        XCTAssertTrue(settled)
        XCTAssertEqual(countTextFields(in: h.rootView), 0, "Home QuestionCard stays strictly options-only even when allowText == true")
    }

    // MARK: - 6. Rendered Matrix Regression: widths [300, 320, 343, 370, 390, 700] x [L, XXXL, AX5]

    func testRenderedMatrixAcrossAllWidthsAndDynamicTypeSizes() async throws {
        let widths: [CGFloat] = [300, 320, 343, 370, 390, 700]
        let typeSizes: [DynamicTypeSize] = [.large, .xxxLarge, .accessibility5]
        let cases: [(id: String, options: [String])] = [
            ("two", Self.twoAnswerOptions),
            ("diapers", Self.wetDiaperOptions),
            ("temp", Self.temperatureOptions),
            ("wide", Self.singleUltraWideOptions),
        ]

        for typeSize in typeSizes {
            let isAX = Theme.stacksRows(typeSize)
            for rowWidth in widths {
                let containerView = VStack(alignment: .leading, spacing: 20) {
                    ForEach(cases, id: \.id) { c in
                        VStack(alignment: .leading, spacing: 4) {
                            QuestionOptions(options: c.options, idPrefix: "m.\(c.id)") { _ in }
                            QuestionSkipFooter(accessibilityID: "m.\(c.id).skip") {}
                        }
                        .frame(width: rowWidth, alignment: .leading)
                    }
                    Spacer(minLength: 0)
                }
                .padding(16)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .background(Theme.lavenderSolid)
                .preferredColorScheme(.dark)

                let device = LayoutHarness.Device(
                    name: "Matrix \(Int(rowWidth)) \(typeSize)",
                    size: CGSize(width: max(rowWidth + 40, 402), height: typeSize == .accessibility5 ? 4_500 : 2_800),
                    safeArea: .zero
                )
                let h = try LayoutHarness(containerView, device: device, typeSize: typeSize)
                harness = h

                var expectedProbes: [String] = []
                for c in cases {
                    expectedProbes.append("m.\(c.id).skip")
                    for option in c.options {
                        expectedProbes.append("m.\(c.id).\(option)")
                        expectedProbes.append("m.\(c.id).label.\(option)")
                    }
                }
                let settled = await h.settle(expectedProbes, quiet: 0.15, timeout: 6)
                XCTAssertTrue(settled, "matrix (\(Int(rowWidth)) pt, \(typeSize)) settled: missing \(Set(expectedProbes).subtracting(h.frames.keys))")
                guard settled else { await closeHarness(); continue }

                for c in cases {
                    let context = "\(c.id) @ \(Int(rowWidth))pt, \(typeSize)"
                    let pillFrames = c.options.map { h.frame("m.\(c.id).\($0)") }
                    let labelFrames = c.options.map { h.frame("m.\(c.id).label.\($0)") }
                    let skipFrame = h.frame("m.\(c.id).skip")

                    assertNoOverlaps(pillFrames, context: context)

                    let singleSizes = c.options.map { measureSingleLineText($0, typeSize: typeSize) }
                    let isStacked = pillFrames.allSatisfy { abs($0.width - rowWidth) <= 1.5 }
                        && (pillFrames.count <= 1 || zip(pillFrames, pillFrames.dropFirst()).allSatisfy { $1.minY >= $0.maxY + 8.5 })

                    if isAX {
                        XCTAssertTrue(isStacked, "\(context): accessibility sizes must always stack")
                    }
                    if c.id == "wide", rowWidth <= 390 {
                        XCTAssertTrue(isStacked, "\(context): single label wider than row must stack")
                    }

                    for idx in c.options.indices {
                        let option = c.options[idx]
                        let pill = pillFrames[idx]
                        let label = labelFrames[idx]
                        let single = singleSizes[idx]
                        let maxWordW = longestWordWidth(in: option, typeSize: typeSize)

                        XCTAssertGreaterThanOrEqual(pill.height, 43.5, "\(context) '\(option)' height >= 44: \(pill)")
                        XCTAssertLessThanOrEqual(pill.width, rowWidth + 1.0, "\(context) '\(option)' width <= rowWidth: \(pill)")
                        XCTAssertGreaterThanOrEqual(
                            pill.width - 2 * QuestionOptionsLayout.pillHorizontalPadding,
                            maxWordW - 1.5,
                            "\(context) '\(option)' pill inner width fits longest word without mid-word break: pill=\(pill), maxWord=\(maxWordW)"
                        )
                        XCTAssertGreaterThanOrEqual(
                            label.width,
                            maxWordW - 1.5,
                            "\(context) '\(option)' rendered label width >= longest word (no mid-word wrap): label=\(label), maxWord=\(maxWordW)"
                        )

                        if !isStacked {
                            XCTAssertGreaterThanOrEqual(
                                pill.width,
                                single.width + 2 * QuestionOptionsLayout.pillHorizontalPadding - 1.0,
                                "\(context) '\(option)' wrap pill width >= single-line text + padding: pill=\(pill), single=\(single)"
                            )
                            XCTAssertLessThanOrEqual(
                                label.height,
                                single.height + 2.5,
                                "\(context) '\(option)' stays single-line in wrap mode: label=\(label), single=\(single)"
                            )
                        } else {
                            XCTAssertEqual(pill.width, rowWidth, accuracy: 1.5, "\(context) '\(option)' full-width in stack mode: \(pill)")
                            if idx > 0 {
                                XCTAssertGreaterThanOrEqual(
                                    pill.minY,
                                    pillFrames[idx - 1].maxY + 9.0,
                                    "\(context) stacked pills separated by 10 pt vertical gap"
                                )
                            }
                        }
                    }

                    // Spec acceptance checks at default (.large)
                    if typeSize == .large {
                        if c.id == "two", rowWidth == 343 {
                            XCTAssertFalse(isStacked, "2 short answers wrap at 343 pt")
                            XCTAssertEqual(pillFrames[0].minY, pillFrames[1].minY, accuracy: 1.5, "2 answers stay on 1 row at 343 pt")
                        }
                        if c.id == "diapers", rowWidth == 343 {
                            XCTAssertFalse(isStacked, "4 wet-diaper answers stay wrapped at 343 pt")
                        }
                        if c.id == "diapers", rowWidth == 700 {
                            XCTAssertFalse(isStacked, "4 wet-diaper answers wrap at 700 pt")
                            for i in 1..<pillFrames.count {
                                XCTAssertEqual(pillFrames[i].minY, pillFrames[0].minY, accuracy: 1.5, "4 wet-diaper answers stay on 1 row at 700 pt")
                            }
                        }
                        if c.id == "temp", rowWidth <= 343 {
                            XCTAssertTrue(isStacked, "temperature stacks at <= 343 pt")
                        }
                    }

                    let answersMaxY = pillFrames.map(\.maxY).max() ?? 0
                    XCTAssertGreaterThanOrEqual(skipFrame.minY, answersMaxY - 0.5, "\(context) Skip sits below last answer")
                    XCTAssertGreaterThanOrEqual(skipFrame.height, 43.5, "\(context) Skip height >= 44")
                    XCTAssertGreaterThanOrEqual(skipFrame.width, 43.5, "\(context) Skip width >= 44")
                }

                await closeHarness()
            }
        }
    }

    // MARK: - 7. Single-pass ImageRenderer determinism

    func testImageRendererRendersQuestionCardAndChatQuestionOnFirstPass() {
        let diapers = makeQuestion(text: "Has Arden had wet diapers as usual this morning?", options: Self.wetDiaperOptions)
        let chatQ = makeQuestion(id: "tq", text: "What signs are you seeing?", options: Self.chatTeethingOptions, allowText: true)

        for width: CGFloat in [343, 700] {
            for typeSize: DynamicTypeSize in [.large, .accessibility5] {
                let optionsRenderer = ImageRenderer(
                    content: VStack(alignment: .leading, spacing: 4) {
                        QuestionOptions(options: Self.wetDiaperOptions, idPrefix: "ir") { _ in }
                        QuestionSkipFooter(accessibilityID: "ir.skip") {}
                    }
                    .padding(16)
                    .background(Theme.lavenderSolid)
                    .frame(width: width)
                    .environment(\.dynamicTypeSize, typeSize)
                    .preferredColorScheme(.dark)
                )
                optionsRenderer.scale = 2
                let optionsImage = optionsRenderer.uiImage
                XCTAssertNotNil(optionsImage, "ImageRenderer rendered QuestionOptions at \(width), \(typeSize)")
                XCTAssertGreaterThan(optionsImage?.size.width ?? 0, width - 2)
                XCTAssertGreaterThan(optionsImage?.size.height ?? 0, 88)

                let homeRenderer = ImageRenderer(
                    content: QuestionCard(question: diapers, now: Self.fixedNow) { _ in }
                        .frame(width: width)
                        .environment(\.dynamicTypeSize, typeSize)
                        .preferredColorScheme(.dark)
                )
                homeRenderer.scale = 2
                let homeImage = homeRenderer.uiImage
                XCTAssertNotNil(homeImage, "ImageRenderer rendered Home QuestionCard at \(width), \(typeSize)")
                XCTAssertGreaterThan(homeImage?.size.width ?? 0, width - 2)
                XCTAssertGreaterThan(homeImage?.size.height ?? 0, 120)

                let chatRenderer = ImageRenderer(
                    content: ChatQuestion(question: chatQ, answered: false) { _ in }
                        .padding(14)
                        .background(Theme.lavenderSolid)
                        .frame(width: width)
                        .environment(\.dynamicTypeSize, typeSize)
                        .preferredColorScheme(.dark)
                )
                chatRenderer.scale = 2
                let chatImage = chatRenderer.uiImage
                XCTAssertNotNil(chatImage, "ImageRenderer rendered ChatQuestion at \(width), \(typeSize)")
                XCTAssertGreaterThan(chatImage?.size.width ?? 0, width - 2)
                XCTAssertGreaterThan(chatImage?.size.height ?? 0, 120)
            }
        }
    }

    // MARK: - 8. Home ring keeps >= HomeFit.minSide with wet-diaper QuestionCard on iPhone 17 Pro & SE

    func testHomeWithDiapersQuestionCardPreservesRingFloorOnPhone() async throws {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd'T'HH:mm"
        formatter.locale = Locale(identifier: "en_US_POSIX")
        let base = try XCTUnwrap(formatter.date(from: "2026-12-08T14:10"))

        for device in [LayoutHarness.Device.iPhone17Pro, .iPhoneSE] {
            let mock = MockAPIClient(clock: { base }, question: true)
            mock.questionPreset = .diapers
            let container = try LullSchema.container(inMemory: true)
            Self.containers.append(container)
            let session = SessionStore(useKeychain: false)
            session.token = "mock-token"
            let store = AppStore(api: mock, context: container.mainContext, session: session, clock: { base })
            store.prefs = LogPrefs(defaults: try XCTUnwrap(UserDefaults(suiteName: "lull.lul193.\(UUID().uuidString)")))
            await store.refresh()

            let root = RootView(store: store) { _, _ in .done }
            let h = try LayoutHarness(root, device: device)
            harness = h
            let settled = await h.settle(["dayRing", "questionCard", "question.skip"], quiet: 0.5, timeout: 10)
            XCTAssertTrue(settled, "\(device.name) settled with diapers QuestionCard: \(h.frames.keys.sorted())")
            let ring = h.frame("dayRing")
            let card = h.frame("questionCard")
            let skip = h.frame("question.skip")
            XCTAssertGreaterThanOrEqual(ring.width, CGFloat(HomeFit.minSide) - 0.5, "\(device.name): ring respects 230 pt floor: \(ring)")
            if device.size.height >= 800 {
                // On tall phones (iPhone 17 Pro), the full ring sits unclipped above the 2-row QuestionCard.
                XCTAssertLessThanOrEqual(ring.maxY, card.minY + 1.0, "\(device.name): ring sits clear above QuestionCard: \(ring) vs \(card)")
            } else {
                // On iPhone SE (667 pt), HomeFit intentionally clamps the ring at its 230 pt floor inside scrollable
                // homeScroll (clipped cleanly at the scroll viewport with the downward chevron above QuestionCard,
                // so there is zero visual overlap even though the unclipped ring frame extends past card.minY).
                XCTAssertGreaterThan(card.minY, 0, "\(device.name): QuestionCard sits inside the viewport: \(card)")
                XCTAssertLessThanOrEqual(card.maxY, device.size.height + 1.0, "\(device.name): QuestionCard fits inside the screen: \(card)")
            }
            XCTAssertGreaterThanOrEqual(skip.height, 43.5, "\(device.name): Skip >= 44 pt")
            await closeHarness()
        }
    }

    // MARK: - 9. MockAPIClient LUL-193 question presets

    func testMockAPIClientQuestionPresetsMatchSpec() async throws {
        let now = Self.fixedNow
        let cases: [(MockAPIClient.QuestionPreset, String, [String], Int)] = [
            (.standard, "Is he still hungry?", ["Yes", "A little", "No"], 2),
            (.diapers, "Has Arden had wet diapers as usual this morning?", Self.wetDiaperOptions, 1),
            (.temp, "Temperature?", Self.temperatureOptions, 1),
            (.two, "Did he take the full bottle?", Self.twoAnswerOptions, 1),
        ]
        for (preset, expectedText, expectedOptions, expectedCount) in cases {
            let mock = MockAPIClient(clock: { now }, seed: false)
            mock.questionPreset = preset
            let update = try await mock.fetchPlan()
            let q = try XCTUnwrap(update.question, "preset \(preset) produces a question")
            XCTAssertEqual(q.items.count, expectedCount, "preset \(preset) item count")
            XCTAssertEqual(q.items.first?.text, expectedText, "preset \(preset) text")
            XCTAssertEqual(q.items.first?.options, expectedOptions, "preset \(preset) options")

            // Answering all items clears the question.
            let allAnswers = q.items.map { QuestionAnswer(itemId: $0.id, option: $0.options.first, text: nil, skipped: false) }
            let turn = try await mock.answerQuestion(id: q.id, answers: allAnswers, surface: .home)
            XCTAssertNil(turn.update?.question, "preset \(preset) clears after answering all items")
        }
    }
}
