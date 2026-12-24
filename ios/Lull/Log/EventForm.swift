import SwiftUI

struct EventDraft: Equatable {
    var type: String = EventKind.diaper
    var start: Date
    var end: Date?
    var diaper = "wet"
    /// What was taken (a bottle), in ml as typed; "" for none.
    var ml = "120"
    /// What was offered, when he did not finish; "" when it is the same as taken.
    var offered = ""
    /// He did not finish the bottle: offered is more than taken.
    var unfinished = false
    var milk = "formula"
    /// left, right or both (a breast feed).
    var side = "left"
    /// The side the feed ended on, when both were used: it goes last in `sides`.
    var endedOn = "right"
    /// Feeding minutes on each side (`sideSeconds`). Empty for a feed without them (a past feed, another phone): none are invented.
    var sideMinutes: [String: Int] = [:]
    /// The seconds per side the feed was opened with. A side whose minutes were not changed is saved with these, not with its
    /// rounded minutes.
    private(set) var openedSideSeconds: [String: Double] = [:]
    var text = ""
    /// The note on a feed, a diaper or a sleep (`payload.note`), as typed.
    var note = ""
    var location = "crib"
    var source = "tap"
    var extra: [String: JSONValue] = [:]

    /// Types that can have an end. The others are instant: saved with `end == start`.
    static let typesWithEnd: Set<String> = [EventKind.sleep, EventKind.breast]

    init(now: Date) { start = now }

    init(event e: EventDTO) {
        type = e.type; start = e.start; end = e.end; extra = e.payload; source = e.source
        diaper = e.text("kind") ?? "wet"; milk = (e.text("milk") ?? "formula").replacingOccurrences(of: "_", with: " ")
        // An event with no amount shows none, so saving it does not invent one.
        if let n = (e.payload["takenMl"] ?? e.payload["offeredMl"])?.doubleValue { ml = n == n.rounded() ? String(Int(n)) : String(n) } else { ml = "" }
        if let o = e.payload["offeredMl"]?.doubleValue, let t = e.payload["takenMl"]?.doubleValue, o > t {
            offered = o == o.rounded() ? String(Int(o)) : String(o); unfinished = true
        }
        let sides = (e.payload["sides"]?.arrayValue ?? []).compactMap(\.stringValue)
        side = sides.count > 1 ? "both" : (sides.first ?? "left")
        if sides.count > 1, let last = sides.last { endedOn = last }
        if let per = e.payload["sideSeconds"]?.objectValue {
            for (k, v) in per { if let s = v.doubleValue { sideMinutes[k] = Self.minutes(s); openedSideSeconds[k] = s } }
        }
        text = e.text("text") ?? ""; location = e.text("location") ?? "crib"
        note = e.text("note") ?? ""
    }

    var hasEnd: Bool { Self.typesWithEnd.contains(type) }

    // MARK: The times card (LUL-78)

    /// The switch in the times card, as on the Log sheet: on means it is still going (no end yet).
    static func stillLabel(type: String) -> String { type == EventKind.sleep ? "Still asleep" : "Still feeding" }
    /// The end's label, under the switch while it is off.
    static func endLabel(type: String) -> String { type == EventKind.sleep ? "Woke up" : "Ended" }
    var isStillGoing: Bool { end == nil }
    /// On: no end. Off: it ended now, or at the start when that is later.
    mutating func setStillGoing(_ on: Bool, now: Date) { end = on ? nil : max(now, start) }

    /// The line under the times card: "Slept 1 h 27 min" or "Asleep for 11 h 26 min"; a breast feed's "Fed 22 min" (with its pauses)
    /// once it has ended, "Feeding for 22 min" while "Still feeding" is on (LUL-79), each with its pauses, when it has minutes per side. Nil otherwise.
    func timesSummary(now: Date) -> String? {
        switch type {
        case EventKind.sleep:
            if let end { return "Slept \(HomeModel.durationText(end.timeIntervalSince(start)))" }
            return "Asleep for \(HomeModel.durationText(now.timeIntervalSince(start)))"
        case EventKind.breast:
            guard let f = feedingMinutes else { return nil }
            // P&D L3: a feed still going shows its pauses so far too ("Feeding for 20 min · paused 3 min")
            let paused = pausedMinutes(until: end ?? now).map { $0 > 0 ? " · paused \($0) min" : "" } ?? ""
            return (end == nil ? "Feeding for \(f) min" : "Fed \(f) min") + paused
        default:
            return nil
        }
    }

    /// The types that carry a note.
    static func takesNote(_ type: String) -> Bool { [EventKind.bottle, EventKind.breast, EventKind.diaper, EventKind.sleep].contains(type) }

    // MARK: Feeds

    /// The sides of a breast feed in order, the side it ended on last.
    var sides: [String] {
        switch side {
        case "both": endedOn == "left" ? ["right", "left"] : ["left", "right"]
        default: [side]
        }
    }
    /// Feeding minutes of the sides used, or nil when the feed has none.
    var feedingMinutes: Int? {
        let used = sides.compactMap { sideMinutes[$0] }
        return used.isEmpty ? nil : used.reduce(0, +)
    }
    /// The feed's length less the feeding time: the pauses. Nil when that is not known, also while a used side is untimed.
    var pausedMinutes: Int? { pausedMinutes(until: end) }
    /// The pauses up to `stop` (the end, or now while the feed still runs).
    func pausedMinutes(until stop: Date?) -> Int? {
        guard let f = feedingMinutes, let stop, sides.allSatisfy({ sideMinutes[$0] != nil }) else { return nil }
        return max(0, Int((stop.timeIntervalSince(start) / 60).rounded()) - f)
    }

    private static func minutes(_ seconds: Double) -> Int { Int((seconds / 60).rounded()) }
    /// The seconds to save for side `s`: as opened while its minutes are unchanged, else its minutes.
    private func seconds(_ s: String, minutes m: Int) -> Double {
        if let o = openedSideSeconds[s], Self.minutes(o) == m { return o }
        return Double(m * 60)
    }

    /// "Did not finish" needs an amount taken to compare what was offered with.
    var canMarkUnfinished: Bool { Double(ml.trimmingCharacters(in: .whitespaces)).map { $0 >= 0 } ?? false }
    var showsUnfinished: Bool { unfinished && canMarkUnfinished }

    /// Turning "didn't finish" ON moves the existing amount to Offered so drank starts equal to Offered (LUL-173).
    mutating func setUnfinished(_ on: Bool) {
        unfinished = on
        if on {
            offered = ml
        }
    }

    private var parsedTakenMl: Int? {
        Double(ml.trimmingCharacters(in: .whitespaces)).map { Int($0.rounded()) }
    }
    private var parsedOfferedMl: Int? {
        let raw = offered.trimmingCharacters(in: .whitespaces)
        let source = raw.isEmpty ? ml.trimmingCharacters(in: .whitespaces) : raw
        return Double(source).map { Int($0.rounded()) }
    }

    var canDecrementOffered: Bool {
        guard let o = parsedOfferedMl else { return false }
        if showsUnfinished, let t = parsedTakenMl { return o > t }
        return o > 0
    }
    var canIncrementOffered: Bool {
        guard let o = parsedOfferedMl else { return true }
        return o < BottleAmount.maxMl
    }
    var canDecrementTaken: Bool {
        guard let t = parsedTakenMl else { return false }
        return t > 0
    }
    var canIncrementTaken: Bool {
        guard let t = parsedTakenMl else { return true }
        if showsUnfinished, let o = parsedOfferedMl { return t < o }
        return t < BottleAmount.maxMl
    }

    /// Where "Add minutes" starts a side without any: what the feed's length leaves after the other sides' minutes (at least one).
    func suggestedMinutes(_ s: String) -> Int {
        guard let end else { return 10 }
        let length = Int((end.timeIntervalSince(start) / 60).rounded())
        let others = sides.filter { $0 != s }.compactMap { sideMinutes[$0] }.reduce(0, +)
        return max(1, min(600, length - others))
    }
    mutating func addMinutes(_ s: String) { sideMinutes[s] = suggestedMinutes(s) }

    mutating func stepMinutes(_ s: String, by steps: Int) {
        let v = (sideMinutes[s] ?? 0) + steps
        sideMinutes[s] = v <= 0 ? nil : min(v, 600)
    }

    /// The 5 ml stepper of the Log sheet. An odd amount snaps to the grid; clamps `taken <= offered` when unfinished (LUL-173).
    mutating func stepTaken(by steps: Int) {
        var next = Self.step(ml, steps)
        if showsUnfinished, let ceiling = parsedOfferedMl { next = min(next, ceiling) }
        ml = String(next)
    }
    mutating func stepOffered(by steps: Int) {
        var next = Self.step(offered.isEmpty ? ml : offered, steps)
        if showsUnfinished, let floor = parsedTakenMl { next = max(next, floor) }
        offered = String(next)
    }
    /// LUL-34: the stepper in the family's unit (±5 ml, or ±0.5 / ±1 oz); an odd amount snaps to the unit's grid. Stored as whole ml.
    mutating func stepTaken(byDelta d: Double, unit: VolumeUnit) {
        var next = Self.step(ml, d, unit)
        if showsUnfinished, let ceiling = parsedOfferedMl { next = min(next, ceiling) }
        ml = String(next)
    }
    mutating func stepOffered(byDelta d: Double, unit: VolumeUnit) {
        var next = Self.step(offered.isEmpty ? ml : offered, d, unit)
        if showsUnfinished, let floor = parsedTakenMl { next = max(next, floor) }
        offered = String(next)
    }
    private static func step(_ text: String, _ delta: Double, _ unit: VolumeUnit) -> Int {
        let v = Int((Double(text.trimmingCharacters(in: .whitespaces)) ?? 0).rounded())
        if unit == .ml { return step(text, delta > 0 ? 1 : -1) }
        return BottleAmount.stepped(v, by: delta, unit: unit)
    }
    private static func step(_ text: String, _ steps: Int) -> Int {
        let v = Double(text.trimmingCharacters(in: .whitespaces)) ?? 0
        let snapped = Int((v / Double(BottleAmount.step)).rounded(steps > 0 ? .down : .up)) * BottleAmount.step
        return BottleAmount.stepped(snapped, by: steps)
    }

    /// Breast ↔ bottle. The other type's fields go when saved; a breast feed gets a length, a bottle has none.
    mutating func setType(_ t: String, now: Date) {
        type = t
        if t == EventKind.breast, end == nil || end == start { end = min(start.addingTimeInterval(15 * 60), max(now, start)) }
        if t == EventKind.bottle { end = nil }
    }

    /// Moves the start. An end that would then be before the start goes along with it.
    mutating func moveStart(to d: Date) {
        start = d
        if let e = end, e < d { end = d }
    }

    /// The payload the server stores: typed fields (`offeredMl` is a number), not strings.
    /// Fields the form does not edit stay as they were.
    var payload: [String: JSONValue] {
        var p = extra
        switch type {
        case EventKind.diaper: p["kind"] = .string(diaper)
        case EventKind.bottle:
            for k in ["sides", "sideSeconds", "activeSeconds"] { p[k] = nil }
            p["milk"] = .string(milk.replacingOccurrences(of: " ", with: "_"))
            if let taken = Double(ml.trimmingCharacters(in: .whitespaces)), taken >= 0, taken <= 1000 {
                p["takenMl"] = .number(taken)
                let o = unfinished ? Double(offered.trimmingCharacters(in: .whitespaces)) : nil
                p["offeredMl"] = .number(max(taken, o ?? taken))
            } else { p["takenMl"] = nil; p["offeredMl"] = nil }
            // LUL-81: amounts edited by hand are no longer the follow-up card's answer
            if p["takenMl"] != extra["takenMl"] || p["offeredMl"] != extra["offeredMl"] { p["followUp"] = nil }
        case EventKind.breast:
            for k in ["milk", "takenMl", "offeredMl", "followUp"] { p[k] = nil }
            p["sides"] = .array(sides.map { .string($0) })
            // the minutes per side and the feeding time, for the sides used; a feed without minutes keeps what it had
            let per = sides.compactMap { s in sideMinutes[s].map { (s, $0) } }
            if !per.isEmpty {
                let secs = Dictionary(uniqueKeysWithValues: per.map { ($0.0, seconds($0.0, minutes: $0.1)) })
                // nothing about the minutes changed: what the server has stays as it is (activeSeconds may not be their sum)
                if secs != openedSideSeconds {
                    p["sideSeconds"] = .object(secs.mapValues { JSONValue.number($0) })
                    p["activeSeconds"] = .number(secs.values.reduce(0, +))
                }
            } else if p["sideSeconds"] != nil {
                p["sideSeconds"] = nil; p["activeSeconds"] = nil
            }
        case EventKind.note: p["text"] = .string(text)
        case EventKind.sleep: p["location"] = .string(location)
        default: break
        }
        if Self.takesNote(type) { p["note"] = NoteText.clean(note).map { .string($0) } }
        return p
    }

    /// Why the draft cannot be saved, or nil. `editingID` is the event being edited, if any.
    func validationError(now: Date, events: [EventDTO], editingID: String? = nil, unit: VolumeUnit = .ml) -> String? {
        let range = unit == .ml ? "0 to 1000 ml" : "0 to 33.5 oz"
        let slack: TimeInterval = 5 * 60
        if start > now.addingTimeInterval(slack) { return "The start is in the future." }
        if type == EventKind.note, text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return "Write something in the note." }
        if type == EventKind.bottle {
            let amount = ml.trimmingCharacters(in: .whitespaces)
            if !amount.isEmpty, !(Double(amount).map { $0 >= 0 && $0 <= 1000 } ?? false) { return "The amount must be a number from \(range)." }
            if unfinished, !offered.trimmingCharacters(in: .whitespaces).isEmpty {
                guard let o = Double(offered.trimmingCharacters(in: .whitespaces)), o >= 0, o <= 1000 else { return "The amount must be a number from \(range)." }
                if let t = Double(amount), o < t { return "Offered is less than what was taken." }
            }
        }
        if type == EventKind.breast, let f = feedingMinutes, let end, Double(f * 60) > end.timeIntervalSince(start) + 59 {
            return "The minutes on each side add up to more than the feed."
        }
        if hasEnd, let end {
            if end < start { return "The end is before the start." }
            if end > now.addingTimeInterval(slack) { return "The end is in the future." }
        }
        if type == EventKind.sleep, end == nil,
           events.contains(where: { $0.type == EventKind.sleep && !$0.deleted && $0.id != editingID && $0.end != nil && $0.start > start }) {
            return "A later sleep is already logged. Set an end for this one."
        }
        return nil
    }

    /// Moves `d` by whole days on the calendar, so the clock time stays the same across daylight saving.
    static func shifted(_ d: Date, days: Int, calendar: Calendar) -> Date {
        calendar.date(byAdding: .day, value: days, to: d) ?? d.addingTimeInterval(Double(days) * 86400)
    }

    func event(id: String? = nil) -> EventDTO {
        EventDTO(id: id ?? UUID().uuidString.lowercased(), type: type, start: start, end: hasEnd ? end : start, payload: payload, source: source)
    }
}

/// Shared by the Log sheet and the editor.
struct EventForm: View {
    @Binding var draft: EventDraft
    let now: Date
    var allowTypeChange: Bool
    var error: String? = nil
    /// Who logged it when it was someone else ("Sam"), under the note; nil for your own entries or when not known.
    var loggedBy: String? = nil
    /// LUL-34: how the amounts read and step (the family's unit).
    var unit: VolumeUnit = .ml
    /// LUL-173: pronoun-aware bottle labels ("He/She/They drank", "He/She/They didn't finish").
    var ref: BabyRef = .they
    static let feedTypes: Set<String> = [EventKind.bottle, EventKind.breast]
    private let types: [(String, String)] = [(EventKind.diaper, "Diaper"), (EventKind.bottle, "Bottle"), (EventKind.breast, "Breast"),
                                             (EventKind.sleep, "Sleep"), (EventKind.note, "Note")]

    var body: some View {
        Form {
            if allowTypeChange {
                Section {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack { ForEach(types, id: \.0) { t in
                            Button { draft.type = t.0 } label: {
                                Text(t.1).font(Theme.ui(15, weight: .medium))
                                    .padding(.horizontal, 14).frame(minHeight: 44)
                                    .glassButton(draft.type == t.0 ? .selected(Theme.lavender) : .plain, in: Capsule())
                                    .foregroundStyle(Theme.text)
                            }.buttonStyle(.plain).accessibilityIdentifier("type.\(t.0)")
                        } }
                    }
                }.listRowBackground(Color.clear)
            }
            if !allowTypeChange && Self.feedTypes.contains(draft.type) {
                // a feed can be a bottle or a breast feed: the server takes the type in the edit
                Section {
                    Picker("", selection: Binding(get: { draft.type }, set: { draft.setType($0, now: now) })) {
                        Text("Breast").tag(EventKind.breast); Text("Bottle").tag(EventKind.bottle)
                    }.pickerStyle(.segmented).accessibilityIdentifier("feedType")
                }.listRowBackground(Color.clear)
            }
            fields
            // LUL-55: the times in a glass card, as on the Log sheets: flush with the section's rounded clip, it cut the "W" of "When"
            // LUL-78: one card, as the Log sheet's sleep: the start, the "Still asleep" / "Still feeding" switch, and the end while it
            // is off; a line under the card says how long
            Section {
                VStack(alignment: .leading, spacing: 8) {
                    GlassSection { TimeSelector(label: draft.hasEnd ? TimeSelector.startLabel(type: draft.type) : "When",
                                                date: Binding(get: { draft.start }, set: { draft.moveStart(to: $0) }), now: { now }, id: "start")
                        if draft.hasEnd {
                            SectionDivider()
                            Toggle(EventDraft.stillLabel(type: draft.type), isOn: Binding(get: { draft.isStillGoing }, set: { draft.setStillGoing($0, now: now) }))
                                .tint(draft.type == EventKind.sleep ? Theme.lavender : Theme.mint).font(Theme.ui(17)).foregroundStyle(Theme.text)
                                .accessibilityIdentifier("editStill")
                            if !draft.isStillGoing {
                                SectionDivider()
                                TimeSelector(label: EventDraft.endLabel(type: draft.type), date: Binding(get: { draft.end ?? now }, set: { draft.end = $0 }),
                                             now: { now }, earliest: draft.start, id: "end")
                            }
                        }
                    }
                    if let summary = draft.timesSummary(now: now) {
                        Text(summary).font(Theme.ui(13)).foregroundStyle(Theme.textDim).padding(.horizontal, 16)
                            .accessibilityIdentifier(draft.type == EventKind.breast ? "feedSummary" : "sleepSummary")
                    }
                }
            }.listRowBackground(Color.clear).listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
            if EventDraft.takesNote(draft.type) {
                Section {
                    NoteField(text: $draft.note, id: "editNote")
                        .listRowBackground(Color.clear).listRowInsets(EdgeInsets(top: 6, leading: 0, bottom: 6, trailing: 0))
                } footer: {
                    if let loggedBy { Text(loggedBy).font(Theme.ui(13)).foregroundStyle(Theme.textDim).accessibilityLabel(LoggedBy.spoken(loggedBy)).accessibilityIdentifier("loggedBy") }
                }
            } else if let loggedBy {
                Section { } footer: { Text(loggedBy).font(Theme.ui(13)).foregroundStyle(Theme.textDim).accessibilityLabel(LoggedBy.spoken(loggedBy)).accessibilityIdentifier("loggedBy") }
            }
            if let error {
                Section { Text(error).font(Theme.ui(14)).foregroundStyle(Theme.coral).accessibilityIdentifier("formError") }
            }
        }
        .scrollContentBackground(.hidden).accessibilityIdentifier("eventForm")
    }

    @ViewBuilder private var fields: some View {
        switch draft.type {
        case EventKind.diaper:
            Section("Diaper") { segmented(["wet", "dirty", "both"], $draft.diaper, id: "diaper") }
        case EventKind.bottle:
            Section("Bottle") {
                segmented([("breast milk", "Breast milk"), ("formula", "Formula")], $draft.milk, id: "milk")
                    .layoutProbe("editBottle.milk")
                // the Log sheet's stepper: 5 ml a step, or half an ounce
                if draft.ml.trimmingCharacters(in: .whitespaces).isEmpty {
                    Button("Add the amount") { draft.ml = String(unit.snapped(120)) }.foregroundStyle(Theme.accent).accessibilityIdentifier("addAmount")
                        .layoutProbe("editBottle.addAmount")
                } else if draft.showsUnfinished {
                    BottleStepper(title: "Offered", text: unit.format(Double(draft.offered.isEmpty ? draft.ml : draft.offered) ?? 0), idPrefix: "editOffered", unit: unit,
                                  canDecrement: draft.canDecrementOffered, canIncrement: draft.canIncrementOffered) { draft.stepOffered(byDelta: $0, unit: unit) }
                        .layoutProbe("editBottle.offered")
                    BottleStepper(title: LogText.drank(ref), text: unit.format(Double(draft.ml) ?? 0), idPrefix: "editTaken", unit: unit,
                                  canDecrement: draft.canDecrementTaken, canIncrement: draft.canIncrementTaken) { draft.stepTaken(byDelta: $0, unit: unit) }
                        .layoutProbe("editBottle.drank")
                } else {
                    BottleStepper(title: "Amount", text: unit.format(Double(draft.ml) ?? 0), idPrefix: "editTaken", unit: unit,
                                  canDecrement: draft.canDecrementTaken, canIncrement: draft.canIncrementTaken) { draft.stepTaken(byDelta: $0, unit: unit) }
                        .layoutProbe("editBottle.drank")
                }
                // without an amount there is nothing to compare offered with (and it would not be saved): the switch is off and dim
                Toggle(LogText.didntFinish(ref), isOn: Binding(get: { draft.showsUnfinished }, set: { draft.setUnfinished($0) }))
                    .tint(Theme.mint).disabled(!draft.canMarkUnfinished).accessibilityIdentifier("editUnfinished")
                    .layoutProbe("editBottle.didntFinish")
            }
        case EventKind.breast:
            Section("Side") {
                segmented(["left", "right", "both"], $draft.side, id: "side")
                if draft.side == "both" {
                    HStack {
                        Text("Ended on").foregroundStyle(Theme.textDim)
                        segmented(["left", "right"], $draft.endedOn, id: "endedOn")
                    }
                }
            }
            Section {
                // the feeding time is the line under the times card (LUL-78)
                ForEach(draft.sides, id: \.self) { s in minutesRow(s) }
            } header: { Text("Minutes on each side") }
        case EventKind.sleep:
            Section("Where") { segmented(["crib", "contact", "stroller", "car"], $draft.location, id: "location") }
        case EventKind.note:
            Section("Note") { TextField("What happened", text: $draft.text, axis: .vertical).accessibilityIdentifier("noteText") }
        default:
            // a cue, a stir or a status: plain words, never the payload's keys
            Section(EventText.title(EventDTO(type: draft.type, start: draft.start))) {
                ForEach(Array(EventText.plainLines(EventDTO(type: draft.type, start: draft.start, payload: draft.extra)).enumerated()), id: \.offset) { _, l in
                    HStack { Text(l.label); Spacer(); Text(l.value).foregroundStyle(Theme.textDim) }
                }
            }
        }
    }

    /// "Left  − 12 min +": the feeding minutes on one side. A side without any (a past feed, another phone) says "Not timed" and
    /// offers Add minutes, which starts from what the feed's length leaves; stepping back to zero makes it untimed again.
    @ViewBuilder private func minutesRow(_ side: String) -> some View {
        if let m = draft.sideMinutes[side] {
            HStack(spacing: 14) {
                Text(side.capitalized)
                Spacer()
                Button { draft.stepMinutes(side, by: -1) } label: { Image(systemName: "minus").frame(width: 44, height: 44) }
                    .buttonStyle(.plain)
                    .accessibilityLabel("One minute less on the \(side)").accessibilityIdentifier("minutes.\(side).minus")
                Text("\(m) min").font(Theme.ui(17, weight: .semibold).monospacedDigit())
                    .frame(minWidth: 70).accessibilityIdentifier("minutes.\(side).value")
                Button { draft.stepMinutes(side, by: 1) } label: { Image(systemName: "plus").frame(width: 44, height: 44) }
                    .buttonStyle(.plain)
                    .accessibilityLabel("One minute more on the \(side)").accessibilityIdentifier("minutes.\(side).plus")
            }
        } else {
            HStack(spacing: 14) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(side.capitalized)
                    Text("Not timed").font(Theme.ui(13)).foregroundStyle(Theme.textDim).accessibilityIdentifier("minutes.\(side).value")
                }
                Spacer()
                Button { Haptics.tap(); draft.addMinutes(side) } label: {
                    Label("Add minutes", systemImage: "plus").font(Theme.ui(15, weight: .semibold)).frame(minHeight: 44)
                }
                .buttonStyle(.plain).foregroundStyle(Theme.lavender)
                .accessibilityLabel("Add minutes on the \(side)").accessibilityIdentifier("minutes.\(side).add")
            }
            // the separator starts at the row's edge, as on a timed side, not under the button's label
            .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
        }
    }

    private func segmented(_ options: [(id: String, title: String)], _ sel: Binding<String>, id: String) -> some View {
        Picker("", selection: sel) { ForEach(options, id: \.id) { Text($0.title).tag($0.id) } }
            .pickerStyle(.segmented).accessibilityIdentifier(id)
    }

    private func segmented(_ options: [String], _ sel: Binding<String>, id: String) -> some View {
        segmented(options.map { ($0, $0.capitalized) }, sel, id: id)
    }
}
