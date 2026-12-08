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
    var extra: [String: String] = [:]

    init(now: Date) { start = now }

    init(event e: EventDTO) {
        type = e.type; start = e.start; end = e.end; extra = e.payload
        diaper = e.payload["kind"] ?? "wet"; ml = e.payload["ml"] ?? "120"; milk = e.payload["milk"] ?? "formula"
        side = e.payload["side"] ?? "left"; text = e.payload["text"] ?? ""; location = e.payload["location"] ?? "crib"
    }

    var payload: [String: String] {
        var p = extra
        switch type {
        case EventKind.diaper: p["kind"] = diaper
        case EventKind.bottle: p["ml"] = ml; p["milk"] = milk
        case EventKind.breast: p["side"] = side
        case EventKind.note: p["text"] = text
        case EventKind.sleep: p["location"] = location
        default: break
        }
        return p
    }

    func event(id: String? = nil) -> EventDTO {
        var e = EventDTO(id: id ?? UUID().uuidString, type: type, start: start, end: end, payload: payload)
        if end == nil && (type == EventKind.diaper || type == EventKind.bottle || type == EventKind.note) { e.end = nil }
        return e
    }
}

/// Shared by the Log sheet and the editor.
struct EventForm: View {
    @Binding var draft: EventDraft
    let now: Date
    var allowTypeChange: Bool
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
            if [EventKind.sleep, EventKind.breast].contains(draft.type) {
                Section("End") {
                    Toggle("Has an end", isOn: Binding(get: { draft.end != nil }, set: { draft.end = $0 ? max(now, draft.start) : nil }))
                        .accessibilityIdentifier("hasEnd")
                    if draft.end != nil { timeRows(date: Binding(get: { draft.end ?? now }, set: { draft.end = $0 }), prefix: "end") }
                }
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
                ForEach(draft.extra.sorted(by: { $0.key < $1.key }), id: \.key) { k, v in HStack { Text(k); Spacer(); Text(v).foregroundStyle(Theme.textDim) } }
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
                nudge("−1 day", -86400, date, "\(prefix).minus1d")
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
