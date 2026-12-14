import SwiftUI

struct ChatView: View {
    @Bindable var store: AppStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.inTab) private var inTab
    @Environment(\.tabActive) private var tabActive
    @Environment(\.openBabySettings) private var openBabySettings
    @State private var babyToast: BabySwitcher.Toast?
    @State private var input = ""
    /// Questions whose last answer was given on this phone (key: question id and attempt). The card is gone then, so the text must not stay hidden if the clocks disagree.
    @State private var answeredHere: Set<String> = []
    @FocusState private var focused: Bool
    /// A hardware Shift+Return: the next new line is kept, not sent.
    @State private var newlineAllowed = false
    /// Until then, just after a send, the field takes the focus back if anything takes it (the return key ending the editing, the reply
    /// arriving): the keyboard stays up. A tap on the messages or a scroll the parent makes puts it away at once.
    @State private var keepFocusUntil = Date.distantPast
    @State private var atBottom = true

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
        VStack(spacing: 0) {
            header
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 10) {
                        if store.chat.isEmpty {
                            Text("Ask about today's plan, or tell Lull what happened.").font(Theme.ui(15)).foregroundStyle(Theme.textDim)
                                .multilineTextAlignment(.center).padding(.top, 40)
                        }
                        ForEach(rows) { m in row(m).id(m.id) }
                        // the reply on its way: the dots, then its words as they come (an answer to a question shows the dots)
                        if store.chatBusy { StreamingBubble(state: store.chatStream ?? ChatStreamState()) }
                        Color.clear.frame(height: 1).id(ChatScroll.bottomID)
                    }
                    .padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 4)
                }
                // a short thread sits at the bottom, by the input, and the newest row stays in view when the page gets shorter (the keyboard)
                .defaultScrollAnchor(.bottom)
                // a swipe down, or a tap on the messages, puts the keyboard away (and brings the tab bar back)
                .scrollDismissesKeyboard(.interactively)
                .simultaneousGesture(TapGesture().onEnded { keepFocusUntil = .distantPast; focused = false })
                .onScrollPhaseChange { _, phase in if phase == .interacting { keepFocusUntil = .distantPast } }
                .accessibilityIdentifier("chatScroll")
                .onAppear { scrollToNewest(proxy, animated: false) }
                // whether the reader is at the bottom: a growing reply scrolls only then (someone reading above is left alone)
                .onScrollGeometryChange(for: Bool.self) { g in g.visibleRect.maxY >= g.contentSize.height - 48 } action: { _, atBottomNow in atBottom = atBottomNow }
                .onChange(of: ChatScroll.key(rows, busy: store.chatBusy)) { _, _ in
                    if atBottom || rows.last?.kind == "parent" { scrollToNewest(proxy) }
                }
                .onChange(of: store.chatStream?.text) { _, _ in if atBottom { scrollToNewest(proxy, animated: false) } }
                .onChange(of: store.replyAnnouncement) { _, a in
                    // said once, when the reply is complete
                    if let a, tabActive || !inTab { AccessibilityNotification.Announcement(a.text).post() }
                }
                .onChange(of: tabActive) { _, active in if active { scrollToNewest(proxy, animated: false) } }
                .onChange(of: focused) { _, f in
                    if f { scrollToNewest(proxy) } else if Date() < keepFocusUntil { DispatchQueue.main.async { focused = true } }
                }
                .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardDidShowNotification)) { _ in scrollToNewest(proxy) }
            }
            chips
            inputBar
        }
        .background(Backdrop())
        .task { await store.refreshChat() }
        // a message started elsewhere ("Ask about this nap" on Home): in the field to edit and send, never sent by itself
        .task(id: store.chatDraft) {
            guard let d = store.chatDraft else { return }
            input = d; store.chatDraft = nil; focused = true
        }
        // the page stays alive between visits: showing it again pulls the thread again (it may have failed, or another phone wrote)
        .onChange(of: tabActive) { _, active in if active { Task { await store.refreshChat() } } }
    }

    private var rows: [ChatMessageDTO] { Self.collapsed(store.chat) }

    private func scrollToNewest(_ proxy: ScrollViewProxy, animated: Bool = true) {
        // after this layout pass, so a row that just arrived (or the keyboard's inset) is measured
        DispatchQueue.main.async {
            if animated { withAnimation(.easeOut(duration: 0.25)) { proxy.scrollTo(ChatScroll.bottomID, anchor: .bottom) } }
            else { proxy.scrollTo(ChatScroll.bottomID, anchor: .bottom) }
        }
    }

    /// "Ask Lull" and the state pill, as in the mock; Done when the page is a sheet.
    private var header: some View {
        VStack(spacing: 6) {
        HStack(spacing: 10) {
            Text("Ask Lull").font(Theme.display(26, weight: .semibold)).foregroundStyle(Theme.text)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 8)
            if !inTab { Button("Done") { dismiss() }.font(Theme.ui(16, weight: .semibold)).foregroundStyle(ChatColors.action).accessibilityIdentifier("closeChat") }
        }
        // whose chat this is: the same chip and switcher as Home, and the baby's state
        HStack(spacing: 10) {
            BabyChip(store: store, onSwitch: { t in withAnimation { babyToast = t } }, openSettings: openBabySettings)
            Spacer(minLength: 8)
            TimelineView(.periodic(from: .now, by: 30)) { _ in
                let now = store.now
                HStack(spacing: 7) {
                    Circle().fill(ChatColors.pillDot).frame(width: 8, height: 8)
                    Text(ChatHeader.pillText(store.home, now: now)).font(Theme.ui(13.5, weight: .semibold)).foregroundStyle(Theme.text).oneLine()
                }
                .padding(.horizontal, 12).padding(.vertical, 6)
                .background(Capsule().fill(ChatColors.pill))
                .accessibilityElement(children: .combine).accessibilityIdentifier("chatStatePill")
            }
        }
        BabyToastSlot(toast: $babyToast, store: store)
        }
        .frame(minHeight: 44).padding(.horizontal, 20).padding(.top, 4)
    }

    /// A bubble with a small corner on the speaker's side, as in the mock.
    static func bubble(mine: Bool) -> UnevenRoundedRectangle {
        UnevenRoundedRectangle(topLeadingRadius: 20, bottomLeadingRadius: mine ? 20 : 6, bottomTrailingRadius: mine ? 6 : 20, topTrailingRadius: 20, style: .continuous)
    }

    @ViewBuilder private func row(_ m: ChatMessageDTO) -> some View {
        switch m.kind {
        case _ where m.isDoctorLine:
            DoctorLine(text: m.text)
        case "parent":
            Text(m.text).font(Theme.ui(15.5, weight: .medium)).lineSpacing(3).foregroundStyle(ChatColors.onSent)
                .padding(.horizontal, 14).padding(.vertical, 11).background(Self.bubble(mine: true).fill(ChatColors.sent))
                .frame(maxWidth: .infinity, alignment: .trailing).padding(.leading, 56).accessibilityIdentifier("parentText")
        case "work":
            Text("\(m.text) · \(Fmt.clock(m.createdAt))").font(Theme.ui(12)).foregroundStyle(Theme.textDim)
                .frame(maxWidth: .infinity).padding(.vertical, 2).accessibilityIdentifier("workRow")
        case "receipt":
            HStack {
                Image(systemName: m.undone ? "arrow.uturn.backward.circle" : "checkmark.circle.fill").foregroundStyle(Theme.sun)
                Text(m.text).font(Theme.ui(14)).foregroundStyle(Theme.text).strikethrough(m.undone)
                Spacer()
                if m.undo != nil && !m.undone {
                    Button("Undo") { store.undo(m) }.font(Theme.ui(14, weight: .semibold)).foregroundStyle(ChatColors.action).accessibilityIdentifier("undo")
                } else if m.undone { Text("Undone").font(Theme.ui(12)).foregroundStyle(Theme.textDim) }
            }
            .padding(.horizontal, 14).padding(.vertical, 10)
            .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Theme.card))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Theme.line))
            .accessibilityElement(children: .contain).accessibilityIdentifier("receipt")
        case "question":
            let answered = ChatQuestionLayout.isAnswered(m, chat: store.chat, answeredHere: answeredHere, attempt: store.answerAttempt)
            VStack(alignment: .leading, spacing: 8) {
                if ChatQuestionLayout.showsLeadText(m, answered: answered) { Text(m.text).font(Theme.ui(15.5)).lineSpacing(3).accessibilityIdentifier("chatQuestionText") }
                if let q = m.question { ChatQuestion(question: q, answered: answered) { a in answeredHere.insert("\(q.id)-\(store.answerAttempt)"); Task { await store.answer(q, answers: a) } }.id("\(q.id)-\(store.answerAttempt)") }
            }
            .padding(.horizontal, 14).padding(.vertical, 12).background(Self.bubble(mine: false).fill(Theme.lavenderSolid)).foregroundStyle(.white)
            .frame(maxWidth: .infinity, alignment: .leading).accessibilityIdentifier("chatQuestion")
        default:
            Text(m.text).font(Theme.ui(15.5)).lineSpacing(3).foregroundStyle(Theme.text)
                .padding(.horizontal, 14).padding(.vertical, 11)
                .background(Self.bubble(mine: false).fill(Theme.card))
                .overlay(Self.bubble(mine: false).stroke(Theme.line))
                .frame(maxWidth: .infinity, alignment: .leading).padding(.trailing, 56).accessibilityIdentifier("modelText")
        }
    }

    private var chips: some View {
        HStack(spacing: 8) {
            if !store.statusActive("teething") {
                Button { Task { await store.send("I think \(store.ref.contraction) teething") } } label: { Text("Teething").suggestion() }.accessibilityIdentifier("chip.teething")
            }
            if !store.statusActive("unwell") {
                Button { Task { await store.send("\(store.ref.Subject) \(store.ref.pronoun == .they ? "seem" : "seems") unwell") } } label: { Text("Unwell").suggestion() }.accessibilityIdentifier("chip.unwell")
            }
            Spacer()
        }.padding(.horizontal, 16).padding(.top, 6).padding(.bottom, 8)
    }

    private var canSend: Bool { ChatComposer.canSend(input, busy: store.chatBusy) }

    /// The field's height with one line, and the send button's: they match, the button at the bottom as the field grows (as Messages).
    static let fieldHeight: CGFloat = 52

    /// The input is glass: the field in a glass capsule, Send a tinted glass circle as tall as the one-line field.
    /// The keyboard's return key reads Send and sends; on a hardware keyboard Return sends and Shift+Return adds a line.
    private var inputBar: some View {
        GlassEffectContainer(spacing: 8) {
            HStack(alignment: .bottom, spacing: 8) {
                HStack(alignment: .bottom, spacing: 8) {
                    TextField("Message", text: $input, prompt: Text("Ask about sleep, feeds…").foregroundStyle(.secondary), axis: .vertical)
                        .lineLimit(1...4).focused($focused).font(Theme.ui(15.5)).foregroundStyle(.primary).tint(ChatColors.action)
                        .padding(.vertical, 15).accessibilityIdentifier("chatInput").submitLabel(.send)
                        // a hardware keyboard: Return sends, Shift+Return lets the line through
                        .onKeyPress(.return, phases: .down) { press in
                            if press.modifiers.contains(.shift) { newlineAllowed = true; return .ignored }
                            send(); return .handled
                        }
                        // the on-screen keyboard's return (Send) arrives as a typed new line: it sends instead
                        .onChange(of: input) { old, new in
                            if newlineAllowed { newlineAllowed = false; return }
                            if let text = ChatComposer.returnPressed(old: old, new: new) { input = text; send() }
                        }
                }
                .padding(.leading, 18).padding(.trailing, 6).frame(minHeight: Self.fieldHeight)
                .glassEffect(.regular.interactive(), in: .rect(cornerRadius: 26))
                .accessibilityElement(children: .contain).accessibilityIdentifier("chatField")
                Button(action: send) {
                    Image(systemName: "arrow.up").font(.system(size: 17, weight: .bold)).foregroundStyle(ChatColors.onSend)
                        .frame(width: Self.fieldHeight, height: Self.fieldHeight)
                        .contentShape(Circle())   // the whole circle is the target (52 pt, over the 44 pt minimum)
                }
                .buttonStyle(.plain)
                .glassEffect(.regular.tint(ChatColors.send).interactive(), in: .circle)
                .opacity(canSend ? 1 : 0.45).disabled(!canSend)
                .accessibilityLabel("Send").accessibilityIdentifier("chatSend")
            }
        }
        .padding(.horizontal, 16).padding(.bottom, 8)
    }

    /// Sends and keeps the keyboard up (as Messages): scrolling the conversation is what puts it away.
    private func send() {
        guard canSend else { return }
        let t = input; input = ""
        // the button's tap, the return key ending the field's editing or the reply arriving can take the focus: it comes back for
        // the next two seconds (see keepFocusUntil), so the keyboard stays up
        keepFocusUntil = Date().addingTimeInterval(2)
        focused = true
        Task { await store.send(t) }
    }
}

/// The composer's rules, apart from the view.
enum ChatComposer {
    /// The on-screen keyboard's return (shown as Send) in a multi-line field types a new line: when that one new line is the only
    /// change, it was a send. Returns the text without it; nil for any other change (a letter, a paste, a deletion).
    static func returnPressed(old: String, new: String) -> String? {
        let o = Array(old), n = Array(new)
        guard n.count == o.count + 1 else { return nil }
        var i = 0
        while i < o.count && o[i] == n[i] { i += 1 }
        guard n[i] == "\n", Array(n[(i + 1)...]) == Array(o[i...]) else { return nil }
        return old
    }

    /// Something to send (not only spaces or new lines), and no reply on its way.
    static func canSend(_ text: String, busy: Bool) -> Bool { !busy && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
}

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

    var body: some View {
        if answered || answers.count >= question.items.count { EmptyView() }
        else {
            let item = question.items[answers.count]
            VStack(alignment: .leading, spacing: 8) {
                Text(item.text).font(Theme.ui(16, weight: .semibold))
                FlowRow(spacing: 8) {
                    ForEach(item.options, id: \.self) { o in
                        Button { add(QuestionAnswer(itemId: item.id, option: o, text: nil, skipped: false)) } label: {
                            Text(o).font(Theme.ui(14, weight: .medium)).foregroundStyle(Theme.lavenderSolid)
                                .padding(.horizontal, 12).frame(minHeight: 40).background(Capsule().fill(.white))
                        }.accessibilityIdentifier("chatOption.\(o)")
                    }
                    Button("Skip") { add(QuestionAnswer(itemId: item.id, option: nil, text: nil, skipped: true)) }.foregroundStyle(.white.opacity(0.8))
                }
                if item.allowText {
                    HStack {
                        TextField("Or type", text: $text).textFieldStyle(.roundedBorder).foregroundStyle(.black)
                        Button("Send") { add(QuestionAnswer(itemId: item.id, option: nil, text: text, skipped: false)); text = "" }.disabled(text.isEmpty)
                    }
                }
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
