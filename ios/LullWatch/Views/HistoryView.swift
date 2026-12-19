import SwiftUI

/// Screen 2: Recent History, the last dozen events of the baby, newest first. Rows and details are redacted when the wrist is down.
struct HistoryView: View {
    let store: WatchStore
    @State private var selected: EventDTO?

    var body: some View {
        let rows = store.historyEvents()
        List {
            if rows.isEmpty {
                Text("Nothing logged yet").font(LullActivityFont.ui(14, .medium)).foregroundStyle(LullPalette.dim)
            }
            ForEach(rows) { e in
                Button { selected = e } label: {
                    HStack(spacing: 8) {
                        Image(systemName: WatchEventText.symbol(e)).font(.system(size: 13, weight: .semibold)).foregroundStyle(LullPalette.lavender).frame(width: 18)
                        VStack(alignment: .leading, spacing: 0) {
                            Text(WatchEventText.title(e, unit: store.snapshot.unit)).font(LullActivityFont.ui(14, .semibold)).lineLimit(1).minimumScaleFactor(0.75)
                            Text(WatchEventText.time(e)).font(LullActivityFont.ui(11, .medium)).foregroundStyle(LullPalette.dim)
                        }
                    }
                    .privacySensitive()
                }
                .listRowInsets(EdgeInsets(top: 2, leading: 8, bottom: 2, trailing: 8))
                .accessibilityLabel("\(WatchEventText.title(e, unit: store.snapshot.unit)), \(WatchEventText.time(e))")
            }
        }
        .navigationTitle("Recent")
        .onAppear {
            #if DEBUG
            if WatchDemo.scenario == "detail" { selected = rows.first }
            #endif
        }
        .sheet(item: $selected) { e in EventDetailSheet(store: store, event: e) { selected = nil } }
    }
}

/// A lightweight look at one event with a confirmed Delete. No editing on the wrist.
struct EventDetailSheet: View {
    let store: WatchStore
    let event: EventDTO
    let close: () -> Void
    @State private var confirming = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Image(systemName: WatchEventText.symbol(event)).foregroundStyle(LullPalette.lavender)
                    Text(WatchEventText.title(event, unit: store.snapshot.unit)).font(LullActivityFont.display(18, .semibold, relativeTo: .headline)).lineLimit(2)
                }
                Text(WatchEventText.time(event)).font(LullActivityFont.ui(13, .medium)).foregroundStyle(LullPalette.dim)
                Button(role: .destructive) { confirming = true } label: {
                    Text("Delete").font(LullActivityFont.ui(15, .semibold)).frame(maxWidth: .infinity, minHeight: 36)
                }
                .padding(.top, 6)
            }
            .privacySensitive()
        }
        .confirmationDialog("Delete this entry?", isPresented: $confirming, titleVisibility: .visible) {
            Button("Delete", role: .destructive) { store.delete(eventId: event.id); close() }
            Button("Keep", role: .cancel) {}
        }
    }
}
