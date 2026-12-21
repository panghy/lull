import SwiftUI

// MARK: LUL-81: the bottle follow-up card

/// When a bottle is logged as finished, Home asks how it went: "How did the 4:10 bottle go?", "120 ml formula", with Took it all, Took less
/// and Didn't take it. In the decision card's place, for 20 minutes after the bottle ended; gone earlier once answered (on any phone: the
/// answer is the bottle's `followUp`) or when the next feed starts. Never for a bottle saved with "They didn't finish" already on.
/// The answer is kept on the bottle (taken and offered, as the "didn't finish" switch keeps them), so the planner sees it as a fact. Took it
/// all, and Took less of at least half, are quiet (the server makes no model call); under half, and Didn't take it, re-plan.
enum BottleFollowUp {
    /// How long the card asks after the bottle ended.
    static let window: TimeInterval = 20 * 60
    /// "Noted" folds away after this.
    static let notedFor: TimeInterval = 2
    /// "Got it. Next feed moved to ~3:10" stays this long after the new plan came (and at least this long after the answer).
    static let movedFor: TimeInterval = 10
    /// "Updating the plan…" waits at most this long for the new plan.
    static let waitAtMost: TimeInterval = 60

    enum Answer: String { case all, less, none }

    static func offered(_ e: EventDTO) -> Double? { e.payload["offeredMl"]?.doubleValue }
    static func taken(_ e: EventDTO) -> Double? { e.payload["takenMl"]?.doubleValue }
    /// The amount logged: what was taken (equal to offered for a finished bottle), else offered.
    static func loggedMl(_ e: EventDTO) -> Double { taken(e) ?? offered(e) ?? 0 }

    /// "They didn't finish": taken under offered.
    static func didntFinish(_ e: EventDTO) -> Bool {
        guard let o = offered(e), let t = taken(e) else { return false }
        return t < o
    }

    /// The bottle the card asks about now, if any: the latest feed is a bottle that ended in the last 20 minutes, not answered, not saved
    /// as unfinished. A feed started since (a bottle, or a breast feed running or done) takes its place.
    static func bottle(events: [EventDTO], now: Date) -> EventDTO? {
        let feeds = events.filter { !$0.deleted && ($0.type == EventKind.bottle || $0.type == EventKind.breast) && $0.start <= now }
        guard let last = feeds.max(by: { ($0.start, $0.id) < ($1.start, $1.id) }), last.type == EventKind.bottle,
              let end = last.end, end <= now, now.timeIntervalSince(end) < window,
              last.payload["followUp"] == nil, !didntFinish(last) else { return nil }
        return last
    }

    /// Re-plan when under half of what was offered was taken; at half or more it is a quiet fact (the server's rule, LUL-81).
    static func replans(offered: Double, taken: Double) -> Bool { taken * 2 < offered }
    static func replans(_ e: EventDTO) -> Bool {
        guard let o = offered(e) else { return false }
        return replans(offered: o, taken: taken(e) ?? o)
    }

    /// The bottle with the answer: Took it all, finished (taken = offered); Took less, the two amounts given (taken never above offered);
    /// Didn't take it, taken 0 of what was offered.
    static func answered(_ e: EventDTO, _ a: Answer, offered o: Int? = nil, took t: Int? = nil) -> EventDTO {
        var e = e
        let logged = loggedMl(e)
        let off = offered(e) ?? logged
        switch a {
        case .all:
            let full = max(off, logged)
            e.payload["offeredMl"] = .number(full); e.payload["takenMl"] = .number(full)
        case .less:
            let newOffered = o.map(Double.init) ?? off
            e.payload["offeredMl"] = .number(newOffered)
            e.payload["takenMl"] = .number(min(newOffered, t.map(Double.init) ?? logged))
        case .none:
            e.payload["offeredMl"] = .number(off); e.payload["takenMl"] = .number(0)
        }
        e.payload["followUp"] = .string(a.rawValue)
        return e
    }

    /// "How did the 4:10 bottle go?": the logged time, in the app's time style.
    static func title(_ e: EventDTO, calendar: Calendar) -> String { "How did the \(Fmt.clock(e.start, calendar: calendar)) bottle go?" }
    /// "120 ml formula": the bottle as given (offered; the same as taken for a finished one, and still that after an answer) and the milk.
    static func detail(_ e: EventDTO, unit: VolumeUnit) -> String {
        let amount = unit.format(offered(e) ?? loggedMl(e))
        guard let milk = e.payload["milk"]?.stringValue, !milk.isEmpty else { return amount }
        return "\(amount) \(milk.replacingOccurrences(of: "_", with: " "))"
    }
    /// After a re-plan: "Got it. Next feed moved to ~3:10".
    static func movedText(next: Date?, calendar: Calendar) -> String {
        guard let next else { return "Got it. The plan is updated." }
        return "Got it. Next feed moved to ~\(Fmt.clock(next, calendar: calendar))"
    }
    /// The plan's next feed after `after`: its likely time.
    static func nextFeed(rows: [PlanRow], after: Date) -> Date? {
        rows.filter { ($0.kind == PlanKind.feed || $0.kind == PlanKind.dreamFeed) && $0.likely > after }.map(\.likely).min()
    }
}

/// Took less: "Offered" and "Took", both from the logged amount. Took never goes above Offered (lowering Offered pulls it down); Save only
/// once Took is under Offered.
struct TookLessDraft: Equatable {
    var offered: Int
    var took: Int
    init(event: EventDTO) {
        let ml = Int(BottleFollowUp.loggedMl(event).rounded())
        offered = ml; took = ml
    }
    var canSave: Bool { took < offered }
    // stub (tests first): filled in by the fix commit
    var answer: BottleFollowUp.Answer { .less }
    var saveTitle: String { "Save" }
    mutating func stepOffered(by delta: Double, unit: VolumeUnit) {
        offered = BottleAmount.stepped(offered, by: delta, unit: unit)
        took = min(took, offered)
    }
    mutating func stepTook(by delta: Double, unit: VolumeUnit) {
        took = min(offered, BottleAmount.stepped(took, by: delta, unit: unit))
    }
}

/// An answer given on this phone: what the card shows after it (Noted, Updating the plan…, the new time).
struct BottleAnswer: Equatable {
    var eventID: String
    var answer: BottleFollowUp.Answer
    var at: Date
    var replans: Bool
    /// The plan's rows when it was answered: a re-planning answer waits until they change.
    var rowsBefore: [PlanRow]
    /// When the new plan came.
    var planAt: Date?
}

struct BottleFollowUpCard: Equatable {
    enum Phase: Equatable { case asking, noted, updating, moved(String) }
    var event: EventDTO
    var phase: Phase
}

extension AppStore {
    /// The card on Home now, if any: an answer's line while it lasts, else the question.
    func bottleFollowUp(now: Date) -> BottleFollowUpCard? {
        _ = bottleTick   // redrawn when a line runs out
        if let a = bottleAnswer, let e = event(id: a.eventID), e.payload["followUp"] != nil {
            if !a.replans {
                if now.timeIntervalSince(a.at) < BottleFollowUp.notedFor { return BottleFollowUpCard(event: e, phase: .noted) }
            } else if let planAt = a.planAt {
                if now < max(planAt, a.at).addingTimeInterval(BottleFollowUp.movedFor) {
                    let next = BottleFollowUp.nextFeed(rows: plan?.rows ?? [], after: e.end ?? e.start)
                    return BottleFollowUpCard(event: e, phase: .moved(BottleFollowUp.movedText(next: next, calendar: calendar)))
                }
            } else if now.timeIntervalSince(a.at) < BottleFollowUp.waitAtMost {
                return BottleFollowUpCard(event: e, phase: .updating)
            }
        }
        return BottleFollowUp.bottle(events: events, now: now).map { BottleFollowUpCard(event: $0, phase: .asking) }
    }

    /// Answers the card. The first answer wins: a bottle already answered (here or on another phone) is left as it is. Undo puts the bottle
    /// back as it was logged, and the card asks again.
    func answerBottle(_ e: EventDTO, _ answer: BottleFollowUp.Answer, offered: Int? = nil, took: Int? = nil) {
        guard let current = event(id: e.id), current.payload["followUp"] == nil else { return }
        let new = BottleFollowUp.answered(current, answer, offered: offered, took: took)
        let replans = BottleFollowUp.replans(new)
        bottleAnswer = BottleAnswer(eventID: current.id, answer: answer, at: now, replans: replans, rowsBefore: plan?.rows ?? [])
        update(new)
        lastSaved = SavedLine(text: Self.bottleSavedText(answer), eventIDs: [], at: now, revert: current)
        redrawBottleCard(after: replans ? BottleFollowUp.waitAtMost : BottleFollowUp.notedFor)
    }

    static func bottleSavedText(_ a: BottleFollowUp.Answer) -> String {
        switch a {
        case .all: "Bottle finished"
        case .less: "Bottle updated"
        case .none: "Bottle not taken"
        }
    }

    /// The plan changed: a re-planning answer that was waiting has its new time now.
    func bottlePlanChanged() {
        guard var a = bottleAnswer, a.replans, a.planAt == nil, (plan?.rows ?? []) != a.rowsBefore else { return }
        a.planAt = now
        bottleAnswer = a
        redrawBottleCard(after: BottleFollowUp.movedFor)
    }

    /// Undo of an answer: the card's line goes, the bottle is put back.
    func clearBottleAnswer(eventID: String) {
        if bottleAnswer?.eventID == eventID { bottleAnswer = nil }
    }

    private func redrawBottleCard(after seconds: TimeInterval) {
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds + 0.1))
            self?.bottleTick &+= 1
        }
    }
}

// MARK: The card

/// The follow-up on Home, styled as the decision cards: a light glass card, the bottle glyph before the question, the amount under it, and
/// three flat pills (Took it all emphasized). After an answer, its one line: "Noted", "Updating the plan…", or the new time.
struct BottleFollowUpBanner: View {
    let card: BottleFollowUpCard
    let unit: VolumeUnit
    let calendar: Calendar
    var onAnswer: (BottleFollowUp.Answer) -> Void
    var onTookLess: () -> Void
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private var tint: Color { Theme.accent }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                RingEntryGlyph(kind: .bottle(ml: nil, milk: nil), size: 20, outline: false)
                    .alignmentGuide(.firstTextBaseline) { $0[.bottom] - 3 }.accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(BottleFollowUp.title(card.event, calendar: calendar)).font(Theme.ui(16, weight: .medium)).foregroundStyle(Theme.text)
                        .fixedSize(horizontal: false, vertical: true).accessibilityIdentifier("bottleFollowUp.title")
                    Text(BottleFollowUp.detail(card.event, unit: unit)).font(Theme.ui(14)).foregroundStyle(Theme.textDim)
                        .fixedSize(horizontal: false, vertical: true).accessibilityIdentifier("bottleFollowUp.detail")
                }
            }
            switch card.phase {
            case .asking: choices
            case .noted: line("Noted", icon: "checkmark.circle.fill")
            case .updating:
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Updating the plan…").font(Theme.ui(15)).foregroundStyle(Theme.text)
                }.accessibilityElement(children: .combine).accessibilityIdentifier("bottleFollowUp.line")
            case .moved(let text): line(text, icon: "clock.arrow.circlepath")
            }
        }
        .padding(14).frame(maxWidth: .infinity, alignment: .leading)
        .glassEffect(.regular.tint(tint.opacity(0.08)), in: .rect(cornerRadius: 26))
        .overlay(RoundedRectangle(cornerRadius: 26, style: .continuous).stroke(.white.opacity(0.28), lineWidth: 0.75))
        .accessibilityElement(children: .contain).accessibilityIdentifier("bottleFollowUp")
    }

    private func line(_ text: String, icon: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: icon).foregroundStyle(tint).accessibilityHidden(true)
            Text(text).font(Theme.ui(15, weight: .medium)).foregroundStyle(Theme.text).fixedSize(horizontal: false, vertical: true)
        }.accessibilityElement(children: .combine).accessibilityIdentifier("bottleFollowUp.line")
    }

    private struct Choice { let title: String; let id: String; let primary: Bool; let act: () -> Void }

    @ViewBuilder private var choices: some View {
        let a = [Choice(title: "Took it all", id: "all", primary: true) { onAnswer(.all) },
                 Choice(title: "Took less", id: "less", primary: false) { onTookLess() },
                 Choice(title: "Didn't take it", id: "none", primary: false) { onAnswer(.none) }]
        if Theme.stacksRows(dynamicTypeSize) {
            VStack(spacing: 8) { ForEach(a.indices, id: \.self) { pill(a[$0], fill: true) } }
        } else {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { ForEach(a.indices, id: \.self) { pill(a[$0], fill: false) } }
                VStack(spacing: 8) {
                    pill(a[0], fill: true)
                    HStack(spacing: 8) { pill(a[1], fill: true); pill(a[2], fill: true) }
                }
                VStack(spacing: 8) { ForEach(a.indices, id: \.self) { pill(a[$0], fill: true) } }
            }
        }
    }

    private func pill(_ c: Choice, fill: Bool) -> some View {
        Button { Haptics.ok(); c.act() } label: {
            Text(c.title).font(Theme.ui(15, weight: .semibold)).foregroundStyle(Theme.text).lineLimit(1).fixedSize()
                .padding(.horizontal, 14).frame(maxWidth: fill ? .infinity : nil, minHeight: 44)
                .background(Capsule().fill(c.primary ? tint.opacity(0.3) : .white.opacity(0.08)))
                .overlay(Capsule().stroke(c.primary ? tint : .white.opacity(0.18), lineWidth: c.primary ? 1.5 : 0.5))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain).accessibilityIdentifier("bottleFollowUp.\(c.id)")
    }
}

/// Took less: two steppers, "Offered" and "Took", and Save (off until Took is under Offered).
struct TookLessSheet: View {
    let event: EventDTO
    let unit: VolumeUnit
    var onSave: (TookLessDraft) -> Void
    @State private var draft: TookLessDraft
    @Environment(\.dismiss) private var dismiss

    init(event: EventDTO, unit: VolumeUnit, onSave: @escaping (TookLessDraft) -> Void) {
        self.event = event; self.unit = unit; self.onSave = onSave
        _draft = State(initialValue: TookLessDraft(event: event))
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 24) {
                    BottleStepper(title: "Offered", text: unit.format(draft.offered), idPrefix: "tookLess.offered", unit: unit) { draft.stepOffered(by: $0, unit: unit) }
                    BottleStepper(title: "Took", text: unit.format(draft.took), idPrefix: "tookLess.took", unit: unit) { draft.stepTook(by: $0, unit: unit) }
                }.padding(.vertical, 20).padding(.horizontal, 16)
            }
            .navigationTitle("Took less").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.accessibilityIdentifier("tookLess.cancel") }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { onSave(draft); dismiss() }.disabled(!draft.canSave).accessibilityIdentifier("tookLess.save")
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}
