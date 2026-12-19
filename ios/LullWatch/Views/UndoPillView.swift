import SwiftUI

/// The 10-second Undo: full width at the bottom, pure Undo and nothing else ("Bottle saved · Undo").
struct UndoPillView: View {
    let pill: WatchUndoPill
    let undo: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "checkmark.circle.fill").font(.system(size: 14, weight: .semibold)).foregroundStyle(LullPalette.mint)
            VStack(alignment: .leading, spacing: 0) {
                Text(pill.title).font(LullActivityFont.ui(13, .semibold)).lineLimit(1).minimumScaleFactor(0.6)
                if let d = pill.detail {
                    Text(d).font(LullActivityFont.ui(10.5, .medium)).foregroundStyle(LullPalette.mint).lineLimit(1)
                }
            }
            .foregroundStyle(LullPalette.text)
            Spacer(minLength: 0)
            Button(action: undo) {
                Text("Undo").font(LullActivityFont.ui(13, .semibold)).foregroundStyle(LullPalette.onAccent)
                    .lineLimit(1).fixedSize()
                    .padding(.horizontal, 11).frame(minHeight: 32)
                    .background(Capsule().fill(LullPalette.text))
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Undo \(pill.title)")
        }
        .padding(.horizontal, 10).padding(.vertical, 6).padding(.bottom, 2)
        .frame(maxWidth: .infinity, minHeight: 46)
        .background(Capsule().fill(Color.black))
        .overlay(Capsule().stroke(LullPalette.mint.opacity(0.55), lineWidth: 1))
        .overlay(alignment: .bottom) {
            // what is left of the 10 seconds, drawn only while the pill shows
            TimelineView(.animation(minimumInterval: 0.25)) { ctx in
                let left = max(0, min(1, pill.expiresAt.timeIntervalSince(ctx.date) / WatchQuickLog.undoWindow))
                GeometryReader { g in
                    Capsule().fill(LullPalette.mint.opacity(0.85)).frame(width: g.size.width * left, height: 2)
                }
                .frame(height: 2)
            }
            .padding(.horizontal, 22).padding(.bottom, 2)
            .accessibilityHidden(true)
        }
        .accessibilityElement(children: .contain)
    }
}
