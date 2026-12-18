import SwiftUI

/// The Bottle quick-pick: opens on the last amount and milk, − / + and the Digital Crown change it by 5 ml (the iPhone's step), and
/// one full-width pill logs it, closes, and leaves the 10-second Undo on Now.
struct BottleSheet: View {
    let store: WatchStore
    let close: () -> Void
    @State private var ml: Double
    @State private var milk: WatchMilk

    init(store: WatchStore, close: @escaping () -> Void) {
        self.store = store; self.close = close
        _ml = State(initialValue: Double(WatchQuickLog.initialBottleMl(store.snapshot)))
        _milk = State(initialValue: WatchMilk(stored: store.snapshot.lastMilk))
    }

    private var amount: Int { Int(ml) }

    var body: some View {
        VStack(spacing: 6) {
            HStack(spacing: 6) {
                stepButton("minus", steps: -1, label: "Less")
                Text("\(amount)")
                    .font(LullActivityFont.display(34, .bold, relativeTo: .title))
                    .monospacedDigit().lineLimit(1).minimumScaleFactor(0.6)
                    .foregroundStyle(LullPalette.text)
                    .overlay(alignment: .bottom) { Text("ml").font(LullActivityFont.ui(10, .medium)).foregroundStyle(LullPalette.dim).offset(y: 12) }
                    .frame(maxWidth: .infinity)
                    .accessibilityLabel("\(amount) millilitres")
                stepButton("plus", steps: 1, label: "More")
            }
            .padding(.bottom, 8)
            HStack(spacing: 4) {
                ForEach(WatchMilk.allCases, id: \.self) { m in
                    Button { milk = m } label: {
                        Text(m.title).font(LullActivityFont.ui(12, .semibold)).lineLimit(1).minimumScaleFactor(0.7)
                            .foregroundStyle(milk == m ? LullPalette.onAccent : LullPalette.text)
                            .frame(maxWidth: .infinity, minHeight: 28)
                            .background(Capsule().fill(milk == m ? LullPalette.sun : Color.white.opacity(0.14)))
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(m.title)
                    .accessibilityAddTraits(milk == m ? .isSelected : [])
                }
            }
            Button {
                store.perform(.bottleCustom(ml: amount, milk: milk.wire))
                close()
            } label: {
                Text("Log \(amount) ml").font(LullActivityFont.ui(16, .semibold)).foregroundStyle(LullPalette.onAccent)
                    .frame(maxWidth: .infinity, minHeight: 38)
                    .background(Capsule().fill(LullPalette.sun))
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 4)
        .focusable()
        .digitalCrownRotation($ml, from: Double(WatchQuickLog.bottleRange.lowerBound), through: Double(WatchQuickLog.bottleRange.upperBound),
                              by: Double(WatchQuickLog.bottleStepMl), sensitivity: .medium, isContinuous: false, isHapticFeedbackEnabled: true)
        .navigationTitle("Bottle")
    }

    private func stepButton(_ symbol: String, steps: Int, label: String) -> some View {
        Button { ml = Double(WatchQuickLog.steppedBottle(amount, by: steps)) } label: {
            Image(systemName: symbol).font(.system(size: 16, weight: .bold)).foregroundStyle(LullPalette.text)
                .frame(width: 38, height: 38)
                .background(Circle().fill(Color.white.opacity(0.14)))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(label), 5 millilitres")
    }
}
