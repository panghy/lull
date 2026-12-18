import SwiftUI

/// The Diaper quick-pick: Wet, Dirty or Both, one tap each (the iPhone's diaper kinds). It logs, closes and leaves the 10-second Undo on Now.
struct DiaperSheet: View {
    let store: WatchStore
    let close: () -> Void

    var body: some View {
        ScrollView {
            VStack(spacing: 6) {
                ForEach(WatchDiaperKind.allCases, id: \.self) { kind in
                    Button {
                        store.perform(kind.action)
                        close()
                    } label: {
                        Text(kind.title)
                            .font(LullActivityFont.ui(18, .semibold))
                            .foregroundStyle(LullPalette.text)
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .background(Capsule().fill(Color.white.opacity(0.14)))
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Diaper, \(kind.title)")
                }
            }
        }
        .navigationTitle("Diaper")
    }
}
