import SwiftUI

extension View {
    /// LUL-19: in History's split the detail's stack paints its own opaque black; the backdrop goes on its root and as the navigation container's
    /// background (as `SettingsView.titled`), so it runs seamlessly up to the hairline. A modal sheet (`inline` false) keeps the system's look.
    @ViewBuilder func inlineDetailBackdrop(_ inline: Bool) -> some View {
        if inline { background(Backdrop()).containerBackground(for: .navigation) { Backdrop() } } else { self }
    }
}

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
            let error = draft.validationError(now: store.now, events: store.events, editingID: eventID, unit: store.volumeUnit)
            EventForm(draft: $draft, now: store.now, allowTypeChange: false, error: error,
                      loggedBy: store.event(id: eventID).flatMap { store.loggedBy($0) }, unit: store.volumeUnit, ref: store.ref)
                .inlineDetailBackdrop(onClose != nil)
                .navigationTitle("Edit").navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    // LUL-55: [ × ] [ 🗑 ]  Edit  [ Save ]. The × keeps "Cancel" for VoiceOver; the trash asks before it deletes. Both are
                    // leading items in this order (a cancellation-action × would be placed after the leading trash).
                    ToolbarItem(placement: .topBarLeading) {
                        Button { close() } label: { Image(systemName: "xmark") }.accessibilityLabel("Cancel").accessibilityIdentifier("closeEvent")
                    }
                    EditorTrash.spacer
                    ToolbarItem(placement: .topBarLeading) {
                        EditorTrash(confirm: $confirmDelete) { store.delete(id: eventID); close() }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Save") { store.update(draft.event(id: eventID)); Haptics.ok(); close() }
                            .disabled(error != nil).accessibilityIdentifier("saveEvent")
                    }
                }
        }
    }
}

/// History: one day at a time, picked on the week row (or the calendar), newest entry first. It opens on today.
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
    @Environment(\.contentWidth) private var contentWidth
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.openBabySettings) private var openBabySettings
    @State private var babyToast: BabySwitcher.Toast?
    @State private var selection: HistorySelection
    @State private var showCalendar = false
    /// The day "Add an entry for …" opened the Log sheet on.
    @State private var addingOn: AddDay?
    struct AddDay: Identifiable { var day: Date; var id: Date { day } }

    init(store: AppStore) {
        self.store = store
        _selection = State(initialValue: HistorySelection(today: store.now, calendar: store.calendar))
    }

    private var dayEvents: [EventDTO] { HistoryDay.events(on: selection.day, in: store.events, calendar: store.calendar) }
    private var ongoing: EventDTO? { HistoryDay.ongoing(on: selection.day, in: store.events, now: store.now, calendar: store.calendar) }
    private var ringPalette: RingPalette { store.home.isNight ? .night : .day }
    /// A row opens its entry: beside the list on the wide iPad, else in a sheet.
    private func open(_ e: EventDTO) {
        if LogDetail.usesSplit(mode, contentWidth: contentWidth) { selectedID = e.id }
        else if e.type == EventKind.decision { viewingDecision = e } else { editing = e }
    }
    private var marked: Set<Date> { HistoryDay.daysWithEntries(store.events, calendar: store.calendar) }
    /// The calendar is a sheet on the iPhone and a popover on the iPad.
    private var calendarIsPopover: Bool { mode != .compact }

    private var calendarView: some View {
        HistoryCalendar(selected: selection.day, today: store.now, calendar: store.calendar, marked: marked,
                        firstEntry: store.events.map(\.start).min(), pick: { d in
            withAnimation(.snappy) { selection.select(d, calendar: store.calendar) }
            showCalendar = false
        })
    }

    var body: some View {
        if LogDetail.usesSplit(mode, contentWidth: contentWidth) {
            HStack(spacing: 0) {
                listPane.padding(.trailing, LogDetail.splitDividerGutter).frame(width: CGFloat(LayoutMode.secondaryPaneWidth))
                Rectangle().fill(Theme.line).frame(width: 1)
                detailPane.padding(.leading, LogDetail.splitDividerGutter).frame(maxWidth: .infinity).background(Backdrop())
            }
            // A NavigationStack whose edge touches the rail's safe-area inset spreads under the rail and lays out its rows, chip and
            // toast from the screen's edge (under the rail). One point of padding stops that spread, so it stays beside the rail.
            .padding(.leading, 1)
        } else {
            // beside the rail the page's navigation stack must not spread under it (see the split's padding above)
            listPane.padding(.leading, mode.usesRail ? 1 : 0)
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

    /// The list's page width: its column in the split, else the page.
    private var listPaneWidth: CGFloat {
        LogDetail.usesSplit(mode, contentWidth: contentWidth)
            ? CGFloat(LayoutMode.secondaryPaneWidth) - LogDetail.splitDividerGutter : CGFloat(contentWidth)
    }

    /// LUL-141: in the narrow iPad History split sidebar at AX sizes, place the baby picker above the week row instead of
    /// squeezing it beside the centred "History" title (where 100 pt truncated even "Baby" to "B…").
    static func showsBabyChipInHeader(mode: LayoutMode, contentWidth: Double, dynamicTypeSize: DynamicTypeSize) -> Bool {
        LogDetail.usesSplit(mode, contentWidth: contentWidth) && dynamicTypeSize.isAccessibilitySize
    }

    private var showsBabyChipInHeader: Bool {
        Self.showsBabyChipInHeader(mode: mode, contentWidth: contentWidth, dynamicTypeSize: dynamicTypeSize)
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
                SwiftUI.Section {
                    // a sleep still going since last evening shows at the top of today, so a night at 2 AM does not leave today empty
                    if let o = ongoing {
                        Button { open(o) } label: {
                            HistoryRow(event: o, baby: store.ref, now: store.now, calendar: store.calendar, palette: ringPalette,
                                       title: HistoryRowText.ongoingTitle(o, calendar: store.calendar),
                                       detail: HistoryRowText.ongoingDetail(o, baby: store.ref, now: store.now, calendar: store.calendar),
                                       unit: store.volumeUnit)
                        }
                        .foregroundStyle(Theme.text).accessibilityIdentifier("logRow.ongoing").listRowBackground(Theme.card)
                    }
                    if dayEvents.isEmpty && ongoing == nil {
                        HistoryEmptyDay(day: selection.day, calendar: store.calendar) {
                            addingOn = AddDay(day: HistoryDay.entryTime(for: selection.day, now: store.now, calendar: store.calendar))
                        }
                        .listRowBackground(Theme.card)
                    }
                        ForEach(dayEvents) { e in
                            Button { open(e) } label: {
                                HistoryRow(event: e, baby: store.ref, now: store.now, calendar: store.calendar, palette: ringPalette,
                                           unit: store.volumeUnit, loggedBy: store.loggedBy(e))
                            }
                            .foregroundStyle(Theme.text)
                            .accessibilityIdentifier("logRow.\(e.type)")
                            .listRowBackground(Theme.card)
                        }
                } header: {
                    HistoryDayHeading(day: selection.day, events: dayEvents, allEvents: store.events, plan: store.plan, calendar: store.calendar, unit: store.volumeUnit, now: store.now).textCase(nil)
                        .listRowInsets(EdgeInsets(top: 0, leading: 4, bottom: 6, trailing: 4))
                }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            // the floating bar is over the end of the list (the stack does not pass its inset on, as in Settings): room so the last row (an
            // empty day's Add an entry) scrolls clear of it
            .contentMargins(.bottom, mode.usesRail ? 0 : 96, for: .scrollContent)
            .frame(maxWidth: .infinity)
            .background(Backdrop())
            .simultaneousGesture(DragGesture(minimumDistance: 24).onEnded { g in
                guard let delta = HistoryDaySwipe.delta(translation: g.translation) else { return }
                var moved = false
                withAnimation(.snappy) { moved = selection.move(days: delta, today: store.now, calendar: store.calendar) }
                if moved { Haptics.tap() }
            })
            // the week row stays under the title; the list fades out under it
            .safeAreaBar(edge: .top) {
                VStack(alignment: .leading, spacing: 8) {
                    if showsBabyChipInHeader {
                        BabyChip(store: store, onSwitch: { t in withAnimation { babyToast = t } }, openSettings: openBabySettings,
                                 probe: "historyChip", allowsAccessibilityWrap: true)
                    }
                    HistoryWeekRow(selection: selection, today: store.now, calendar: store.calendar, marked: marked,
                                   showCalendar: $showCalendar, calendarIsPopover: calendarIsPopover) { calendarView }
                }
                .padding(.horizontal, 16).padding(.bottom, 6)
            }
            .sheet(isPresented: Binding(get: { showCalendar && !calendarIsPopover }, set: { showCalendar = $0 })) {
                calendarView.presentationDetents([.medium, .large]).presentationBackground(.regularMaterial)
            }
            .sheet(item: $addingOn) { a in LogSheet(store: store, at: a.day).formSheet() }
            .refreshable { await store.pullToRefresh() }
            .navigationTitle("History").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                // whose log this is: the same chip and switcher as Home
                if !showsBabyChipInHeader {
                    ToolbarItem(placement: .topBarLeading) {
                        // its ideal width, capped to stay clear of the title: a long name truncates as on Home (LUL-98); the bar's own
                        // offer would squeeze the name away
                        BabyChipBarWidth(max: BabyChipBarWidth.max(paneWidth: listPaneWidth)) {
                            BabyChip(store: store, onSwitch: { t in withAnimation { babyToast = t } }, openSettings: openBabySettings, probe: "historyChip")
                        }
                    }.sharedBackgroundVisibility(.hidden)
                }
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

/// LUL-55: Delete on the editors, a darker-red trash beside the × at the top left. Its confirmation hangs off the button itself, so on the
/// iPad (a popover) it points at the trash. The baby card keeps its own Remove button at the bottom.
struct EditorTrash: View {
    @Binding var confirm: Bool
    let delete: () -> Void
    /// Keeps the trash its own glass beside the ×, not merged into one capsule with it.
    @ToolbarContentBuilder static var spacer: some ToolbarContent { ToolbarSpacer(.fixed, placement: .topBarLeading) }

    var body: some View {
        Button(role: .destructive) { confirm = true } label: {
            Image(systemName: "trash").foregroundStyle(Theme.destructiveRed)
        }
        .accessibilityLabel("Delete").accessibilityIdentifier("deleteEvent")
        .confirmationDialog("Delete this entry?", isPresented: $confirm, titleVisibility: .visible) {
            Button("Delete", role: .destructive, action: delete).accessibilityIdentifier("confirmDelete")
        }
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
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .inlineDetailBackdrop(onClose != nil)
            .navigationTitle("Decision").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                // LUL-55: the editor's bar, [ × ] [ 🗑 ], with nothing to save
                ToolbarItem(placement: .topBarLeading) {
                    Button { close() } label: { Image(systemName: "xmark") }.accessibilityLabel("Close").accessibilityIdentifier("closeDecision")
                }
                EditorTrash.spacer
                ToolbarItem(placement: .topBarLeading) {
                    EditorTrash(confirm: $confirmDelete) { store.delete(id: event.id); close() }
                }
            }
        }
        .accessibilityIdentifier("decisionDetail")
    }
}
