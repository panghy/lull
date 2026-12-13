import SwiftUI

struct EventEditor: View {
    @Bindable var store: AppStore
    let eventID: String
    @Environment(\.dismiss) private var dismiss
    @State private var draft: EventDraft
    @State private var confirmDelete = false
    /// In the Log's detail pane there is no sheet to dismiss: this clears the selection instead.
    var onClose: (() -> Void)?

    init(store: AppStore, event: EventDTO, onClose: (() -> Void)? = nil) {
        self.store = store; eventID = event.id; self.onClose = onClose
        _draft = State(initialValue: EventDraft(event: event))
    }

    private func close() { if let onClose { onClose() } else { dismiss() } }

    var body: some View {
        NavigationStack {
            let error = draft.validationError(now: store.now, events: store.events, editingID: eventID)
            EventForm(draft: $draft, now: store.now, allowTypeChange: false, error: error)
                // a bar, not a bare inset: the form fades out under it (the system's scroll edge effect) on any background
                .safeAreaBar(edge: .bottom) {
                    Button("Delete", role: .destructive) { confirmDelete = true }
                        .buttonStyle(BigButtonStyle(tint: Theme.coral, filled: false)).padding()
                        .accessibilityIdentifier("deleteEvent")
                }
                .navigationTitle("Edit").navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel") { close() } }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Save") { store.update(draft.event(id: eventID)); Haptics.ok(); close() }
                            .disabled(error != nil).accessibilityIdentifier("saveEvent")
                    }
                }
                .confirmationDialog("Delete this entry?", isPresented: $confirmDelete, titleVisibility: .visible) {
                    Button("Delete", role: .destructive) { store.delete(id: eventID); close() }.accessibilityIdentifier("confirmDelete")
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
    /// In wide landscape the Log is a list and a detail pane: the entry shown there.
    /// The entry shown there, by id: the pane reads the event as it is now (an edit or a delete on the other phone shows), not a snapshot.
    @State private var selectedID: String?
    private var selected: EventDTO? { selectedID.flatMap { id in store.events.first { $0.id == id && !$0.deleted } } }
    @Environment(\.layoutMode) private var mode
    @Environment(\.openBabySettings) private var openBabySettings
    @State private var babyToast: BabySwitcher.Toast?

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
        if LogDetail.usesSplit(mode) {
            HStack(spacing: 0) {
                listPane.frame(width: 430)
                Rectangle().fill(Theme.line).frame(width: 1)
                detailPane.frame(maxWidth: .infinity).background(Backdrop())
            }
            // A NavigationStack whose edge touches the rail's safe-area inset spreads under the rail and lays out its rows, chip and
            // toast from the screen's edge (under the rail). One point of padding stops that spread, so it stays beside the rail.
            .padding(.leading, 1)
        } else {
            listPane
        }
    }

    @ViewBuilder private var detailPane: some View {
        if let e = selected {
            switch LogDetail.kind(for: e) {
            case .editor: EventEditor(store: store, event: e, onClose: { selectedID = nil }).id(e.id)
            case .decision: DecisionDetailView(store: store, event: e, onClose: { selectedID = nil }).id(e.id)
            }
        } else {
            VStack(spacing: 8) {
                Image(systemName: "list.bullet.rectangle").font(.system(size: 34)).foregroundStyle(Theme.textDim)
                Text("Pick an entry").font(Theme.ui(17, weight: .medium)).foregroundStyle(Theme.textDim)
            }.frame(maxWidth: .infinity, maxHeight: .infinity).accessibilityIdentifier("logDetailEmpty")
        }
    }

    private var listPane: some View {
        NavigationStack {
            List {
                // an edit the server refused says why here too, in the server's words: the editor has closed by then
                if let err = store.lastError {
                    Button { store.lastError = nil } label: {
                        Label(err, systemImage: "exclamationmark.triangle").font(Theme.ui(14)).foregroundStyle(Theme.sand)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .buttonStyle(.plain).listRowBackground(Theme.card)
                    .accessibilityIdentifier("logError").accessibilityHint("Dismiss")
                }
                ForEach(sections) { s in
                    SwiftUI.Section {
                        if s.events.isEmpty { Text("Nothing logged").foregroundStyle(Theme.textDim).listRowBackground(Theme.card) }
                        ForEach(s.events) { e in
                            Button {
                                if LogDetail.usesSplit(mode) { selectedID = e.id }
                                else if e.type == EventKind.decision { viewingDecision = e } else { editing = e }
                            } label: {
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
            .toolbar {
                // whose log this is: the same chip and switcher as Home
                ToolbarItem(placement: .topBarLeading) {
                    BabyChip(store: store, onSwitch: { t in withAnimation { babyToast = t } }, openSettings: openBabySettings)
                        .fixedSize()   // the bar would squeeze the name away
                }.sharedBackgroundVisibility(.hidden)
                if !inTab { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() }.accessibilityIdentifier("closeLogList") } }
            }
            .sheet(item: $editing) { e in EventEditor(store: store, event: e).formSheet() }
            .sheet(item: $viewingDecision) { e in DecisionDetailView(store: store, event: e).formSheet() }
        }
        .accessibilityIdentifier("logList")
        // outside the NavigationStack: inside it, the list runs on under the floating tab bar and so did the toast, with its Undo
        .overlay(alignment: .bottom) { BabyToastSlot(toast: $babyToast, store: store).padding(.bottom, 12) }
    }
}

/// A decision, read only: the question, the answer, when. No fields to change; the one action is Delete.
struct DecisionDetailView: View {
    @Bindable var store: AppStore
    let event: EventDTO
    @Environment(\.dismiss) private var dismiss
    @State private var confirmDelete = false
    var onClose: (() -> Void)?
    private func close() { if let onClose { onClose() } else { dismiss() } }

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
            .scrollContentBackground(.hidden)
            .safeAreaBar(edge: .bottom) {
                Button("Delete", role: .destructive) { confirmDelete = true }
                    .buttonStyle(BigButtonStyle(tint: Theme.coral, filled: false)).padding().accessibilityIdentifier("deleteEvent")
            }
            .navigationTitle("Decision").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Done") { close() }.accessibilityIdentifier("closeDecision") } }
            .confirmationDialog("Delete this entry?", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("Delete", role: .destructive) { store.delete(id: event.id); close() }.accessibilityIdentifier("confirmDelete")
            }
        }
        .accessibilityIdentifier("decisionDetail")
    }
}
