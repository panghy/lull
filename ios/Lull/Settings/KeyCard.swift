import SwiftUI

/// What the key card needs from a model: onboarding's and Settings' both have it, so one view serves both.
@MainActor protocol KeyCardModel: AnyObject, Observable {
    var keyText: String { get set }
    var keyError: String? { get }
    var isBusy: Bool { get }
    var hasUnsavedConnectedKey: Bool { get }
    func connectKey() async
    func retryKey() async
    func checkKey() async
}

/// The way to give Lull an OpenRouter key: Connect with OpenRouter first, a pasted key as the second way, one validation and one
/// set of errors. A key that Connect made but the server could not take is kept for "Save the key again".
struct KeyCard<Model: KeyCardModel, Extra: View>: View {
    @Bindable var model: Model
    @ViewBuilder var beforeCheck: () -> Extra

    var body: some View {
        Link("Get a key at openrouter.ai/keys", destination: URL(string: "https://openrouter.ai/keys")!)
            .font(Theme.ui(15, weight: .medium)).foregroundStyle(Theme.lavender)
        if model.hasUnsavedConnectedKey {
            PrimaryButton(title: "Save the key again", busy: model.isBusy, id: "retryConnectedKey") { Task { await model.retryKey() } }
        }
        PrimaryButton(title: "Connect with OpenRouter", busy: model.isBusy, id: "connectOpenRouter") { Task { await model.connectKey() } }
        Text("or paste a key").font(Theme.ui(13)).foregroundStyle(Theme.textDim)
        Field {
            SecureField("Paste the key", text: $model.keyText).textInputAutocapitalization(.never).autocorrectionDisabled()
                .submitLabel(KeyboardPolicy.submitLabel(for: .key))
                .accessibilityIdentifier("keyField")
        }
        Text("The key is kept on Lull's server, encrypted. It is never stored on this phone.")
            .font(Theme.ui(13)).foregroundStyle(Theme.textDim)
        ErrorLine(text: model.keyError)
        beforeCheck()
        PrimaryButton(title: "Check key", busy: model.isBusy, id: "keyCheck", filled: false) { Task { await model.checkKey() } }
    }
}

extension KeyCard where Extra == EmptyView {
    init(model: Model) { self.init(model: model) { EmptyView() } }
}
