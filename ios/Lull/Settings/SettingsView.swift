import SwiftUI
@preconcurrency import UserNotifications

@MainActor @Observable
final class SettingsModel {
    var settings: SettingsDTO?
    var calls: [DebugCall] = []
    var error: String?
    var saving = false
    let api: APIClient
    let store: AppStore
    init(api: APIClient, store: AppStore? = nil) { self.api = api; self.store = store ?? AppEnvironment.shared.store }

    /// True after a failed load (or none yet): the page loads again when it is shown again.
    var needsReload: Bool { settings == nil || error != nil }
    func reloadIfNeeded() async { if needsReload { error = nil; await load() } }

    func load() async {
        let e = store.currentEpoch
        do { settings = try await api.settings() }
        catch { if !expired(error, epoch: e) { self.error = Self.notBuilt(error) ? "Settings are not available yet." : "Could not load settings." } }
    }
    /// A 401 signs the app out, like everywhere else, unless it answers a request from an older session.
    private func expired(_ error: Error, epoch: Int) -> Bool {
        guard (error as? APIError) == .unauthorized else { return false }
        store.handleUnauthorized(epoch: epoch)
        return true
    }
    /// The settings routes are proposed, not on the server yet: a 404 is a calm "not yet", never a sign-out.
    private static func notBuilt(_ error: Error) -> Bool { (error as? APIError).map(AppStore.isNotFound) ?? false }

    func loadCalls() async {
        let e = store.currentEpoch
        do { calls = Array(try await api.debugCalls().prefix(50)) } catch { _ = expired(error, epoch: e) }
    }
    func setModel(_ id: String) async {
        let id = id.trimmingCharacters(in: .whitespaces); guard !id.isEmpty else { return }
        let e = store.currentEpoch
        do { let s = try await api.updateSettings(model: id, reasoning: nil); if store.currentEpoch == e { settings = s } }
        catch { if !expired(error, epoch: e), Self.notBuilt(error) { self.error = "Settings are not available yet." } }
    }
    var pronounError: String?
    /// Changes the pronoun alone. A failure keeps the old choice.
    func setPronoun(_ p: Pronoun) async {
        let e = store.currentEpoch
        do { let b = try await api.patchBaby(BabyPatch(pronoun: p)); if store.currentEpoch == e { store.setBabyFromEdit(b); pronounError = nil } }
        catch { if !expired(error, epoch: e) { self.pronounError = "Could not save that. Try again." } }
    }
    func setReasoning(_ r: String) async {
        let e = store.currentEpoch
        do { let s = try await api.updateSettings(model: nil, reasoning: r); if store.currentEpoch == e { settings = s } }
        catch { if !expired(error, epoch: e), Self.notBuilt(error) { self.error = "Settings are not available yet." } }
    }
    var connector: OpenRouterConnector = .system
    static let focusAlertsNote = "To get Lull's alerts during Sleep Focus, allow Lull in Settings → Focus → Sleep → Apps."
    static let connectNote = "Connecting makes a new key at OpenRouter. The old key stays valid there until you delete it at openrouter.ai/keys."

    /// A key from Connect that could not be saved yet. It exists at OpenRouter already: kept in memory only, so "Save again"
    /// needs no new sign-in.
    private var pendingConnectedKey: String?
    var hasUnsavedConnectedKey: Bool { pendingConnectedKey != nil }

    /// "Connect with OpenRouter" replaces the key without copy and paste. The key goes to the server only.
    func connectOpenRouter() async {
        saving = true
        let key: String
        do { key = try await connector.connect() }
        catch {
            saving = false
            if let c = error as? OpenRouterConnectError, let m = c.message { self.error = m }
            return
        }
        saving = false
        await save(key, connected: true)
    }

    func retryConnectedKeySave() async {
        guard let key = pendingConnectedKey else { return }
        await save(key, connected: true)
    }

    private func save(_ key: String, connected: Bool) async {
        saving = true; defer { saving = false }
        pendingConnectedKey = nil
        let e = store.currentEpoch
        do {
            var saved: SettingsDTO?
            do { saved = try await api.setKey(key) }
            catch let u as APIError where u == .undecodable { saved = try? await api.settings() } // stored; the answer was unreadable
            if store.currentEpoch == e { if let saved { settings = saved }; error = nil }
        } catch {
            if expired(error, epoch: e) { return }
            if connected, KeySaveFailure.isRetriable(error) { pendingConnectedKey = key }
            self.error = KeySaveFailure.message(error)
        }
    }
    func setKey(_ k: String) async {
        await save(k.trimmingCharacters(in: .whitespacesAndNewlines), connected: false)
    }
}

struct SettingsView: View {
    @State private var model: SettingsModel
    var onSignOut: (_ deleteAccount: Bool, _ force: Bool) async -> AppStore.EndSessionResult
    @Environment(\.dismiss) private var dismiss
    @Environment(\.inTab) private var inTab
    @Environment(\.tabActive) private var tabActive
    @State private var nightOverride = NightMode.override
    @Bindable private var store = AppEnvironment.shared.store
    @State private var nightNow = NightModeState()
    @State private var newKey = ""
    @State private var customModel = ""
    @State private var confirmDelete = false
    enum Field { case model, key }
    @FocusState private var field: Field?
    @State private var unsynced: Int?
    @State private var endError: String?
    @State private var ending = false
    @State private var notificationStatus: UNAuthorizationStatus?

    init(api: APIClient, onSignOut: @escaping (_ deleteAccount: Bool, _ force: Bool) async -> AppStore.EndSessionResult) {
        let m = SettingsModel(api: api)
        m.connector = AppEnvironment.shared.connector
        _model = State(initialValue: m); self.onSignOut = onSignOut
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Baby") {
                    PronounChips(selection: Binding(get: { Pronoun(raw: store.baby?.pronoun) }, set: { if let p = $0 { Task { await model.setPronoun(p) } } }),
                                 idPrefix: "settings.pronoun")
                        .listRowBackground(Color.clear)
                    Text("Lull says he, she or they about the baby in its lines and alerts.").font(Theme.ui(13)).foregroundStyle(Theme.textDim)
                    if let e = model.pronounError { Text(e).foregroundStyle(Theme.coral).font(Theme.ui(13)).accessibilityIdentifier("pronounError") }
                }
                Section("OpenRouter key") {
                    LabeledContent("Key", value: model.settings?.keyMasked ?? "Not set").accessibilityIdentifier("keyMasked")
                    if let c = model.settings?.creditLeftUsd { LabeledContent("Credit left", value: String(format: "$%.2f", c)) }
                    Button("Connect with OpenRouter") { Task { await model.connectOpenRouter() } }
                        .disabled(model.saving).accessibilityIdentifier("connectOpenRouter")
                    Text(SettingsModel.connectNote).font(.footnote).foregroundStyle(.secondary)
                    if model.hasUnsavedConnectedKey {
                        Button("Save the new key again") { Task { await model.retryConnectedKeySave() } }
                            .disabled(model.saving).accessibilityIdentifier("retryConnectedKey")
                    }
                    SecureField("Or paste a new key", text: $newKey).textInputAutocapitalization(.never).autocorrectionDisabled()
                        .focused($field, equals: .key).submitLabel(.done).onSubmit { field = nil }.accessibilityIdentifier("newKeyField")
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
                                .focused($field, equals: .model).submitLabel(.done).onSubmit { field = nil }.accessibilityIdentifier("customModelField")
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
                    Picker("Night mode", selection: $nightOverride) {
                        ForEach(NightMode.Override.allCases) { Text($0.title).tag($0) }
                    }.accessibilityIdentifier("nightMode")
                    // One change, one announcement: the app re-plans its backup alerts when it hears it.
                    .onChange(of: nightOverride) { _, new in NightMode.override = new }
                    LabeledContent("Now", value: nightNow.isOn ? "On" : "Off").accessibilityIdentifier("nightModeNow")
                    Text("To follow the Sleep Focus: open the Settings app, then Focus, Sleep, Focus Filters, Add Filter, Lull night mode, and turn Night mode on. Lull then follows Sleep Focus; opening Lull updates it.")
                        .font(Theme.ui(13)).foregroundStyle(Theme.textDim)
                    Text(SettingsModel.focusAlertsNote).font(Theme.ui(13)).foregroundStyle(Theme.textDim)
                    // The server does not know this setting yet, so it only covers the alerts this phone schedules itself.
                    Text("When the plan could not be refreshed, this phone's backup alerts at night are only the must-act ones and the dream feed, quietly.").font(Theme.ui(13)).foregroundStyle(Theme.textDim)
                }
                Section("Cost") {
                    LabeledContent("Today", value: model.settings?.todayCostUsd.map { String(format: "$%.3f", $0) } ?? "–").accessibilityIdentifier("todayCost")
                    NavigationLink("Debug: last 50 calls") { DebugView(model: model) }.accessibilityIdentifier("debugLink")
                }
                Section("Notifications") {
                    switch notificationStatus {
                    case .authorized, .provisional, .ephemeral:
                        LabeledContent("Alerts", value: "On").accessibilityIdentifier("notificationsOn")
                    case .denied:
                        Button("Open iOS Settings to allow alerts") {
                            if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                        }.accessibilityIdentifier("notificationsOpenSettings")
                    case .notDetermined:
                        Button("Allow notifications") {
                            Task { _ = await AppEnvironment.shared.requestNotificationPermission(); await loadNotificationStatus() }
                        }.accessibilityIdentifier("notificationsAllow")
                    default: EmptyView()
                    }
                }
                Section {
                    Button("Sign out") { end(deleteAccount: false) }.disabled(ending).accessibilityIdentifier("signOut")
                    Button("Delete account", role: .destructive) { confirmDelete = true }.disabled(ending).accessibilityIdentifier("deleteAccount")
                    if let endError { Text(endError).foregroundStyle(Theme.coral).font(Theme.ui(13)).accessibilityIdentifier("endSessionError") }
                }
            }
            .scrollContentBackground(.hidden).background(Backdrop())
            .scrollDismissesKeyboard(.interactively)
            .toolbar { ToolbarItemGroup(placement: .keyboard) { Spacer(); Button("Done") { field = nil }.accessibilityIdentifier("keyboardDone") } }
            .navigationTitle("Settings").navigationBarTitleDisplayMode(.inline)
            .toolbar { if !inTab { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() }.accessibilityIdentifier("closeSettings") } } }
            .confirmationDialog("Delete your account and all baby data? This cannot be undone.", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("Delete account", role: .destructive) { end(deleteAccount: true) }.accessibilityIdentifier("confirmDeleteAccount")
            }
            .confirmationDialog("\(unsynced ?? 0) change(s) have not reached the server yet. Sign out anyway and lose them?",
                                isPresented: Binding(get: { unsynced != nil }, set: { if !$0 { unsynced = nil } }), titleVisibility: .visible) {
                Button("Sign out and lose them", role: .destructive) { end(deleteAccount: false, force: true) }.accessibilityIdentifier("confirmSignOutUnsynced")
            }
        }
        .task { await model.load(); await loadNotificationStatus() }
        // the page stays alive between visits: after a failed load, showing it again tries again
        .onChange(of: tabActive) { _, active in if active { Task { await model.reloadIfNeeded(); await loadNotificationStatus() } } }
    }

    private func loadNotificationStatus() async {
        notificationStatus = AppEnvironment.shared.isMock ? .authorized : await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
    }

    private func end(deleteAccount: Bool, force: Bool = false) {
        endError = nil; ending = true
        Task {
            let r = await onSignOut(deleteAccount, force)
            ending = false
            switch r {
            case .done: break
            case .failed(let msg): endError = msg
            case .unsyncedWrites(let n): unsynced = n
            }
        }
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
