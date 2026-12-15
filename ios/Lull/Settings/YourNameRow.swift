import SwiftUI

/// Settings → Account: "Your name", which "Logged by …" shows to the rest of the family. Saved when the keyboard's Done is tapped,
/// through the family model (the one owner of `PATCH /api/account`, which the join's name step uses too).
struct YourNameRow: View {
    @Bindable var family: FamilyModel
    @State private var name = ""
    @State private var error: String?
    @State private var saving = false
    @State private var saved = false
    @FocusState private var focused: Bool

    private var stored: String { family.account?.member.displayName ?? "" }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 12) {
                Text("Your name").foregroundStyle(Theme.text)
                Spacer(minLength: 8)
                TextField("Add your name", text: Binding(get: { name }, set: { name = String(NoteText.limit($0).prefix(DisplayName.maxLength + 10)); error = nil; saved = false }))
                    .multilineTextAlignment(.trailing).foregroundStyle(Theme.text)
                    .textContentType(.givenName).submitLabel(.done).focused($focused)
                    .onSubmit { save() }
                    .disabled(saving)
                    .accessibilityIdentifier("yourName")
                if saved { Image(systemName: "checkmark").foregroundStyle(Theme.accent).accessibilityLabel("Saved").accessibilityIdentifier("yourNameSaved") }
            }
            if let error { Text(error).font(Theme.ui(13)).foregroundStyle(Theme.coral).accessibilityIdentifier("yourNameError") }
            else { Text("Shown as “\(DisplayName.clean(name).isEmpty ? "…" : DisplayName.clean(name))” next to what you log, to the rest of the family.").font(Theme.ui(13)).foregroundStyle(Theme.textDim) }
        }
        .onAppear { name = stored }
        .onChange(of: stored) { _, s in if !focused { name = s } }
    }

    private func save() {
        guard DisplayName.clean(name) != stored else { return }
        saving = true
        Task {
            if let p = DisplayName.problem(name) { error = p }
            else { error = await family.setName(DisplayName.clean(name)) ? nil : (family.errorMessage ?? "Lull could not save your name. Try again in a moment.") }
            saving = false
            saved = error == nil
            if saved { name = stored }
        }
    }
}
