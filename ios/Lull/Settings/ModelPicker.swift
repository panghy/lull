import SwiftUI

/// One row of the model list: from `GET /api/models`, or (offline) from the settings shortlist, which has no provider or price.
struct ModelRow: Identifiable, Hashable {
    var id: String
    var name: String
    var provider: String?
    var cost: String?
}

enum ModelPicker {
    struct Sections: Equatable {
        var recommended: [ModelRow]
        var others: [ModelRow]
        /// The model in use when no list has it (an id typed before this picker existed).
        var current: ModelRow?
    }

    /// "$3 / $15 per 1M" (prompt / completion, USD per million tokens), "Free", or nothing when no price is known.
    static func costText(_ m: ModelInfo) -> String? {
        // "$3", "$0.15", and "<$0.01" for a price under half a cent (it is not free)
        func f(_ v: Double) -> String {
            if v > 0 && v < 0.005 { return "<$0.01" }
            return "$" + (v == v.rounded() ? String(format: "%.0f", v) : String(format: "%.2f", v))
        }
        switch (m.promptUsdPerMillion, m.completionUsdPerMillion) {
        case (nil, nil): return nil
        case (0?, 0?): return "Free"
        case let (p?, c?): return "\(f(p)) / \(f(c)) per 1M"
        case let (p?, nil): return "\(f(p)) in per 1M"
        case let (nil, c?): return "\(f(c)) out per 1M"
        }
    }

    /// What a row says for the model in use: the shortlist's name, a name kept when it was chosen from the full list, else the id.
    static func displayName(for id: String, shortlist: [ModelChoice], chosen: [String: String]) -> String {
        shortlist.first(where: { $0.id == id })?.name ?? chosen[id] ?? id
    }

    /// Every word of the search must be in the id, the name or the provider, in any case and any order.
    static func matches(_ query: String, _ haystack: String) -> Bool {
        let words = query.lowercased().split(whereSeparator: { $0 == " " }).map(String.init)
        let h = haystack.lowercased()
        return words.allSatisfy { h.contains($0) }
    }

    /// `all` is nil when the list could not be had (offline, or a server without the route): only the shortlist shows then.
    static func sections(all: [ModelInfo]?, shortlist: [ModelChoice], query: String, current: String? = nil) -> Sections {
        let q = query.trimmingCharacters(in: .whitespaces)
        var recommended: [ModelRow], others: [ModelRow] = []
        if let all {
            let rows = all.map { ModelRow(id: $0.id, name: $0.name, provider: $0.provider, cost: costText($0)) }
            let flagged = Set(all.filter(\.recommended).map(\.id)).union(shortlist.map(\.id))
            recommended = rows.filter { flagged.contains($0.id) }
            others = rows.filter { !flagged.contains($0.id) }
        } else {
            recommended = shortlist.map { ModelRow(id: $0.id, name: $0.name, provider: nil, cost: nil) }
        }
        let known = Set((recommended + others).map(\.id))
        let unknown = current.flatMap { known.contains($0) || $0.isEmpty ? nil : ModelRow(id: $0, name: $0) }
        func keep(_ r: ModelRow) -> Bool { q.isEmpty || matches(q, r.id + " " + r.name + " " + (r.provider ?? "")) }
        return Sections(recommended: recommended.filter(keep), others: others.filter(keep), current: unknown.flatMap { keep($0) ? $0 : nil })
    }
}

/// Loads the list once when the picker opens and filters it on the phone as the parent types.
@MainActor @Observable
final class ModelPickerModel {
    let api: APIClient
    let shortlist: [ModelChoice]
    let current: String?
    var query = ""
    private(set) var all: [ModelInfo]?
    private(set) var loading = false
    /// Set when the list could not be had for a reason the parent should hear (no connection). A server without the route is quiet.
    private(set) var note: String?

    init(api: APIClient, shortlist: [ModelChoice], current: String?) { self.api = api; self.shortlist = shortlist; self.current = current }

    var isFull: Bool { all != nil }
    var sections: ModelPicker.Sections { ModelPicker.sections(all: all, shortlist: shortlist, query: query, current: current) }

    func load() async {
        guard all == nil else { return }
        loading = true; defer { loading = false }
        do { all = try await api.models(query: nil); note = nil }
        catch {
            if let e = error as? APIError, AppStore.isNotFound(e) { note = nil; return }
            note = "Only the recommended models are shown. The full list needs a connection."
        }
    }
}

/// A searchable list: Recommended on top, then every model that can call tools. Choosing one calls `onChoose` and closes.
struct ModelPickerView: View {
    @State var model: ModelPickerModel
    /// Saves the choice; returns what to tell the parent if it could not be saved (the list stays open), or nil (the list closes).
    var onChoose: (ModelRow) async -> String?
    @State private var saveError: String?
    @State private var saving = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            let s = model.sections
            List {
                if let note = model.note { Text(note).font(Theme.ui(13)).foregroundStyle(Theme.sand).listRowBackground(Color.clear) }
                if let c = s.current { Section("In use") { row(c) } }
                if !s.recommended.isEmpty { Section("Recommended") { ForEach(s.recommended) { row($0) } } }
                if !s.others.isEmpty { Section("All models") { ForEach(s.others) { row($0) } } }
                if model.loading && model.all == nil { HStack { ProgressView(); Text("Loading the list…").font(Theme.ui(13)).foregroundStyle(Theme.textDim) }.listRowBackground(Color.clear) }
                if s.recommended.isEmpty && s.others.isEmpty && s.current == nil && !model.loading {
                    Text("No model matches \"\(model.query)\".").foregroundStyle(Theme.textDim).listRowBackground(Color.clear).accessibilityIdentifier("modelNoMatch")
                }
            }
            .scrollContentBackground(.hidden).background(Backdrop())
            .scrollDismissesKeyboard(.interactively)
            // The failure shows pinned above the list, so it is in view after a tap far down a list of 400 models.
            .safeAreaInset(edge: .top) {
                if let e = saveError {
                    Text(e).font(Theme.ui(14, weight: .medium)).foregroundStyle(Theme.bg).frame(maxWidth: .infinity, alignment: .leading)
                        .padding(12).background(RoundedRectangle(cornerRadius: 12).fill(Theme.coral)).padding(.horizontal, 16).padding(.top, 4)
                        .accessibilityIdentifier("modelSaveError")
                }
            }
            .searchable(text: $model.query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search models")
            .textInputAutocapitalization(.never).autocorrectionDisabled()
            .navigationTitle("Model").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.accessibilityIdentifier("modelPickerCancel") } }
            .accessibilityIdentifier("modelList")
            .onChange(of: saveError) { _, e in if let e { AccessibilityNotification.Announcement(e).post() } }
        }
        .task { await model.load() }
        .preferredColorScheme(.dark)
    }

    private func row(_ r: ModelRow) -> some View {
        Button {
            guard !saving else { return }
            saving = true; saveError = nil
            Task {
                if let e = await onChoose(r) { saveError = e } else { dismiss() }
                saving = false
            }
        } label: {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(r.name).font(Theme.ui(16, weight: .medium)).foregroundStyle(Theme.text)
                    if r.provider != nil || r.cost != nil {
                        Text([r.provider, r.cost].compactMap { $0 }.joined(separator: " · ")).font(Theme.ui(13)).foregroundStyle(Theme.textDim)
                    }
                }
                Spacer()
                if r.id == model.current { Image(systemName: "checkmark").foregroundStyle(Theme.lavender) }
            }
        }
        .accessibilityIdentifier("model.\(r.id)")
        .accessibilityAddTraits(r.id == model.current ? .isSelected : [])
    }
}
