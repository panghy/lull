import SwiftUI

struct ChatView: View {
    @Bindable var store: AppStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.inTab) private var inTab
    @Environment(\.tabActive) private var tabActive
    @State private var input = ""
    /// Questions whose last answer was given on this phone (key: question id and attempt). The card is gone then, so the text must not stay hidden if the clocks disagree.
    @State private var answeredHere: Set<String> = []
    @FocusState private var focused: Bool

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
        NavigationStack {
            VStack(spacing: 0) {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 10) {
                            if store.chat.isEmpty {
                                Text("Ask about today's plan, or tell Lull what happened.").font(Theme.ui(15)).foregroundStyle(Theme.textDim).padding(.top, 40)
                            }
                            ForEach(Self.collapsed(store.chat)) { m in row(m).id(m.id) }
                            if store.chatBusy { ProgressView().padding() }
                        }.padding()
                    }
                    // a swipe down, or a tap on the messages, puts the keyboard away (and brings the tab bar back)
                    .scrollDismissesKeyboard(.interactively)
                    .simultaneousGesture(TapGesture().onEnded { focused = false })
                    .onChange(of: store.chat.count) { _, _ in if let id = Self.collapsed(store.chat).last?.id { withAnimation { proxy.scrollTo(id, anchor: .bottom) } } }
                }
                chips
                inputBar
            }
            .background(Backdrop())
            .navigationTitle("Ask").navigationBarTitleDisplayMode(.inline)
            .toolbar { if !inTab { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() }.accessibilityIdentifier("closeChat") } } }
        }
        .task { await store.refreshChat() }
        // the page stays alive between visits: showing it again pulls the thread again (it may have failed, or another phone wrote)
        .onChange(of: tabActive) { _, active in if active { Task { await store.refreshChat() } } }
    }

    @ViewBuilder private func row(_ m: ChatMessageDTO) -> some View {
        switch m.kind {
        case _ where m.isDoctorLine:
            DoctorLine(text: m.text)
        case "parent":
            Text(m.text).font(Theme.ui(16)).foregroundStyle(Theme.bg)
                .padding(12).background(RoundedRectangle(cornerRadius: 16).fill(Theme.lavender))
                .frame(maxWidth: .infinity, alignment: .trailing).padding(.leading, 50)
        case "work":
            Text("\(m.text) · \(Fmt.clock(m.createdAt))").font(Theme.ui(12)).foregroundStyle(Theme.textDim)
                .frame(maxWidth: .infinity).accessibilityIdentifier("workRow")
        case "receipt":
            HStack {
                Image(systemName: m.undone ? "arrow.uturn.backward.circle" : "checkmark.circle.fill").foregroundStyle(Theme.sun)
                Text(m.text).font(Theme.ui(14)).strikethrough(m.undone)
                Spacer()
                if m.undo != nil && !m.undone {
                    Button("Undo") { store.undo(m) }.font(Theme.ui(14, weight: .semibold)).accessibilityIdentifier("undo")
                } else if m.undone { Text("Undone").font(Theme.ui(12)).foregroundStyle(Theme.textDim) }
            }
            .padding(10).background(RoundedRectangle(cornerRadius: 12).fill(Theme.card))
            .accessibilityElement(children: .contain).accessibilityIdentifier("receipt")
        case "question":
            let answered = ChatQuestionLayout.isAnswered(m, chat: store.chat, answeredHere: answeredHere, attempt: store.answerAttempt)
            VStack(alignment: .leading, spacing: 8) {
                if ChatQuestionLayout.showsLeadText(m, answered: answered) { Text(m.text).font(Theme.ui(15)).accessibilityIdentifier("chatQuestionText") }
                if let q = m.question { ChatQuestion(question: q, answered: answered) { a in answeredHere.insert("\(q.id)-\(store.answerAttempt)"); Task { await store.answer(q, answers: a) } }.id("\(q.id)-\(store.answerAttempt)") }
            }
            .padding(12).background(RoundedRectangle(cornerRadius: 16).fill(Theme.lavenderSolid)).foregroundStyle(.white)
            .frame(maxWidth: .infinity, alignment: .leading).accessibilityIdentifier("chatQuestion")
        default:
            Text(m.text).font(Theme.ui(16)).foregroundStyle(Theme.text)
                .padding(12).background(RoundedRectangle(cornerRadius: 16).fill(Theme.card))
                .frame(maxWidth: .infinity, alignment: .leading).padding(.trailing, 50).accessibilityIdentifier("modelText")
        }
    }

    private var chips: some View {
        HStack(spacing: 8) {
            if !store.statusActive("teething") {
                Button { Task { await store.send("I think \(store.ref.contraction) teething") } } label: { Text("Teething").chip() }.accessibilityIdentifier("chip.teething")
            }
            if !store.statusActive("unwell") {
                Button { Task { await store.send("\(store.ref.Subject) \(store.ref.pronoun == .they ? "seem" : "seems") unwell") } } label: { Text("Unwell").chip() }.accessibilityIdentifier("chip.unwell")
            }
            Spacer()
        }.padding(.horizontal).padding(.vertical, 6)
    }

    private var inputBar: some View {
        HStack(spacing: 10) {
            TextField("Message", text: $input, axis: .vertical).lineLimit(1...4).focused($focused)
                .padding(12).background(RoundedRectangle(cornerRadius: 20).fill(Theme.card))
                .accessibilityIdentifier("chatInput").submitLabel(.send).onSubmit(send)
            Button(action: send) { Image(systemName: "arrow.up.circle.fill").font(.system(size: 36)).foregroundStyle(Theme.lavender) }
                .disabled(input.trimmingCharacters(in: .whitespaces).isEmpty || store.chatBusy).accessibilityIdentifier("chatSend")
        }.padding(.horizontal).padding(.bottom, 8)
    }

    private func send() {
        let t = input; input = ""
        Task { await store.send(t) }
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
