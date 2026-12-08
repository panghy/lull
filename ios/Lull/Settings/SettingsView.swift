import SwiftUI

@MainActor @Observable
final class SettingsModel {
    var settings: SettingsDTO?
    var calls: [DebugCall] = []
    var error: String?
    var saving = false
    let api: APIClient
    init(api: APIClient) { self.api = api }

    func load() async {
        do { settings = try await api.settings() } catch { self.error = "Could not load settings." }
    }
    func loadCalls() async { calls = Array(((try? await api.debugCalls()) ?? []).prefix(50)) }
    func setModel(_ id: String) async {
        let id = id.trimmingCharacters(in: .whitespaces); guard !id.isEmpty else { return }
        if let s = try? await api.updateSettings(model: id, reasoning: nil) { settings = s }
    }
    func setReasoning(_ r: String) async { if let s = try? await api.updateSettings(model: nil, reasoning: r) { settings = s } }
    func setKey(_ k: String) async {
        saving = true; defer { saving = false }
        do { settings = try await api.setKey(k.trimmingCharacters(in: .whitespacesAndNewlines)); error = nil }
        catch { self.error = "That key was not accepted." }
    }
}

struct SettingsView: View {
    @State private var model: SettingsModel
    var onSignOut: (Bool) async -> Void
    @Environment(\.dismiss) private var dismiss
    @AppStorage("nightMode") private var nightMode = false
    @State private var newKey = ""
    @State private var customModel = ""
    @State private var confirmDelete = false

    init(api: APIClient, onSignOut: @escaping (Bool) async -> Void) {
        _model = State(initialValue: SettingsModel(api: api)); self.onSignOut = onSignOut
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("OpenRouter key") {
                    LabeledContent("Key", value: model.settings?.keyMasked ?? "Not set").accessibilityIdentifier("keyMasked")
                    if let c = model.settings?.creditLeftUsd { LabeledContent("Credit left", value: String(format: "$%.2f", c)) }
                    SecureField("Paste a new key", text: $newKey).textInputAutocapitalization(.never).autocorrectionDisabled()
                    Button("Save key") { Task { await model.setKey(newKey); newKey = "" } }.disabled(newKey.isEmpty || model.saving)
                    if let e = model.error { Text(e).foregroundStyle(Theme.coral).font(Theme.ui(13)) }
                }
                Section("Model") {
                    if let s = model.settings {
                        Picker("Model", selection: Binding(get: { s.model }, set: { v in Task { await model.setModel(v) } })) {
                            ForEach(s.shortlist) { Text($0.name).tag($0.id) }
                            if !s.shortlist.contains(where: { $0.id == s.model }) { Text(s.model).tag(s.model) }
                        }.accessibilityIdentifier("modelPicker")
                        HStack {
                            TextField("Any model id", text: $customModel).textInputAutocapitalization(.never).autocorrectionDisabled()
                            Button("Use") { Task { await model.setModel(customModel); customModel = "" } }.disabled(customModel.isEmpty)
                        }
                        if s.toolSupport == false {
                            Label("This model may not support tool calls. Plans can fail.", systemImage: "exclamationmark.triangle").foregroundStyle(Theme.sand).font(Theme.ui(13))
                        }
                        Picker("Reasoning", selection: Binding(get: { s.reasoning }, set: { v in Task { await model.setReasoning(v) } })) {
                            ForEach(["off", "low", "medium", "high"], id: \.self) { Text($0.capitalized).tag($0) }
                        }.pickerStyle(.segmented).accessibilityIdentifier("reasoning")
                    } else { ProgressView() }
                }
                Section("Night") {
                    Toggle("Night mode", isOn: $nightMode).accessibilityIdentifier("nightMode")
                    Text("At night, only must-act alerts and the dream feed come through, quietly.").font(Theme.ui(13)).foregroundStyle(Theme.textDim)
                }
                Section("Cost") {
                    LabeledContent("Today", value: model.settings?.todayCostUsd.map { String(format: "$%.3f", $0) } ?? "–").accessibilityIdentifier("todayCost")
                    NavigationLink("Debug: last 50 calls") { DebugView(model: model) }.accessibilityIdentifier("debugLink")
                }
                Section {
                    Button("Sign out") { Task { await onSignOut(false) } }.accessibilityIdentifier("signOut")
                    Button("Delete account", role: .destructive) { confirmDelete = true }.accessibilityIdentifier("deleteAccount")
                }
            }
            .scrollContentBackground(.hidden).background(Backdrop())
            .navigationTitle("Settings").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() }.accessibilityIdentifier("closeSettings") } }
            .confirmationDialog("Delete your account and all baby data? This cannot be undone.", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("Delete account", role: .destructive) { Task { await onSignOut(true) } }.accessibilityIdentifier("confirmDeleteAccount")
            }
        }
        .task { await model.load() }
    }
}

struct DebugView: View {
    let model: SettingsModel
    var body: some View {
        List(model.calls) { c in
            VStack(alignment: .leading, spacing: 3) {
                HStack { Text(c.purpose.capitalized).font(Theme.ui(15, weight: .semibold)); Spacer()
                    Text(c.outcome).font(Theme.ui(12)).foregroundStyle(c.outcome == "ok" ? Theme.textDim : Theme.sand) }
                Text(c.model).font(Theme.ui(12)).foregroundStyle(Theme.textDim)
                Text([c.totalTokens.map { "\($0) tok" }, c.costUsd.map { String(format: "$%.4f", $0) }, c.latencyMs.map { "\($0) ms" }, c.tools.map { $0.joined(separator: ", ") }]
                    .compactMap { $0 }.joined(separator: " · ")).font(Theme.ui(12)).foregroundStyle(Theme.textDim)
            }.listRowBackground(Theme.card)
        }
        .scrollContentBackground(.hidden).background(Backdrop())
        .navigationTitle("Debug").navigationBarTitleDisplayMode(.inline)
        .task { await model.loadCalls() }
    }
}
