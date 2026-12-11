import SwiftUI

/// The first-run flow after sign-in. `OnboardingModel` holds the state; each step is a small view.
struct OnboardingView: View {
    @State private var model: OnboardingModel

    init(env: AppEnvironment) {
        let store = env.store, registrar = env.registrar
        let m = OnboardingModel(store: store, api: env.api, now: { store.now },
                                requestNotifications: { await env.requestNotificationPermission() },
                                registerDevice: { await registrar.registerManifest() },
                                signOut: { _ = await env.endSession(deleteAccount: false, force: true) })
        m.connector = env.connector
        _model = State(initialValue: m)
    }

    var body: some View {
        ZStack {
            Backdrop()
            VStack(spacing: 0) {
                header
                if let d = model.store.doctorNotice {
                    DoctorLine(text: d.text) { model.store.dismissDoctorNotice() }.padding(.horizontal, 24).padding(.bottom, 8)
                }
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        switch model.step {
                        case .baby: BabyStep(model: model)
                        case .key: KeyStep(model: model)
                        case .model: ModelStep(model: model)
                        case .questions: QuestionsStep(model: model)
                        case .backfill: BackfillStep(model: model)
                        case .plan: PlanStep(model: model)
                        case .notifications: NotificationsStep(model: model)
                        }
                    }
                    .padding(.horizontal, 24).padding(.bottom, 30)
                }
                .scrollDismissesKeyboard(.interactively)
            }
        }
        .preferredColorScheme(.dark)
        .task { await model.loadExistingBaby() }
    }

    private var header: some View {
        HStack {
            Button { model.back() } label: { Image(systemName: "chevron.left").font(.system(size: 18, weight: .semibold)).frame(width: 44, height: 44) }
                .opacity(model.canGoBack ? 1 : 0).disabled(!model.canGoBack).accessibilityIdentifier("onboardingBack").accessibilityLabel("Back")
            Spacer()
            HStack(spacing: 6) {
                ForEach(OnboardingModel.Step.allCases, id: \.self) { s in
                    Circle().fill(s.rawValue <= model.step.rawValue ? Theme.lavender : Theme.line).frame(width: 7, height: 7)
                }
            }
            .accessibilityElement(children: .ignore).accessibilityLabel("Step \(model.step.rawValue + 1) of \(OnboardingModel.Step.allCases.count)")
            Spacer()
            Color.clear.frame(width: 44, height: 44)
        }
        .padding(.horizontal, 12).padding(.top, 6)
    }
}

// MARK: Pieces

private struct StepTitle: View {
    let title: String
    var subtitle: String?
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(Theme.display(32, weight: .medium)).foregroundStyle(Theme.text)
            if let subtitle { Text(subtitle).font(Theme.ui(16)).foregroundStyle(Theme.textDim) }
        }.padding(.top, 8)
    }
}

private struct ErrorLine: View {
    let text: String?
    var body: some View {
        if let text { Text(text).font(Theme.ui(14)).foregroundStyle(Theme.coral).accessibilityIdentifier("onboardingError") }
    }
}

private struct Field<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        content.font(Theme.ui(17)).foregroundStyle(Theme.text).padding(14)
            .background(RoundedRectangle(cornerRadius: 14).fill(Theme.card)).overlay(RoundedRectangle(cornerRadius: 14).stroke(Theme.line))
    }
}

private struct PrimaryButton: View {
    let title: String
    var busy = false
    var id: String
    var filled = true
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) { if busy { ProgressView() }; Text(title) }
        }
        .buttonStyle(BigButtonStyle(filled: filled)).disabled(busy).accessibilityIdentifier(id)
    }
}

// MARK: Steps

private struct BabyStep: View {
    @Bindable var model: OnboardingModel
    private let feeding = [("breast", "Breast"), ("formula", "Formula"), ("solids", "Solids")]
    var body: some View {
        StepTitle(title: "Tell me about him", subtitle: "A few facts, so the plan fits his age.")
        Field { TextField("His name", text: $model.baby.name).textContentType(.givenName).accessibilityIdentifier("babyName") }
        if model.baby.birthDateChosen {
            Field { DatePicker("Birth date", selection: $model.baby.birthDate, in: ...Date(), displayedComponents: .date).accessibilityIdentifier("birthDate") }
        } else {
            // The plan depends on his age: the date is chosen, not left at a default.
            Button { model.baby.birthDateChosen = true } label: {
                Field { HStack { Text("Birth date"); Spacer(); Text("Choose").foregroundStyle(Theme.lavender) } }
            }.buttonStyle(.plain).accessibilityIdentifier("birthDateChoose")
        }
        Field {
            VStack(alignment: .leading, spacing: 10) {
                Toggle("He was born early", isOn: $model.baby.hasDueDate).accessibilityIdentifier("hasDueDate")
                if model.baby.hasDueDate {
                    DatePicker("Due date", selection: $model.baby.dueDate, displayedComponents: .date).accessibilityIdentifier("dueDate")
                    Text("Lull uses it for his corrected age.").font(Theme.ui(13)).foregroundStyle(Theme.textDim)
                }
            }
        }
        Text("How is he fed?").font(Theme.ui(16, weight: .medium)).foregroundStyle(Theme.text)
        HStack(spacing: 10) {
            ForEach(feeding, id: \.0) { id, label in
                let on = model.baby.feeding.contains(id)
                Button {
                    if on { model.baby.feeding.remove(id) } else { model.baby.feeding.insert(id) }
                } label: {
                    Text(label).font(Theme.ui(15, weight: .medium)).foregroundStyle(on ? Theme.bg : Theme.text)
                        .padding(.horizontal, 16).frame(minHeight: 44)
                        .background(Capsule().fill(on ? Theme.lavender : Theme.card)).overlay(Capsule().stroke(Theme.line))
                }
                .accessibilityIdentifier("feeding.\(id)").accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        ErrorLine(text: model.error)
        PrimaryButton(title: "Continue", busy: model.busy, id: "babyContinue") { Task { await model.saveBaby() } }
        Button("Not you? Sign out") { Task { await model.signOutFromOnboarding() } }
            .font(Theme.ui(14)).foregroundStyle(Theme.textDim).accessibilityIdentifier("onboardingSignOut")
    }
}

private struct KeyStep: View {
    @Bindable var model: OnboardingModel
    var body: some View {
        StepTitle(title: "Your OpenRouter key", subtitle: "Lull plans with a model you choose, paid from your own OpenRouter account.")
        Link("Get a key at openrouter.ai/keys", destination: URL(string: "https://openrouter.ai/keys")!)
            .font(Theme.ui(15, weight: .medium)).foregroundStyle(Theme.lavender)
        if model.hasUnsavedConnectedKey {
            PrimaryButton(title: "Save the key again", busy: model.busy, id: "retryConnectedKey") { Task { await model.retryConnectedKeySave() } }
        }
        PrimaryButton(title: "Connect with OpenRouter", busy: model.busy, id: "connectOpenRouter") { Task { await model.connectOpenRouter() } }
        Text("or paste a key").font(Theme.ui(13)).foregroundStyle(Theme.textDim)
        Field {
            SecureField("Paste the key", text: $model.keyText).textInputAutocapitalization(.never).autocorrectionDisabled()
                .accessibilityIdentifier("keyField")
        }
        Text("The key is kept on Lull's server, encrypted. It is never stored on this phone.")
            .font(Theme.ui(13)).foregroundStyle(Theme.textDim)
        ErrorLine(text: model.error)
        if let masked = model.savedKeyMasked {
            // The server already has a key (after Back, or a restart): no need to paste it again.
            PrimaryButton(title: "Use the saved key (\(masked))", id: "keyUseSaved") { model.useSavedKey() }
        }
        PrimaryButton(title: "Check key", busy: model.busy, id: "keyCheck", filled: false) { Task { await model.saveKey() } }
        if model.canSkipForNow {
            PrimaryButton(title: "Go on without a key", id: "keySkip", filled: false) { model.skipForNow() }
        }
        Color.clear.frame(height: 0).task { await model.checkSavedKey() }
    }
}

private struct ModelStep: View {
    @Bindable var model: OnboardingModel
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            StepTitle(title: "Model and thinking", subtitle: "You can change both later in Settings.")
            if let credit = model.settings?.creditLeftUsd {
                Text(String(format: "Credit left on the key: $%.2f", credit)).font(Theme.ui(14)).foregroundStyle(Theme.textDim)
            }
            Field {
                Picker("Model", selection: Binding(get: { model.chosenModel ?? "" }, set: { model.chosenModel = $0 })) {
                    ForEach(model.settings?.shortlist ?? []) { Text($0.name).tag($0.id) }
                    if let m = model.chosenModel, !(model.settings?.shortlist.contains { $0.id == m } ?? false) { Text(m).tag(m) }
                }.pickerStyle(.menu).accessibilityIdentifier("modelPicker")
            }
            Text("How hard should it think?").font(Theme.ui(16, weight: .medium)).foregroundStyle(Theme.text)
            Picker("Reasoning", selection: $model.reasoning) {
                ForEach(model.reasoningOptions, id: \.self) { Text($0.capitalized).tag($0) }
            }.pickerStyle(.segmented).accessibilityIdentifier("reasoningPicker")
            Text("More thinking costs more and takes longer. Medium is a good start.").font(Theme.ui(13)).foregroundStyle(Theme.textDim)
            if model.toolWarning {
                Label("This model may not support tool calls, so plans can fail. Pick another, or use it anyway.", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(Theme.sand).font(Theme.ui(14)).accessibilityIdentifier("toolWarning")
            }
            ErrorLine(text: model.error)
            PrimaryButton(title: model.toolWarning ? "Use it anyway" : "Continue", busy: model.busy, id: "modelContinue") { Task { await model.saveModel() } }
        }
        .accessibilityElement(children: .contain).accessibilityIdentifier("modelStep")
    }
}

private struct QuestionsStep: View {
    @Bindable var model: OnboardingModel
    @State private var text = ""
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            if model.questionsSkipped {
                StepTitle(title: "A few questions later", subtitle: "Lull cannot ask its questions right now. It will ask when it needs to, in chat.")
                PrimaryButton(title: "Continue", id: "questionsContinue") { model.continueAfterSkippedQuestions() }
            } else if let q = model.currentQuestion, let total = model.questionSet?.items.count {
                Text("Question \(model.questionIndex + 1) of \(total)").font(Theme.ui(14)).foregroundStyle(Theme.textDim).accessibilityIdentifier("questionProgress")
                Text(q.text).font(Theme.display(28, weight: .medium)).foregroundStyle(Theme.text).accessibilityIdentifier("questionText")
                ForEach(Array(q.options.enumerated()), id: \.offset) { i, o in
                    Button { model.answerQuestion(option: o); text = "" } label: { Text(o).frame(maxWidth: .infinity) }
                        .buttonStyle(BigButtonStyle(filled: false)).accessibilityIdentifier("q.option.\(i)")
                }
                if q.allowText {
                    HStack {
                        Field { TextField("Or write it", text: $text).accessibilityIdentifier("q.text") }
                        Button("Send") { model.answerQuestion(text: text); text = "" }.disabled(text.trimmingCharacters(in: .whitespaces).isEmpty)
                            .accessibilityIdentifier("q.send")
                    }
                }
                Button("Skip") { model.skipQuestion(); text = "" }.font(Theme.ui(15)).foregroundStyle(Theme.textDim).accessibilityIdentifier("q.skip")
            } else if model.questionsAnswered {
                StepTitle(title: "Thank you", subtitle: model.sendingSubtitle)
                ErrorLine(text: model.error)
                if model.error != nil || !model.busy {
                    PrimaryButton(title: "Try again", busy: model.busy, id: "questionsRetry") { Task { await model.submitAnswers() } }
                    PrimaryButton(title: "Continue without sending", id: "questionsSkip", filled: false) { model.skipAnswers() }
                }
            } else {
                StepTitle(title: "A few questions", subtitle: "Lull is thinking of questions for him…")
                ProgressView().accessibilityIdentifier("questionsLoading")
                PrimaryButton(title: "Skip for now", id: "questionsLoadingSkip", filled: false) { model.skipQuestionsWhileWaiting() }
            }
        }
        .task { await model.loadQuestions() }
        .onChange(of: model.questionsAnswered) { _, done in if done { Task { await model.submitAnswers() } } }
    }
}

private struct BackfillStep: View {
    @Bindable var model: OnboardingModel
    @FocusState private var lineFocused: Bool
    var body: some View {
        StepTitle(title: "What has happened today?", subtitle: "Last night and today's naps, so the first plan starts from the real day.")
            .accessibilityIdentifier("backfillTitle")
        if model.backfillAlreadyDone {
            Text("Today is already saved. Nothing is added twice.").font(Theme.ui(15)).foregroundStyle(Theme.textDim).accessibilityIdentifier("backfillDone")
            PrimaryButton(title: "Continue", id: "backfillContinue") { Task { await model.writeBackfill() } }
        } else {
        Field {
            VStack(alignment: .leading, spacing: 10) {
                Toggle("Add last night", isOn: $model.backfill.includeNight).accessibilityIdentifier("includeNight")
                if model.lineOnly && model.backfill.includeNight {
                    Text("Lull takes the night from your line.").font(Theme.ui(13)).foregroundStyle(Theme.textDim).accessibilityIdentifier("nightFromLine")
                }
                if model.backfill.includeNight {
                    TimeSelector(label: "Bedtime last night", date: Binding(get: { model.backfill.bedtime }, set: { model.setBedtime($0) }),
                                 now: model.now, id: "bedtime")
                    TimeSelector(label: "Woke up this morning", date: Binding(get: { model.backfill.wakeTime }, set: { model.setWakeTime($0) }),
                                 now: model.now, id: "wakeTime")
                }
            }
        }
        // Read-only copies: every change goes through the model by id, so no binding into the list is read while the list changes.
        ForEach(model.backfill.naps) { nap in
            let id = nap.id
            Field {
                VStack(alignment: .leading, spacing: 8) {
                    HStack { Text("Nap").font(Theme.ui(15, weight: .semibold)); Spacer()
                        Button(role: .destructive) { model.removeNap(id) } label: { Image(systemName: "trash") }
                            .accessibilityLabel("Remove nap") }
                    // Every value is read from the model by id, never from the copy this row was drawn with.
                    TimeSelector(label: "Nap started", date: Binding(get: { model.nap(id)?.start ?? nap.start }, set: { model.setNapStart(id, $0) }),
                                 now: model.now, id: "napStart.\(id)")
                    if !(model.nap(id)?.stillAsleep ?? nap.stillAsleep) {
                        TimeSelector(label: "Nap ended", date: Binding(get: { model.nap(id)?.end ?? model.nap(id)?.start.addingTimeInterval(3600) ?? nap.start },
                                                                         set: { model.setNapEnd(id, $0) }),
                                     now: model.now, earliest: model.nap(id)?.start, id: "napEnd.\(id)")
                    }
                    Toggle("Still asleep", isOn: Binding(get: { model.nap(id)?.stillAsleep ?? nap.stillAsleep }, set: { model.setNapStillAsleep(id, $0) }))
                        .accessibilityIdentifier("stillAsleep.\(id)")
                }
            }
        }
        Button { model.addNap() } label: { Label("Add a nap", systemImage: "plus").chip() }.accessibilityIdentifier("addNap")
        if model.oneLineVisible {
            Field { TextField("Or tell me in one line", text: $model.backfill.freeText, axis: .vertical).focused($lineFocused)
                .submitLabel(.done).onSubmit { lineFocused = false }.accessibilityIdentifier("backfillText") }
            if lineFocused {
                // The multi-line box has no Done key: this button, a tap outside and scrolling all close the keyboard.
                Button("Done") { lineFocused = false }.font(Theme.ui(15, weight: .semibold)).foregroundStyle(Theme.lavender)
                    .accessibilityIdentifier("keyboardDone")
            }
            Text("For example: he napped from 9:10 to 10:20.").font(Theme.ui(13)).foregroundStyle(Theme.textDim)
        } else {
            Text("You entered times, so the one-line box is off. Remove the naps or turn off last night to write a line instead.").font(Theme.ui(13)).foregroundStyle(Theme.textDim)
        }
        ErrorLine(text: model.error)
        PrimaryButton(title: "Continue", busy: model.busy, id: "backfillContinue") { Task { await model.writeBackfill() } }
            // Asked at Continue, never while a picker is open. No Cancel: the parent picks one.
            .alert("Your times and your line say different things", isPresented: $model.askWhichToKeep) {
                Button("Use my times") { Task { await model.chooseTimes() } }
                Button("Use my line") { Task { await model.chooseLine() } }
            } message: { Text("Which one should Lull use?") }
        }
    }
}

private struct PlanStep: View {
    @Bindable var model: OnboardingModel
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            switch model.planState {
            case .idle, .working:
                StepTitle(title: "Making his first plan", subtitle: "This can take up to a minute.")
                ProgressView().accessibilityIdentifier("planWorking")
                PrimaryButton(title: "Skip for now", id: "planSkip", filled: false) { model.skipPlanWhileWaiting() }
            case .ready:
                StepTitle(title: "Your first plan is ready", subtitle: model.planSummary)
                    .accessibilityElement(children: .contain).accessibilityIdentifier("planReady")
                Text("It changes as the day goes. Tell Lull what happens, and it keeps up.").font(Theme.ui(15)).foregroundStyle(Theme.textDim)
                PrimaryButton(title: "Continue", id: "planContinue") { model.step = .notifications }
            case .notReady:
                StepTitle(title: "The plan is not ready yet", subtitle: "You can log his day now. The first plan shows on Home as soon as Lull can make it.")
                    .accessibilityElement(children: .contain).accessibilityIdentifier("planNotReady")
                PrimaryButton(title: "Try again", id: "planRetry", filled: false) { Task { await model.makePlan() } }
                PrimaryButton(title: "Continue", id: "planContinue") { model.step = .notifications }
            }
        }
        .task { if model.planState == .idle { await model.makePlan() } }
    }
}

private struct NotificationsStep: View {
    @Bindable var model: OnboardingModel
    var body: some View {
        StepTitle(title: "Stay one step ahead")
        Text("Lull can tell you when to put him down and when to wake him, also when the app is closed. Allow notifications to get those nudges.")
            .font(Theme.ui(17)).foregroundStyle(Theme.text).accessibilityIdentifier("notifReason")
        PrimaryButton(title: "Allow notifications", busy: model.busy, id: "notifAllow") { Task { model.busy = true; await model.finish(allowNotifications: true); model.busy = false } }
        PrimaryButton(title: "Not now", id: "notifLater", filled: false) { Task { await model.finish(allowNotifications: false) } }
        Text("You can turn them on later in Settings.").font(Theme.ui(13)).foregroundStyle(Theme.textDim)
    }
}
