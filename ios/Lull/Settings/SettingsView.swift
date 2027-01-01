import SwiftUI
@preconcurrency import UserNotifications

@MainActor @Observable
final class SettingsModel {
    var settings: SettingsDTO?
    var calls: [DebugCall] = []
    /// LUL-68: the Debug list by planner turn; nil on a server without turns (the flat `calls` show).
    var turns: [DebugTurn]?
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

    /// The key, the model and reasoning are the owner's (server #190); a caregiver sees them read-only with this note.
    var canChange: Bool { store.isFamilyOwner }
    var ownerNote: String? { canChange ? nil : OwnerOnly.note(ownerName: store.familyOwnerName) }
    /// A reasoning setting as it is read: "Medium" (the control's titles; a caregiver sees it as text).
    static func reasoningTitle(_ r: String) -> String { r.capitalized }

    /// "Connected, ends 7e2b", "Connected" when the server does not say the end, or "Not set".
    var keyStatus: String {
        guard let masked = settings?.keyMasked, !masked.isEmpty else { return "Not set" }
        // the server masks the middle: "sk-or-…7e2b" or "sk-or-...7e2b"
        let tail = masked.components(separatedBy: CharacterSet(charactersIn: "…")).last.map { $0.components(separatedBy: "...").last ?? $0 } ?? ""
        return tail != masked && !tail.isEmpty ? "Connected, ends \(tail)" : "Connected"
    }

    /// "Connected · ··7e2b" for the one-line key row, "Connected" without the end, or "Not set".
    var keyStatusShort: String {
        if hasUnsavedConnectedKey { return "Not saved" }
        let full = keyStatus
        guard full.hasPrefix("Connected, ends ") else { return full }
        return "Connected · ··" + full.dropFirst("Connected, ends ".count)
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
    /// The server has no turns for Debug (LUL-68): `?group=turn` is unknown (404) or answers a shape this build cannot read.
    private static func noTurns(_ error: Error) -> Bool { notBuilt(error) || (error as? APIError) == .undecodable }

    /// The turns first. A 401 signs out. The first load falls back to the flat list of calls on any other error; a refresh does only on a
    /// 404 (an older server) or an answer that does not decode, and otherwise (offline, a 500) keeps the turns on screen.
    func loadCalls() async {
        let e = store.currentEpoch
        do { turns = Array(try await api.debugTurns().prefix(50)); return } catch {
            if expired(error, epoch: e) { return }
            if !Self.noTurns(error), turns != nil { return }   // a failed refresh keeps the turns on screen
        }
        turns = nil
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
            if OwnerOnly.isRefusal(error) { message = OwnerOnly.note(ownerName: store.familyOwnerName) }
            else if Self.notBuilt(error) { message = "Settings are not available yet." }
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
        catch {
            if expired(error, epoch: e) { return }
            if OwnerOnly.isRefusal(error) { self.error = OwnerOnly.note(ownerName: store.familyOwnerName) }
            else if Self.notBuilt(error) { self.error = "Settings are not available yet." }
        }
    }
    var connector: OpenRouterConnector = .system
    static let connectNote = "Connecting makes a new OpenRouter key for Lull. Your old key stays valid in your OpenRouter account until you delete it."

    /// A key from Connect that could not be saved yet. It exists at OpenRouter already: kept in memory only, so "Save again"
    /// needs no new sign-in.
    var pendingConnectedKey: String?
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
            if OwnerOnly.isRefusal(error) { keyError = OwnerOnly.note(ownerName: store.familyOwnerName); return }
            if connected, KeySaveFailure.isRetriable(error) { pendingConnectedKey = key }
            self.keyError = KeySaveFailure.message(error, connected: connected)
        }
    }
    func setKey(_ k: String) async {
        await save(k.trimmingCharacters(in: .whitespacesAndNewlines), connected: false)
    }

    // MARK: LUL-34 volume units

    /// A change of unit is in flight.
    var unitBusy = false
    /// Why the last change did not happen ("Only Jordan can change this.").
    var unitError: String?

    /// The owner's ml / oz switch (`PATCH /settings { volumeUnit }`), on every plan. The phone shows the new unit at once; the widgets, the
    /// Live Activities and the Watch follow through `store.onVolumeUnitChanged`. A caregiver (or a screen from before the role changed)
    /// gets the owner note and nothing changes. Returns whether the server took it.
    @discardableResult
    func setVolumeUnit(_ unit: VolumeUnit) async -> Bool {
        guard canChange else { unitError = OwnerOnly.note(ownerName: store.familyOwnerName); return false }
        guard unit != store.volumeUnit, !unitBusy else { return true }
        unitBusy = true; defer { unitBusy = false }
        unitError = nil
        let e = store.currentEpoch
        do {
            let s = try await api.setVolumeUnit(unit)
            guard store.currentEpoch == e else { return false }
            store.applyVolumeUnit(s.volumeUnit ?? unit)
            return true
        } catch {
            if expired(error, epoch: e) { return false }
            if OwnerOnly.isRefusal(error) { unitError = OwnerOnly.note(ownerName: store.familyOwnerName) }
            else if Self.notBuilt(error) { unitError = "Settings are not available yet." }
            else { unitError = "Could not change that. Try again." }
            return false
        }
    }

    // MARK: LUL-7 optional BYOK on Standard / Pro

    /// A switch of optional BYOK is in flight.
    var byokBusy = false
    /// Why the last switch did not happen.
    var byokError: String?

    /// Turns the owner's "Use my own OpenRouter key" on or off. Off deletes the key on the server (no idle key at rest).
    /// Returns whether the server took it; the caller then refreshes billing so Model & key shows or hides.
    @discardableResult
    func setPreferByok(_ on: Bool) async -> Bool {
        on ? await byokChange { try await self.api.setPreferByok(true) } : await switchBackToIncludedAI()
    }

    /// The 1-tap "Switch back to Lull's included AI": deletes the stored key and turns optional BYOK off in one step.
    @discardableResult
    func switchBackToIncludedAI() async -> Bool {
        await byokChange { try await self.api.deleteKey() }
    }

    private func byokChange(_ call: @escaping () async throws -> SettingsDTO) async -> Bool {
        byokBusy = true; defer { byokBusy = false }
        byokError = nil
        let e = store.currentEpoch
        do {
            let s = try await call()
            if store.currentEpoch == e { settings = s; modelError = nil; keyError = nil; pendingConnectedKey = nil }
            return true
        } catch {
            if expired(error, epoch: e) { return false }
            if OwnerOnly.isRefusal(error) { byokError = OwnerOnly.note(ownerName: store.familyOwnerName) }
            else if Self.notBuilt(error) { byokError = "Settings are not available yet." }
            else if case .server(_, let body)? = error as? APIError, let m = OnboardingModel.serverMessage(body) { byokError = m }
            else { byokError = "Could not change that. Try again." }
            return false
        }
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
    @State private var aboutSupport: AboutSupportModel
    var onSignOut: (_ deleteAccount: Bool, _ force: Bool) async -> AppStore.EndSessionResult
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @Bindable private var store = AppEnvironment.shared.store
    @Bindable private var billing = AppEnvironment.shared.billing
    @State private var showPlanPicker = false
    @State private var showKeyCard = false
    @State private var showModelPicker = false
    /// LUL-7: asks before switching back to included AI from Model & key (the saved key is deleted).
    @State private var confirmSwitchBack = false
    @AppStorage(StatsPrefs.boundaryKey) private var statsBoundary = DayBoundary.midnight.rawValue
    @State private var babyCard: BabyDTO?
    @State private var addingBaby = false
    @Bindable private var family = AppEnvironment.shared.family
    @State private var addingCaregiver = false
    @State private var confirmLeave = false
    @State private var needsOwner: MemberDTO?
    @State private var confirmDelete = false
    @State private var unsynced: Int?
    @State private var endError: String?
    @State private var ending = false
    @State private var notificationStatus: UNAuthorizationStatus?
    /// "Remind me to prepare bottles" and "How early", as saved (the preferences are not observed).
    @State private var prepareOn = false
    @State private var prepareLead = PrepareReminders.defaultLead
    /// Live Activities on this phone (the switch), and allowed in iOS Settings.
    @State private var liveOn = true
    @State private var liveSystemOn = true
    @State private var part = SettingsPart.initial

    init(api: APIClient, aboutSupport: AboutSupportModel? = nil, onSignOut: @escaping (_ deleteAccount: Bool, _ force: Bool) async -> AppStore.EndSessionResult) {
        let m = SettingsModel(api: api)
        m.connector = AppEnvironment.shared.connector
        _model = State(initialValue: m)
        _aboutSupport = State(initialValue: aboutSupport ?? AboutSupportModel())
        self.onSignOut = onSignOut
    }

    var body: some View {
        SettingsContentLayout(
            model: model,
            aboutSupport: aboutSupport,
            store: store,
            billing: billing,
            family: family,
            part: $part,
            statsBoundary: $statsBoundary,
            babyCard: $babyCard,
            addingBaby: $addingBaby,
            addingCaregiver: $addingCaregiver,
            confirmLeave: $confirmLeave,
            confirmDelete: $confirmDelete,
            showPlanPicker: $showPlanPicker,
            showKeyCard: $showKeyCard,
            showModelPicker: $showModelPicker,
            confirmSwitchBack: $confirmSwitchBack,
            prepareOn: $prepareOn,
            prepareLead: $prepareLead,
            liveOn: $liveOn,
            liveSystemOn: liveSystemOn,
            notificationStatus: notificationStatus,
            endError: endError,
            ending: ending,
            onDismiss: { dismiss() },
            onAfterByokChange: { await afterByokChange() },
            onLoadNotificationStatus: { await loadNotificationStatus() },
            onSyncPrepareState: { syncPrepareStateFromAccount() },
            onEnd: { deleteAccount, force in end(deleteAccount: deleteAccount, force: force) },
            onEmailSupport: { emailSupport() }
        )
        .modifier(SettingsSheetsModifier(
            model: model,
            store: store,
            billing: billing,
            family: family,
            showPlanPicker: $showPlanPicker,
            showKeyCard: $showKeyCard,
            babyCard: $babyCard,
            addingBaby: $addingBaby,
            showModelPicker: $showModelPicker,
            addingCaregiver: $addingCaregiver
        ))
        .modifier(SettingsDialogsModifier(
            model: model,
            family: family,
            confirmLeave: $confirmLeave,
            needsOwner: $needsOwner,
            confirmSwitchBack: $confirmSwitchBack,
            confirmDelete: $confirmDelete,
            unsynced: $unsynced,
            onLeaveFamily: { await leaveFamily() },
            onAfterByokChange: { await afterByokChange() },
            onEnd: { deleteAccount, force in end(deleteAccount: deleteAccount, force: force) }
        ))
        .modifier(SettingsObserversModifier(
            model: model,
            aboutSupport: aboutSupport,
            store: store,
            billing: billing,
            family: family,
            part: $part,
            onSyncPrepareState: { syncPrepareStateFromAccount() },
            onLoadNotificationStatus: { await loadNotificationStatus() }
        ))
    }

    private func emailSupport() {
        let info = SupportEmailBuilder.currentInfo(watchState: AppEnvironment.shared.watchBridge.watchSupportState)
        let support = aboutSupport
        guard let url = SupportEmailBuilder.mailtoURL(for: info) else {
            support.handleMailOpenResult(accepted: false, info: info)
            return
        }
        openURL(url) { accepted in
            Task { @MainActor in
                support.handleMailOpenResult(accepted: accepted, info: info)
            }
        }
    }

    /// After optional BYOK turned on or off: the billing answer decides whether Model & key shows, the iPad split leaves a hidden
    /// part, and the plan refreshes calmly on the AI the family now uses.
    private func afterByokChange() async {
        await billing.refreshStatus()
        part = SettingsPart.fallbackSelection(current: part, billing: billing.status)
        await model.load()
        if billing.status?.isActive == true { await store.refresh(showPlanning: true) }
    }

    private func syncPrepareStateFromAccount() {
        guard !AppEnvironment.shared.feedPrepSync.isSaving else { return }
        if let enabled = family.account?.member.feedPrepEnabled {
            prepareOn = enabled
            if let lead = family.account?.member.feedPrepLeadMin, PrepareReminders.leadOptions.contains(lead) {
                prepareLead = lead
            } else {
                prepareLead = store.prefs.prepareLead
            }
        } else {
            prepareOn = store.prefs.prepareReminders
            prepareLead = store.prefs.prepareLead
        }
    }

    private func loadNotificationStatus() async {
        liveOn = AppEnvironment.shared.liveActivities.enabled
        liveSystemOn = AppEnvironment.shared.liveActivities.systemEnabled
        notificationStatus = AppEnvironment.shared.isMock ? .authorized : await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
    }

    private func leaveFamily() async {
        switch await family.leave() {
        case .left: AppEnvironment.shared.leftFamily()
        case .needsOwner(let next): needsOwner = next
        case .failed: break
        }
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

private struct SettingsContentLayout: View {
    let model: SettingsModel
    let aboutSupport: AboutSupportModel
    let store: AppStore
    let billing: BillingManager
    let family: FamilyModel
    @Binding var part: SettingsPart
    @Binding var statsBoundary: String
    @Binding var babyCard: BabyDTO?
    @Binding var addingBaby: Bool
    @Binding var addingCaregiver: Bool
    @Binding var confirmLeave: Bool
    @Binding var confirmDelete: Bool
    @Binding var showPlanPicker: Bool
    @Binding var showKeyCard: Bool
    @Binding var showModelPicker: Bool
    @Binding var confirmSwitchBack: Bool
    @Binding var prepareOn: Bool
    @Binding var prepareLead: Int
    @Binding var liveOn: Bool
    let liveSystemOn: Bool
    let notificationStatus: UNAuthorizationStatus?
    let endError: String?
    let ending: Bool
    let onDismiss: () -> Void
    let onAfterByokChange: @MainActor () async -> Void
    let onLoadNotificationStatus: @MainActor () async -> Void
    let onSyncPrepareState: () -> Void
    let onEnd: (_ deleteAccount: Bool, _ force: Bool) -> Void
    let onEmailSupport: () -> Void

    @Environment(\.inTab) private var inTab
    @Environment(\.layoutMode) private var mode
    @Environment(\.contentWidth) private var contentWidth

    var body: some View {
        Group {
            if SettingsPart.usesSplit(mode, contentWidth: contentWidth) {
                HStack(spacing: 0) {
                    SettingsSidebarColumn(billing: billing, part: $part)
                    Rectangle().fill(Theme.line).frame(width: 1)
                    // only the detail is a stack: a page pushed from it (the model list, Debug) stays in this column, the sections stay on the left
                    NavigationStack {
                        SettingsSplitDetail(
                            title: part.title,
                            blocks: part.blocks,
                            model: model,
                            aboutSupport: aboutSupport,
                            store: store,
                            billing: billing,
                            family: family,
                            statsBoundary: $statsBoundary,
                            babyCard: $babyCard,
                            addingBaby: $addingBaby,
                            addingCaregiver: $addingCaregiver,
                            confirmLeave: $confirmLeave,
                            confirmDelete: $confirmDelete,
                            showPlanPicker: $showPlanPicker,
                            showKeyCard: $showKeyCard,
                            showModelPicker: $showModelPicker,
                            confirmSwitchBack: $confirmSwitchBack,
                            prepareOn: $prepareOn,
                            prepareLead: $prepareLead,
                            liveOn: $liveOn,
                            liveSystemOn: liveSystemOn,
                            notificationStatus: notificationStatus,
                            endError: endError,
                            ending: ending,
                            onAfterByokChange: onAfterByokChange,
                            onLoadNotificationStatus: onLoadNotificationStatus,
                            onSyncPrepareState: onSyncPrepareState,
                            onEnd: onEnd,
                            onEmailSupport: onEmailSupport
                        )
                        .frame(maxWidth: 720).frame(maxWidth: .infinity, alignment: .leading)
                        .modifier(SettingsTitledModifier(onDismiss: onDismiss))
                        // in the tab no empty bar pushes the heading down; a page pushed from here keeps its back bar
                        .toolbar(inTab ? .hidden : .automatic, for: .navigationBar)
                    }
                    .id(part)   // another section starts a fresh stack: a page pushed in the old one is gone
                }
                .padding(.leading, SettingsPart.splitLeadingInset)   // beside the rail, as the single list
            } else {
                NavigationStack {
                    SettingsFormView(
                        blocks: SettingsPart.visibleListBlocks(for: billing.status),
                        model: model,
                        aboutSupport: aboutSupport,
                        store: store,
                        billing: billing,
                        family: family,
                        statsBoundary: $statsBoundary,
                        babyCard: $babyCard,
                        addingBaby: $addingBaby,
                        addingCaregiver: $addingCaregiver,
                        confirmLeave: $confirmLeave,
                        confirmDelete: $confirmDelete,
                        showPlanPicker: $showPlanPicker,
                        showKeyCard: $showKeyCard,
                        showModelPicker: $showModelPicker,
                        confirmSwitchBack: $confirmSwitchBack,
                        prepareOn: $prepareOn,
                        prepareLead: $prepareLead,
                        liveOn: $liveOn,
                        liveSystemOn: liveSystemOn,
                        notificationStatus: notificationStatus,
                        endError: endError,
                        ending: ending,
                        onAfterByokChange: onAfterByokChange,
                        onLoadNotificationStatus: onLoadNotificationStatus,
                        onSyncPrepareState: onSyncPrepareState,
                        onEnd: onEnd,
                        onEmailSupport: onEmailSupport
                    )
                    .modifier(SettingsTitledModifier(onDismiss: onDismiss))
                }
                .padding(.leading, mode.usesRail ? 1 : 0)   // not under the rail
            }
        }
        .background(Backdrop())
        .scrollDismissesKeyboard(.interactively)
    }
}

/// The title and the Done button belong to the stack the list is in.
private struct SettingsTitledModifier: ViewModifier {
    let onDismiss: () -> Void
    @Environment(\.inTab) private var inTab
    @Environment(\.layoutMode) private var mode
    @Environment(\.contentWidth) private var contentWidth

    func body(content: Content) -> some View {
        // the stack paints its own opaque background: the backdrop goes on the stack's root (and as the navigation container's background)
        content
            .background(Backdrop()).containerBackground(for: .navigation) { Backdrop() }
            .navigationTitle(SettingsPart.usesSplit(mode, contentWidth: contentWidth) ? "" : "Settings")
            .navigationBarTitleDisplayMode(mode == .compact ? .large : .inline)
            .toolbar { if !inTab { ToolbarItem(placement: .confirmationAction) { Button("Done") { onDismiss() }.accessibilityIdentifier("closeSettings") } } }
    }
}

private struct SettingsSidebarRowBackground: View {
    let selected: Bool
    var body: some View {
        if selected {
            Theme.accent.opacity(0.18)
        } else {
            SettingsGlass.card
        }
    }
}

/// The split's sections list under its heading, on the detail heading's line.
private struct SettingsSidebarColumn: View {
    let billing: BillingManager
    @Binding var part: SettingsPart
    @Environment(\.headerTop) private var headerTop

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SettingsGlass.heading("Settings", id: "settingsHeading")
                .padding(.horizontal, 20)
                .padding(.top, SettingsPart.splitTop(headerTop: headerTop))
                .padding(.bottom, 4)
            List {
                ForEach(SettingsPart.visibleCases(for: billing.status)) { p in
                    Button { part = p } label: {
                        HStack(spacing: 12) {
                            IconTile(symbol: p.icon, tint: p.tint)
                            Text(p.title).foregroundStyle(part == p ? Theme.accent : Theme.text)
                            Spacer(minLength: 8)
                            Image(systemName: "chevron.right").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.textDim)
                                .accessibilityIdentifier("settingsChevron.\(p.id)")
                        }
                    }
                    .listRowBackground(SettingsSidebarRowBackground(selected: part == p))
                    .accessibilityIdentifier("settingsPart.\(p.id)").accessibilityAddTraits(part == p ? .isSelected : [])
                }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .contentMargins(.top, SettingsPart.splitScrollTopMargin, for: .scrollContent)
            .padding(.trailing, SettingsPart.splitDividerGutter)   // clear of the hairline, whatever margins the system keeps (LUL-17)
        }
        .frame(width: CGFloat(SettingsPart.sidebarWidth))
    }
}

/// The detail's heading and form, clear of the hairline on their side too.
private struct SettingsSplitDetail: View {
    let title: String
    let blocks: [SettingsPart.Block]
    let model: SettingsModel
    let aboutSupport: AboutSupportModel
    let store: AppStore
    let billing: BillingManager
    let family: FamilyModel
    @Binding var statsBoundary: String
    @Binding var babyCard: BabyDTO?
    @Binding var addingBaby: Bool
    @Binding var addingCaregiver: Bool
    @Binding var confirmLeave: Bool
    @Binding var confirmDelete: Bool
    @Binding var showPlanPicker: Bool
    @Binding var showKeyCard: Bool
    @Binding var showModelPicker: Bool
    @Binding var confirmSwitchBack: Bool
    @Binding var prepareOn: Bool
    @Binding var prepareLead: Int
    @Binding var liveOn: Bool
    let liveSystemOn: Bool
    let notificationStatus: UNAuthorizationStatus?
    let endError: String?
    let ending: Bool
    let onAfterByokChange: @MainActor () async -> Void
    let onLoadNotificationStatus: @MainActor () async -> Void
    let onSyncPrepareState: () -> Void
    let onEnd: (_ deleteAccount: Bool, _ force: Bool) -> Void
    let onEmailSupport: () -> Void
    @Environment(\.headerTop) private var headerTop

    var body: some View {
        VStack(spacing: 0) {
            SettingsGlass.heading(title, id: "settingsDetailHeading")
                .padding(.horizontal, 20)
                .padding(.top, SettingsPart.splitTop(headerTop: headerTop))
                .padding(.bottom, 4)
            SettingsFormView(
                blocks: blocks,
                model: model,
                aboutSupport: aboutSupport,
                store: store,
                billing: billing,
                family: family,
                statsBoundary: $statsBoundary,
                babyCard: $babyCard,
                addingBaby: $addingBaby,
                addingCaregiver: $addingCaregiver,
                confirmLeave: $confirmLeave,
                confirmDelete: $confirmDelete,
                showPlanPicker: $showPlanPicker,
                showKeyCard: $showKeyCard,
                showModelPicker: $showModelPicker,
                confirmSwitchBack: $confirmSwitchBack,
                prepareOn: $prepareOn,
                prepareLead: $prepareLead,
                liveOn: $liveOn,
                liveSystemOn: liveSystemOn,
                notificationStatus: notificationStatus,
                endError: endError,
                ending: ending,
                onAfterByokChange: onAfterByokChange,
                onLoadNotificationStatus: onLoadNotificationStatus,
                onSyncPrepareState: onSyncPrepareState,
                onEnd: onEnd,
                onEmailSupport: onEmailSupport
            )
            .contentMargins(.top, SettingsPart.splitScrollTopMargin, for: .scrollContent)
        }
        .padding(.leading, SettingsPart.splitDividerGutter)
    }
}

/// The list of sections, all of them (the iPhone and the iPad's portrait) or the ones of one part (the split's detail).
private struct SettingsFormView: View {
    let blocks: [SettingsPart.Block]
    let model: SettingsModel
    let aboutSupport: AboutSupportModel
    let store: AppStore
    let billing: BillingManager
    let family: FamilyModel
    @Binding var statsBoundary: String
    @Binding var babyCard: BabyDTO?
    @Binding var addingBaby: Bool
    @Binding var addingCaregiver: Bool
    @Binding var confirmLeave: Bool
    @Binding var confirmDelete: Bool
    @Binding var showPlanPicker: Bool
    @Binding var showKeyCard: Bool
    @Binding var showModelPicker: Bool
    @Binding var confirmSwitchBack: Bool
    @Binding var prepareOn: Bool
    @Binding var prepareLead: Int
    @Binding var liveOn: Bool
    let liveSystemOn: Bool
    let notificationStatus: UNAuthorizationStatus?
    let endError: String?
    let ending: Bool
    let onAfterByokChange: @MainActor () async -> Void
    let onLoadNotificationStatus: @MainActor () async -> Void
    let onSyncPrepareState: () -> Void
    let onEnd: (_ deleteAccount: Bool, _ force: Bool) -> Void
    let onEmailSupport: () -> Void
    @Environment(\.inTab) private var inTab
    @Environment(\.layoutMode) private var mode

    var body: some View {
        Form {
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, b in
                SettingsBlockView(
                    block: b,
                    model: model,
                    aboutSupport: aboutSupport,
                    store: store,
                    billing: billing,
                    family: family,
                    statsBoundary: $statsBoundary,
                    babyCard: $babyCard,
                    addingBaby: $addingBaby,
                    addingCaregiver: $addingCaregiver,
                    confirmLeave: $confirmLeave,
                    confirmDelete: $confirmDelete,
                    showPlanPicker: $showPlanPicker,
                    showKeyCard: $showKeyCard,
                    showModelPicker: $showModelPicker,
                    confirmSwitchBack: $confirmSwitchBack,
                    prepareOn: $prepareOn,
                    prepareLead: $prepareLead,
                    liveOn: $liveOn,
                    liveSystemOn: liveSystemOn,
                    notificationStatus: notificationStatus,
                    endError: endError,
                    ending: ending,
                    onAfterByokChange: onAfterByokChange,
                    onLoadNotificationStatus: onLoadNotificationStatus,
                    onSyncPrepareState: onSyncPrepareState,
                    onEnd: onEnd,
                    onEmailSupport: onEmailSupport
                )
            }
        }
        .scrollContentBackground(.hidden).accessibilityIdentifier("settingsForm")
        // the floating bar is over the end of the list (the stack does not pass its inset on): leave room so the last row scrolls clear of it
        .contentMargins(.bottom, inTab && !mode.usesRail ? 96 : 0, for: .scrollContent)
    }
}

/// One block of the list: the same sections whichever way they are shown. The rows sit on a frosted material (the cards of Home);
/// the switches and the segmented control are the system's Liquid Glass.
private struct SettingsBlockView: View {
    let block: SettingsPart.Block
    let model: SettingsModel
    let aboutSupport: AboutSupportModel
    let store: AppStore
    let billing: BillingManager
    let family: FamilyModel
    @Binding var statsBoundary: String
    @Binding var babyCard: BabyDTO?
    @Binding var addingBaby: Bool
    @Binding var addingCaregiver: Bool
    @Binding var confirmLeave: Bool
    @Binding var confirmDelete: Bool
    @Binding var showPlanPicker: Bool
    @Binding var showKeyCard: Bool
    @Binding var showModelPicker: Bool
    @Binding var confirmSwitchBack: Bool
    @Binding var prepareOn: Bool
    @Binding var prepareLead: Int
    @Binding var liveOn: Bool
    let liveSystemOn: Bool
    let notificationStatus: UNAuthorizationStatus?
    let endError: String?
    let ending: Bool
    let onAfterByokChange: @MainActor () async -> Void
    let onLoadNotificationStatus: @MainActor () async -> Void
    let onSyncPrepareState: () -> Void
    let onEnd: (_ deleteAccount: Bool, _ force: Bool) -> Void
    let onEmailSupport: () -> Void

    var body: some View {
        switch block {
        case .babies:
            // Each baby's he, she or they is in its card.
            BabiesSection(store: store, card: $babyCard, adding: $addingBaby).settingsCard()
        case .stats:
            SettingsStatsSections(model: model, store: store, statsBoundary: $statsBoundary)
        case .subscription:
            SubscriptionSection(
                billing: billing,
                isOwner: store.isFamilyOwner,
                ownerName: store.familyOwnerName,
                onSubscribe: { showPlanPicker = true },
                onConnectKey: { model.beginKeyCard(); showKeyCard = true },
                onRestored: { Task { await model.load(); await store.refresh(showPlanning: true) } },
                hasSavedKey: model.settings?.hasOpenRouterKey == true || model.settings?.keyMasked != nil,
                byokBusy: model.byokBusy,
                byokError: model.byokError,
                onEnableByok: { Task { if await model.setPreferByok(true) { await onAfterByokChange() } } },
                onSwitchBack: { Task { if await model.switchBackToIncludedAI() { await onAfterByokChange() } } }
            )
        case .modelKey:
            SettingsModelKeySection(
                model: model,
                billing: billing,
                showKeyCard: $showKeyCard,
                showModelPicker: $showModelPicker,
                confirmSwitchBack: $confirmSwitchBack,
                onAfterByokChange: onAfterByokChange
            )
        case .notifications:
            SettingsNotificationsSection(
                store: store,
                family: family,
                notificationStatus: notificationStatus,
                prepareOn: $prepareOn,
                prepareLead: $prepareLead,
                liveOn: $liveOn,
                liveSystemOn: liveSystemOn,
                onLoadNotificationStatus: onLoadNotificationStatus,
                onSyncPrepareState: onSyncPrepareState
            )
        case .caregivers:
            CaregiversSection(family: family, addCaregiver: { addingCaregiver = true }, leave: { confirmLeave = true })
        case .account:
            SettingsAccountSection(
                family: family,
                confirmDelete: $confirmDelete,
                endError: endError,
                ending: ending,
                onEnd: onEnd
            )
        case .about:
            SettingsAboutSection(
                model: model,
                aboutSupport: aboutSupport,
                billing: billing,
                onEmailSupport: onEmailSupport
            )
        }
    }
}

private struct SettingsStatsSections: View {
    let model: SettingsModel
    let store: AppStore
    @Binding var statsBoundary: String
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        Section {
            if typeSize.isAccessibilitySize {
                let selectedBoundary = DayBoundary(rawValue: statsBoundary) ?? .midnight
                HStack(alignment: .top, spacing: 12) {
                    IconTile(symbol: "chart.bar.fill", tint: Theme.lavender)
                        .padding(.top, 8)
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Day boundary")
                            .foregroundStyle(Theme.text)
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                            .layoutProbe("stats.boundary.label")
                        Menu {
                            ForEach(DayBoundary.allCases) { option in
                                Button {
                                    statsBoundary = option.rawValue
                                } label: {
                                    if statsBoundary == option.rawValue {
                                        Label(option.title, systemImage: "checkmark")
                                    } else {
                                        Text(option.title)
                                    }
                                }
                            }
                        } label: {
                            HStack(alignment: .firstTextBaseline, spacing: 6) {
                                Text(selectedBoundary.title)
                                    .multilineTextAlignment(.leading)
                                    .fixedSize(horizontal: false, vertical: true)
                                Image(systemName: "chevron.up.chevron.down")
                                    .imageScale(.small)
                            }
                            .foregroundStyle(Theme.textDim)
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .tint(Theme.textDim)
                        .buttonStyle(.plain)
                        .accessibilityLabel("Day boundary")
                        .accessibilityValue(selectedBoundary.title)
                        .accessibilityIdentifier("stats.boundary")
                        .layoutProbe("stats.boundary.picker")
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            } else {
                HStack(spacing: 12) {
                    IconTile(symbol: "chart.bar.fill", tint: Theme.lavender)
                    // one line each at the usual sizes ("Midnight to midnight" wrapped to three); accessibility sizes stack above
                    Text("Day boundary").foregroundStyle(Theme.text)
                        .fixedSize(horizontal: true, vertical: false)
                        .layoutProbe("stats.boundary.label")
                    Spacer(minLength: 8)
                    Picker("Day boundary", selection: $statsBoundary) {
                        ForEach(DayBoundary.allCases) { Text($0.title).tag($0.rawValue) }
                    }
                    .labelsHidden().pickerStyle(.menu).tint(Theme.textDim)
                    .lineLimit(1).minimumScaleFactor(0.85)
                    .accessibilityIdentifier("stats.boundary")
                    .layoutProbe("stats.boundary.picker")
                }
            }
        } header: { SettingsGlass.header("Stats", id: "statsSettings") }
        footer: {
            Text(statsBoundary == DayBoundary.wake.rawValue
                 ? "A day runs from the morning wake-up to the next one, so a night counts for the day before it."
                 : "A day runs from midnight to midnight; a night is split at midnight.")
                .font(Theme.ui(13)).foregroundStyle(Theme.textDim)
        }
        .settingsCard()
        Section {
            HStack(spacing: 12) {
                IconTile(symbol: "drop.fill", tint: Theme.mint)
                Text("Volume units").foregroundStyle(Theme.text)
                    .fixedSize(horizontal: !typeSize.isAccessibilitySize, vertical: false)
                Spacer(minLength: 8)
                Picker("Volume units", selection: Binding(get: { store.volumeUnit }, set: { u in Task { await model.setVolumeUnit(u) } })) {
                    ForEach(VolumeUnit.allCases, id: \.self) { Text($0.symbol).tag($0) }
                }
                .pickerStyle(.segmented).frame(maxWidth: 140).labelsHidden()
                .disabled(!model.canChange || model.unitBusy)
                .accessibilityIdentifier("volumeUnit.picker")
            }
        } header: { SettingsGlass.header("Units", id: "unitsSettings") }
        footer: {
            if let note = model.unitError ?? model.ownerNote {
                Text(note).font(Theme.ui(13)).foregroundStyle(Theme.textDim).accessibilityIdentifier("volumeUnit.note")
            } else {
                Text("Bottles are shown and logged in \(store.volumeUnit == .oz ? "fluid ounces" : "millilitres") for everyone in the family.")
                    .font(Theme.ui(13)).foregroundStyle(Theme.textDim)
            }
        }
        .settingsCard()
    }
}

private struct SettingsModelKeySection: View {
    let model: SettingsModel
    let billing: BillingManager
    @Binding var showKeyCard: Bool
    @Binding var showModelPicker: Bool
    @Binding var confirmSwitchBack: Bool
    let onAfterByokChange: @MainActor () async -> Void
    @Environment(\.layoutMode) private var mode
    @Environment(\.contentWidth) private var contentWidth

    var body: some View {
        Section {
            if let s = model.settings {
                // One row: it opens the searchable list (Recommended on top, then every model that can call tools).
                let modelRow = HStack(spacing: 12) {
                    IconTile(symbol: "sparkles", tint: Theme.lavender)
                    LabelValueRow(label: Text("Model").foregroundStyle(Theme.text),
                                  value: Text(s.model.map { ModelPicker.displayName(for: $0, shortlist: s.shortlist, chosen: model.chosenNames) } ?? "Managed").foregroundStyle(Theme.textDim).oneLine())
                    if model.canChange { Image(systemName: "chevron.right").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.textDim) }
                }
                if model.canChange {
                    Button { showModelPicker = true } label: { modelRow }.accessibilityIdentifier("modelPicker")
                } else {
                    // a caregiver: read-only (the owner's, #190)
                    modelRow.accessibilityElement(children: .combine).accessibilityIdentifier("modelReadOnly")
                }
                if let e = model.modelError { Text(e).foregroundStyle(Theme.coral).font(Theme.ui(13)).accessibilityIdentifier("modelError") }
                if let note = s.modelNote {
                    Label(note, systemImage: "exclamationmark.triangle").foregroundStyle(Theme.sand).font(Theme.ui(13)).accessibilityIdentifier("modelNote")
                }
                if model.canChange {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("How hard it thinks").font(Theme.ui(15)).foregroundStyle(Theme.textDim).accessibilityIdentifier("reasoningLabel")
                        Picker("Reasoning", selection: Binding(get: { s.reasoning ?? "medium" }, set: { v in Task { await model.setReasoning(v) } })) {
                            ForEach(["off", "low", "medium", "high"], id: \.self) { Text(SettingsModel.reasoningTitle($0)).tag($0) }
                        }.pickerStyle(.segmented).labelsHidden().accessibilityIdentifier("reasoning")
                    }
                } else {
                    // a caregiver: plain text, like the model row (the owner's, #190)
                    LabelValueRow(label: Text("How hard it thinks").foregroundStyle(Theme.text),
                                  value: Text(SettingsModel.reasoningTitle(s.reasoning ?? "medium")).foregroundStyle(Theme.textDim).oneLine())
                        .accessibilityElement(children: .combine).accessibilityIdentifier("reasoningReadOnly")
                }
            } else if let e = model.error {
                Text(e).foregroundStyle(Theme.coral).font(Theme.ui(13)).accessibilityIdentifier("settingsLoadError")
            } else { ProgressView() }
            // One row for the key: it leads to the page with Change key and Debug.
            NavigationLink {
                SettingsKeyPage(model: model, showKeyCard: $showKeyCard)
            } label: {
                HStack(spacing: 12) {
                    IconTile(symbol: "key.fill", tint: Theme.sand)
                    LabelValueRow(label: Text("OpenRouter key").foregroundStyle(Theme.text).oneLine().layoutPriority(1),
                                  value: ViewThatFits(in: .horizontal) {
                                      // the end of the key when there is room, else just "Connected"
                                      Text(model.keyStatusShort).oneLine()
                                      Text(model.keyStatusShort.hasPrefix("Connected") ? "Connected" : model.keyStatusShort).oneLine()
                                  }.foregroundStyle(model.hasUnsavedConnectedKey ? Theme.sand : Theme.textDim))
                }
            }.accessibilityIdentifier("keyRow")
            if let c = model.settings?.creditLeftUsd { LabeledContent("Credit left", value: String(format: "$%.2f", c)) }
            LabeledContent("Cost today", value: model.settings?.todayCostUsd.map { String(format: "$%.3f", $0) } ?? "–").accessibilityIdentifier("todayCost")
            // LUL-7: when the owner's own key fails (no key, no credit, refused), included AI is one tap away (owner only).
            let hasSavedKey = model.settings?.hasOpenRouterKey == true || model.settings?.keyMasked != nil
            if SettingsPart.showsModelKeySwitchBack(isOwner: model.canChange, billing: billing.status, hasSavedKey: hasSavedKey,
                                                    usesSplit: SettingsPart.usesSplit(mode, contentWidth: contentWidth)) {
                Button(BillingCopy.switchBackToIncludedAI) {
                    if hasSavedKey { confirmSwitchBack = true }
                    else { Task { if await model.switchBackToIncludedAI() { await onAfterByokChange() } } }
                }
                .foregroundStyle(Theme.lavender).disabled(model.byokBusy)
                .accessibilityIdentifier("modelKey.switchBackToIncludedAI")
                if let e = model.byokError { Text(e).foregroundStyle(Theme.coral).font(Theme.ui(13)).accessibilityIdentifier("modelKey.byokError") }
            }
        } header: { SettingsGlass.header("Model & key", id: "modelKey") }
        footer: {
            if let note = model.ownerNote {
                Text(note).font(Theme.ui(13)).foregroundStyle(Theme.textDim).accessibilityIdentifier("ownerNote")
            }
        }
        .settingsCard()
    }
}

private struct SettingsNotificationsSection: View {
    let store: AppStore
    let family: FamilyModel
    let notificationStatus: UNAuthorizationStatus?
    @Binding var prepareOn: Bool
    @Binding var prepareLead: Int
    @Binding var liveOn: Bool
    let liveSystemOn: Bool
    let onLoadNotificationStatus: @MainActor () async -> Void
    let onSyncPrepareState: () -> Void
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        Section {
            switch notificationStatus {
            case .authorized, .provisional, .ephemeral:
                HStack(spacing: 12) {
                    IconTile(symbol: "bell.fill", tint: Theme.sunset)
                    Text("Alerts").foregroundStyle(Theme.text); Spacer()
                    Text("On").foregroundStyle(Theme.textDim)
                }.accessibilityElement(children: .combine).accessibilityIdentifier("notificationsOn")
            case .denied:
                Button("Open iOS Settings to allow alerts") {
                    if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                }.accessibilityIdentifier("notificationsOpenSettings")
            case .notDetermined:
                Button("Allow notifications") {
                    Task { _ = await AppEnvironment.shared.requestNotificationPermission(); await onLoadNotificationStatus() }
                }.accessibilityIdentifier("notificationsAllow")
            default: EmptyView()
            }
            // a reminder before each predicted bottle, with the amount to make
            VStack(alignment: .leading, spacing: 4) {
                Toggle(isOn: Binding(get: { prepareOn }, set: { on in
                    prepareOn = on
                    if on, notificationStatus == .notDetermined {
                        Task { _ = await AppEnvironment.shared.requestNotificationPermission(); await onLoadNotificationStatus() }
                    }
                    Task {
                        await AppEnvironment.shared.saveFeedPrepPrefs(enabled: on, leadMin: on ? prepareLead : nil)
                        onSyncPrepareState()
                    }
                })) {
                    HStack(spacing: 12) {
                        IconTile(symbol: "waterbottle.fill", tint: RingPalette.day.mint)
                        Text("Remind me to prepare bottles").foregroundStyle(Theme.text)
                    }
                }
                .tint(Theme.accent).accessibilityIdentifier("prepare.toggle")
                if store.babies.count > 1 {
                    Text("Covers all your babies.")
                        .font(.footnote).foregroundStyle(Theme.textDim)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.leading, typeSize.isAccessibilitySize ? 0 : 42)
                        .accessibilityIdentifier("prepare.allBabiesNote")
                }
                if let err = family.feedPrepError {
                    Text(err)
                        .font(Theme.ui(13)).foregroundStyle(Theme.coral)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.leading, typeSize.isAccessibilitySize ? 0 : 42)
                        .accessibilityIdentifier("prepare.error")
                }
            }
            if prepareOn {
                Picker("How early", selection: Binding(get: { prepareLead }, set: { v in
                    prepareLead = v
                    Task {
                        await AppEnvironment.shared.saveFeedPrepPrefs(leadMin: v)
                        onSyncPrepareState()
                    }
                })) {
                    ForEach(PrepareReminders.leadOptions, id: \.self) { Text("\($0) min").tag($0) }
                }
                .foregroundStyle(Theme.text).accessibilityIdentifier("prepare.lead")
            }
            // the Lock Screen, Dynamic Island and Watch cards: on by default; off ends them and stops the server's
            Toggle(isOn: Binding(get: { liveOn }, set: { on in
                liveOn = on
                Task { await AppEnvironment.shared.liveActivities.setEnabled(on) }
            })) {
                HStack(spacing: 12) {
                    IconTile(symbol: "platter.filled.bottom.iphone", tint: Theme.lavender)
                    Text("Live Activities").foregroundStyle(Theme.text)
                }
            }
            .tint(Theme.accent).accessibilityIdentifier("liveActivities.toggle")
            if liveOn && !liveSystemOn {
                HStack(spacing: 12) {
                    Text("Off in iOS Settings").foregroundStyle(Theme.textDim)
                    Spacer()
                    Button("Open Settings") {
                        if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                    }
                    .accessibilityIdentifier("liveActivities.openSettings")
                }
                .accessibilityElement(children: .contain)
            }
        } header: { SettingsGlass.header("Notifications", id: "notifications") }
        .settingsCard()
    }
}

private struct SettingsAccountSection: View {
    let family: FamilyModel
    @Binding var confirmDelete: Bool
    let endError: String?
    let ending: Bool
    let onEnd: (_ deleteAccount: Bool, _ force: Bool) -> Void

    var body: some View {
        Section {
            YourNameRow(family: family)
            Button { onEnd(false, false) } label: { Text("Sign out").foregroundStyle(ending ? Theme.textDim : Theme.text).frame(maxWidth: .infinity) }.disabled(ending).accessibilityIdentifier("signOut")
            Button(role: .destructive) { confirmDelete = true } label: { Text("Delete account").frame(maxWidth: .infinity) }.disabled(ending).accessibilityIdentifier("deleteAccount")
            if let endError { Text(endError).foregroundStyle(Theme.coral).font(Theme.ui(13)).accessibilityIdentifier("endSessionError") }
        } header: { SettingsGlass.header("Account", id: "account") } footer: {
            Text(family.deleteFooter).accessibilityIdentifier("accountFootnote")
        }
        .settingsCard()
    }
}

private struct SettingsAboutSection: View {
    let model: SettingsModel
    let aboutSupport: AboutSupportModel
    let billing: BillingManager
    let onEmailSupport: () -> Void
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        Section {
            Link("Privacy Policy", destination: BillingCopy.privacyURL).foregroundStyle(Theme.text)
                .accessibilityIdentifier("about.privacy")
            Link("Terms of Use", destination: BillingCopy.termsURL).foregroundStyle(Theme.text)
                .accessibilityIdentifier("about.terms")
            Link("Support", destination: BillingCopy.supportURL).foregroundStyle(Theme.text)
                .accessibilityIdentifier("about.support")
            Button {
                onEmailSupport()
            } label: {
                Text("Email Support").foregroundStyle(Theme.text)
            }
            .accessibilityIdentifier("about.emailSupport")
            if let notice = aboutSupport.mailUnavailableNotice {
                Text(notice)
                    .font(Theme.ui(13)).foregroundStyle(Theme.textDim)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("about.emailSupportNotice")
            }
            Link("Rate Lull on the App Store", destination: BillingCopy.writeReviewURL).foregroundStyle(Theme.text)
                .accessibilityIdentifier("about.rateLull")
            if billing.status?.overrideReason == "founder" && !SettingsPart.showsModelKey(for: billing.status) {
                NavigationLink("Debug: last 50 calls") { DebugView(model: model) }
                    .accessibilityIdentifier("about.founderDebug")
            }
            Button {
                aboutSupport.copyVersion()
            } label: {
                LabelValueRow(
                    label: Text("Version").foregroundStyle(Theme.text),
                    value: Text(aboutSupport.versionCopied ? "Copied" : aboutSupport.versionDisplay)
                        .foregroundStyle(aboutSupport.versionCopied ? Theme.accent : Theme.textDim)
                        .monospacedDigit()
                        .multilineTextAlignment(typeSize.isAccessibilitySize ? .leading : .trailing)
                        .fixedSize(horizontal: false, vertical: true)
                )
            }
            .accessibilityIdentifier("about.version")
            .accessibilityLabel(aboutSupport.versionAccessibilityLabel)
            .accessibilityValue(aboutSupport.versionCopied ? "Copied" : "")
            .accessibilityHint("Double-tap to copy")
        } header: { SettingsGlass.header("About", id: "about") } footer: {
            Text(BillingCopy.nonMedicalDisclosure)
                .font(Theme.ui(13)).foregroundStyle(Theme.textDim)
                .accessibilityIdentifier("settings.nonMedicalDisclosure")
        }
        .settingsCard()
    }
}

/// The same card as onboarding's key step.
private struct SettingsKeySheet: View {
    let model: SettingsModel
    @Binding var showKeyCard: Bool

    var body: some View {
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
}

/// The page behind the key row: the key's status, Change key (the card of onboarding's key step) and Debug.
private struct SettingsKeyPage: View {
    let model: SettingsModel
    @Binding var showKeyCard: Bool

    var body: some View {
        Form {
            Section {
                LabeledContent("Key", value: model.keyStatus).accessibilityIdentifier("keyMasked")
                if let c = model.settings?.creditLeftUsd { LabeledContent("Credit left", value: String(format: "$%.2f", c)) }
                if let note = model.ownerNote {
                    // a caregiver: the key is the owner's (#190)
                    Text(note).font(Theme.ui(13)).foregroundStyle(Theme.textDim).accessibilityIdentifier("keyOwnerNote")
                } else {
                    // One button: the card has Connect with OpenRouter first and a pasted key second, like onboarding's key step.
                    Button("Change key") { model.beginKeyCard(); showKeyCard = true }.accessibilityIdentifier("keyCardOpen")
                    Text(SettingsModel.connectNote).font(.footnote).foregroundStyle(.secondary)
                }
                if model.canChange, model.hasUnsavedConnectedKey {
                    HStack {
                        Text("A new key is waiting to be saved.").font(Theme.ui(13)).foregroundStyle(Theme.sand)
                        Spacer()
                        Button("Save again") { Task { await model.retryConnectedKeySave() } }.disabled(model.saving)
                            .accessibilityIdentifier("keyWaitingSave")
                    }
                }
                if let e = model.error { Text(e).foregroundStyle(Theme.coral).font(Theme.ui(13)) }
            }
            .settingsCard()
            Section {
                NavigationLink("Debug: last 50 calls") { DebugView(model: model) }.accessibilityIdentifier("debugLink")
            }
            .settingsCard()
        }
        .scrollContentBackground(.hidden)
        .background(Backdrop()).containerBackground(for: .navigation) { Backdrop() }
        .navigationTitle("OpenRouter key").navigationBarTitleDisplayMode(.inline)
    }
}

private struct SettingsSheetsModifier: ViewModifier {
    let model: SettingsModel
    let store: AppStore
    let billing: BillingManager
    let family: FamilyModel
    @Binding var showPlanPicker: Bool
    @Binding var showKeyCard: Bool
    @Binding var babyCard: BabyDTO?
    @Binding var addingBaby: Bool
    @Binding var showModelPicker: Bool
    @Binding var addingCaregiver: Bool

    func body(content: Content) -> some View {
        content
            .sheet(isPresented: $showPlanPicker) {
                PlanPickerSheet(billing: billing, isOwner: store.isFamilyOwner, ownerName: store.familyOwnerName, source: .settings, now: { store.now }, calendar: store.calendar) {
                    Task { await model.load(); await store.refresh(showPlanning: true) }
                }
            }
            .sheet(isPresented: $showKeyCard) { SettingsKeySheet(model: model, showKeyCard: $showKeyCard).formSheet() }
            .sheet(item: $babyCard) { b in BabyCardSheet(model: BabyCardModel(baby: b, store: store, api: model.api, calendar: store.calendar)).formSheet() }
            .sheet(isPresented: $addingBaby) { AddBabySheet(store: store).formSheet() }
            .sheet(isPresented: $showModelPicker) {
                ModelPickerView(model: ModelPickerModel(api: model.api, shortlist: model.settings?.shortlist ?? [], current: model.settings?.model)) { row in
                    await model.setModel(row.id, name: row.name)
                }
                .formSheet()
            }
            .onChange(of: model.keySavedCount) { _, _ in
                showKeyCard = false
                Task { await billing.refreshStatus(); await store.refresh(showPlanning: true) }
            }
            .sheet(isPresented: $addingCaregiver) { AddCaregiverSheet(family: family, familyBabies: store.babies.compactMap(\.name)).formSheet() }
    }
}

private struct SettingsDialogsModifier: ViewModifier {
    let model: SettingsModel
    let family: FamilyModel
    @Binding var confirmLeave: Bool
    @Binding var needsOwner: MemberDTO?
    @Binding var confirmSwitchBack: Bool
    @Binding var confirmDelete: Bool
    @Binding var unsynced: Int?
    let onLeaveFamily: @MainActor () async -> Void
    let onAfterByokChange: @MainActor () async -> Void
    let onEnd: (_ deleteAccount: Bool, _ force: Bool) -> Void

    func body(content: Content) -> some View {
        content
            .confirmationDialog(family.leaveConfirmation,
                                isPresented: $confirmLeave, titleVisibility: .visible) {
                Button("Leave", role: .destructive) { Task { await onLeaveFamily() } }.accessibilityIdentifier("confirmLeaveFamily")
            }
            .confirmationDialog("Make \(needsOwner?.displayName ?? "someone") an owner first? A family always keeps an owner.",
                                isPresented: Binding(get: { needsOwner != nil }, set: { if !$0 { needsOwner = nil } }), titleVisibility: .visible) {
                Button("Make \(needsOwner?.displayName ?? "them") owner") { if let m = needsOwner { Task { await family.makeOwner(m); await onLeaveFamily() } } }
                    .accessibilityIdentifier("makeOwnerThenLeave")
            }
            .alert(BillingCopy.switchBackAlertTitle, isPresented: $confirmSwitchBack) {
                Button(BillingCopy.deleteKeyAndSwitchBack, role: .destructive) {
                    Task { if await model.switchBackToIncludedAI() { await onAfterByokChange() } }
                }.accessibilityIdentifier("modelKey.confirmSwitchBack")
                Button("Cancel", role: .cancel) {}
            } message: {
                Text(BillingCopy.switchBackAlertMessage)
            }
            .confirmationDialog(family.deleteConfirmation, isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("Delete account", role: .destructive) { onEnd(true, false) }.accessibilityIdentifier("confirmDeleteAccount")
            }
            .confirmationDialog("\(unsynced ?? 0) change(s) have not reached the server yet. Sign out anyway and lose them?",
                                isPresented: Binding(get: { unsynced != nil }, set: { if !$0 { unsynced = nil } }), titleVisibility: .visible) {
                Button("Sign out and lose them", role: .destructive) { onEnd(false, true) }.accessibilityIdentifier("confirmSignOutUnsynced")
            }
    }
}

private struct SettingsObserversModifier: ViewModifier {
    let model: SettingsModel
    let aboutSupport: AboutSupportModel
    let store: AppStore
    let billing: BillingManager
    let family: FamilyModel
    @Binding var part: SettingsPart
    let onSyncPrepareState: () -> Void
    let onLoadNotificationStatus: @MainActor () async -> Void
    @Environment(\.tabActive) private var tabActive

    func body(content: Content) -> some View {
        content
            .task {
                onSyncPrepareState()
                await billing.refreshStatus()
                part = SettingsPart.fallbackSelection(current: part, billing: billing.status)
                await model.load(); await onLoadNotificationStatus(); await store.refreshBabies(); await family.load()
            }
            .onChange(of: family.account) { _, _ in onSyncPrepareState() }
            // optional BYOK turned on or off (here or on another phone): Model & key shows or hides
            .onChange(of: billing.status?.preferByok) { _, _ in
                part = SettingsPart.fallbackSelection(current: part, billing: billing.status)
                Task { await model.load() }
            }
            .onChange(of: billing.status?.tier) { oldTier, newTier in
                part = SettingsPart.fallbackSelection(current: part, billing: billing.status)
                if oldTier != newTier {
                    Task {
                        await model.load()
                        if newTier?.isActive == true { await store.refresh(showPlanning: true) }
                    }
                }
            }
            // the name of a model outside the shortlist is looked up on its own, so the page does not wait for it
            .task(id: model.settings?.model) { await model.resolveModelName() }
            .onAppear { aboutSupport.dismissTransientNotices(); family.clearFeedPrepError(); onSyncPrepareState() }
            // the page stays alive between visits: after a failed load, showing it again tries again
            .onChange(of: tabActive) { _, active in
                if active {
                    aboutSupport.dismissTransientNotices()
                    family.clearFeedPrepError()
                    onSyncPrepareState()
                    Task { await billing.refreshStatus(); await model.reloadIfNeeded(); await model.resolveModelName(); await onLoadNotificationStatus(); await family.load() }
                }
            }
    }
}

struct DebugView: View {
    let model: SettingsModel
    /// The turns opened in place (LUL-68).
    @State private var open: Set<String> = []
    var body: some View {
        // one container, so `.task` runs once and not again when the list switches between calls and turns
        ZStack {
            if let turns = model.turns { turnList(turns) } else { callList }
        }
        .scrollContentBackground(.hidden).background(Backdrop())
        .navigationTitle("Debug").navigationBarTitleDisplayMode(.inline)
        .task { await model.loadCalls() }
        .refreshable { await model.loadCalls() }
    }

    /// An older server: one row per model call.
    private var callList: some View {
        List(model.calls) { c in
            VStack(alignment: .leading, spacing: 3) {
                HStack { Text(c.purpose.capitalized).font(Theme.ui(15, weight: .semibold)); Spacer()
                    Text(DebugCallText.outcome(c)).font(Theme.ui(12)).foregroundStyle(c.outcome == "ok" ? Theme.textDim : Theme.sand) }
                Text(when(c.createdAt, c.model)).font(Theme.ui(12)).foregroundStyle(Theme.textDim)
                    .accessibilityIdentifier("debugCall.when")
                Text(DebugCallText.tokens(c)).font(Theme.ui(12)).foregroundStyle(Theme.textDim).accessibilityIdentifier("debugCall.tokens")
            }.listRowBackground(Theme.card)
        }
    }

    /// One row per planner turn. A turn of several calls opens in place on them: "Step 2 · correction", each with its time and numbers.
    /// A single-call turn reads like a call did (same identifiers).
    private func turnList(_ turns: [DebugTurn]) -> some View {
        List {
            ForEach(turns) { t in
                let several = t.callCount > 1 && !t.calls.isEmpty
                VStack(alignment: .leading, spacing: 3) {
                    HStack {
                        turnLabel(t, several: several)
                        if several {
                            Image(systemName: open.contains(t.id) ? "chevron.down" : "chevron.right").font(Theme.ui(11)).foregroundStyle(Theme.textDim)
                                .accessibilityHidden(true)
                        }
                        Spacer()
                        Text(DebugCallText.outcome(t)).font(Theme.ui(12)).foregroundStyle(t.outcome == "ok" ? Theme.textDim : Theme.sand)
                    }
                    Text(when(t.createdAt, t.calls.first?.model)).font(Theme.ui(12)).foregroundStyle(Theme.textDim)
                        .accessibilityIdentifier(several ? "debugTurn.when" : "debugCall.when")
                    let tokens = DebugCallText.tokens(t)
                    if !tokens.isEmpty {
                        Text(tokens).font(Theme.ui(12)).foregroundStyle(Theme.textDim)
                            .accessibilityIdentifier(several ? "debugTurn.tokens" : "debugCall.tokens")
                    }
                }
                .contentShape(Rectangle())
                .onTapGesture { if several { toggle(t.id) } }
                .listRowBackground(Theme.card)
                if several && open.contains(t.id) {
                    ForEach(t.calls) { c in
                        VStack(alignment: .leading, spacing: 3) {
                            HStack {
                                Text(DebugCallText.step(c) ?? c.purpose.capitalized).font(Theme.ui(13, weight: .semibold))
                                    .accessibilityIdentifier("debugTurn.step")
                                Spacer()
                                Text(DebugCallText.outcome(c)).font(Theme.ui(12)).foregroundStyle(c.outcome == "ok" ? Theme.textDim : Theme.sand)
                            }
                            Text(when(c.createdAt, c.model)).font(Theme.ui(12)).foregroundStyle(Theme.textDim)
                                .accessibilityIdentifier("debugCall.when")
                            let tokens = DebugCallText.tokens(c)
                            if !tokens.isEmpty {
                                Text(tokens).font(Theme.ui(12)).foregroundStyle(Theme.textDim).accessibilityIdentifier("debugCall.tokens")
                            }
                        }
                        .padding(.leading, 14)
                        .listRowBackground(Theme.card)
                    }
                }
            }
        }
    }

    /// The turn's label. A turn of several calls opens on tap, so VoiceOver reads it as a button that is expanded or collapsed.
    @ViewBuilder private func turnLabel(_ t: DebugTurn, several: Bool) -> some View {
        let text = Text(t.label).font(Theme.ui(15, weight: .semibold)).accessibilityIdentifier("debugTurn.label")
        if several {
            text.accessibilityAddTraits(.isButton)
                .accessibilityValue(open.contains(t.id) ? "Expanded" : "Collapsed")
                .accessibilityHint("Shows its \(t.callCount) model calls")
                .accessibilityAction { toggle(t.id) }
        } else {
            text
        }
    }

    private func toggle(_ id: String) {
        if open.contains(id) { open.remove(id) } else { open.insert(id) }
    }

    /// "8:13 PM · model", or the time alone when the call is redacted.
    private func when(_ d: Date, _ modelName: String?) -> String {
        [DebugCallText.time(d, now: model.store.now, calendar: model.store.calendar), modelName].compactMap { $0 }.joined(separator: " · ")
    }
}

/// A debug row's words: when the call ran, and its outcome with a timeout's kind.
enum DebugCallText {
    /// "8:13 PM" today, "Yesterday 10:02 PM", else "Dec 12, 10:02 PM", in the phone's time zone (24-hour phones: "22:02").
    static func time(_ d: Date, now: Date, calendar: Calendar = .current, locale: Locale = .autoupdatingCurrent) -> String {
        let clock = Fmt.clockAmPm(d, calendar: calendar)
        if calendar.isDate(d, inSameDayAs: now) { return clock }
        if let y = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(d, inSameDayAs: y) { return "Yesterday \(clock)" }
        let f = DateFormatter(); f.calendar = calendar; f.timeZone = calendar.timeZone; f.locale = locale
        f.setLocalizedDateFormatFromTemplate("MMMd")
        return "\(f.string(from: d)), \(clock)"
    }

    /// The row's numbers: "19,785 tok · 16,200 cached · +1,200 cache write · $0.0091 · 6834 ms · tools". The cache parts only when the server
    /// sends them; a cache write only when there was one.
    static func tokens(_ c: DebugCall, locale: Locale = .autoupdatingCurrent) -> String {
        numbers(total: c.totalTokens, cached: c.cachedTokens, cacheWrite: c.cacheWriteTokens, cost: c.costUsd, latency: c.latencyMs,
                tools: c.tools, locale: locale)
    }

    /// A turn's numbers, summed by the server (LUL-68): "27,885 tok · 22,518 cached · $0.1400 · 41000 ms". No cost on a redacted
    /// turn; empty when no call had numbers (the row hides the line).
    static func tokens(_ t: DebugTurn, locale: Locale = .autoupdatingCurrent) -> String {
        numbers(total: t.totalTokens, cached: t.cachedTokens, cacheWrite: t.cacheWriteTokens, cost: t.costUsd, latency: t.latencyMs,
                tools: nil, locale: locale)
    }

    private static func numbers(total: Int?, cached: Int?, cacheWrite: Int?, cost: Double?, latency: Int?, tools: [String]?,
                                locale: Locale) -> String {
        let n = { (v: Int) in v.formatted(.number.locale(locale).grouping(.automatic)) }
        return [total.map { "\(n($0)) tok" }, cached.map { "\(n($0)) cached" },
                cacheWrite.flatMap { $0 > 0 ? "+\(n($0)) cache write" : nil },
                cost.map { String(format: "$%.4f", $0) }, latency.map { "\($0) ms" }, tools.map { $0.joined(separator: ", ") }]
            .compactMap { $0 }.joined(separator: " · ")
    }

    /// Why a call of a turn was retried, in the server's words (`RETRY_WORDS` in server/lib/llm/calls.ts).
    private static let retryWords = ["bounds": "correction", "repair": "repair", "leak": "rewrite", "read": "read data",
                                     "unknown_tool": "unknown tool"]

    /// A call's place in its turn: "Step 1", "Step 2 · correction"; nil for a call logged before turns.
    static func step(_ c: DebugCall) -> String? {
        guard let step = c.step else { return nil }
        guard let word = c.retryReason.flatMap({ retryWords[$0] }) else { return "Step \(step)" }
        return "Step \(step) · \(word)"
    }

    /// The outcome; a timeout says which: "timeout · idle" (no token for 20 s) or "timeout · total" (the turn's cap).
    static func outcome(_ c: DebugCall) -> String {
        guard c.outcome == "timeout" else { return c.outcome }
        let notes = (c.validation ?? "").split(separator: ";").map { $0.trimmingCharacters(in: .whitespaces) }
        if notes.contains("idle_timeout") { return "timeout · idle" }
        if notes.contains("total_timeout") { return "timeout · total" }
        return c.outcome
    }

    /// A turn's outcome (the first failed call's): a timeout says which, from that call.
    static func outcome(_ t: DebugTurn) -> String {
        guard let failed = t.calls.first(where: { $0.outcome == t.outcome }) else { return t.outcome }
        return outcome(failed)
    }
}
