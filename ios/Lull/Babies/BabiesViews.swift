import SwiftUI

/// The baby's initial on its colour: in Settings, on the Home chip and in the switcher.
struct BabyAvatar: View {
    let baby: BabyDTO
    let babies: [BabyDTO]
    var size: CGFloat = 36
    var body: some View {
        Text(BabyLook.initial(baby.name))
            .font(Theme.display(size * 0.5, weight: .semibold)).foregroundStyle(Theme.bg)
            .frame(width: size, height: size)
            .background(Circle().fill(BabyLook.colour(of: baby.id, in: babies)))
            .accessibilityHidden(true)
    }
}

/// Settings → Babies: the baby on screen first with a Current pill, the others, and Add baby last.
/// The card and the add flow are sheets of the page (a sheet on a section of a form does not open).
struct BabiesSection: View {
    @Bindable var store: AppStore
    @Binding var card: BabyDTO?
    @Binding var adding: Bool

    var body: some View {
        Section {
            ForEach(BabiesModel.rows(store), id: \.id) { b in
                Button { card = b } label: { row(b) }
                    .accessibilityIdentifier("babyRow.\(b.name ?? "")")
            }
            Button { adding = true } label: {
                HStack(spacing: 12) {
                    Image(systemName: "plus").font(.system(size: 15, weight: .semibold)).frame(width: 36, height: 36)
                        .overlay(Circle().stroke(Theme.textDim.opacity(0.6), lineWidth: 1.5))
                    Text("Add baby").font(Theme.ui(16, weight: .medium))
                }
                .foregroundStyle(BabiesModel.canAdd(store) ? Theme.accent : Theme.textDim.opacity(0.6))
            }
            .disabled(!BabiesModel.canAdd(store)).accessibilityIdentifier("addBaby")
        } header: { SettingsGlass.header("Babies", id: "babies") } footer: {
            if let note = BabiesModel.footnote(store) { Text(note).accessibilityIdentifier("babiesFootnote") }
        }
    }

    private func row(_ b: BabyDTO) -> some View {
        HStack(spacing: 12) {
            BabyAvatar(baby: b, babies: store.babies)
            VStack(alignment: .leading, spacing: 2) {
                Text(BabyLook.label(b.name)).font(Theme.ui(16, weight: .medium)).foregroundStyle(Theme.text)
                Text(BabiesModel.subtitle(b, now: store.now, calendar: store.calendar)).font(Theme.ui(13)).foregroundStyle(Theme.textDim)
            }
            Spacer(minLength: 8)
            if b.id == store.currentBabyID {
                Text("Current").font(Theme.ui(12, weight: .semibold)).foregroundStyle(Theme.accent)
                    .oneLine().fixedSize().padding(.horizontal, 9).padding(.vertical, 3).background(Capsule().fill(Theme.statusCard))
                    .accessibilityIdentifier("currentPill")
            }
            Image(systemName: "chevron.right").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.textDim)
        }
        .contentShape(Rectangle())
    }
}

/// A baby's card: the onboarding card with Cancel and Save, and for another baby Make current and Remove.
struct BabyCardSheet: View {
    @State var model: BabyCardModel
    @Environment(\.dismiss) private var dismiss
    @State private var confirmRemove = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    HStack(spacing: 14) {
                        BabyAvatar(baby: model.baby, babies: model.store.babies, size: 60)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(BabyLook.label(model.baby.name)).font(Theme.display(30, weight: .medium)).foregroundStyle(Theme.text)
                            Text(model.subtitle).font(Theme.ui(15)).foregroundStyle(Theme.textDim)
                        }
                    }
                    BabyCardFields(draft: $model.draft)
                    DreamFeedRow(choice: $model.draft.dreamFeed)
                    ErrorLine(text: model.error)
                    if model.isCurrent {
                        Text(model.currentNote).font(Theme.ui(13)).foregroundStyle(Theme.textDim).accessibilityIdentifier("babyCurrentNote")
                    } else {
                        Button("Make \(model.name) current") { model.makeCurrent(); dismiss() }
                            .buttonStyle(BigButtonStyle()).accessibilityIdentifier("babyMakeCurrent")
                    }
                    // any baby but the last; the one on screen too (another shows first)
                    if model.canRemove {
                        Button { confirmRemove = true } label: {
                            Text("Remove \(model.name)").font(Theme.ui(17, weight: .semibold)).foregroundStyle(Theme.coral)
                                .frame(maxWidth: .infinity, minHeight: 56)
                                .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(Theme.coral.opacity(0.08)))
                                .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).stroke(Theme.coral.opacity(0.45)))
                        }
                        .buttonStyle(.plain).disabled(model.busy).accessibilityIdentifier("babyRemove")
                        // on the button, so on iOS 26 its popover points at Remove (not at the middle of the card)
                        .confirmationDialog(model.removeTitle, isPresented: $confirmRemove, titleVisibility: .visible) {
                            Button("Remove \(model.name)", role: .destructive) { Task { if await model.remove() { dismiss() } } }
                                .accessibilityIdentifier("babyRemoveConfirm")
                        } message: { Text(model.removeMessage) }
                    }
                }
                .padding(.horizontal, 20).padding(.bottom, 30)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(Backdrop())
            .navigationTitle(BabyLook.label(model.baby.name)).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.accessibilityIdentifier("babyCancel") }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { Task { if await model.save() { dismiss() } } }
                        .disabled(!model.changed || model.busy).accessibilityIdentifier("babySave")
                }
            }
        }
        .presentationDetents([.large])
    }
}

/// "Dream feed": say the parent is up for it, so the model can plan one when it helps ("a can, not a must"). Three chips and a line about the choice.
struct DreamFeedRow: View {
    @Binding var choice: DreamFeed?
    @Environment(\.dynamicTypeSize) private var textSize

    private static let choices: [(DreamFeed?, String)] = [(.open, "open"), (.off, "off"), (nil, "unset")]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Dream feed").font(Theme.ui(16, weight: .medium)).foregroundStyle(Theme.text)
            let layout = Theme.stacksRows(textSize) ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8)) : AnyLayout(HStackLayout(spacing: 8))
            layout {
                ForEach(Self.choices, id: \.1) { value, key in
                    let on = choice == value
                    Button { choice = value } label: {
                        Text(DreamFeedText.title(value)).font(Theme.ui(14, weight: .medium)).foregroundStyle(on ? Theme.bg : Theme.text)
                            .padding(.horizontal, 12).frame(maxWidth: Theme.stacksRows(textSize) ? nil : .infinity, minHeight: 44)
                            .background(Capsule().fill(on ? Theme.lavender : Theme.card)).overlay(Capsule().stroke(Theme.line))
                    }
                    .buttonStyle(.plain).accessibilityAddTraits(on ? .isSelected : []).accessibilityIdentifier("dreamFeed.\(key)")
                }
            }
            Text(DreamFeedText.detail(choice)).font(Theme.ui(13)).foregroundStyle(Theme.textDim).accessibilityIdentifier("dreamFeedDetail")
        }
        .accessibilityElement(children: .contain).accessibilityIdentifier("dreamFeedRow")
    }
}

/// Settings → Add baby: the onboarding card, the questions and today so far, for the new baby, under a three-step bar.
/// When the first plan is ready, the parent says whether to show the new baby on Home now.
struct AddBabySheet: View {
    @State private var model: OnboardingModel
    @Environment(\.dismiss) private var dismiss

    init(store: AppStore) {
        let env = AppEnvironment.shared
        let registrar = env.registrar
        _model = State(initialValue: OnboardingModel(store: store, api: store.api, calendar: store.calendar, now: { store.now },
                                                     requestNotifications: { true }, registerDevice: { await registrar.registerManifest() },
                                                     adding: true))
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    progress
                    switch model.step {
                    case .questions: QuestionsStep(model: model)
                    case .backfill: BackfillStep(model: model)
                    case .plan: PlanStep(model: model)
                    default: BabyStep(model: model)
                    }
                }
                .padding(.horizontal, 24).padding(.bottom, 30)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(Backdrop())
            .navigationTitle("New baby").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.accessibilityIdentifier("addBabyCancel") }
                if model.step == .baby {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Next") { Task { await model.saveBaby() } }
                            .disabled(!model.canContinueBaby || model.busy).accessibilityIdentifier("addBabyNext")
                    }
                } else if model.canGoBack {
                    ToolbarItem(placement: .confirmationAction) { Button("Back") { model.back() }.accessibilityIdentifier("addBabyBack") }
                }
            }
            .alert(model.showNewBabyTitle, isPresented: $model.askShowNewBaby) {
                Button(model.showNewBabyButton) { model.finishAdding(show: true) }
                    .keyboardShortcut(.defaultAction).accessibilityIdentifier("showNewBaby")
                Button(model.stayTitle) { model.finishAdding(show: false) }.accessibilityIdentifier("stayWithBaby")
            } message: { Text(model.showNewBabyMessage) }
            // the alert's labels take this tint: light text on its purple default button (and on the plain one), not lavender on
            // purple; only while it shows, so the steps keep their lavender
            .tint(model.askShowNewBaby ? Theme.text : Theme.lavender)
            .onChange(of: model.addFinished) { _, done in if done { dismiss() } }
        }
        .presentationDetents([.large])
        .interactiveDismissDisabled(model.addedBaby != nil && !model.addFinished)
    }

    /// 1 About the baby, 2 Questions, 3 Today so far.
    private var progress: some View {
        HStack(spacing: 6) {
            ForEach(1...3, id: \.self) { i in
                Capsule().fill(i <= model.addStepNumber ? Theme.accent : Theme.line).frame(height: 4)
            }
            Text("\(min(model.addStepNumber, 3)) of 3").font(Theme.ui(13)).foregroundStyle(Theme.textDim).fixedSize()
        }
        .padding(.top, 6)
        .accessibilityElement(children: .ignore).accessibilityLabel("Step \(min(model.addStepNumber, 3)) of 3").accessibilityIdentifier("addBabyProgress")
    }
}
