import SwiftUI

struct ChatView: View {
    @Bindable var store: AppStore
    @Bindable private var billing = AppEnvironment.shared.billing
    @State private var showPlanPicker = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.inTab) private var inTab
    @Environment(\.layoutMode) private var mode
    @Environment(\.headerTop) private var headerTop
    @Environment(\.topRightStatusClearance) private var statusClearance
    @Environment(\.tabActive) private var tabActive
    @Environment(\.openBabySettings) private var openBabySettings
    @State private var babyToast: BabySwitcher.Toast?
    /// Questions whose last answer was given on this phone (key: question id and attempt). The card is gone then, so the text must not stay hidden if the clocks disagree.
    @State private var answeredHere: Set<String> = []
    @FocusState private var focused: Bool
    /// The keyboard's return sends; a hardware Shift+Return lets one new line through (see ChatComposer.ReturnGate).
    @State private var returnGate = ChatComposer.ReturnGate()
    /// During a send's own frame (until the frame after it, LUL-85; two seconds at most), the field takes the focus back if anything
    /// takes it, so the keyboard stays up; after that a lost focus is the person's (the hide key) and stays lost. It is a guard:
    /// measured on the iOS 26.5 simulator (Dec 2026), neither the button's tap, nor the keyboard's Send, nor the reply arriving took the
    /// focus, so the hold never acted; remove it if a device shows the same. It ends at once on a tap or scroll on the messages, when the
    /// tab goes inactive, when the page disappears or closes, and when another field (a question card's "Or type") takes the keyboard.
    /// It takes the focus back once at most, so it never fights a message's Copy menu (see ChatComposer.FocusHold). No long-press
    /// gesture ends it: one on the thread competed with the messages' own long-press and the Copy menu stopped opening (LUL-62).
    @State private var hold = ChatComposer.FocusHold()
    /// A send between its tap and its work, a frame later (see send()): no second send, and no suggestion chip, in that frame (LUL-60).
    @State private var sendGate = ChatComposer.SendGate()
    /// UI tests only (LULL_MOCK=1 and LULL_CHAT_REDRAW_MS): the page redraws this often, as it can on a busy phone (LUL-62).
    @State private var redrawTick = 0
    /// How many newest collapsed rows are currently materialized in the eager `VStack` (LUL-162).
    @State private var historyLimit = ChatHistoryWindow.initialLimit

    /// Consecutive "work" rows merge into one row with the time of the last. Receipts stay visible.
    static func collapsed(_ msgs: [ChatMessageDTO]) -> [ChatMessageDTO] {
        var out: [ChatMessageDTO] = []
        for m in msgs {
            if m.kind == "work", let last = out.last, last.kind == "work" { out[out.count - 1] = m; continue }
            if m.kind == "work", let last = out.last, last.kind == "receipt", let prev = out.dropLast().last, prev.kind == "work" {
                out.removeAll(where: { $0.id == prev.id }); out.append(m); continue
            }
            out.append(m)
        }
        return out
    }

    var body: some View {
        let _ = redrawTick
        let rows = Self.collapsed(store.chat)
        let window = ChatHistoryWindow.slice(rows, limit: historyLimit)
        let history = ChatHistoryList.make(
            store: store,
            rows: window.visible,
            answeredHere: answeredHere,
            isFree: billing.isFree,
            onUndo: { store.undo($0) },
            onAnswer: { q, a in
                answeredHere.insert("\(q.id)-\(store.answerAttempt)")
                Task { await store.answer(q, answers: a, on: .chat) }
            },
            onRetry: { id in
                resetHistoryWindow()
                Task { await store.retryChat(failureID: id) }
            }
        )
        VStack(spacing: 0) {
            header
            ChatScrollArea(
                store: store,
                history: history,
                hiddenCount: window.hiddenCount,
                scrollKey: ChatScroll.key(rows, busy: store.chatBusy),
                lastRowIsParent: rows.last?.kind == "parent",
                focused: focused,
                onTapMessages: {
                    ChatTrace.shared.mark("tap")
                    hold.end()
                    focused = false
                },
                onUserScroll: {
                    ChatTrace.shared.mark("scroll")
                    hold.end()
                },
                onLoadEarlier: {
                    historyLimit = ChatHistoryWindow.expanded(limit: historyLimit, total: rows.count)
                }
            )
            if billing.isFree {
                FreeModeChatBar(isOwner: store.isFamilyOwner, ownerName: store.familyOwnerName) {
                    showPlanPicker = true
                }
            } else {
                ChatComposerArea(
                    store: store,
                    focused: $focused,
                    returnGate: $returnGate,
                    hold: $hold,
                    sendGate: $sendGate,
                    onLocalSend: resetHistoryWindow
                )
            }
        }
        .onChange(of: store.currentEpoch) { _, _ in
            historyLimit = ChatHistoryWindow.initialLimit
        }
        .onChange(of: store.replyAnnouncement) { _, a in
            // said once, when the reply is complete
            if let a, tabActive || !inTab { AccessibilityNotification.Announcement(a.text).post() }
        }
        .onChange(of: focused) { _, f in
            ChatTrace.shared.mark("focus=\(f)")
            if !f && hold.lost(at: Date()) {
                DispatchQueue.main.async {
                    // another field (a question card's "Or type") took the keyboard: leave it there
                    if FirstResponder.current is UITextInput { hold.end(); return }
                    if hold.takeBack(at: Date()) { ChatTrace.shared.mark("takeBack"); focused = true }
                }
            }
        }
        .sheet(isPresented: $showPlanPicker) {
            PlanPickerSheet(billing: billing, isOwner: store.isFamilyOwner, ownerName: store.familyOwnerName, source: .chat, now: { store.now }, calendar: store.calendar) {
                Task { await store.refreshChat() }
            }
        }
        // UI tests read what the reply bubble showed (`ChatTrace`, LULL_CHAT_TRACE=1 only), taking no room
        .background(alignment: .topLeading) {
            if ChatTrace.enabled {
                Color.clear.frame(width: 1, height: 1).accessibilityElement().accessibilityLabel("chat trace")
                    .accessibilityValue(ChatTrace.shared.text).accessibilityIdentifier("chatTrace")
                Color.clear.frame(width: 1, height: 1).accessibilityElement().accessibilityLabel("chat focus trace")
                    .accessibilityValue(ChatTrace.shared.focusText).accessibilityIdentifier("chatFocusTrace")
            }
        }
        // UI tests only (LULL_CHAT_TRACE=1, debug builds): what the keyboard's own hide key does, which the iPhone's keyboard lacks:
        // resigns the first responder, with no tap on the thread (LUL-85, ChatComposerUITests)
        .overlay(alignment: .topLeading) {
            if ChatTrace.enabled {
                Button {
                    ChatTrace.shared.mark("test-dismiss")
                    UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                } label: { Color.clear.frame(width: 30, height: 30).contentShape(Rectangle()) }
                .buttonStyle(.plain).accessibilityLabel("Test: put the keyboard away").accessibilityIdentifier("chatTestDismissKeyboard")
            }
        }
        .background(Backdrop())
        .task { await store.refreshChat() }
        // a message started elsewhere ("Ask about this nap" on Home): in the field to edit and send, never sent by itself
        .task(id: store.chatDraft) {
            guard let d = store.chatDraft else { return }
            store.chatInput = d; store.chatDraft = nil; focused = true
        }
        // the page stays alive between visits: showing it again pulls the thread again (it may have failed, or another phone wrote)
        .onChange(of: tabActive) { _, active in
            if active { Task { await store.refreshChat() } } else { hold.end(); focused = false }
        }
        // the hold after a send ends with the page: it must not bring the keyboard back on another tab or over another sheet
        .onDisappear { hold.end() }
        // the focus trace's keyboard steps (LULL_CHAT_TRACE=1 and LULL_FOLD_DIAG=1 only; ChatTrace.mark does nothing otherwise)
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in ChatTrace.shared.mark("kb-show") }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in ChatTrace.shared.mark("kb-hide") }
        // a backup to the hold's settle (the LUL-85 fix, in send()): the keyboard is down with the field unfocused, so the person put it
        // away and any hold left ends; it arrives after the animation, too late to cancel a take-back already run. A hardware keyboard
        // attached on the iPad hides the on-screen one with the field still focused, and changes nothing
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardDidHideNotification)) { _ in
            ChatTrace.shared.mark("kb-didhide focus=\(focused)")
            hold.keyboardHid(fieldFocused: focused)
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillChangeFrameNotification)) { n in
            let h = (n.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect)?.height ?? -1
            ChatTrace.shared.mark("kb-frame=\(Int(h))")
        }
        .task {
            let env = ProcessInfo.processInfo.environment
            guard env["LULL_MOCK"] == "1", let ms = env["LULL_CHAT_REDRAW_MS"].flatMap(Int.init), ms > 0 else { return }
            while !Task.isCancelled { try? await Task.sleep(for: .milliseconds(ms)); redrawTick &+= 1 }
        }
    }

    private var chatChip: some View { BabyChip(store: store, onSwitch: { t in withAnimation { babyToast = t } }, openSettings: openBabySettings) }

    /// The baby's state ("Awake · 45 min"), on one line.
    private var statePill: some View {
        TimelineView(.periodic(from: .now, by: 30)) { _ in
            HStack(spacing: 7) {
                Circle().fill(ChatColors.pillDot).frame(width: 8, height: 8)
                Text(ChatHeader.pillText(store.home, now: store.now)).font(Theme.ui(13.5, weight: .semibold)).foregroundStyle(Theme.text)
                    .lineLimit(1).fixedSize()
            }
            .padding(.horizontal, 12).padding(.vertical, 6)
            .background(Capsule().fill(ChatColors.pill))
            .accessibilityElement(children: .combine).accessibilityIdentifier("chatStatePill")
        }
        .fixedSize()
    }

    /// "Ask Lull" and the state pill, as in the mock; Done when the page is a sheet.
    private var header: some View {
        VStack(spacing: 6) {
        HStack(spacing: 10) {
            Text("Ask Lull").font(Theme.display(26, weight: .semibold)).foregroundStyle(Theme.text).layoutProbe("chatTitle")
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 8)
            if !inTab { Button("Done") { hold.end(); dismiss() }.font(Theme.ui(16, weight: .semibold)).foregroundStyle(ChatColors.action).accessibilityIdentifier("closeChat") }
        }
        // whose chat this is: the same chip and switcher as Home, and the baby's state
        // the pill beside the chip; when it does not fit (the large text sizes), under it, whole: never "Awake 45…"
        // on the rail layouts (iPad, unfolded Duo) the pill pairs with the chip on the leading side, leaving the top-right status cluster
        // clear (LUL-48); on the phone it keeps the trailing edge
        ViewThatFits(in: .horizontal) {
            if ChatHeader.pairsStatePillLeading(mode: mode) {
                HStack(spacing: 8) {
                    chatChip
                    statePill
                    Spacer(minLength: 0)
                }
            } else {
                HStack(spacing: 10) {
                    chatChip
                    Spacer(minLength: 8)
                    statePill
                }
            }
            VStack(alignment: .leading, spacing: 6) {
                chatChip
                statePill
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        // only the tab sits under the window's status cluster: a sheet (which inherits the clearance) keeps its full width
        .clearsStatusCluster(side: EdgeMargins.side(mode))
        .environment(\.topRightStatusClearance, inTab ? statusClearance : .zero)
        BabyToastSlot(toast: $babyToast, store: store)
        }
        // the same margins as Home's chip: 12 pt below the status bar, the layout's side margin (EdgeMargins); a sheet keeps its own
        .frame(minHeight: 44).padding(.horizontal, inTab ? EdgeMargins.side(mode) : 20).padding(.top, inTab ? headerTop : 4)
    }

    /// What VoiceOver reads for your own or another caregiver's message: "text. Sent by Sam" (no extra full stop after ! ? .).
    static func spokenParent(_ text: String, sender: String?) -> String {
        guard let sender else { return text }
        let ends = text.last.map { ".!?".contains($0) } ?? false
        return ends ? "\(text) Sent by \(sender)" : "\(text). Sent by \(sender)"
    }

    /// A bubble with a small corner on the speaker's side, as in the mock.
    static func bubble(mine: Bool) -> UnevenRoundedRectangle {
        UnevenRoundedRectangle(topLeadingRadius: 20, bottomLeadingRadius: mine ? 20 : 6, bottomTrailingRadius: mine ? 6 : 20, topTrailingRadius: 20, style: .continuous)
    }

    /// Resets an expanded history window back to the O(1) initial window on local send or retry (LUL-162).
    private func resetHistoryWindow() {
        if historyLimit != ChatHistoryWindow.initialLimit {
            historyLimit = ChatHistoryWindow.initialLimit
        }
    }

    /// The field's height with one line, and the send button's: they match, the button at the bottom as the field grows (as Messages).
    static let fieldHeight: CGFloat = 52
}

/// Owns the suggestion chip and composer bar so keystrokes in `store.chatInput` invalidate only this view,
/// never `ChatView.body` or the 300-row history inputs (LUL-162).
private struct ChatComposerArea: View {
    @Bindable var store: AppStore
    var focused: FocusState<Bool>.Binding
    @Binding var returnGate: ChatComposer.ReturnGate
    @Binding var hold: ChatComposer.FocusHold
    @Binding var sendGate: ChatComposer.SendGate
    let onLocalSend: () -> Void

    private var input: String { get { store.chatInput } nonmutating set { store.chatInput = newValue } }
    private var canSend: Bool { ChatComposer.canSend(input, busy: store.chatBusy || !sendGate.open) }

    var body: some View {
        VStack(spacing: 0) {
            chips
            inputBar
        }
    }

    /// One suggested follow-up from the server (or "What can you do?"): a tap sends it. Hidden while a reply streams and while the
    /// composer has text; the row keeps its height, so the thread does not jump as the chip comes and goes.
    private var chips: some View {
        HStack(spacing: 8) {
            if let s = ChatSuggestion.chip(suggestion: store.chatSuggestion, threadEmpty: store.chat.isEmpty, busy: store.chatBusy || !sendGate.open, input: input) {
                Button {
                    onLocalSend()
                    Task { await store.send(s) }
                } label: { Text(s).lineLimit(1).truncationMode(.tail).suggestion() }
                    .accessibilityHint(ChatSuggestion.hint).accessibilityIdentifier("chatSuggestion")
            } else {
                // a hidden chip keeps the row's height at every text size
                Text(ChatSuggestion.fallback).lineLimit(1).suggestion().hidden().accessibilityHidden(true)
            }
            Spacer(minLength: 0)
        }.padding(.horizontal, 16).padding(.top, 6).padding(.bottom, 8)
    }

    /// The input is glass: the field in a glass capsule, Send a tinted glass circle as tall as the one-line field.
    /// The keyboard's return key reads Send and sends; on a hardware keyboard Return sends and Shift+Return adds a line.
    private var inputBar: some View {
        GlassEffectContainer(spacing: 8) {
            HStack(alignment: .bottom, spacing: 8) {
                HStack(alignment: .bottom, spacing: 8) {
                    TextField("Message", text: $store.chatInput, prompt: Text("Ask about sleep, feeds…").foregroundStyle(.secondary), axis: .vertical)
                        .lineLimit(1...4).focused(focused).font(Theme.ui(15.5)).foregroundStyle(.primary).tint(ChatColors.action)
                        .padding(.vertical, 15).accessibilityIdentifier("chatInput").submitLabel(.send)
                        // a hardware keyboard: Return sends, Shift+Return lets the line through
                        // (an input method composing: Return confirms its text and is left to the text view)
                        // Not proven in a UI test: XCUITest's Return (typeKey) never reaches the app on the simulator, so the rules are
                        // unit-tested (ChatComposerTests). If this does not fire on a device, Return types a new line and onChange sends it.
                        .onKeyPress(.return, phases: .down) { press in
                            switch ChatComposer.hardwareReturn(shift: press.modifiers.contains(.shift), composing: ChatComposer.composing(FirstResponder.textInput)) {
                            case .send: send(); return .handled
                            case .newLine: returnGate.allowNewline(); return .ignored
                            case .passThrough: return .ignored
                            }
                        }
                        // the on-screen keyboard's return (Send) arrives as a typed new line: it sends instead
                        .onChange(of: input) { old, new in
                            if let text = returnGate.change(old: old, new: new) { input = text; send() }
                        }
                }
                .padding(.leading, 18).padding(.trailing, 6).frame(minHeight: ChatView.fieldHeight)
                .glassEffect(.regular.interactive(), in: .rect(cornerRadius: 26))
                .accessibilityElement(children: .contain).accessibilityIdentifier("chatField")
                Button(action: send) {
                    // on: the sun-yellow glass with a dark arrow; off (nothing to send, or a reply coming): no glass, a faint circle and a light
                    // arrow at 32% (the dark one would vanish on the dark sky)
                    Image(systemName: "arrow.up").font(.system(size: 17, weight: .bold)).foregroundStyle(canSend ? ChatColors.onSend : Theme.text)
                        .frame(width: ChatView.fieldHeight, height: ChatView.fieldHeight)
                        .contentShape(Circle())   // the whole circle is the target (52 pt, over the 44 pt minimum)
                }
                .buttonStyle(.plain)
                .modifier(SendGlass(on: canSend))
                .disabled(!canSend)
                .accessibilityLabel("Send").accessibilityIdentifier("chatSend")
            }
        }
        .padding(.horizontal, 16).padding(.bottom, 8)
    }

    /// Sends and keeps the keyboard up (as Messages): scrolling the conversation is what puts it away.
    private func send() {
        guard canSend, sendGate.start(epoch: store.currentEpoch) else { return }
        onLocalSend()
        let t = input; input = ""
        ChatTrace.shared.mark("send")
        #if DEBUG
        let before = store.chat.count
        ComposerProbe.watch(sent: t) { store.chat.count > before }
        #endif
        // if the send itself takes the focus (until the frame after it), it comes back once (see hold), so the keyboard stays up
        hold.start(at: Date())
        focused.wrappedValue = true
        // LUL-60: the empty box reaches the screen first. The new bubble and the thread's layout take a few frames' work; started in
        // the same turn (as the keyboard's Send does, from inside the text view's change), they held the sent text on screen ~200 ms.
        // A switch to another baby in that frame drops the message rather than send it to that baby.
        Task {
            #if DEBUG
            ComposerProbe.resumed(byFrame: await ChatComposer.nextFrame())   // the probe's diagnosis only (LUL-80): a frame, or the fallback
            #else
            await ChatComposer.nextFrame()
            #endif
            // LUL-85: the send's frame has passed; a loss from here on is the person's (the hide key) and stays
            hold.settle(); ChatTrace.shared.mark("settle")
            guard sendGate.finish(epoch: store.currentEpoch) else { return }
            await store.send(t)
        }
    }
}

/// The chat thread's saved rows, isolated from `store.chatStream` and compared by value: streaming tokens never invalidate these rows,
/// and redraws of `ChatView` or `ChatScrollArea` skip the `ForEach` whenever history inputs are unchanged (LUL-95, LUL-162).
struct ChatHistoryList: View, Equatable {
    static let chunkSize = 24

    let rows: [ChatMessageDTO]
    let retries: [String: String]
    let account: AccountDTO?
    let answeredHere: Set<String>
    let answerAttempt: Int
    let isFree: Bool
    let retryDisabled: Bool
    let onUndo: (ChatMessageDTO) -> Void
    let onAnswer: (QuestionDTO, [QuestionAnswer]) -> Void
    let onRetry: (String) -> Void

    static func make(
        store: AppStore,
        rows: [ChatMessageDTO],
        answeredHere: Set<String>,
        isFree: Bool,
        onUndo: @escaping (ChatMessageDTO) -> Void = { _ in },
        onAnswer: @escaping (QuestionDTO, [QuestionAnswer]) -> Void = { _, _ in },
        onRetry: @escaping (String) -> Void = { _ in }
    ) -> ChatHistoryList {
        ChatHistoryList(
            rows: rows,
            retries: ChatFailureRetry.retries(store.chat, now: store.now),
            account: store.familyAccount(),
            answeredHere: answeredHere,
            answerAttempt: store.answerAttempt,
            isFree: isFree,
            retryDisabled: store.chatBusy,
            onUndo: onUndo,
            onAnswer: onAnswer,
            onRetry: onRetry
        )
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.rows == rhs.rows
            && lhs.retries == rhs.retries
            && lhs.account == rhs.account
            && lhs.answeredHere == rhs.answeredHere
            && lhs.answerAttempt == rhs.answerAttempt
            && lhs.isFree == rhs.isFree
            && (lhs.retries.isEmpty || lhs.retryDisabled == rhs.retryDisabled)
    }

    var body: some View {
        if rows.isEmpty {
            Text("Ask about today's plan, or tell Lull what happened.").font(Theme.ui(15)).foregroundStyle(Theme.textDim)
                .multilineTextAlignment(.center).padding(.top, 40)
        } else {
            let chunks = Self.makeChunks(
                rows: rows,
                retries: retries,
                account: account,
                answeredHere: answeredHere,
                answerAttempt: answerAttempt,
                isFree: isFree,
                retryDisabled: retryDisabled,
                onUndo: onUndo,
                onAnswer: onAnswer,
                onRetry: onRetry
            )
            // Single geometry-grouped VStack of immutable chunks so SwiftUI DisplayList skips all finished rows in O(1)
            // while streaming, and appends only re-diff the trailing chunk (LUL-95, LUL-162).
            VStack(spacing: 10) {
                ForEach(chunks) { chunk in
                    chunk.equatable()
                }
            }
            .geometryGroup()
        }
    }

    private static func makeChunks(
        rows: [ChatMessageDTO],
        retries: [String: String],
        account: AccountDTO?,
        answeredHere: Set<String>,
        answerAttempt: Int,
        isFree: Bool,
        retryDisabled: Bool,
        onUndo: @escaping (ChatMessageDTO) -> Void,
        onAnswer: @escaping (QuestionDTO, [QuestionAnswer]) -> Void,
        onRetry: @escaping (String) -> Void
    ) -> [ChatHistoryChunk] {
        var chunks: [ChatHistoryChunk] = []
        chunks.reserveCapacity((rows.count + chunkSize - 1) / chunkSize)
        var start = 0
        while start < rows.count {
            let end = min(start + chunkSize, rows.count)
            let slice = Array(rows[start..<end])
            var chunkRetries: [String: String] = [:]
            if !retries.isEmpty {
                for m in slice {
                    if let r = retries[m.id] { chunkRetries[m.id] = r }
                }
            }
            var hasQuestion = false
            var answeredQuestionIDs: Set<String> = []
            for m in slice where m.kind == "question" {
                hasQuestion = true
                if ChatQuestionLayout.isAnswered(m, chat: rows, answeredHere: answeredHere, attempt: answerAttempt) {
                    answeredQuestionIDs.insert(m.id)
                }
            }
            chunks.append(ChatHistoryChunk(
                id: chunks.count,
                rows: slice,
                retries: chunkRetries,
                account: account,
                answeredQuestionIDs: answeredQuestionIDs,
                hasQuestion: hasQuestion,
                answerAttempt: answerAttempt,
                isFree: isFree,
                retryDisabled: retryDisabled,
                onUndo: onUndo,
                onAnswer: onAnswer,
                onRetry: onRetry
            ))
            start = end
        }
        return chunks
    }
}

/// One immutable page of up to `ChatHistoryList.chunkSize` finished rows: earlier pages stay equal across
/// new sends and replies, and `.geometryGroup()` isolates each page in SwiftUI's DisplayList (LUL-162).
private struct ChatHistoryChunk: View, Identifiable, Equatable {
    let id: Int
    let rows: [ChatMessageDTO]
    let retries: [String: String]
    let account: AccountDTO?
    let answeredQuestionIDs: Set<String>
    let hasQuestion: Bool
    let answerAttempt: Int
    let isFree: Bool
    let retryDisabled: Bool
    let onUndo: (ChatMessageDTO) -> Void
    let onAnswer: (QuestionDTO, [QuestionAnswer]) -> Void
    let onRetry: (String) -> Void

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.id == rhs.id
            && lhs.rows == rhs.rows
            && lhs.retries == rhs.retries
            && lhs.account == rhs.account
            && lhs.answeredQuestionIDs == rhs.answeredQuestionIDs
            && (!lhs.hasQuestion || lhs.answerAttempt == rhs.answerAttempt)
            && (lhs.retries.isEmpty || (lhs.isFree == rhs.isFree && lhs.retryDisabled == rhs.retryDisabled))
    }

    var body: some View {
        VStack(spacing: 10) {
            ForEach(rows) { m in row(m, retry: retries[m.id]) }
        }
        .geometryGroup()
    }

    /// `retry`: the latest failed reply, recent and with no reply after it: Retry under it, sending this message again.
    @ViewBuilder private func row(_ m: ChatMessageDTO, retry: String? = nil) -> some View {
        switch m.kind {
        case _ where m.isDoctorLine:
            DoctorLine(text: m.text)
        case "parent":
            // its own view, compared by value: a redraw of this page leaves the bubble and an open Copy menu alone (ParentMessage)
            ParentMessage(text: m.text, sender: LoggedBy.text(memberId: m.memberId, account: account)).equatable()
        case "work":
            Text(ChatWorkRow.text(m.text, at: m.createdAt)).font(Theme.ui(12)).foregroundStyle(Theme.textDim)
                .frame(maxWidth: .infinity).padding(.vertical, 2).accessibilityIdentifier("workRow")
        case "receipt":
            HStack {
                Image(systemName: m.undone ? "arrow.uturn.backward.circle" : "checkmark.circle.fill").foregroundStyle(Theme.sun)
                Text(m.text).font(Theme.ui(14)).foregroundStyle(Theme.text).strikethrough(m.undone)
                Spacer()
                if m.undo != nil && !m.undone {
                    Button("Undo") { onUndo(m) }.font(Theme.ui(14, weight: .semibold)).foregroundStyle(ChatColors.action).accessibilityIdentifier("undo")
                } else if m.undone { Text("Undone").font(Theme.ui(12)).foregroundStyle(Theme.textDim) }
            }
            .padding(.horizontal, 14).padding(.vertical, 10)
            .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Theme.card))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Theme.line))
            .accessibilityElement(children: .contain).accessibilityIdentifier("receipt")
        case "question":
            let answered = answeredQuestionIDs.contains(m.id)
            VStack(alignment: .leading, spacing: 8) {
                if ChatQuestionLayout.showsLeadText(m, answered: answered) { Text(m.text).font(Theme.ui(15.5)).lineSpacing(3).accessibilityIdentifier("chatQuestionText") }
                if let q = m.question { ChatQuestion(question: q, answered: answered) { a in onAnswer(q, a) }.id("\(q.id)-\(answerAttempt)") }
            }
            .padding(.horizontal, 14).padding(.vertical, 12).background(ChatView.bubble(mine: false).fill(Theme.lavenderSolid)).foregroundStyle(.white)
            .frame(maxWidth: .infinity, alignment: .leading).accessibilityIdentifier("chatQuestion")
        default:
            // a paragraph at a time, each with its slice of the bubble; one message to VoiceOver (the whole reply) and to Copy
            // long-press a paragraph: Copy copies the whole reply (the menu works on that paragraph's slice, never the whole reply: a menu
            // on a reply thousands of points tall held the main thread for over 30 s)
            ReplyMessage(text: m.text).equatable()
                .frame(maxWidth: .infinity, alignment: .leading).padding(.trailing, 56).accessibilityIdentifier("modelText")
            // a failed reply: Retry sends the message again (not on the free plan, where chat is paused; not while a reply is coming)
            if let retry, !isFree {
                Button { onRetry(m.id) } label: {
                    Label("Retry", systemImage: "arrow.clockwise").font(Theme.ui(14, weight: .semibold)).foregroundStyle(Theme.text)
                        .padding(.horizontal, 16).frame(minHeight: 44)
                }
                .buttonStyle(.plain).glassButton(.plain, in: Capsule())
                .disabled(retryDisabled)   // off: no glass and a faint label (glassButton)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityHint("Sends \u{2018}\(retry)\u{2019} again")
                .accessibilityIdentifier("chatRetry")
            }
        }
    }
}

/// Loads an earlier page of history rows when the thread is windowed (LUL-162).
/// Uses a continuous rounded rectangle (`minHeight: 44`, multiline centered) so AX5 text wraps cleanly
/// without crowding circular capsule endcaps and meets HIG minimum touch-target guidelines.
struct ChatLoadEarlierButton: View {
    let action: () -> Void

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 22, style: .continuous)
        Button(action: action) {
            Text("Show earlier messages")
                .font(Theme.ui(13, weight: .semibold))
                .foregroundStyle(Theme.textDim)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .frame(minHeight: 44)
                .background(shape.fill(Theme.card))
                .overlay(shape.stroke(Theme.line))
                .contentShape(shape)
        }
        .buttonStyle(.plain)
        .accessibilityHint("Loads earlier messages in this conversation")
        .accessibilityIdentifier("chatLoadEarlier")
    }
}

/// Non-observable coalescer so streaming scroll nudges never mutate `@State` or invalidate `ChatScrollArea.body` (LUL-162).
private final class ChatScrollCoalescer {
    var pending = false
    var animated = false
    var streamingOnly = false
    var loadingEarlier = false
    var prependBaseHeight: CGFloat?
    var prependToken = 0
    var lastGeo: ChatPin.Geo?
}

/// Owns the chat `ScrollView` and its pin state so streaming autoscroll never invalidates `ChatView` or `ChatScrollArea` (LUL-95, LUL-162).
private struct ChatScrollArea: View {
    let store: AppStore
    let history: ChatHistoryList
    let hiddenCount: Int
    let scrollKey: ChatScroll.Key
    let lastRowIsParent: Bool
    let focused: Bool
    let onTapMessages: () -> Void
    let onUserScroll: () -> Void
    let onLoadEarlier: () -> Void
    @Environment(\.tabActive) private var tabActive
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The thread follows the reply while pinned to the bottom (see ChatPin).
    @State private var pin = ChatPin()
    @State private var scrollGate = ChatScrollCoalescer()
    /// Briefly keeps `.defaultScrollAnchor(.bottom, for: .sizeChanges)` active while prepending an earlier page so reading position holds steady.
    @State private var preservingPrepend = false

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                // every mounted row laid out in a plain VStack, not a lazy stack: on iOS 26.5 a send with the keyboard up could set a lazy stack
                // and the bottom anchor re-anchoring each other into a freeze (LUL-63). `ChatHistoryWindow` bounds the mounted eager VStack to
                // the newest 24 rows while streaming (O(1) at 300+ rows, LUL-162) and loads earlier pages on demand when the reader scrolls up.
                VStack(spacing: 10) {
                    if hiddenCount > 0 {
                        ChatLoadEarlierButton(action: triggerLoadEarlier)
                            .padding(.top, 8)
                    }
                    history.equatable()
                    // the reply on its way: the dots, then its words as they come (an answer to a question shows the dots)
                    ChatStreamingSlot(store: store)
                    Color.clear.frame(height: 1).id(ChatScroll.bottomID)
                }
                .padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 4)
                .frame(maxWidth: ChatLayout.columnWidth).frame(maxWidth: .infinity)
            }
            // a short thread sits at the bottom, by the input, and the newest row stays in view when the page gets shorter (the keyboard)
            .defaultScrollAnchor(.bottom)
            // pinned, the bottom stays put as the reply grows (no scroll per word); a reader who scrolled up is left where they are
            // (and briefly anchored while prepending an earlier history page above the viewport when not streaming so reading position stays put)
            .defaultScrollAnchor((pin.pinned || preservingPrepend) ? .bottom : nil, for: .sizeChanges)
            // a swipe down, or a tap on the messages, puts the keyboard away (and brings the tab bar back)
            .scrollDismissesKeyboard(.interactively)
            .simultaneousGesture(TapGesture().onEnded { onTapMessages() })
            .onScrollPhaseChange { _, phase in
                if phase == .interacting { onUserScroll() }
                updatePin { $0.phase(phase) }
                if phase == .idle, let geo = scrollGate.lastGeo,
                   ChatHistoryWindow.shouldAutoLoadEarlier(
                       hiddenCount: hiddenCount,
                       pinned: pin.pinned,
                       readerScrolling: pin.isReaderScrolling,
                       busy: scrollKey.busy,
                       geo: geo
                   ) {
                    triggerLoadEarlier()
                }
            }
            .accessibilityIdentifier("chatScroll")
            .onAppear { toBottom(proxy, animated: false) }
            // reaching the bottom pins the thread; a scroll away from it that is not the content or the keyboard unpins (see ChatPin)
            .onScrollGeometryChange(for: ChatPin.Geo.self) { g in
                // the bottom is the scroll view's real end, inset included: where scrollTo(edge: .bottom) lands (measured at rest on the
                // 17 Pro and the iPad with the keyboard up, and on the SE at AX sizes: the offset is exactly this)
                ChatPin.Geo(contentHeight: g.contentSize.height, containerHeight: g.containerSize.height, offsetY: g.contentOffset.y,
                            maxOffsetY: g.contentSize.height + g.contentInsets.bottom - g.containerSize.height)
            } action: { old, new in
                scrollGate.lastGeo = new
                updatePin { $0.voiceOver = UIAccessibility.isVoiceOverRunning; $0.geometry(from: old, to: new) }
                if let baseHeight = scrollGate.prependBaseHeight, new.contentHeight > baseHeight + 1 {
                    finishLoadEarlier()
                }
                // safety net when content grows while pinned and defaultScrollAnchor left the bottom slightly below the viewport
                if ChatScroll.needsStreamingFollow(pinned: pin.pinned, readerScrolling: pin.isReaderScrolling, old: old, new: new) {
                    toBottom(proxy, animated: false, streamingFollow: true)
                } else if ChatHistoryWindow.shouldAutoLoadEarlier(
                    hiddenCount: hiddenCount,
                    pinned: pin.pinned,
                    readerScrolling: pin.isReaderScrolling,
                    busy: scrollKey.busy,
                    geo: new
                ) {
                    triggerLoadEarlier()
                }
            }
            // a new row (the message sent, a work line, a receipt, the final reply): pinned, the thread follows; a send pins it
            .onChange(of: scrollKey) { _, _ in
                if lastRowIsParent { updatePin { $0.sent() } }
                if pin.pinned { toBottom(proxy) }
            }
            // structural stream transitions (dots <-> words, work line, reset): pinned, its last line stays in view without firing per word
            .background {
                ChatStreamScrollObserver(store: store) { if pin.pinned { toBottom(proxy, animated: false, streamingFollow: true) } }
            }
            .onChange(of: tabActive) { _, active in if active && pin.pinned { toBottom(proxy, animated: false) } }
            // the keyboard coming up keeps a pinned thread at its newest line; it never pins or unpins
            .onChange(of: focused) { _, f in if f && pin.pinned { toBottom(proxy) } }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardDidShowNotification)) { _ in if pin.pinned { toBottom(proxy) } }
        }
    }

    private func triggerLoadEarlier() {
        guard hiddenCount > 0, !scrollGate.loadingEarlier else { return }
        scrollGate.loadingEarlier = true
        scrollGate.prependBaseHeight = scrollGate.lastGeo?.contentHeight
        scrollGate.prependToken &+= 1
        let token = scrollGate.prependToken
        // Never enable bottom size-change anchoring while actively streaming so tapping Load Earlier
        // cannot yank the reader down to the growing bottom bubble.
        preservingPrepend = !scrollKey.busy
        onLoadEarlier()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
            guard scrollGate.prependToken == token else { return }
            finishLoadEarlier()
        }
    }

    private func finishLoadEarlier() {
        scrollGate.prependBaseHeight = nil
        scrollGate.loadingEarlier = false
        if preservingPrepend { preservingPrepend = false }
    }

    /// Changes the pin, and writes it only when it changed (the geometry reports every scroll frame).
    private func updatePin(_ change: (inout ChatPin) -> Void) {
        var p = pin; change(&p)
        if p != pin { pin = p }
    }

    /// To the newest line. Coalesced per main-queue turn after this layout pass, using imperative `ScrollViewProxy`
    /// so scrolling never mutates `@State` or re-evaluates `ChatScrollArea.body` (LUL-162).
    private func toBottom(_ proxy: ScrollViewProxy, animated: Bool = true, streamingFollow: Bool = false) {
        if scrollGate.pending {
            if animated { scrollGate.animated = true }
            if !streamingFollow { scrollGate.streamingOnly = false }
            return
        }
        scrollGate.pending = true
        scrollGate.animated = animated
        scrollGate.streamingOnly = streamingFollow
        DispatchQueue.main.async {
            let shouldAnimate = scrollGate.animated
            let isStreamingOnly = scrollGate.streamingOnly
            scrollGate.pending = false
            scrollGate.animated = false
            scrollGate.streamingOnly = false
            if isStreamingOnly {
                guard pin.pinned, !pin.isReaderScrolling else { return }
            }
            // an animated scroll passes above the bottom on its way: the pin ignores its frames until the scroll view is idle
            // to the bottom marker (the last row), not the edge: when the thread was a lazy stack the edge trusted its estimated height,
            // which jumped at the accessibility text sizes and left the SE scrolled past everything it had drawn; the marker lands exactly
            if shouldAnimate && !reduceMotion {
                updatePin { $0.appScrollStarted() }
                withAnimation(.easeOut(duration: 0.25)) { proxy.scrollTo(ChatScroll.bottomID, anchor: .bottom) }
            } else {
                var t = Transaction(); t.disablesAnimations = true
                withTransaction(t) { proxy.scrollTo(ChatScroll.bottomID, anchor: .bottom) }
            }
        }
    }
}

/// The composer's rules, apart from the view.
enum ChatComposer {
    /// The on-screen keyboard's return (shown as Send) in a multi-line field types a new line: when a change adds exactly one new
    /// line, as the last thing it inserts, it was a send. Return can also apply a pending autocorrection in the same change ("teh"
    /// becomes "the\n"): text before the new line counts only when the change also replaced something. Returns the text without that
    /// new line; nil for any other change (a letter, a paste or dictation, even one ending in a new line, a deletion).
    static func returnPressed(old: String, new: String) -> String? {
        let o = Array(old), n = Array(new)
        guard n.filter({ $0 == "\n" }).count == o.filter({ $0 == "\n" }).count + 1 else { return nil }
        var p = 0
        while p < o.count && p < n.count && o[p] == n[p] { p += 1 }
        var q = 0
        while q < o.count - p && q < n.count - p && o[o.count - 1 - q] == n[n.count - 1 - q] { q += 1 }
        let inserted = n[p..<(n.count - q)], replaced = o.count - q - p
        guard inserted.last == "\n", !inserted.dropLast().contains("\n") else { return nil }
        // text before the new line only with an autocorrection, which replaces something; a paste or dictation only adds
        guard inserted.count == 1 || replaced > 0 else { return nil }
        var out = n
        out.remove(at: n.count - q - 1)
        return String(out)
    }

    /// The two seconds just after a send when the field takes the focus back if something takes it. It takes it back ONCE: a second
    /// loss is something that wants the keyboard, and fighting it froze the app. A long-pressed message's Copy menu took the focus, the
    /// field took it back, the menu took it again..., and UIKit queued a keyboard reload each round (695 deep on the main thread, the
    /// iOS 26.5 simulator under load; LUL-62).
    ///
    /// LUL-85: the hold covers only the send's own frame. The view calls `settle()` once the frame after the send has come (the send's
    /// `nextFrame`); after that a loss of the focus is the person's (the keyboard's hide key, a swipe down, the iPad's hardware-keyboard
    /// dismiss) and is never taken back. Held for the whole two seconds, it brought the keyboard straight back after the hide key.
    /// A loss seen inside the frame (`lost`) is still taken back once when the take-back runs, a main-queue turn later, after the
    /// settle; `end()` or `keyboardHid(fieldFocused: false)` drops it. `length` stays as the cap should the frame never come.
    struct FocusHold {
        static let length: TimeInterval = 2
        private var until = Date.distantPast
        private var tookBack = false
        /// A loss seen inside the hold, its take-back not yet run.
        private var pending = false
        mutating func start(at now: Date) { until = now.addingTimeInterval(Self.length); tookBack = false; pending = false }
        /// Ends the hold and drops a pending take-back (a tap or scroll on the messages, the page going, a dismiss).
        mutating func end() { until = .distantPast; pending = false }
        /// The send's frame has passed: no later loss is taken back; one already seen still is.
        mutating func settle() { until = .distantPast }
        func holds(at now: Date) -> Bool { now < until }
        /// The field lost the focus: true when it is to be taken back (inside the hold, the first time); the view then calls takeBack
        /// on the next main-queue turn. A second loss ends the hold.
        mutating func lost(at now: Date) -> Bool {
            guard holds(at: now), !tookBack else { end(); return false }
            pending = true
            return true
        }
        /// A backup only: `settle()` is the fix. keyboardDidHide arrives after the keyboard's animation, well after a take-back's one
        /// main-queue turn, so it never cancels a take-back already run; it ends a hold still open (the frame never came) and drops a
        /// take-back still pending. With the field unfocused the person put the keyboard away: the hold ends. With the field still
        /// focused (a hardware keyboard attached on the iPad hides the on-screen one) nothing changes.
        mutating func keyboardHid(fieldFocused: Bool) { if !fieldFocused { end() } }
        /// Take the focus back (true) the first time, inside the hold or for a loss seen inside it; after that the hold ends.
        mutating func takeBack(at now: Date) -> Bool {
            guard holds(at: now) || pending, !tookBack else { end(); return false }
            tookBack = true
            pending = false
            return true
        }
    }

    /// Decides each change of the field's text: a hardware Shift+Return lets the next change through once (its new line stays).
    struct ReturnGate {
        private var newlineAllowed = false
        mutating func allowNewline() { newlineAllowed = true }
        /// The text to send, or nil to leave the change alone. The Shift+Return allowance is used by the next change, whatever it is.
        mutating func change(old: String, new: String) -> String? {
            if newlineAllowed { newlineAllowed = false; return nil }
            return ChatComposer.returnPressed(old: old, new: new)
        }
    }

    enum HardwareReturn: Equatable { case send, newLine, passThrough }
    /// A hardware Return sends and Shift+Return adds a line; while an input method is composing (marked text) Return confirms it,
    /// so the key is left to the text view either way.
    static func hardwareReturn(shift: Bool, composing: Bool) -> HardwareReturn {
        if composing { return .passThrough }
        return shift ? .newLine : .send
    }

    /// An input method is composing in this text input (marked text, e.g. kana before conversion).
    @MainActor static func composing(_ input: UITextInput?) -> Bool { input?.markedTextRange != nil }

    /// Returns at the next frame, once what is already changed (the emptied field) is on screen: true. Never later than `fallback`
    /// (false): with no frame coming (the app in the background, the screen off) it returns then. The fallback is long (250 ms) so the
    /// frame wins a main-thread stall: at 50 ms, a stall of 200-300 ms (the Mac under load) made both due together and the fallback ran
    /// first, the send's work before the emptied box was drawn. `linked: false` (tests) waits for the fallback only.
    @discardableResult
    @MainActor static func nextFrame(fallback: Duration = .milliseconds(250), linked: Bool = true) async -> Bool {
        await withCheckedContinuation { (c: CheckedContinuation<Bool, Never>) in OneFrame.wait(fallback: fallback, linked: linked) { c.resume(returning: $0) } }
    }

    /// One send at a time from its tap until the store has it (a frame later, see nextFrame), when the store's chatBusy takes over.
    /// It also keeps the baby on screen at the tap (the store's epoch): a switch in that frame drops the message.
    struct SendGate {
        private var startedAt: Int?
        /// No send is starting.
        var open: Bool { startedAt == nil }
        /// Starts a send under `epoch`; false (send nothing) while another is starting.
        mutating func start(epoch: Int) -> Bool {
            guard startedAt == nil else { return false }
            startedAt = epoch
            return true
        }
        /// The frame has passed: the gate opens, and true when the send is still for the baby on screen (`epoch` now).
        mutating func finish(epoch: Int) -> Bool {
            defer { startedAt = nil }
            return startedAt == epoch
        }
    }

    /// Something to send (not only spaces or new lines), and no reply on its way.
    static func canSend(_ text: String, busy: Bool) -> Bool { !busy && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
}

/// Calls back once: at the next display frame (true), or after `fallback` if no frame comes first (false).
@MainActor private final class OneFrame: NSObject {
    private var done: ((Bool) -> Void)?
    private var link: CADisplayLink?
    static func wait(fallback: Duration, linked: Bool, _ done: @escaping (Bool) -> Void) {
        let f = OneFrame(); f.done = done
        if linked {
            // the link holds its target until invalidated
            let l = CADisplayLink(target: f, selector: #selector(tick)); f.link = l; l.add(to: .main, forMode: .common)
        }
        Task { try? await Task.sleep(for: fallback); f.fire(byFrame: false) }
    }
    @objc private func tick() { fire(byFrame: true) }
    private func fire(byFrame: Bool) { link?.invalidate(); link = nil; let d = done; done = nil; d?(byFrame) }
}

/// The parent's message in its bubble, with Copy on a long-press. A view of its own, compared by its text and sender: built inline in
/// ChatView.body, every redraw of the page gave the bubble's .contextMenu a new closure, and SwiftUI swapped the visible menu for a new one
/// each time (UpdateContextMenuInteraction -> _replaceVisibleMenu). On a busy phone the page redraws often enough that the open menu
/// never settled and the app never went idle (sampled on the iOS 26.5 simulator, LUL-62; ChatRetryUITests redraws every 100 ms).
struct ParentMessage: View, Equatable {
    let text: String
    let sender: String?
    var body: some View {
        VStack(alignment: .trailing, spacing: 3) {
            Text(text).font(Theme.ui(15.5, weight: .medium)).lineSpacing(3).foregroundStyle(ChatColors.onSent)
            if let sender {
                Text(sender).font(Theme.ui(11, weight: .medium)).foregroundStyle(ChatColors.onSent.opacity(0.65)).lineLimit(1)
            }
        }
        // one element for VoiceOver: the message, then who sent it (no doubled full stop); still static text, as the UI tests query it
        .accessibilityElement(children: .ignore).accessibilityAddTraits(.isStaticText)
        .accessibilityLabel(ChatView.spokenParent(text, sender: sender))
        .padding(.horizontal, 14).padding(.vertical, 11).background(ChatView.bubble(mine: true).fill(ChatColors.sent))
        // a long-press copies the message: the menu lifts the bubble itself, not the row's full width
        .contentShape(.contextMenuPreview, ChatView.bubble(mine: true))
        .contextMenu { Button("Copy", systemImage: "doc.on.doc") { UIPasteboard.general.string = text } }
        .accessibilityAction(named: "Copy") { UIPasteboard.general.string = text }
        .frame(maxWidth: .infinity, alignment: .trailing).padding(.leading, 56).accessibilityIdentifier("parentText")
    }
}

/// The text input that has the keyboard now (the field being edited), found through the responder chain.
@MainActor enum FirstResponder {
    fileprivate static weak var found: UIResponder?
    static var current: UIResponder? {
        found = nil
        UIApplication.shared.sendAction(#selector(UIResponder.lullCaptureFirstResponder), to: nil, from: nil, for: nil)
        return found
    }
    /// The editing text input, if any.
    static var textInput: UITextInput? { current as? UITextInput }
}

extension UIResponder {
    @objc fileprivate func lullCaptureFirstResponder() { FirstResponder.found = self }
}

#if DEBUG
/// UI tests only (LULL_CHAT_TRACE=1; debug builds only): after a send, reads the text the field's text view really holds on every frame
/// for a second and records in the focus trace (`ChatTrace.probe`, not the bubble's steps, which tests compare exactly) how many frames
/// still held the sent text, and whether the send's work (the new bubble) had already run when the first frame came ("early 1": that
/// work held the screen with the sent text still showing). "composer1:0/60 early 0 first 20ms gap 40ms skip 1@3.21": the first send, a
/// box empty from the first frame on, drawn before the bubble's work; the times and skips are for reading, not asserted (LUL-60).
/// Only frames from the send's own run-loop turn's commit on count (LUL-80): a display-link tick in that turn read the text view before
/// SwiftUI pushed "" into it, a frame never drawn ("composer5:1/43 ... first 0ms" in the TF42 gate). Such ticks are the "skip". The
/// commit's own frame is frame 0: read at the commit, with whether the send's work had run by then ("early"). No counted frame in the
/// second is "failed 0/0", never a pass. A tick before the commit observer means a frame went by before it (TF43, under load: the
/// observer ran 244 ms in, after the send's work, which waits for one tick): frame 0 was not seen at the commit, so "early" is not
/// judged ("early -") and the result is "failed missed-commit <stale>/<frames>"; "skip N (sent s ran r via frame|fallback|-)" says
/// what the first skipped tick saw (the sent text still in the view, the send's work already run) and how OneFrame resumed that work.
@MainActor final class ComposerProbe: NSObject {
    /// The counting, apart from the display link (unit-tested).
    struct Count {
        let sent: String
        private(set) var frames = 0, stale = 0, skipped = 0
        /// Whether the send's turn has committed (its "" reached the text view): ticks before it are not frames of the send.
        private(set) var armed = false
        /// A tick came before the commit observer: the commit's frame was not the first frame after the send.
        private(set) var missedCommit = false
        /// Whether the send's work had run at the commit's frame; nil when not judged (no commit, or a missed one).
        private(set) var early: Bool?
        /// What the first skipped tick saw: the sent text still in the view, and the send's work already run.
        private(set) var firstSkip: (sent: Bool, ran: Bool)?
        /// Whether the send's work had run when the commit observer fired, judged or missed (nil until it fires). On a missed commit,
        /// false still proves the order: the observer runs right after Core Animation's commit, so that commit held the empty box first.
        private(set) var ranAtCommit: Bool?
        /// How OneFrame resumed the send's work: by a frame (true) or its 250 ms fallback (false); nil until it has.
        private(set) var byFrame: Bool?
        mutating func resumed(byFrame: Bool) { if self.byFrame == nil { self.byFrame = byFrame } }
        init(sent: String) { self.sent = sent.trimmingCharacters(in: .whitespacesAndNewlines) }
        /// The send's turn committed: from now on ticks count, `text` (what that commit drew) is frame 0, and `ran` (the send's work
        /// had run) is "early", unless a tick came first.
        mutating func committed(text: String, ran: Bool) {
            missedCommit = skipped > 0
            armed = true
            ranAtCommit = ran
            early = missedCommit ? nil : ran
            tick(text: text)
        }
        /// No frame counted, or the commit's frame missed: the probe cannot say the box was empty from the commit on, so not a pass.
        var failed: Bool { frames == 0 || missedCommit }
        /// "<frames with the sent text>/<frames>", "failed missed-commit <s>/<n>", or "failed 0/0".
        var result: String {
            if frames == 0 { return "failed 0/0" }
            return missedCommit ? "failed missed-commit \(stale)/\(frames)" : "\(stale)/\(frames)"
        }
        /// The probe's whole mark for the trace, without a "," (the trace's delimiter): "composer<n>:<result> early <e> first <t>ms
        /// gap <g>ms <skip> armed <bw|aw|->".
        func mark(index: Int, firstMs: Int, maxGapMs: Int, armedBy: String) -> String {
            "composer\(index):\(result) early \(earlyText) first \(firstMs)ms gap \(maxGapMs)ms \(skipText) armed \(armedBy)"
        }
        var earlyText: String { early.map { $0 ? "1" : "0" } ?? "-" }
        var skipText: String {
            guard let f = firstSkip else { return "skip \(skipped)" }
            let via = byFrame.map { $0 ? "frame" : "fallback" } ?? "-"
            // never a "," in a mark: ChatTrace joins its steps with "," and the UI test splits on it
            let atCommit = ranAtCommit.map { "; commit ran \($0 ? 1 : 0)" } ?? ""
            return "skip \(skipped) (sent \(f.sent ? 1 : 0) ran \(f.ran ? 1 : 0) via \(via)\(atCommit))"
        }
        /// A mark's result as a test reads it (ProbeVerdict.counts in the UI tests has the same rule): nil unless it is "<stale>/<frames>" with a frame.
        static func parse(_ s: String) -> (stale: Int, frames: Int)? {
            let head = s.split(separator: " ", maxSplits: 1).first ?? ""
            let parts = head.split(separator: "/", omittingEmptySubsequences: false)
            guard parts.count == 2, let stale = Int(parts[0]), let frames = Int(parts[1]), frames >= 1, stale >= 0 else { return nil }
            return (stale, frames)
        }
        /// One tick reading `text` (`ran`: the send's work had run); whether it counted as a frame.
        @discardableResult mutating func tick(text: String, ran: Bool = false) -> Bool {
            let has = !sent.isEmpty && text.contains(sent)
            guard armed else {
                if firstSkip == nil { firstSkip = (has, ran) }
                skipped += 1
                return false
            }
            frames += 1
            if has { stale += 1 }
            return true
        }
    }

    /// Runs `body` once, after the current main run-loop turn's commit: a one-shot before-waiting observer ordered after Core
    /// Animation's commit (2000000), where SwiftUI's pending updates (the field's "") have reached UIKit. Not a main-queue hop: the run
    /// loop can drain the main queue and go round again without reaching before-waiting, so a hop can still land before the commit.
    /// Also after-waiting (TF43, iPad button sends): a send from a gesture recognizer's action runs inside UIKit's own before-waiting
    /// observer (low order), and an observer added during a before-waiting callout is not called in that pass, while Core Animation's
    /// commit (2000000) still is. Its first chance is then after the wait, ahead of the next frame's display-link callbacks; an
    /// after-waiting always follows a before-waiting pass, so it never comes ahead of a commit the observer could have seen. That
    /// "aw" arming means "after the commit" only when the send ran before Core Animation's commit in that pass (gesture actions run at
    /// order ~0); a send from an observer ordered after 2000000 would arm "aw" with its "" not yet committed.
    /// `body` gets which one fired: "bw" or "aw".
    static func afterCommit(_ body: @escaping @MainActor (String) -> Void) {
        let activities = CFRunLoopActivity.beforeWaiting.rawValue | CFRunLoopActivity.afterWaiting.rawValue
        let o = CFRunLoopObserverCreateWithHandler(nil, activities, false, 2_100_000) { _, activity in
            let how = activity == .afterWaiting ? "aw" : "bw"
            MainActor.assumeIsolated { body(how) }
        }
        CFRunLoopAddObserver(CFRunLoopGetMain(), o, .commonModes)
    }

    private static var running: ComposerProbe?
    private static var count = 0
    private var counted: Count
    /// Whether the send's work (the new bubble) has run.
    private let sendRan: () -> Bool
    private var link: CADisplayLink?
    private let start = CACurrentMediaTime()
    private var last: CFTimeInterval?, firstMs = 0, maxGapMs = 0
    /// Which run-loop activity armed the probe: "bw" (before waiting) or "aw" (after waiting); for the diagnosis.
    private var armedBy = "-"

    private init(sent: String, sendRan: @escaping () -> Bool) { counted = Count(sent: sent); self.sendRan = sendRan }

    static func watch(sent: String, sendRan: @escaping () -> Bool) {
        guard ChatTrace.enabled else { return }
        running?.finish()
        let p = ComposerProbe(sent: sent, sendRan: sendRan)
        running = p
        let l = CADisplayLink(target: p, selector: #selector(tick)); l.add(to: .main, forMode: .common); p.link = l
        afterCommit { [weak p] how in p?.commit(how) }
    }

    /// The send's work resumed (ChatView.send, after nextFrame): by a frame, or by OneFrame's fallback. For the skip diagnosis.
    static func resumed(byFrame: Bool) { running?.counted.resumed(byFrame: byFrame) }

    private static var text: String {
        let r = FirstResponder.current
        return (r as? UITextView)?.text ?? (r as? UITextField)?.text ?? ""
    }

    /// The send's turn committed: what it drew is frame 0, and "early" is read now (deterministic: the commit, not a later tick).
    private func commit(_ how: String) {
        guard link != nil else { return }   // the second is over
        armedBy = how
        counted.committed(text: Self.text, ran: sendRan())
        frameCounted(at: CACurrentMediaTime())
    }

    @objc private func tick() {
        let t = CACurrentMediaTime()
        if t >= start + 1 { finish(); return }
        guard counted.tick(text: Self.text, ran: sendRan()) else { return }
        frameCounted(at: t)
    }

    /// A counted frame at `t`: the first one's time (the commit's), and the longest gap. "early" is the Count's, from the commit only.
    private func frameCounted(at t: CFTimeInterval) {
        if let l = last { maxGapMs = max(maxGapMs, Int((t - l) * 1000)) } else { firstMs = Int((t - start) * 1000) }
        last = t
    }

    private func finish() {
        guard let l = link else { return }
        l.invalidate(); link = nil
        Self.count += 1
        let c = counted
        ChatTrace.shared.probe(c.mark(index: Self.count, firstMs: firstMs, maxGapMs: maxGapMs, armedBy: armedBy))
        if Self.running === self { Self.running = nil }
    }
}
#endif

private extension View {
    /// A suggestion under the thread, as in the mock: smaller than a chip, on the state's soft tint.
    func suggestion() -> some View {
        font(Theme.ui(14, weight: .medium)).foregroundStyle(Theme.text)
            .padding(.horizontal, 12).frame(minHeight: 36)
            .background(Capsule().fill(ChatColors.pill))
            .contentShape(Capsule())
    }
}

struct ChatQuestion: View {
    let question: QuestionDTO
    let answered: Bool
    var onDone: ([QuestionAnswer]) -> Void
    @State private var answers: [QuestionAnswer] = []
    @State private var text = ""
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        if answered || answers.count >= question.items.count { EmptyView() }
        else {
            let item = question.items[answers.count]
            VStack(alignment: .leading, spacing: 14) {
                Text(item.text)
                    .font(Theme.ui(16, weight: .semibold))
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                VStack(alignment: .leading, spacing: 4) {
                    QuestionOptions(options: item.options, idPrefix: "chatOption") { o in
                        add(QuestionAnswer(itemId: item.id, option: o, text: nil, skipped: false))
                    }
                    if item.allowText {
                        freeTextRow(item: item)
                            .padding(.top, 8)
                            .layoutProbe("chatQuestion.textRow")
                    }
                    QuestionSkipFooter(accessibilityID: "chatQuestion.skip") {
                        add(QuestionAnswer(itemId: item.id, option: nil, text: nil, skipped: true))
                    }
                }
            }
        }
    }

    @ViewBuilder private func freeTextRow(item: QuestionItem) -> some View {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let isEmpty = trimmed.isEmpty
        let field = TextField("", text: $text, prompt: Text("Or type an answer…").foregroundStyle(.white.opacity(0.7)))
            .font(Theme.ui(15))
            .foregroundStyle(.white)
            .padding(.horizontal, 12)
            .frame(minHeight: QuestionOptionsLayout.pillMinHeight)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(.white.opacity(0.14)))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(.white.opacity(0.32), lineWidth: 1))
            .accessibilityIdentifier("chatQuestion.input")
        let sendShape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        let send = Button {
            guard !isEmpty else { return }
            add(QuestionAnswer(itemId: item.id, option: nil, text: trimmed, skipped: false))
            text = ""
        } label: {
            Text("Send")
                .font(Theme.ui(15, weight: .semibold))
                .foregroundStyle(isEmpty ? Color.white.opacity(0.92) : Theme.lavenderSolid)
                .padding(.horizontal, 16)
                .frame(maxWidth: Theme.stacksRows(dynamicTypeSize) ? .infinity : nil, minHeight: QuestionOptionsLayout.pillMinHeight)
                .background(sendShape.fill(isEmpty ? .white.opacity(0.18) : .white))
                .overlay(sendShape.stroke(.white.opacity(isEmpty ? 0.38 : 0), lineWidth: 1))
                .contentShape(sendShape)
        }
        .buttonStyle(.plain)
        .disabled(isEmpty)
        .accessibilityIdentifier("chatQuestion.send")

        if Theme.stacksRows(dynamicTypeSize) {
            VStack(alignment: .leading, spacing: 8) {
                field
                send
            }
        } else {
            HStack(spacing: 8) {
                field
                send
            }
        }
    }

    private func add(_ a: QuestionAnswer) {
        answers.append(a)
        if answers.count == question.items.count { onDone(answers) }
    }
}

/// A simple wrapping row.
struct FlowRow: Layout {
    var spacing: CGFloat = 8
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        layout(subviews, width: proposal.width ?? 300).size
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let r = layout(subviews, width: bounds.width)
        for (i, p) in r.points.enumerated() { subviews[i].place(at: CGPoint(x: bounds.minX + p.x, y: bounds.minY + p.y), proposal: .unspecified) }
    }
    private func layout(_ subviews: Subviews, width: CGFloat) -> (size: CGSize, points: [CGPoint]) {
        var x: CGFloat = 0, y: CGFloat = 0, rowH: CGFloat = 0, pts: [CGPoint] = [], maxW: CGFloat = 0
        for s in subviews {
            let sz = s.sizeThatFits(.unspecified)
            if x + sz.width > width && x > 0 { x = 0; y += rowH + spacing; rowH = 0 }
            pts.append(CGPoint(x: x, y: y)); x += sz.width + spacing; rowH = max(rowH, sz.height); maxW = max(maxW, x)
        }
        return (CGSize(width: maxW, height: y + rowH), pts)
    }
}

enum ChatQuestionLayout {
    /// Answered by the server's clock (a parent message after the question), or on this phone just now.
    static func isAnswered(_ m: ChatMessageDTO, chat: [ChatMessageDTO], answeredHere: Set<String>, attempt: Int = 0) -> Bool {
        if let q = m.question, answeredHere.contains("\(q.id)-\(attempt)") { return true }
        return chat.contains { $0.kind == "parent" && $0.createdAt > m.createdAt }
    }

    /// The server's question message repeats the first question's text, and the card shows it with its buttons: while the card is
    /// open that text is left out, so a question is one entry. Once answered or expired the text is the record of what was asked.
    static func showsLeadText(_ m: ChatMessageDTO, answered: Bool) -> Bool {
        guard !m.text.isEmpty else { return false }
        guard let q = m.question, !answered else { return true }
        return q.items.first?.text.trimmingCharacters(in: .whitespacesAndNewlines) != m.text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// Send's look: the sun-yellow glass when there is something to send, the shared disabled look (`disabledGlass`) when not.
private struct SendGlass: ViewModifier {
    let on: Bool
    func body(content: Content) -> some View {
        if on { content.glassEffect(.regular.tint(ChatColors.send).interactive(), in: .circle) } else { content.disabledGlass(in: Circle()) }
    }
}

/// The small centred line for work the app did in the chat ("Logged a feed · 2:35 PM").
enum ChatWorkRow {
    static func text(_ text: String, at: Date, calendar: Calendar = .current) -> String { "\(text) · \(Fmt.time(at, calendar: calendar))" }
}
