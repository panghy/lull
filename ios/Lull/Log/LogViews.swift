import SwiftUI

struct LogSheet: View {
    @Bindable var store: AppStore
    @Environment(\.dismiss) private var dismiss
    @State private var draft: EventDraft

    init(store: AppStore) { self.store = store; _draft = State(initialValue: EventDraft(now: store.now)) }

    var body: some View {
        NavigationStack {
            let error = draft.validationError(now: store.now, events: store.events)
            EventForm(draft: $draft, now: store.now, allowTypeChange: true, error: error)
                .background(Backdrop())
                .navigationTitle("Log").navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Save") {
                            let e = draft.event()
                            store.log(e.type, start: e.start, end: e.end, payload: e.payload)
                            Haptics.ok(); dismiss()
                        }.disabled(error != nil).accessibilityIdentifier("saveEvent")
                    }
                }
        }
    }
}

struct EventEditor: View {
    @Bindable var store: AppStore
    let eventID: String
    @Environment(\.dismiss) private var dismiss
    @State private var draft: EventDraft
    @State private var confirmDelete = false

    init(store: AppStore, event: EventDTO) {
        self.store = store; eventID = event.id
        _draft = State(initialValue: EventDraft(event: event))
    }

    var body: some View {
        NavigationStack {
            let error = draft.validationError(now: store.now, events: store.events, editingID: eventID)
            EventForm(draft: $draft, now: store.now, allowTypeChange: false, error: error)
                .safeAreaInset(edge: .bottom) {
                    Button("Delete", role: .destructive) { confirmDelete = true }
                        .buttonStyle(BigButtonStyle(tint: Theme.coral, filled: false)).padding()
                        .accessibilityIdentifier("deleteEvent")
                }
                .background(Backdrop())
                .navigationTitle("Edit").navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Save") { store.update(draft.event(id: eventID)); Haptics.ok(); dismiss() }
                            .disabled(error != nil).accessibilityIdentifier("saveEvent")
                    }
                }
                .confirmationDialog("Delete this entry?", isPresented: $confirmDelete, titleVisibility: .visible) {
                    Button("Delete", role: .destructive) { store.delete(id: eventID); dismiss() }.accessibilityIdentifier("confirmDelete")
                }
        }
    }
}

/// Today and the past 7 days, grouped by the day each entry started.
struct LogListView: View {
    @Bindable var store: AppStore
    @Environment(\.dismiss) private var dismiss
    @State private var editing: EventDTO?

    struct Section: Identifiable { var id: Date; var title: String; var events: [EventDTO] }

    var sections: [Section] {
        let cal = store.calendar, now = store.now
        let today = cal.startOfDay(for: now)
        let from = cal.date(byAdding: .day, value: -7, to: today)!
        let groups = Dictionary(grouping: store.events.filter { $0.start >= from }) { cal.startOfDay(for: $0.start) }
        var days = Set(groups.keys); days.insert(today)
        return days.sorted(by: >).map { d in
            Section(id: d, title: Fmt.dayTitle(d, now: now, calendar: cal), events: (groups[d] ?? []).sorted { $0.start > $1.start })
        }
    }

    var body: some View {
        NavigationStack {
            List {
                ForEach(sections) { s in
                    SwiftUI.Section {
                        if s.events.isEmpty { Text("Nothing logged").foregroundStyle(Theme.textDim).listRowBackground(Theme.card) }
                        ForEach(s.events) { e in
                            Button { editing = e } label: {
                                HStack(spacing: 12) {
                                    Image(systemName: EventText.icon(e)).frame(width: 28).foregroundStyle(Theme.lavender)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(EventText.title(e)).font(Theme.ui(16, weight: .medium))
                                        let d = EventText.detail(e)
                                        if !d.isEmpty { Text(d).font(Theme.ui(13)).foregroundStyle(Theme.textDim) }
                                    }
                                    Spacer()
                                    Text(EventText.when(e, now: store.now)).font(Theme.ui(14)).foregroundStyle(Theme.textDim)
                                }
                            }
                            .foregroundStyle(Theme.text)
                            .accessibilityIdentifier("logRow.\(e.type)")
                            .listRowBackground(Theme.card)
                        }
                    } header: { Text(s.title).accessibilityIdentifier("day.\(s.title)") }
                }
            }
            .scrollContentBackground(.hidden).background(Backdrop())
            .navigationTitle("Log").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() }.accessibilityIdentifier("closeLogList") } }
            .sheet(item: $editing) { e in EventEditor(store: store, event: e) }
        }
        .accessibilityIdentifier("logList")
    }
}
