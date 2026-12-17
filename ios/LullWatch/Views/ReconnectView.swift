import SwiftUI

/// No token, or a 401: calm, centred, nothing else to do on the wrist.
struct ReconnectView: View {
    let retry: () -> Void

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: "moon.stars.fill").font(.system(size: 30)).foregroundStyle(LullPalette.lavender).accessibilityHidden(true)
            Text("Open Lull on iPhone to reconnect").font(LullActivityFont.display(16, .semibold, relativeTo: .headline)).multilineTextAlignment(.center)
                .foregroundStyle(LullPalette.text)
            Button("Retry", action: retry).font(LullActivityFont.ui(13, .semibold)).buttonStyle(.bordered).tint(LullPalette.lavender)
        }
        .padding(.horizontal, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(WatchBackground(tint: .lavender, dimmed: false))
    }
}
