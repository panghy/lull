import SwiftUI

/// Three dots that rise and fall one after the other, the reply is on its way. With Reduce Motion they hold still.
struct ThinkingDots: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if reduceMotion { dots(at: nil) } else {
            TimelineView(.animation) { t in dots(at: t.date.timeIntervalSinceReferenceDate) }
        }
    }

    private func dots(at time: TimeInterval?) -> some View {
        HStack(spacing: 6) {
            ForEach(0..<3, id: \.self) { i in
                let phase = time.map { (sin(($0 * 4.2) - Double(i) * 0.9) + 1) / 2 } ?? 0.6
                Circle().fill(Theme.textDim).frame(width: 8, height: 8)
                    .opacity(0.35 + 0.65 * phase).offset(y: time == nil ? 0 : -3 * phase)
            }
        }
        .frame(height: 22)
    }
}

/// The reply as it is written, on the model's side: the dots until the first words, then the text as it grows. VoiceOver does not read it
/// word by word: it says "Lull is replying" and the complete reply is announced once, when it is done.
struct StreamingBubble: View {
    let state: ChatStreamState

    var body: some View {
        Group {
            if state.text.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    ThinkingDots().accessibilityIdentifier("chatDots").onAppear { ChatTrace.shared.note("dots") }
                    if let a = state.activity { Text(a).font(Theme.ui(12)).foregroundStyle(Theme.textDim) }
                }
                .padding(.horizontal, 14).padding(.vertical, 11)
                .background(ChatView.bubble(mine: false).fill(Theme.card))
                .overlay(ChatView.bubble(mine: false).stroke(Theme.line))
            } else {
                // the words a paragraph at a time, each with its slice of the bubble
                ReplyBubble(text: state.text).onAppear { ChatTrace.shared.note("words") }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading).padding(.trailing, 56)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Lull is replying")
        .accessibilityValue(state.text)
        .accessibilityIdentifier(state.text.isEmpty ? "chatReplyWaiting" : "chatReplyStreaming")
    }
}

/// The demo mode only, for UI tests: what the reply bubble showed, in order ("dots,words", or "dots,words,dots,words" after a reset).
/// A test reads it after the reply, instead of catching a phase that may last under a second on a busy machine.
@MainActor @Observable final class ChatTrace {
    static let shared = ChatTrace()
    /// On only when a UI test asks for it (LULL_CHAT_TRACE=1), never in release or a plain demo.
    nonisolated static let enabled: Bool = {
        #if DEBUG
        ProcessInfo.processInfo.environment["LULL_CHAT_TRACE"] == "1"
        #else
        false
        #endif
    }()
    private(set) var steps: [String] = []
    func note(_ s: String) { guard Self.enabled else { return }; if steps.last != s { steps.append(s) } }
    /// The composer's focus trace (LUL-62), apart from the bubble's steps (tests compare those exactly): a step with its time in
    /// seconds since launch, "focus=false@12.34", every time.
    private let started = Date()
    private(set) var focusSteps: [String] = []
    func mark(_ s: String) { guard Self.enabled else { return }; focusSteps.append("\(s)@\(String(format: "%.2f", Date().timeIntervalSince(started)))") }
    var focusText: String { focusSteps.joined(separator: ",") }
    var text: String { steps.joined(separator: ",") }
}
