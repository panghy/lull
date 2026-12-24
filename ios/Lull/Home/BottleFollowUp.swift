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
    /// This phone's log or amount/time edit of a bottle (a late back-fill, a correction) restarts the window only this long after the bottle.
    static let loggedLateAtMost: TimeInterval = 60 * 60
    /// The line after an answer ("Noted", the new time) stays as long as its Undo (8 s), then the card goes.
    static var lineFor: TimeInterval { AppStore.savedLineSeconds }
    /// A new time that comes after the Undo ran out is still shown this long.
    static let lateMovedFor: TimeInterval = 3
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

    /// The bottle the card asks about now, if any: the latest feed is a bottle that ended (its start, for one with no end) in the last 20
    /// minutes, or was logged or had its amounts or time edited on this phone in the last 20 (`loggedHere`; a bottle back-filled up to an
    /// hour late still gets its 20 minutes), with an amount, not answered, not saved as unfinished. A feed started since (a bottle, or a
    /// breast feed running or done) takes its place.
    static func bottle(events: [EventDTO], now: Date, loggedHere: (String) -> Date? = { _ in nil }) -> EventDTO? {
        let feeds = events.filter { !$0.deleted && ($0.type == EventKind.bottle || $0.type == EventKind.breast) && $0.start <= now }
        guard let last = feeds.max(by: { ($0.start, $0.id) < ($1.start, $1.id) }), last.type == EventKind.bottle else { return nil }
        let end = last.end ?? last.start
        // Not its last write (`updatedAt`): a sync, a server re-save, a note edit or another phone's edit moves that (round 4). Only this
        // phone's own log or amount/time edit, and only within an hour of the bottle (later, an edit is a correction, not the logging).
        let here = loggedHere(last.id).flatMap { $0 <= end.addingTimeInterval(loggedLateAtMost) ? $0 : nil }
        let from = max(end, here ?? end)
        guard end <= now, now.timeIntervalSince(from) < window, loggedMl(last) > 0 || (offered(last) ?? 0) > 0,
              last.payload["followUp"] == nil, !didntFinish(last) else { return nil }
        return last
    }

    /// When the asking card's window runs out for `e`: 20 minutes after its end, or after this phone's log or amount/time edit.
    static func windowEnds(_ e: EventDTO, loggedHere: Date?) -> Date {
        let end = e.end ?? e.start
        let here = loggedHere.flatMap { $0 <= end.addingTimeInterval(loggedLateAtMost) ? $0 : nil }
        return max(end, here ?? end).addingTimeInterval(window)
    }

    /// Re-plan when under half of what was offered was taken; at half or more it is a quiet fact (the server's rule, LUL-81).
    static func replans(offered: Double, taken: Double) -> Bool { taken * 2 < offered }

    /// An edit of a bottle that counts as logging it again on this phone: its time or amounts changed, neither side answered (an answer
    /// and its Undo are not; a note, the milk, or any other field is not).
    static func restartsWindow(old: EventDTO, new: EventDTO) -> Bool {
        guard new.type == EventKind.bottle, old.payload["followUp"] == nil, new.payload["followUp"] == nil else { return false }
        // Compared as the editor saves them (EventDraft): no end is the start, and a bottle with one amount gets both (offered = max(taken, offered)),
        // so a note or milk edit of a bottle chat logged does not look like an amount/time edit.
        func shape(_ e: EventDTO) -> [Double] {
            let logged = loggedMl(e)
            return [e.start.timeIntervalSince1970, (e.end ?? e.start).timeIntervalSince1970, logged, offered(e) ?? logged]
        }
        return shape(old) != shape(new)
    }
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
            let full = o.map(Double.init) ?? max(off, logged)
            e.payload["offeredMl"] = .number(full); e.payload["takenMl"] = .number(full)
        case .less:
            let newOffered = o.map(Double.init) ?? off
            e.payload["offeredMl"] = .number(newOffered)
            e.payload["takenMl"] = .number(min(newOffered, t.map(Double.init) ?? logged))
        case .none:
            e.payload["offeredMl"] = .number(o.map(Double.init) ?? off); e.payload["takenMl"] = .number(0)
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

/// Took less: "Offered" and "Took", both from the logged amount. Took never goes above Offered (lowering Offered pulls it down). Save is
/// the answer Took gives: Took = Offered is Took it all (and Save says so), Took = 0 is Didn't take it, in between Took less.
struct TookLessDraft: Equatable {
    var offered: Int
    var took: Int
    init(event: EventDTO) {
        let ml = Int(BottleFollowUp.loggedMl(event).rounded())
        offered = ml; took = ml
    }
    var answer: BottleFollowUp.Answer { took >= offered ? .all : took <= 0 ? .none : .less }
    var saveTitle: String { answer == .all ? "Took it all" : "Save" }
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
    /// When a plan that saw the answer came (its `logRev` reached the answer's revision): "Updating the plan…" ends then.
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
                if now.timeIntervalSince(a.at) < BottleFollowUp.lineFor { return BottleFollowUpCard(event: e, phase: .noted) }
            } else if let planAt = a.planAt {
                if now < max(a.at.addingTimeInterval(BottleFollowUp.lineFor), planAt.addingTimeInterval(BottleFollowUp.lateMovedFor)) {
                    let next = BottleFollowUp.nextFeed(rows: plan?.rows ?? [], after: e.end ?? e.start)
                    return BottleFollowUpCard(event: e, phase: .moved(BottleFollowUp.movedText(next: next, calendar: calendar)))
                }
            } else if now.timeIntervalSince(a.at) < BottleFollowUp.waitAtMost {
                return BottleFollowUpCard(event: e, phase: .updating)
            }
        }
        guard let asking = BottleFollowUp.bottle(events: events, now: now, loggedHere: bottleLoggedHere) else { return nil }
        // the minute timeline alone would leave the card up to a minute past its 20: redraw when it runs out (once per deadline)
        let until = BottleFollowUp.windowEnds(asking, loggedHere: bottleLoggedHere(asking.id))
        if bottleRedrawFor != until, until > now { bottleRedrawFor = until; redrawBottleCard(after: until.timeIntervalSince(now)) }
        return BottleFollowUpCard(event: asking, phase: .asking)
    }

    /// What the pinned slot above the big buttons shows now: the first of the decision card, the bottle follow-up, the question card, the
    /// headline/status. One state evaluation, so when a card leaves the next one is already the answer (never an empty slot while a
    /// headline exists).
    func homeSlot(home h: HomeModel, now: Date) -> HomeSlot {
        if homeDecision(now: now) != nil { return .decision }
        if let c = bottleFollowUp(now: now) { return .bottle(c) }
        if let q = question, q.expiresAt > now { return .question }
        return headlineLine(h, now: now) != nil ? .headline : .none
    }

    /// The headline: Home's own line, else the planner's status line (unless stale for the current night, LUL-163).
    func headlineLine(_ h: HomeModel, now: Date) -> HomeModel.HeadlineLine? {
        h.headlineLine(now: now, calendar: calendar, baby: ref, plan: plan, feeds: feedPredictions)
            ?? (HomeModel.isStatusLineStaleForNight(home: h, plan: plan, now: now) ? nil : visibleStatusLine.map(HomeModel.HeadlineLine.init))
    }

    /// Answers the card. The first answer wins: a bottle already answered (here or on another phone) is left as it is. Undo puts the bottle
    /// back as it was logged, and the card asks again.
    func answerBottle(_ e: EventDTO, _ answer: BottleFollowUp.Answer, offered: Int? = nil, took: Int? = nil) {
        guard let current = event(id: e.id), current.payload["followUp"] == nil else { return }
        let new = BottleFollowUp.answered(current, answer, offered: offered, took: took)
        let replans = BottleFollowUp.replans(new)
        bottleAnswer = BottleAnswer(eventID: current.id, answer: answer, at: now, replans: replans)
        update(new)
        lastSaved = SavedLine(text: Self.bottleSavedText(answer), eventIDs: [], at: now, revert: current)
        redrawBottleCard(after: replans ? BottleFollowUp.waitAtMost : BottleFollowUp.lineFor)
    }

    static func bottleSavedText(_ a: BottleFollowUp.Answer) -> String {
        switch a {
        case .all: "Bottle finished"
        case .less: "Bottle updated"
        case .none: "Bottle not taken"
        }
    }

    /// A plan came, or a write was answered: a re-planning answer that was waiting has its new time once the plan in force saw the
    /// answer (its `logRev` reached the answer's revision; the rows may be the same).
    func bottlePlanChanged() {
        guard var a = bottleAnswer, a.replans, a.planAt == nil, let p = plan, let e = event(id: a.eventID),
              feedKnowledge.planSaw(e, plan: p) else { return }
        a.planAt = now
        bottleAnswer = a
        redrawBottleCard(after: max(a.at.addingTimeInterval(BottleFollowUp.lineFor).timeIntervalSince(now), BottleFollowUp.lateMovedFor))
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

/// What the pinned slot above the big buttons holds, in order: decision, bottle follow-up, question, headline.
enum HomeSlot: Equatable { case decision, bottle(BottleFollowUpCard), question, headline, none }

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

    private var stacked: Bool { Theme.stacksRows(dynamicTypeSize) }

    private func pill(_ c: Choice, fill: Bool) -> some View {
        Button { Haptics.ok(); c.act() } label: {
            // a row of pills keeps each on one line (ViewThatFits stacks them when they do not fit); stacked at the accessibility sizes,
            // a long title may wrap. Took it all has a tinted fill, never a ring: nothing looks picked before a tap.
            Text(c.title).font(Theme.ui(15, weight: .semibold)).foregroundStyle(Theme.text)
                .lineLimit(stacked ? nil : 1).multilineTextAlignment(.center)
                .fixedSize(horizontal: !stacked, vertical: stacked)
                .padding(.horizontal, 14).padding(.vertical, stacked ? 10 : 0).frame(maxWidth: fill ? .infinity : nil, minHeight: 44)
                .background(Capsule().fill(c.primary ? tint.opacity(0.22) : .white.opacity(0.08)))
                .overlay(Capsule().stroke(.white.opacity(0.18), lineWidth: 0.5))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain).accessibilityIdentifier("bottleFollowUp.\(c.id)")
    }
}

/// Took less: two steppers, "Offered" and "Took", and Save (Took it all when Took = Offered; Didn't take it when Took = 0). A medium sheet.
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
            // centred in the medium sheet (no empty band under the steppers); it still scrolls at large text sizes
            GeometryReader { proxy in
                ScrollView {
                    VStack(spacing: 16) {
                        BottleStepper(title: "Offered", text: unit.format(draft.offered), idPrefix: "tookLess.offered", unit: unit) { draft.stepOffered(by: $0, unit: unit) }
                        BottleStepper(title: "Took", text: unit.format(draft.took), idPrefix: "tookLess.took", unit: unit) { draft.stepTook(by: $0, unit: unit) }
                    }
                    .padding(.vertical, 12).padding(.horizontal, 16)
                    .frame(maxWidth: .infinity, minHeight: proxy.size.height)
                }
                .scrollBounceBehavior(.basedOnSize)
            }
            .navigationTitle("Took less").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.accessibilityIdentifier("tookLess.cancel") }
                ToolbarItem(placement: .confirmationAction) {
                    Button(draft.saveTitle) { onSave(draft); dismiss() }.disabled(draft.offered <= 0).accessibilityIdentifier("tookLess.save")
                }
            }
        }
        .presentationDetents([.medium])
    }
}
