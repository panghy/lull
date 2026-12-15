import SwiftUI

/// "Add a note": one line (a return becomes a space, as the server takes no control characters), at most 280 characters, with the
/// count left shown near the end.
struct NoteField: View {
    @Binding var text: String
    var id = "logNote"
    var placeholder = "Add a note (optional)"
    /// In a Liquid Glass log sheet: the glass section's look (it is its own section), not the card fill.
    var glass = false
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "note.text").foregroundStyle(Theme.sheetDim).accessibilityHidden(true)
            TextField(placeholder, text: Binding(get: { text }, set: { text = NoteText.limit($0) }))
                .font(Theme.ui(16)).foregroundStyle(Theme.text)
                .submitLabel(.done).focused($focused).onSubmit { focused = false }
                .accessibilityIdentifier(id)
            let left = NoteText.maxLength - text.utf16.count
            if left <= 40 { Text("\(left)").font(Theme.ui(13).monospacedDigit()).foregroundStyle(left <= 10 ? Theme.sand : Theme.sheetDim) }
        }
        .padding(.horizontal, glass ? 16 : 14).frame(minHeight: glass ? 52 : 48)
        .background { if glass { GlassSectionShape() } else { RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Theme.card) } }
    }
}
