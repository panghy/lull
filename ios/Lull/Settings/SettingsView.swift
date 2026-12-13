import SwiftUI
@preconcurrency import UserNotifications

@MainActor @Observable
final class SettingsModel {
    var settings: SettingsDTO?
    var calls: [DebugCall] = []
    var error: String?
    /// The key card's own error: not the page's, and cleared when the card opens and when a save starts.
    var keyError: String?
    var saving = false
    /// What the key card's field holds. Cleared once the server has the key: the phone does not keep it.
    var keyText = ""
    /// Counts saved keys: the card closes when it goes up.
    private(set) var keySavedCount = 0
    let api: APIClient
    let store: AppStore
    init(api: APIClient, store: AppStore? = nil) { self.api = api; self.store = store ?? AppEnvironment.shared.store }

    /// "Connected, ends 7e2b", "Connected" when the server does not say the end, or "Not set".
    var keyStatus: String {
        guard let masked = settings?.keyMasked, !masked.isEmpty else { return "Not set" }
        // the server masks the middle: "sk-or-…7e2b" or "sk-or-...7e2b"
        let tail = masked.components(separatedBy: CharacterSet(charactersIn: "…")).last.map { $0.components(separatedBy: "...").last ?? $0 } ?? ""
        return tail != masked && !tail.isEmpty ? "Connected, ends \(tail)" : "Connected"
    }

    /// True after a failed load (or none yet): the page loads again when it is shown again.
    var needsReload: Bool { settings == nil || error != nil }
    func reloadIfNeeded() async { if needsReload { error = nil; await load() } }

    func load() async {
        let e = store.currentEpoch
        do { settings = try await api.settings() }
        catch { if !expired(error, epoch: e) { self.error = Self.notBuilt(error) ? "Settings are not available yet." : "Could not load settings." } }
    }

    /// The settings answer carries only the id of a model outside the shortlist: look its name up in the list (after a relaunch, or
    /// when another phone chose it). A miss is quiet: the row keeps the id.
    @ObservationIgnored private var resolving: Set<String> = []   // ids being looked up now (not observed: no view reads it)
    func resolveModelName() async {
        guard let id = settings?.model, !resolving.contains(id), !(settings?.shortlist.contains { $0.id == id } ?? false), chosenNames[id] == nil else { return }
        resolving.insert(id); defer { resolving.remove(id) }
        guard let found = try? await api.models(query: id), let row = found.first(where: { $0.id == id }) else { return }
        chosenNames[id] = row.name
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
    /// The error under Model: a refusal in the server's words, or that the save failed. Not the key's, not the page's.
    var modelError: String?
    /// Names of models chosen from the full list (the settings answer carries only the id), so the row can show the name.
    var chosenNames: [String: String] = [:]

    /// Saves the model. Returns what to tell the parent when it could not be saved (the picker stays open), else nil.
    @discardableResult
    func setModel(_ id: String, name: String? = nil) async -> String? {
        let id = id.trimmingCharacters(in: .whitespaces); guard !id.isEmpty else { return nil }
        let e = store.currentEpoch
        do {
            let s = try await api.updateSettings(model: id, reasoning: nil)
            if store.currentEpoch == e { settings = s; modelError = nil; if let name { chosenNames[id] = name } }
            return nil
        } catch {
            if expired(error, epoch: e) { return nil }
            let message: String
            if Self.notBuilt(error) { message = "Settings are not available yet." }
            // a refusal says why in the server's words ("This model cannot call tools, so Lull cannot plan with it.")
            else if case .server(let code, let body)? = error as? APIError, code == 400 || code == 422 { message = OnboardingModel.serverMessage(body) ?? "That model was not accepted." }
            else { message = "Could not save that. Try again." }
            modelError = message
            return message
        }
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
        keyError = nil
        saving = true
        let key: String
        do { key = try await connector.connect() }
        catch {
            saving = false
            if let c = error as? OpenRouterConnectError, let m = c.message { self.keyError = m }
            return
        }
        saving = false
        await save(key, connected: true)
    }

    func retryConnectedKeySave() async {
        guard let key = pendingConnectedKey else { return }
        await save(key, connected: true)
    }

    /// The card opens clean: no old error, no old text.
    func beginKeyCard() { keyError = nil; keyText = "" }

    private func save(_ key: String, connected: Bool) async {
        saving = true; defer { saving = false }
        keyError = nil
        pendingConnectedKey = nil
        let e = store.currentEpoch
        do {
            var saved: SettingsDTO?
            do { saved = try await api.setKey(key) }
            catch let u as APIError where u == .undecodable { saved = try? await api.settings() } // stored; the answer was unreadable
            if store.currentEpoch == e { if let saved { settings = saved }; keyError = nil; keyText = ""; keySavedCount += 1 }
        } catch {
            if expired(error, epoch: e) { return }
            if connected, KeySaveFailure.isRetriable(error) { pendingConnectedKey = key }
            self.keyError = KeySaveFailure.message(error, connected: connected)
        }
    }
    func setKey(_ k: String) async {
        await save(k.trimmingCharacters(in: .whitespacesAndNewlines), connected: false)
    }
}

extension SettingsModel: KeyCardModel {
    var isBusy: Bool { saving }
    func connectKey() async { await connectOpenRouter() }
    func retryKey() async { await retryConnectedKeySave() }
    func checkKey() async {
        let key = keyText.trimmingCharacters(in: .whitespacesAndNewlines)
        keyError = nil
        guard !key.isEmpty else { keyError = "Paste your OpenRouter key."; return }
        await save(key, connected: false)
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
    @State private var showKeyCard = false
    @State private var showModelPicker = false
    @State private var babyCard: BabyDTO?
    @State private var addingBaby = false
    @State private var confirmDelete = false
    @State private var unsynced: Int?
    @State private var endError: String?
    @State private var ending = false
    @State private var notificationStatus: UNAuthorizationStatus?

    init(api: APIClient, onSignOut: @escaping (_ deleteAccount: Bool, _ force: Bool) async -> AppStore.EndSessionResult) {
        let m = SettingsModel(api: api)
        m.connector = AppEnvironment.shared.connector
        _model = State(initialValue: m); self.onSignOut = onSignOut
    }

    /// The same card as onboarding's key step.
    private var keySheet: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    StepTitle(title: "Your OpenRouter key", subtitle: "Lull plans with a model you choose, paid from your own OpenRouter account.")
                    KeyCard(model: model)
                }.padding(.horizontal, 24).padding(.bottom, 30)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(Backdrop())
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { showKeyCard = false }.accessibilityIdentifier("keyCardClose") } }
            .navigationBarTitleDisplayMode(.inline)
        }
        .presentationDetents([.large])
    }

    @Environment(\.layoutMode) private var mode
    @State private var part = SettingsPart.initial

    /// One block of the list: the same sections as ever, in one place whichever way they are shown.
    @ViewBuilder private func block(_ b: SettingsPart.Block) -> some View {
        switch b {
        case .babies:
                // Each baby's he, she or they is in its card.
                BabiesSection(store: store, card: $babyCard, adding: $addingBaby)
        case .key:
                Section("OpenRouter key") {
                    LabeledContent("Key", value: model.keyStatus).accessibilityIdentifier("keyMasked")
                    if let c = model.settings?.creditLeftUsd { LabeledContent("Credit left", value: String(format: "$%.2f", c)) }
                    // One button: the card has Connect with OpenRouter first and a pasted key second, like onboarding's key step.
                    Button("Change key") { model.beginKeyCard(); showKeyCard = true }.accessibilityIdentifier("keyCardOpen")
                    Text(SettingsModel.connectNote).font(.footnote).foregroundStyle(.secondary)
                    if model.hasUnsavedConnectedKey {
                        HStack {
                            Text("A new key is waiting to be saved.").font(Theme.ui(13)).foregroundStyle(Theme.sand)
                            Spacer()
                            Button("Save again") { Task { await model.retryConnectedKeySave() } }.disabled(model.saving)
                                .accessibilityIdentifier("keyWaitingSave")
                        }
                    }
                    if let e = model.error { Text(e).foregroundStyle(Theme.coral).font(Theme.ui(13)) }
                }
        case .model:
                Section("Model") {
                    if let s = model.settings {
                        // One row: it opens the searchable list (Recommended on top, then every model that can call tools).
                        Button { showModelPicker = true } label: {
                            HStack {
                                Text("Model").foregroundStyle(Theme.text)
                                Spacer()
                                Text(ModelPicker.displayName(for: s.model, shortlist: s.shortlist, chosen: model.chosenNames)).foregroundStyle(Theme.textDim).lineLimit(1)
                                Image(systemName: "chevron.right").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.textDim)
                            }
                        }.accessibilityIdentifier("modelPicker")
                        if let e = model.modelError { Text(e).foregroundStyle(Theme.coral).font(Theme.ui(13)).accessibilityIdentifier("modelError") }
                        if let note = s.modelNote {
                            Label(note, systemImage: "exclamationmark.triangle").foregroundStyle(Theme.sand).font(Theme.ui(13)).accessibilityIdentifier("modelNote")
                        }
                        Picker("Reasoning", selection: Binding(get: { s.reasoning }, set: { v in Task { await model.setReasoning(v) } })) {
                            ForEach(["off", "low", "medium", "high"], id: \.self) { Text($0.capitalized).tag($0) }
                        }.pickerStyle(.segmented).accessibilityIdentifier("reasoning")
                    } else { ProgressView() }
                }
        case .night:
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
        case .cost:
                Section("Cost") {
                    LabeledContent("Today", value: model.settings?.todayCostUsd.map { String(format: "$%.3f", $0) } ?? "–").accessibilityIdentifier("todayCost")
                    NavigationLink("Debug: last 50 calls") { DebugView(model: model) }.accessibilityIdentifier("debugLink")
                }
        case .notifications:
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
        case .account:
                Section {
                    Button("Sign out") { end(deleteAccount: false) }.disabled(ending).accessibilityIdentifier("signOut")
                    Button("Delete account", role: .destructive) { confirmDelete = true }.disabled(ending).accessibilityIdentifier("deleteAccount")
                    if let endError { Text(endError).foregroundStyle(Theme.coral).font(Theme.ui(13)).accessibilityIdentifier("endSessionError") }
                }
        }
    }

    /// The list of sections, all of them (the iPhone and the iPad's portrait) or the ones of one part (the split's detail).
    private func form(_ blocks: [SettingsPart.Block]) -> some View {
        Form {
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, b in block(b) }
        }
        .scrollContentBackground(.hidden)
    }

    private var sidebar: some View {
        List {
            ForEach(SettingsPart.allCases) { p in
                Button { part = p } label: {
                    Label(p.title, systemImage: p.icon).foregroundStyle(part == p ? Theme.accent : Theme.text)
                }
                .listRowBackground(part == p ? Theme.accent.opacity(0.14) : Theme.card)
                .accessibilityIdentifier("settingsPart.\(p.id)").accessibilityAddTraits(part == p ? .isSelected : [])
            }
        }
        .scrollContentBackground(.hidden).frame(width: 300)
    }

    /// The title and the Done button belong to the stack the list is in.
    private func titled<V: View>(_ v: V) -> some View {
        // the stack paints its own opaque background: the backdrop goes on the stack's root (and as the navigation container's background)
        v.background(Backdrop()).containerBackground(for: .navigation) { Backdrop() }.navigationTitle("Settings").navigationBarTitleDisplayMode(.inline)
            .toolbar { if !inTab { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() }.accessibilityIdentifier("closeSettings") } } }
    }

    var body: some View {
        Group {
            Group {
                if SettingsPart.usesSplit(mode) {
                    HStack(spacing: 0) {
                        sidebar.padding(.leading, LayoutMode.railWidth)   // the rail's inset is not applied inside this page
                        Rectangle().fill(Theme.line).frame(width: 1)
                        // only the detail is a stack: a page pushed from it (the model list, Debug) stays in this column, the sections stay on the left
                        NavigationStack {
                            titled(form(part.blocks).frame(maxWidth: 720).frame(maxWidth: .infinity, alignment: .leading))
                        }
                        .id(part)   // another section starts a fresh stack: a page pushed in the old one is gone
                    }
                } else {
                    NavigationStack { titled(form(SettingsPart.listBlocks)) }
                }
            }
            .background(Backdrop())
            .scrollDismissesKeyboard(.interactively)
            .sheet(isPresented: $showKeyCard) { keySheet.formSheet() }
            .sheet(item: $babyCard) { b in BabyCardSheet(model: BabyCardModel(baby: b, store: store, api: model.api, calendar: store.calendar)).formSheet() }
            .sheet(isPresented: $addingBaby) { AddBabySheet(store: store).formSheet() }
            .sheet(isPresented: $showModelPicker) {
                ModelPickerView(model: ModelPickerModel(api: model.api, shortlist: model.settings?.shortlist ?? [], current: model.settings?.model)) { row in
                    await model.setModel(row.id, name: row.name)
                }
                .formSheet()
            }
            .onChange(of: model.keySavedCount) { _, _ in showKeyCard = false }
            .confirmationDialog("Delete your account and all baby data? This cannot be undone.", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("Delete account", role: .destructive) { end(deleteAccount: true) }.accessibilityIdentifier("confirmDeleteAccount")
            }
            .confirmationDialog("\(unsynced ?? 0) change(s) have not reached the server yet. Sign out anyway and lose them?",
                                isPresented: Binding(get: { unsynced != nil }, set: { if !$0 { unsynced = nil } }), titleVisibility: .visible) {
                Button("Sign out and lose them", role: .destructive) { end(deleteAccount: false, force: true) }.accessibilityIdentifier("confirmSignOutUnsynced")
            }
        }
        .task { await model.load(); await loadNotificationStatus(); await store.refreshBabies() }
        // the name of a model outside the shortlist is looked up on its own, so the page does not wait for it
        .task(id: model.settings?.model) { await model.resolveModelName() }
        // the page stays alive between visits: after a failed load, showing it again tries again
        .onChange(of: tabActive) { _, active in if active { Task { await model.reloadIfNeeded(); await model.resolveModelName(); await loadNotificationStatus() } } }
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
