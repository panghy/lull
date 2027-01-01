import SwiftUI

/// Three dots that rise and fall one after the other, the reply is on its way. With Reduce Motion they hold still.
struct ThinkingDots: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    #if DEBUG
    private let environmentOverride: [String: String]?

    init(environment: [String: String]? = nil) {
        self.environmentOverride = environment
    }
    #else
    init() {}
    #endif

    /// Resolves whether Reduce Motion is active for the thinking dots.
    /// In DEBUG builds, `LULL_REDUCE_MOTION=1` overrides the read-only SwiftUI environment value
    /// so UI tests on iOS 27 simulators exercise the still-dots branch (LUL-172).
    nonisolated static func resolveReduceMotion(
        system: Bool,
        environment: [String: String]? = nil
    ) -> Bool {
        #if DEBUG
        if system { return true }
        let env = environment ?? ProcessInfo.processInfo.environment
        return env["LULL_REDUCE_MOTION"] == "1"
        #else
        return system
        #endif
    }

    var body: some View {
        #if DEBUG
        let reduceMotionActive = Self.resolveReduceMotion(system: reduceMotion, environment: environmentOverride)
        #else
        let reduceMotionActive = Self.resolveReduceMotion(system: reduceMotion)
        #endif
        if reduceMotionActive {
            dots(at: nil)
        } else {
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
        .accessibilityIdentifier("chatDots")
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
                    ThinkingDots().onAppear { ChatTrace.shared.note("dots") }
                    if let a = state.activity { Text(a).font(Theme.ui(12)).foregroundStyle(Theme.textDim) }
                }
                .padding(.horizontal, 14).padding(.vertical, 11)
                .background(ChatView.bubble(mine: false).fill(Theme.card))
                .overlay(ChatView.bubble(mine: false).stroke(Theme.line))
            } else {
                // the words a paragraph at a time: completed paragraphs stay immutable while only the trailing slice updates (LUL-162)
                StreamingReplyBubble(text: state.text).onAppear { ChatTrace.shared.note("words") }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading).padding(.trailing, 56)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Lull is replying")
        .accessibilityValue(state.text)
        .accessibilityIdentifier(state.text.isEmpty ? "chatReplyWaiting" : "chatReplyStreaming")
    }
}

/// Reads `store.shownReply` (`store.chatStream`) inside its own body so each incoming streaming token
/// invalidates only the streaming bubble, never `ChatView` or the saved history rows (LUL-95).
struct ChatStreamingSlot: View {
    let store: AppStore

    static func observedReply(in store: AppStore) -> ChatStreamState? { store.shownReply }

    var body: some View {
        if let shown = Self.observedReply(in: store) {
            StreamingBubble(state: shown)
        }
    }
}

/// Observes `store.chatStream` in an isolated zero-size view so autoscroll follows structural stream
/// transitions without making `ChatView` or `ChatScrollArea` observe `store.chatStream` or fire per token (LUL-95, LUL-162).
struct ChatStreamScrollObserver: View {
    let store: AppStore
    let onStreamChange: () -> Void

    static func observedKey(in store: AppStore) -> ChatScroll.StreamKey? {
        ChatScroll.streamKey(store.chatStream)
    }

    /// Lightweight structural key that changes only on phase/activity/reset transitions (dots <-> words),
    /// never hashing the full streaming string or triggering scroll work on plain word tokens (LUL-162).
    struct FollowKey: Equatable {
        var phase: ChatStreamState.Phase
        var activity: String?
        var hasText: Bool
    }

    static func followKey(in store: AppStore) -> FollowKey? {
        guard let s = store.chatStream else { return nil }
        return FollowKey(phase: s.phase, activity: s.activity, hasText: !s.text.isEmpty)
    }

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .onChange(of: Self.followKey(in: store)) { _, _ in
                onStreamChange()
            }
    }
}

/// The demo mode only, for UI tests: what the reply bubble showed, in order ("dots,words", or "dots,words,dots,words" after a reset).
/// A test reads it after the reply, instead of catching a phase that may last under a second on a busy machine.
@MainActor @Observable final class ChatTrace {
    static let shared = ChatTrace(enabled: ChatTrace.enabled, foldDiag: ChatTrace.foldDiag)
    /// On only when a UI test asks for it (LULL_CHAT_TRACE=1), never in release or a plain demo.
    nonisolated static let enabled: Bool = {
        #if DEBUG
        ProcessInfo.processInfo.environment["LULL_CHAT_TRACE"] == "1"
        #else
        false
        #endif
    }()
    /// The LUL-62 fold diagnosis (LULL_FOLD_DIAG=1 as well): only then are the composer's focus steps recorded (LUL-80).
    nonisolated static let foldDiag: Bool = {
        #if DEBUG
        ProcessInfo.processInfo.environment["LULL_FOLD_DIAG"] == "1"
        #else
        false
        #endif
    }()
    private let on: Bool, focusOn: Bool
    init(enabled: Bool, foldDiag: Bool) { on = enabled; focusOn = enabled && foldDiag }
    private(set) var steps: [String] = []
    func note(_ s: String) { guard on else { return }; if steps.last != s { steps.append(s) } }
    /// The composer's focus trace (LUL-62), apart from the bubble's steps (tests compare those exactly): a step with its time in
    /// seconds since launch, "focus=false@12.34". The focus steps (`mark`) only in a fold diagnosis (LULL_FOLD_DIAG=1); the LUL-60
    /// composer probe's result (`probe`) whenever the trace is on, as its test reads it every run.
    private let started = Date()
    private(set) var focusSteps: [String] = []
    func mark(_ s: String) { guard focusOn else { return }; record(s) }
    func probe(_ s: String) { guard on else { return }; record(s) }
    private func record(_ s: String) { focusSteps.append("\(s)@\(String(format: "%.2f", Date().timeIntervalSince(started)))") }
    var focusText: String { focusSteps.joined(separator: ",") }
    var text: String { steps.joined(separator: ",") }
}
