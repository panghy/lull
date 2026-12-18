import SwiftUI

/// The Bottle quick-pick: opens on the last amount and milk, − / + and the Digital Crown change it by 5 ml (the iPhone's step), or by 0.5 oz
/// when the family reads ounces (LUL-34; the amount sent is always whole millilitres), and
/// one full-width pill logs it, closes, and leaves the 10-second Undo on Now.
struct BottleSheet: View {
    let store: WatchStore
    let close: () -> Void
    /// The amount in the family's unit's display terms (ml, or ounces): the Digital Crown turns this.
    @State private var shown: Double
    @State private var milk: WatchMilk
    private let unit: VolumeUnit

    init(store: WatchStore, close: @escaping () -> Void) {
        self.store = store; self.close = close
        unit = store.snapshot.unit
        let start = WatchQuickLog.initialBottleMl(store.snapshot)
        _shown = State(initialValue: store.snapshot.unit == .ml ? Double(start) : Double(start) / VolumeUnit.mlPerOz)
        _milk = State(initialValue: WatchMilk(stored: store.snapshot.lastMilk))
    }

    private var range: ClosedRange<Int> { WatchQuickLog.bottleRange(unit) }
    /// Whole millilitres: what is logged. In ounces, the shown half-ounce converted back (lossless on the 0.5 oz grid).
    private var amount: Int {
        let raw = unit == .ml ? Int(shown) : VolumeUnit.toMl(oz: (shown * 2).rounded() / 2)
        return min(range.upperBound, max(range.lowerBound, raw))
    }
    private var crownRange: ClosedRange<Double> {
        unit == .ml ? Double(range.lowerBound)...Double(range.upperBound) : 0.5...(Double(range.upperBound) / VolumeUnit.mlPerOz)
    }
    private var crownStep: Double { unit == .ml ? Double(WatchQuickLog.bottleStepMl) : 0.5 }

    var body: some View {
        VStack(spacing: 6) {
            HStack(spacing: 6) {
                stepButton("minus", steps: -1, label: "Less")
                Text(unit.number(amount))
                    .font(LullActivityFont.display(34, .bold, relativeTo: .title))
                    .monospacedDigit().lineLimit(1).minimumScaleFactor(0.6)
                    .foregroundStyle(LullPalette.text)
                    .overlay(alignment: .bottom) { Text(unit.symbol).font(LullActivityFont.ui(10, .medium)).foregroundStyle(LullPalette.dim).offset(y: 12) }
                    .frame(maxWidth: .infinity)
                    .accessibilityLabel(unit.spoken(amount))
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
                Text("Log \(unit.format(amount))").font(LullActivityFont.ui(16, .semibold)).foregroundStyle(LullPalette.onAccent)
                    .frame(maxWidth: .infinity, minHeight: 38)
                    .background(Capsule().fill(LullPalette.sun))
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 4)
        .focusable()
        .digitalCrownRotation($shown, from: crownRange.lowerBound, through: crownRange.upperBound,
                              by: crownStep, sensitivity: .medium, isContinuous: false, isHapticFeedbackEnabled: true)
        .navigationTitle("Bottle")
    }

    private func stepButton(_ symbol: String, steps: Int, label: String) -> some View {
        Button {
            let next = WatchQuickLog.steppedBottle(amount, direction: steps, unit: unit)
            shown = unit == .ml ? Double(next) : (Double(next) / VolumeUnit.mlPerOz * 2).rounded() / 2
        } label: {
            Image(systemName: symbol).font(.system(size: 16, weight: .bold)).foregroundStyle(LullPalette.text)
                .frame(width: 38, height: 38)
                .background(Circle().fill(Color.white.opacity(0.14)))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(label), \(unit == .ml ? "5 millilitres" : "half a fluid ounce")")
    }
}
