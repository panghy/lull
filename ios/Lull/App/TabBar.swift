import SwiftUI

/// Set by the tab bar's pages: they are not sheets, so they have no Done button.
private struct InTabKey: EnvironmentKey { static let defaultValue = false }
extension EnvironmentValues {
    var inTab: Bool {
        get { self[InTabKey.self] }
        set { self[InTabKey.self] = newValue }
    }
}

/// Home, Chat, a big + (the Log sheet), History, Settings. Icons only.
struct TabBarView: View {
    @Binding var selection: RootView.Tab
    var openLog: () -> Void

    var body: some View {
        HStack(spacing: 0) {
            item(.home, "house", "Home")
            item(.chat, "bubble.left", "Chat")
            Button { Haptics.tap(); openLog() } label: {
                Image(systemName: "plus").font(.system(size: 28, weight: .semibold)).foregroundStyle(Theme.bg)
                    .frame(width: 58, height: 58).background(Circle().fill(Theme.lavender))
                    .shadow(color: Theme.lavender.opacity(0.35), radius: 10)
            }
            .frame(maxWidth: .infinity).offset(y: -8)
            .accessibilityLabel("Log").accessibilityIdentifier("logButton")
            item(.history, "clock.arrow.circlepath", "History")
            item(.settings, "gearshape", "Settings")
        }
        .padding(.horizontal, 8).frame(height: 62)
        .background(Capsule().fill(Theme.card.opacity(0.95)))
        .overlay(Capsule().stroke(Theme.line))
        .padding(.horizontal, 16).padding(.bottom, 4)
    }

    private func item(_ t: RootView.Tab, _ icon: String, _ label: String) -> some View {
        Button { selection = t } label: {
            Image(systemName: selection == t ? icon + ".fill" : icon).font(.system(size: 22))
                .foregroundStyle(selection == t ? Theme.lavender : Theme.textDim).frame(maxWidth: .infinity, minHeight: 50)
        }
        .accessibilityLabel(label).accessibilityAddTraits(selection == t ? .isSelected : [])
        .accessibilityIdentifier("tab.\(t.rawValue)")
    }
}
