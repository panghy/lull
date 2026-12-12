import SwiftUI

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
    @Environment(\.inTab) private var inTab
    @State private var editing: EventDTO?
    @State private var viewingDecision: EventDTO?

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
                            Button { if e.type == EventKind.decision { viewingDecision = e } else { editing = e } } label: {
                                HStack(spacing: 12) {
                                    Image(systemName: EventText.icon(e)).frame(width: 28).foregroundStyle(Theme.lavender)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(EventText.title(e, baby: store.ref)).font(Theme.ui(16, weight: .medium))
                                        let d = EventText.detail(e, baby: store.ref)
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
            .navigationTitle("History").navigationBarTitleDisplayMode(.inline)
            .toolbar { if !inTab { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() }.accessibilityIdentifier("closeLogList") } } }
            .sheet(item: $editing) { e in EventEditor(store: store, event: e) }
            .sheet(item: $viewingDecision) { e in DecisionDetailView(store: store, event: e) }
        }
        .accessibilityIdentifier("logList")
    }
}

/// A decision, read only: the question, the answer, when. No fields to change; the one action is Delete.
struct DecisionDetailView: View {
    @Bindable var store: AppStore
    let event: EventDTO
    @Environment(\.dismiss) private var dismiss
    @State private var confirmDelete = false

    var body: some View {
        NavigationStack {
            List {
                ForEach(DecisionDetail.lines(for: event, baby: store.ref, now: store.now), id: \.label) { l in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(l.label).font(Theme.ui(13)).foregroundStyle(Theme.textDim)
                        Text(l.value).font(Theme.ui(17, weight: .medium)).foregroundStyle(Theme.text)
                    }
                    .accessibilityElement(children: .combine).listRowBackground(Theme.card)
                }
            }
            .scrollContentBackground(.hidden).background(Backdrop())
            .safeAreaInset(edge: .bottom) {
                Button("Delete", role: .destructive) { confirmDelete = true }
                    .buttonStyle(BigButtonStyle(tint: Theme.coral, filled: false)).padding().accessibilityIdentifier("deleteEvent")
            }
            .navigationTitle("Decision").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() }.accessibilityIdentifier("closeDecision") } }
            .confirmationDialog("Delete this entry?", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("Delete", role: .destructive) { store.delete(id: event.id); dismiss() }.accessibilityIdentifier("confirmDelete")
            }
        }
        .accessibilityIdentifier("decisionDetail")
    }
}
