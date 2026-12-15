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
                    ThinkingDots().accessibilityIdentifier("chatDots")
                    if let a = state.activity { Text(a).font(Theme.ui(12)).foregroundStyle(Theme.textDim) }
                }
                .padding(.horizontal, 14).padding(.vertical, 11)
                .background(ChatView.bubble(mine: false).fill(Theme.card))
                .overlay(ChatView.bubble(mine: false).stroke(Theme.line))
            } else {
                // the words a paragraph at a time, each with its slice of the bubble
                ReplyBubble(text: state.text)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading).padding(.trailing, 56)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Lull is replying")
        .accessibilityValue(state.text)
        .accessibilityIdentifier(state.text.isEmpty ? "chatReplyWaiting" : "chatReplyStreaming")
    }
}
