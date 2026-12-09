import SwiftUI

struct EventDraft: Equatable {
    var type: String = EventKind.diaper
    var start: Date
    var end: Date?
    var diaper = "wet"
    var ml = "120"
    var milk = "formula"
    var side = "left"
    var text = ""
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
        let sides = (e.payload["sides"]?.arrayValue ?? []).compactMap(\.stringValue)
        side = sides.count > 1 ? "both" : (sides.first ?? "left")
        text = e.text("text") ?? ""; location = e.text("location") ?? "crib"
    }

    var hasEnd: Bool { Self.typesWithEnd.contains(type) }

    /// The payload the server stores: typed fields (`offeredMl` is a number), not strings.
    /// Fields the form does not edit stay as they were.
    var payload: [String: JSONValue] {
        var p = extra
        switch type {
        case EventKind.diaper: p["kind"] = .string(diaper)
        case EventKind.bottle:
            p["milk"] = .string(milk.replacingOccurrences(of: " ", with: "_"))
            if let taken = Double(ml.trimmingCharacters(in: .whitespaces)), taken >= 0, taken <= 1000 {
                p["takenMl"] = .number(taken)
                p["offeredMl"] = .number(max(taken, p["offeredMl"]?.doubleValue ?? 0))
            } else { p["takenMl"] = nil; p["offeredMl"] = nil }
        case EventKind.breast: p["sides"] = side == "both" ? ["left", "right"] : [.string(side)]
        case EventKind.note: p["text"] = .string(text)
        case EventKind.sleep: p["location"] = .string(location)
        default: break
        }
        return p
    }

    /// Why the draft cannot be saved, or nil. `editingID` is the event being edited, if any.
    func validationError(now: Date, events: [EventDTO], editingID: String? = nil) -> String? {
        let slack: TimeInterval = 5 * 60
        if start > now.addingTimeInterval(slack) { return "The start is in the future." }
        if type == EventKind.note, text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return "Write something in the note." }
        if type == EventKind.bottle {
            let amount = ml.trimmingCharacters(in: .whitespaces)
            if !amount.isEmpty, !(Double(amount).map { $0 >= 0 && $0 <= 1000 } ?? false) { return "The amount must be a number from 0 to 1000 ml." }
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
                                    .background(Capsule().fill(draft.type == t.0 ? Theme.lavender : Theme.card))
                                    .foregroundStyle(draft.type == t.0 ? Theme.bg : Theme.text)
                            }.buttonStyle(.plain).accessibilityIdentifier("type.\(t.0)")
                        } }
                    }
                }.listRowBackground(Color.clear)
            }
            fields
            Section("Start") { timeRows(date: $draft.start) }
            if draft.hasEnd {
                Section("End") {
                    Toggle("Has an end", isOn: Binding(get: { draft.end != nil }, set: { draft.end = $0 ? max(now, draft.start) : nil }))
                        .accessibilityIdentifier("hasEnd")
                    if draft.end != nil { timeRows(date: Binding(get: { draft.end ?? now }, set: { draft.end = $0 }), prefix: "end") }
                }
            }
            if let error {
                Section { Text(error).font(Theme.ui(14)).foregroundStyle(Theme.coral).accessibilityIdentifier("formError") }
            }
        }
        .scrollContentBackground(.hidden)
    }

    @ViewBuilder private var fields: some View {
        switch draft.type {
        case EventKind.diaper:
            Section("Diaper") { segmented(["wet", "dirty", "both"], $draft.diaper, id: "diaper") }
        case EventKind.bottle:
            Section("Bottle") {
                HStack { Text("Amount"); Spacer(); TextField("ml", text: $draft.ml).keyboardType(.numberPad).multilineTextAlignment(.trailing).frame(width: 80).accessibilityIdentifier("ml"); Text("ml") }
                segmented(["formula", "breast milk"], $draft.milk, id: "milk")
            }
        case EventKind.breast:
            Section("Side") { segmented(["left", "right", "both"], $draft.side, id: "side") }
        case EventKind.sleep:
            Section("Where") { segmented(["crib", "contact", "stroller", "car"], $draft.location, id: "location") }
        case EventKind.note:
            Section("Note") { TextField("What happened", text: $draft.text, axis: .vertical).accessibilityIdentifier("noteText") }
        default:
            Section(EventText.title(EventDTO(type: draft.type, start: draft.start))) {
                ForEach(draft.extra.sorted(by: { $0.key < $1.key }), id: \.key) { k, v in HStack { Text(k); Spacer(); Text(v.stringValue ?? v.doubleValue.map { String($0) } ?? "").foregroundStyle(Theme.textDim) } }
            }
        }
    }

    private func segmented(_ options: [String], _ sel: Binding<String>, id: String) -> some View {
        Picker("", selection: sel) { ForEach(options, id: \.self) { Text($0.capitalized).tag($0) } }
            .pickerStyle(.segmented).accessibilityIdentifier(id)
    }

    @ViewBuilder private func timeRows(date: Binding<Date>, prefix: String = "start") -> some View {
        DatePicker("Time", selection: date, displayedComponents: [.date, .hourAndMinute]).accessibilityIdentifier("\(prefix).picker")
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                Button { date.wrappedValue = EventDraft.shifted(date.wrappedValue, days: -1, calendar: .current) } label: { Text("−1 day").chip() }
                    .buttonStyle(.plain).accessibilityIdentifier("\(prefix).minus1d")
                nudge("−1 h", -3600, date, "\(prefix).minus1h")
                nudge("−15 min", -900, date, "\(prefix).minus15m")
                nudge("+15 min", 900, date, "\(prefix).plus15m")
                Button { date.wrappedValue = now } label: { Text("Now").chip() }.buttonStyle(.plain).accessibilityIdentifier("\(prefix).now")
            }
        }.listRowBackground(Color.clear)
    }

    private func nudge(_ label: String, _ s: TimeInterval, _ date: Binding<Date>, _ id: String) -> some View {
        Button { date.wrappedValue = date.wrappedValue.addingTimeInterval(s) } label: { Text(label).chip() }
            .buttonStyle(.plain).accessibilityIdentifier(id)
    }
}
