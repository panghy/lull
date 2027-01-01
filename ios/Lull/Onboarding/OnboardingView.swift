import SwiftUI

/// The first-run flow after sign-in. `OnboardingModel` holds the state; each step is a small view.
struct OnboardingView: View {
    @State private var model: OnboardingModel

    init(env: AppEnvironment) {
        let store = env.store, registrar = env.registrar
        let m = OnboardingModel(store: store, api: env.api, now: { store.now },
                                requestNotifications: { await env.requestNotificationPermission() },
                                registerDevice: { await registrar.registerManifest() },
                                signOut: { _ = await env.endSession(deleteAccount: false, force: true) },
                                billing: env.billing)
        m.connector = env.connector
        #if DEBUG
        // LULL_ONBOARDING_STEP=today (LUL-84): a UI test of the today step's own controls starts there
        if UITestSwitches.startsOnTodayStep(ProcessInfo.processInfo.environment, isMock: env.isMock) { m.step = .backfill }
        // LULL_BABY_AGE_DAYS=14 (LUL-121, mock only): the baby is that many days old, so a test sees the open "Last feed" row of a newborn.
        if env.isMock, let d = ProcessInfo.processInfo.environment["LULL_BABY_AGE_DAYS"].flatMap(Double.init) {
            m.baby.birthDate = store.now.addingTimeInterval(-d * 86_400)
        }
        #endif
        _model = State(initialValue: m)
    }

    var body: some View {
        ZStack {
            Backdrop()
            VStack(spacing: 0) {
                header
                if let d = model.store.doctorNotice(on: .onboarding) {
                    DoctorLine(text: d.text) { model.store.dismissDoctorNotice(on: .onboarding) }.padding(.horizontal, 24).padding(.bottom, 8)
                }
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        switch model.step {
                        case .baby: BabyStep(model: model)
                        case .planPicker: PlanPickerStep(model: model)
                        case .key: KeyStep(model: model)
                        case .model: ModelStep(model: model)
                        case .questions: QuestionsStep(model: model)
                        case .backfill: BackfillStep(model: model)
                        case .plan: PlanStep(model: model)
                        case .notifications: NotificationsStep(model: model)
                        }
                    }
                    .padding(.horizontal, 24).padding(.bottom, 30)
                    // A tap on plain page (text, empty space) closes the keyboard. A plain tap gesture, not a simultaneous one:
                    // a field, picker, toggle, chip or button takes its own tap and this one does not fire.
                    .contentShape(Rectangle())
                    .onTapGesture { UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil) }
                }
                .scrollDismissesKeyboard(.immediately).scrollBounceBehavior(.always)   // a drag closes the keyboard, even on a short page
            }
        }
        .preferredColorScheme(.dark)
        .task {
            model.trackStarted()
            model.billing?.startListening()
            await model.loadExistingBaby()
        }
    }

    private var header: some View {
        HStack {
            Button { model.back() } label: { Image(systemName: "chevron.left").font(.system(size: 18, weight: .semibold)).frame(width: 44, height: 44) }
                .opacity(model.canGoBack ? 1 : 0).disabled(!model.canGoBack).accessibilityIdentifier("onboardingBack").accessibilityLabel("Back")
            Spacer()
            HStack(spacing: 6) {
                ForEach(Array(model.activeSteps.enumerated()), id: \.element) { idx, _ in
                    Circle().fill(idx <= model.stepIndex ? Theme.lavender : Theme.line).frame(width: 7, height: 7)
                }
            }
            .accessibilityElement(children: .ignore).accessibilityLabel("Step \(model.stepIndex + 1) of \(model.totalSteps)")
            Spacer()
            Color.clear.frame(width: 44, height: 44)
        }
        .padding(.horizontal, 12).padding(.top, 6)
    }
}

// MARK: Pieces

struct StepTitle: View {
    let title: String
    var subtitle: String?
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(Theme.display(32, weight: .medium)).foregroundStyle(Theme.text)
                .fixedSize(horizontal: false, vertical: true)
            if let subtitle {
                Text(subtitle).font(Theme.ui(16)).foregroundStyle(Theme.textDim)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }.padding(.top, 8)
    }
}

struct ErrorLine: View {
    let text: String?
    var body: some View {
        if let text { Text(text).font(Theme.ui(14)).foregroundStyle(Theme.coral).accessibilityIdentifier("onboardingError") }
    }
}

/// He / She / They: three chips, the same on the baby step, in Settings and on Home's card.
/// LUL-151: keeps a single-row equal-width HStack at non-AX sizes, and wraps cleanly into `StatsFlow` with 20 pt horizontal padding
/// at accessibility sizes so "They" never splits mid-word on narrow phones (iPhone SE AX5).
struct PronounChips: View {
    static let axHorizontalPadding: CGFloat = 20
    static func usesFlowLayout(for dynamicTypeSize: DynamicTypeSize) -> Bool { dynamicTypeSize.isAccessibilitySize }

    @Binding var selection: Pronoun?
    var idPrefix: String
    /// Sized to their words, for a one-row card on a narrow phone; else they share the width.
    var compact = false
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        if Self.usesFlowLayout(for: dynamicTypeSize) {
            StatsFlow(spacing: 10, lineSpacing: 10) {
                ForEach(Pronoun.allCases) { p in
                    let on = selection == p
                    Button { selection = p } label: {
                        Text(p.title).font(Theme.ui(compact ? 14 : 15, weight: .medium)).foregroundStyle(Theme.text)
                            .lineLimit(1)
                            .padding(.horizontal, Self.axHorizontalPadding)
                            .padding(.vertical, 8)
                            .frame(minWidth: 44, minHeight: 44)
                            .glassButton(on ? .selected(Theme.lavender) : .plain, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(on ? .isSelected : [])
                    .accessibilityIdentifier("\(idPrefix).\(p.rawValue)")
                    .layoutProbe("\(idPrefix).\(p.rawValue)")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .glassGroup(10)
        } else {
            HStack(spacing: compact ? 6 : 10) {
                ForEach(Pronoun.allCases) { p in
                    let on = selection == p
                    Button { selection = p } label: {
                        Text(p.title).font(Theme.ui(compact ? 14 : 15, weight: .medium)).foregroundStyle(Theme.text)
                            .padding(.horizontal, compact ? 12 : 0)
                            .frame(minWidth: compact ? 44 : nil, maxWidth: compact ? nil : .infinity, minHeight: 44)
                            .glassButton(on ? .selected(Theme.lavender) : .plain, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(on ? .isSelected : [])
                    .accessibilityIdentifier("\(idPrefix).\(p.rawValue)")
                    .layoutProbe("\(idPrefix).\(p.rawValue)")
                }
            }.glassGroup(10)
        }
    }
}

struct Field<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        content.font(Theme.ui(17)).foregroundStyle(Theme.text).padding(14)
            .background(RoundedRectangle(cornerRadius: 14).fill(Theme.card)).overlay(RoundedRectangle(cornerRadius: 14).stroke(Theme.line))
    }
}

struct PrimaryButton: View {
    let title: String
    var busy = false
    var id: String
    var filled = true
    var enabled = true
    var disabledHint: String?
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) { if busy { ProgressView() }; Text(title) }
        }
        .buttonStyle(BigButtonStyle(filled: filled)).disabled(busy || !enabled)
        .accessibilityHint(enabled ? "" : (disabledHint ?? "")).accessibilityIdentifier(id)
    }
}

// MARK: Steps

struct BabyStep: View {
    @Bindable var model: OnboardingModel
    private var ref: BabyRef { BabyRef(name: model.baby.name, pronoun: model.baby.pronoun ?? .they) }
    var body: some View {
        StepTitle(title: OnboardingText.tellMeAbout(ref), subtitle: OnboardingText.tellSubtitle(ref))
        BabyCardFields(draft: $model.baby, showsDreamFeed: model.adding)
        ErrorLine(text: model.error)
        PrimaryButton(title: "Continue", busy: model.busy, id: "babyContinue") { Task { await model.saveBaby() } }
        if model.adding {
            if !model.isFreeMode {
                Text("Next: a few questions, then today so far. Like the first setup, but shorter.")
                    .font(Theme.ui(13)).foregroundStyle(Theme.textDim).frame(maxWidth: .infinity).multilineTextAlignment(.center)
            }
        } else {
            Text(BillingCopy.nonMedicalDisclosure)
                .font(Theme.ui(12)).foregroundStyle(Theme.textDim)
                .accessibilityIdentifier("nonMedicalDisclosure")
            Button("Not you? Sign out") { Task { await model.signOutFromOnboarding() } }
                .font(Theme.ui(14)).foregroundStyle(Theme.textDim).accessibilityIdentifier("onboardingSignOut")
        }
    }
}

private struct PlanPickerStep: View {
    @Bindable var model: OnboardingModel
    var body: some View {
        if let billing = model.billing {
            PlanPickerContent(
                billing: billing,
                isOnboarding: true,
                source: .onboarding,
                now: model.now,
                calendar: model.calendar,
                onSelectManaged: { tier, cadence in _ = await model.chooseManagedPlan(tier: tier, cadence: cadence) },
                onSelectBYOK: { cadence in _ = await model.chooseBYOKPlan(cadence: cadence) },
                onRestore: { _ = await model.restoreFromPlanPicker() },
                onContinueFree: { model.continueFree() }
            )
        }
    }
}

/// A baby's facts: the name, he / she / they, the birth date, born early with the due date, and how the baby is fed.
/// Onboarding's first step, a baby's card in Settings and Add baby use it; the questions follow the chosen pronoun.
struct BabyCardFields: View {
    struct FeedingOption: Equatable {
        let id: String
        let label: String
        let spokenLabel: String
    }

    static let feedingOptions: [FeedingOption] = [
        FeedingOption(id: "breast", label: "Nursing", spokenLabel: "Nursing"),
        FeedingOption(id: "pumped", label: "Pumped milk", spokenLabel: "Pumped milk, by bottle"),
        FeedingOption(id: "formula", label: "Formula", spokenLabel: "Formula"),
        FeedingOption(id: "solids", label: "Solids", spokenLabel: "Solids"),
    ]
    static let feedingHint = "Pick all that apply."

    /// LUL-151: stack Birth date and Due date labels above centred compact DatePickers at accessibility sizes so the picker never clips.
    static func stacksDatePickers(for dynamicTypeSize: DynamicTypeSize) -> Bool { Theme.stacksRows(dynamicTypeSize) }

    @Binding var draft: BabyDraft
    /// The dream feed switch: on a baby's card and in Add baby (first-run onboarding does not show it: the setup chat asks).
    var showsDreamFeed = true
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var showDreamInfo = false
    @FocusState private var nameFocused: Bool
    private var ref: BabyRef { BabyRef(name: draft.name, pronoun: draft.pronoun ?? .they) }
    var body: some View {
        Field {
            TextField(OnboardingText.nameField(BabyRef(name: nil, pronoun: draft.pronoun ?? .they)), text: $draft.name)
                .textContentType(.givenName).focused($nameFocused).submitLabel(KeyboardPolicy.submitLabel(for: .babyName))
                .onSubmit { nameFocused = false }.accessibilityIdentifier("babyName")
        }
        PronounChips(selection: $draft.pronoun, idPrefix: "pronoun")
        if draft.birthDateChosen {
            Field {
                if Self.stacksDatePickers(for: dynamicTypeSize) {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Birth date")
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityHidden(true)
                            .layoutProbe("birthDate.label")
                        DatePicker("Birth date", selection: $draft.birthDate, in: ...Date(), displayedComponents: .date)
                            .labelsHidden()
                            .accessibilityLabel("Birth date")
                            .accessibilityIdentifier("birthDate")
                            .frame(maxWidth: .infinity, alignment: .center)
                            .layoutProbe("birthDate.picker")
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    DatePicker("Birth date", selection: $draft.birthDate, in: ...Date(), displayedComponents: .date).accessibilityIdentifier("birthDate")
                }
            }
        } else {
            // The plan depends on the age: the date is chosen, not left at a default.
            // LUL-141: stack label above value at AX sizes so "Choose" never splits mid-word on SE / 17 Pro at AX5.
            Button { draft.birthDateChosen = true } label: {
                Field {
                    LabelValueRow(
                        label: Text("Birth date")
                            .fixedSize(horizontal: false, vertical: true)
                            .layoutProbe("birthDateChoose.label"),
                        value: Text("Choose")
                            .foregroundStyle(Theme.lavender)
                            .fixedSize(horizontal: false, vertical: true)
                            .layoutProbe("birthDateChoose.value")
                    )
                    .multilineTextAlignment(.leading)
                }
            }.buttonStyle(.plain).accessibilityIdentifier("birthDateChoose")
        }
        Field {
            VStack(alignment: .leading, spacing: 10) {
                Toggle(OnboardingText.bornEarly(ref), isOn: $draft.hasDueDate).accessibilityIdentifier("hasDueDate")
                if draft.hasDueDate {
                    if Self.stacksDatePickers(for: dynamicTypeSize) {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("Due date")
                                .fixedSize(horizontal: false, vertical: true)
                                .accessibilityHidden(true)
                                .layoutProbe("dueDate.label")
                            DatePicker("Due date", selection: $draft.dueDate, displayedComponents: .date)
                                .labelsHidden()
                                .accessibilityLabel("Due date")
                                .accessibilityIdentifier("dueDate")
                                .frame(maxWidth: .infinity, alignment: .center)
                                .layoutProbe("dueDate.picker")
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    } else {
                        DatePicker("Due date", selection: $draft.dueDate, displayedComponents: .date).accessibilityIdentifier("dueDate")
                    }
                    Text(OnboardingText.correctedAge(ref)).font(Theme.ui(13)).foregroundStyle(Theme.textDim)
                }
            }
        }
        VStack(alignment: .leading, spacing: 10) {
            Text(OnboardingText.howFed(ref)).font(Theme.ui(16, weight: .medium)).foregroundStyle(Theme.text)
            StatsFlow(spacing: 10, lineSpacing: 10) {
                ForEach(Self.feedingOptions, id: \.id) { option in
                    let on = draft.feeding.contains(option.id)
                    Button {
                        if on { draft.feeding.remove(option.id) } else { draft.feeding.insert(option.id) }
                    } label: {
                        Text(option.label).font(Theme.ui(15, weight: .medium)).foregroundStyle(Theme.text)
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.horizontal, 16).padding(.vertical, 8).frame(minHeight: 44)
                            .glassButton(on ? .selected(Theme.lavender) : .plain, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(option.spokenLabel)
                    .accessibilityIdentifier("feeding.\(option.id)")
                    .accessibilityAddTraits(on ? .isSelected : [])
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .glassGroup(10)
            Text(Self.feedingHint)
                .font(Theme.ui(13)).foregroundStyle(Theme.textDim)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("feeding.hint")
        }
        if showsDreamFeed {
            // the same row as "born early": "a can, not a must" (on: Lull may plan a dream feed if it helps), with a hint behind the icon
            Field {
                HStack(spacing: 4) {
                    Text(DreamFeedText.label(ref))
                    Button { showDreamInfo = true } label: {
                        Image(systemName: "info.circle").font(.system(size: 17)).foregroundStyle(Theme.textDim).frame(width: 44, height: 44).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).padding(.vertical, -6)
                    .accessibilityLabel(DreamFeedText.infoLabel).accessibilityIdentifier("dreamFeedInfo")
                    Spacer(minLength: 8)
                    Toggle(DreamFeedText.label(ref), isOn: $draft.dreamFeedOn).labelsHidden().accessibilityLabel(DreamFeedText.label(ref))
                        .accessibilityIdentifier("dreamFeedToggle")
                }
            }
            .accessibilityElement(children: .contain).accessibilityIdentifier("dreamFeedRow")
            .sheet(isPresented: $showDreamInfo) { DreamFeedInfoCard(ref: ref) { showDreamInfo = false } }
        }
    }
}

private struct KeyStep: View {
    @Bindable var model: OnboardingModel
    var body: some View {
        StepTitle(title: "Your OpenRouter key", subtitle: "Lull plans with a model you choose, paid from your own OpenRouter account.")
        KeyCard(model: model) {
            if let masked = model.savedKeyMasked {
                // The server already has a key (after Back, or a restart): no need to paste it again.
                PrimaryButton(title: "Use the saved key (\(masked))", id: "keyUseSaved") { model.useSavedKey() }
            }
        }
        if model.canSkipForNow {
            PrimaryButton(title: "Go on without a key", id: "keySkip", filled: false) { model.skipForNow() }
        }
        Color.clear.frame(height: 0).task { await model.checkSavedKey() }
    }
}

private struct ModelStep: View {
    @Bindable var model: OnboardingModel
    @State private var showPicker = false
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            StepTitle(title: "Model and thinking", subtitle: "You can change both later in Settings.")
            if let credit = model.settings?.creditLeftUsd {
                Text(String(format: "Credit left on the key: $%.2f", credit)).font(Theme.ui(14)).foregroundStyle(Theme.textDim)
            }
            Button { showPicker = true } label: {
                Field {
                    HStack {
                        Text("Model").foregroundStyle(Theme.text)
                        Spacer()
                        Text(model.chosenModel.map { ModelPicker.displayName(for: $0, shortlist: model.settings?.shortlist ?? [], chosen: model.chosenNames) } ?? "Choose").foregroundStyle(Theme.textDim).oneLine()
                        Image(systemName: "chevron.right").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.textDim)
                    }
                }
            }.buttonStyle(.plain).accessibilityIdentifier("modelPicker")
            .sheet(isPresented: $showPicker) {
                ModelPickerView(model: ModelPickerModel(api: model.api, shortlist: model.settings?.shortlist ?? [], current: model.chosenModel)) { row in
                    model.chosenNames[row.id] = row.name; model.chosenModel = row.id; model.toolWarning = false
                    return nil
                }
            }
            Text("How hard should it think?").font(Theme.ui(16, weight: .medium)).foregroundStyle(Theme.text)
            Picker("Reasoning", selection: $model.reasoning) {
                ForEach(model.reasoningOptions, id: \.self) { Text($0.capitalized).tag($0) }
            }.pickerStyle(.segmented).accessibilityIdentifier("reasoningPicker")
            Text("More thinking costs more and takes longer. Medium is a good start.").font(Theme.ui(13)).foregroundStyle(Theme.textDim)
            if model.toolWarning {
                Label(model.settings?.modelListed == false ? "This model is no longer offered. Pick another one." : "This model may not support tool calls, so plans can fail. Pick another, or use it anyway.", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(Theme.sand).font(Theme.ui(14)).accessibilityIdentifier("toolWarning")
            }
            ErrorLine(text: model.error)
            PrimaryButton(title: model.toolWarning ? "Use it anyway" : "Continue", busy: model.busy, id: "modelContinue") { Task { await model.saveModel() } }
        }
        .accessibilityElement(children: .contain).accessibilityIdentifier("modelStep")
    }
}

struct QuestionsStep: View {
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
                StepTitle(title: "A few questions", subtitle: OnboardingText.questionsFor(model.babyRef))
                ProgressView().accessibilityIdentifier("questionsLoading")
                PrimaryButton(title: "Skip for now", id: "questionsLoadingSkip", filled: false) { model.skipQuestionsWhileWaiting() }
            }
        }
        .task { await model.loadQuestions() }
        .onChange(of: model.questionsAnswered) { _, done in if done { Task { await model.submitAnswers() } } }
    }
}

struct BackfillStep: View {
    @Bindable var model: OnboardingModel
    @FocusState private var lineFocused: Bool
    var body: some View {
        if model.nightMode {
            StepTitle(title: OnboardingText.nightTitle, subtitle: OnboardingText.nightSubtitle).accessibilityIdentifier("backfillTitle")
        } else {
            StepTitle(title: "What has happened today?", subtitle: "Last night and today's naps, so the first plan starts from the real day.")
                .accessibilityIdentifier("backfillTitle")
        }
        if model.passesBackfillThrough {
            // Today is already in (a restart, or a sleep today): nothing to ask and nothing to say; on to the plan.
            ProgressView().frame(maxWidth: .infinity).padding(.top, 24).task { await model.writeBackfill() }
        } else {
        if model.nightMode {
            NightCard(model: model)
            if model.showsFeedRow { LastFeedRow(model: model) }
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
        }
        if model.nightMode {
            // Naps are optional at night: collapsed, "today's" before midnight and "yesterday's" after it.
            let open = model.napsOpen || !model.backfill.naps.isEmpty
            Button { model.napsOpen.toggle() } label: {
                HStack {
                    Text(model.napsHeading).font(Theme.ui(17, weight: .semibold)).foregroundStyle(Theme.text)
                    Spacer()
                    Image(systemName: open ? "chevron.up" : "chevron.down").foregroundStyle(Theme.textDim).accessibilityHidden(true)
                }
                .frame(minHeight: 44).contentShape(Rectangle())
            }
            .buttonStyle(.plain).accessibilityIdentifier("addNapsDisclosure").accessibilityValue(open ? "expanded" : "collapsed")
            if open { napRows }
        } else {
            napRows
        }
        if model.oneLineVisible {
            Field {
                ZStack(alignment: .topLeading) {
                    if model.backfill.freeText.isEmpty {
                        Text("Or tell me in one line")
                            .foregroundStyle(Theme.textDim)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                            .onTapGesture { lineFocused = true }
                            .accessibilityHidden(true)
                    }
                    TextField("", text: $model.backfill.freeText, axis: .vertical)
                        .focused($lineFocused)
                        .submitLabel(.done).onSubmit { lineFocused = false }
                        .accessibilityLabel("Or tell me in one line")
                        .accessibilityIdentifier("backfillText")
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            if lineFocused {
                // The multi-line box has no Done key: this button, a tap outside and scrolling all close the keyboard.
                Button("Done") { lineFocused = false }.font(Theme.ui(15, weight: .semibold)).foregroundStyle(Theme.lavender)
                    .accessibilityIdentifier("keyboardDone")
            }
            Text(model.oneLineExample).font(Theme.ui(13)).foregroundStyle(Theme.textDim)
        } else {
            Text(model.oneLineDisabledHint).font(Theme.ui(13)).foregroundStyle(Theme.textDim).accessibilityIdentifier("oneLineDisabledHint")
        }
        ErrorLine(text: model.error)
        PrimaryButton(title: "Continue", busy: model.busy, id: "backfillContinue", enabled: model.canContinueBackfill, disabledHint: "Choose one first") { Task { await model.writeBackfill() } }
            // Asked at Continue, never while a picker is open. No Cancel: the parent picks one.
            .alert("Your times and your line say different things", isPresented: $model.askWhichToKeep) {
                Button("Use my times") { Task { await model.chooseTimes() } }
                Button("Use my line") { Task { await model.chooseLine() } }
            } message: { Text("Which one should Lull use?") }
        }
    }

    @ViewBuilder private var napRows: some View {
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
                                 now: model.now, id: "napStart.\(id)", impliedDay: model.napsHeadingDay)
                    if !(model.nap(id)?.stillAsleep ?? nap.stillAsleep) {
                        TimeSelector(label: "Nap ended", date: Binding(get: { model.nap(id)?.end ?? model.nap(id)?.start.addingTimeInterval(3600) ?? nap.start },
                                                                         set: { model.setNapEnd(id, $0) }),
                                     now: model.now, earliest: model.nap(id)?.start, id: "napEnd.\(id)", impliedDay: model.napsHeadingDay)
                    }
                    Toggle("Still asleep", isOn: Binding(get: { model.nap(id)?.stillAsleep ?? nap.stillAsleep }, set: { model.setNapStillAsleep(id, $0) }))
                        .accessibilityIdentifier("stillAsleep.\(id)")
                }
            }
        }
        Button { model.addNap() } label: { Label("Add a nap", systemImage: "plus").chip() }.accessibilityIdentifier("addNap")
    }
}

struct PlanStep: View {
    @Bindable var model: OnboardingModel
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            switch model.planState {
            case .idle, .working:
                StepTitle(title: OnboardingText.firstPlan(model.babyRef), subtitle: "This can take up to a minute.")
                ProgressView().accessibilityIdentifier("planWorking")
                PrimaryButton(title: "Skip for now", id: "planSkip", filled: false) { model.skipPlanWhileWaiting() }
            case .ready:
                StepTitle(title: "Your first plan is ready", subtitle: model.planSummary)
                    .accessibilityElement(children: .contain).accessibilityIdentifier("planReady")
                Text("It changes as the day goes. Tell Lull what happens, and it keeps up.").font(Theme.ui(15)).foregroundStyle(Theme.textDim)
                PrimaryButton(title: "Continue", id: "planContinue") { model.afterPlan() }
            case .notReady:
                StepTitle(title: "The plan is not ready yet", subtitle: OnboardingText.logDay(model.babyRef))
                    .accessibilityElement(children: .contain).accessibilityIdentifier("planNotReady")
                PrimaryButton(title: "Try again", id: "planRetry", filled: false) { Task { await model.makePlan() } }
                PrimaryButton(title: "Continue", id: "planContinue") { model.afterPlan() }
            }
        }
        .task { if model.planState == .idle { await model.makePlan() } }
    }
}

private struct NotificationsStep: View {
    @Bindable var model: OnboardingModel
    var body: some View {
        StepTitle(title: "Stay one step ahead")
        Text(OnboardingText.putDownAndWake(model.babyRef))
            .font(Theme.ui(17)).foregroundStyle(Theme.text).accessibilityIdentifier("notifReason")
        PrimaryButton(title: "Allow notifications", busy: model.busy, id: "notifAllow") { Task { model.busy = true; await model.finish(allowNotifications: true); model.busy = false } }
        PrimaryButton(title: "Not now", id: "notifLater", filled: false) { Task { await model.finish(allowNotifications: false) } }
        Text("You can turn them on later in Settings.").font(Theme.ui(13)).foregroundStyle(Theme.textDim)
    }
}

/// What a dream feed is, in a small bottom card with one "Got it" (the shared ActionCard: the system sheet, a drag handle, no Cancel).
struct DreamFeedInfoCard: View {
    let ref: BabyRef
    var close: () -> Void
    var body: some View {
        ActionCard(kind: "dreamFeed", eyebrow: "", title: DreamFeedText.cardTitle, actionTitle: "Got it", actionID: "dreamFeedGotIt", icon: "moon", onAction: close) {
            Text(DreamFeedText.explanation(ref)).font(Theme.ui(16)).foregroundStyle(Theme.text).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("dreamFeedExplanation")
        }
    }
}


/// "Right now, Milo is…": the night card (LUL-121). One choice, nothing preselected; the pickers belong to the choice.
struct NightCard: View {
    @Bindable var model: OnboardingModel
    private func label(_ c: OnboardingModel.NightChoice) -> String {
        switch c {
        case .asleep: "Asleep for the night"
        case .awake: "Awake in the night"
        case .notInBed: "Not in bed for the night yet"
        case .upForDay: "Up for the day"
        }
    }
    var body: some View {
        card.onAppear { model.refreshNightDefaults() }
    }
    private var card: some View {
        Field {
            VStack(alignment: .leading, spacing: 12) {
                Text(OnboardingText.rightNow(model.babyRef)).font(Theme.ui(17, weight: .semibold)).accessibilityIdentifier("nightQuestion")
                if let open = model.existingOpenSleep {
                    Text(OnboardingText.asleepSince(open.start, calendar: model.calendar)).font(Theme.ui(17)).accessibilityIdentifier("nightExisting")
                } else {
                    VStack(alignment: .leading, spacing: 8) {
                        let choices = model.nightChoices
                        ForEach(Array(choices.enumerated()), id: \.element) { i, c in option(c, index: i, count: choices.count) }
                    }
                    .accessibilityElement(children: .contain).accessibilityLabel(OnboardingText.rightNow(model.babyRef))
                    switch model.nightChoice {
                    case .asleep:
                        TimeSelector(label: "Went down at", date: Binding(get: { model.downAt }, set: { model.setDownAt($0) }),
                                     now: model.now, earliest: model.downAtEarliest, id: "downAt", timeBelow: true)
                    case .awake:
                        TimeSelector(label: "Went down at", date: Binding(get: { model.downAt }, set: { model.setDownAt($0) }),
                                     now: model.now, earliest: model.downAtEarliest, id: "downAt", timeBelow: true)
                        TimeSelector(label: "Woke at", date: Binding(get: { model.wokeAt }, set: { model.setWokeAt($0) }),
                                     now: model.now, earliest: model.wokeAtEarliest, id: "wokeAt", timeBelow: true)
                    case .upForDay:
                        TimeSelector(label: "Bedtime last night", date: Binding(get: { model.backfill.bedtime }, set: { model.setBedtime($0) }),
                                     now: model.now, id: "bedtime", timeBelow: true)
                        TimeSelector(label: "Woke up at", date: Binding(get: { model.backfill.wakeTime }, set: { model.setWakeTime($0) }),
                                     now: model.now, id: "wakeTime", timeBelow: true)
                    case .notInBed, nil: EmptyView()
                    }
                }
            }
        }
    }

    private func option(_ c: OnboardingModel.NightChoice, index: Int, count: Int) -> some View {
        let on = model.nightChoice == c
        return Button { model.chooseNight(c) } label: {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: on ? "largecircle.fill.circle" : "circle").foregroundStyle(on ? Theme.lavender : Theme.textDim).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(label(c)).font(Theme.ui(17, weight: .medium)).foregroundStyle(Theme.text)
                    if c == .awake { Text("A feed or a settle, going back down after").font(Theme.ui(13)).foregroundStyle(Theme.textDim) }
                }
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("night.\(c.rawValue)")
        .accessibilityLabel(c == .awake ? "\(label(c)), a feed or a settle, going back down after" : label(c))
        .accessibilityAddTraits(on ? [.isSelected] : [])
        .accessibilityValue("\(index + 1) of \(count)")
    }
}

/// "Last feed" under the night card: open by default for a baby of 56 days or less, behind "Add last feed" for an older one. Optional.
struct LastFeedRow: View {
    @Bindable var model: OnboardingModel
    var body: some View {
        if model.feedRowOpen {
            Field {
                VStack(alignment: .leading, spacing: 10) {
                    if let f = model.lastFeed {
                        TimeSelector(label: "Last feed", date: Binding(get: { f }, set: { model.setLastFeed($0) }), now: model.now, id: "lastFeed", accent: Theme.mint, timeBelow: true)
                    } else {
                        Text("Last feed: not sure").font(Theme.ui(17)).accessibilityIdentifier("lastFeedNotSure")
                    }
                    HStack(spacing: 10) {
                        Button { model.feedingNow() } label: { Text("Feeding now").chip() }
                            .accessibilityLabel("Feeding now, set the last feed to now").accessibilityIdentifier("feedingNow")
                        if model.lastFeed != nil {
                            Button { model.feedNotSure() } label: { Text("Not sure").chip() }
                                .accessibilityLabel("Not sure, no last feed").accessibilityIdentifier("feedNotSure")
                        } else {
                            Button { model.addLastFeed() } label: { Text("Set the time").chip() }.accessibilityIdentifier("feedSetTime")
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        } else {
            Button { model.addLastFeed() } label: { Label("Add last feed", systemImage: "plus").chip() }.accessibilityIdentifier("addLastFeed")
        }
    }
}
