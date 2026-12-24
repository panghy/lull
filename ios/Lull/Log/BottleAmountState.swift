import SwiftUI

/// Pure value-type state and layout rules for the Log sheet's Bottle amount card (LUL-173 Option A).
struct BottleAmountState: Equatable, Sendable {
    /// Width-adaptive visual and hit-target metrics for `BottleCompactRow` (LUL-173 r3).
    struct CompactMetrics: Equatable, Sendable {
        let buttonSize: CGFloat
        let iconSize: CGFloat
        let amountFontSize: CGFloat
        let amountWidth: CGFloat
        let amountMinScaleFactor: CGFloat
        let innerSpacing: CGFloat
        let outerSpacing: CGFloat

        /// Standard / wide widths (`>= 310 pt` inner, e.g. iPhone 17 Pro `322 pt`, Pro Max `360 pt`):
        /// 48 pt glass circles + 32 pt serif readout (`228 pt` stepper cluster, leaving `82 pt` for labels on 17 Pro after both `6 pt` Spacer gaps).
        static let standard = CompactMetrics(
            buttonSize: 48,
            iconSize: 20,
            amountFontSize: 32,
            amountWidth: 116,
            amountMinScaleFactor: 0.75,
            innerSpacing: 8,
            outerSpacing: 6
        )

        /// Narrow compact widths (`276..<310 pt` inner, e.g. Folded Duo `286 pt`, iPhone SE `295 pt`):
        /// 44 pt glass circles (>= 44×44 pt hit target) + 26 pt serif readout (`196 pt` cluster,
        /// leaving `82 pt` on Duo and `91 pt` on SE after both `4 pt` Spacer gaps; even at `0.85×` scale for "1000 ml", serif stays `>= 22.1 pt`).
        static let narrow = CompactMetrics(
            buttonSize: 44,
            iconSize: 18,
            amountFontSize: 26,
            amountWidth: 96,
            amountMinScaleFactor: 0.85,
            innerSpacing: 6,
            outerSpacing: 4
        )
    }

    var ml: Int
    var offered: Int
    var unfinished: Bool

    init(ml: Int, offered: Int? = nil, unfinished: Bool = false) {
        let clampedMl = min(BottleAmount.maxMl, max(0, ml))
        let clampedOffered = min(BottleAmount.maxMl, max(clampedMl, offered ?? clampedMl))
        self.ml = clampedMl
        self.offered = clampedOffered
        self.unfinished = unfinished
    }

    /// Minimum inner card width (inside `GlassSection`'s 16 pt horizontal padding) that fits
    /// `>= 44×44 pt` hit targets + `>= 22 pt` serif amount (`96 pt` slot) + label without shrinking targets.
    /// Keeps compact rows on iPhone 17 Pro (`~322 pt`), iPhone SE (`~295 pt`), and Folded Duo (`~286 pt`);
    /// narrower widths (`< 276 pt`) and `.xxxLarge` / accessibility sizes fall back to stacked `BottleStepper` rows.
    static let compactRowMinInnerWidth: CGFloat = 276

    /// Inner card width at or above which `CompactMetrics.standard` (48 pt circles + 32 pt serif) is used.
    static let standardCompactRowMinInnerWidth: CGFloat = 310

    /// Width-adaptive compact row sizing for the Amount card's measured inner width (`0` = pre-measurement default).
    static func compactMetrics(for availableWidth: CGFloat) -> CompactMetrics {
        if availableWidth > 0 && availableWidth < standardCompactRowMinInnerWidth {
            return .narrow
        }
        return .standard
    }

    /// Turning "didn't finish" ON moves the existing amount to Offered and starts drank equal to Offered.
    /// Turning it OFF preserves `ml` (drank) as the single amount.
    mutating func toggleUnfinished(on: Bool) {
        unfinished = on
        if on {
            offered = ml
        }
    }

    /// Tapping a preset:
    /// - Toggle OFF: sets `ml = preset` (and keeps `offered` synced).
    /// - Toggle ON: sets `offered = preset` and clamps `ml = min(ml, preset)`.
    mutating func applyPreset(_ preset: Int) {
        let clamped = min(BottleAmount.maxMl, max(0, preset))
        if unfinished {
            offered = clamped
            ml = min(ml, offered)
        } else {
            ml = clamped
            offered = clamped
        }
    }

    /// Highlighted preset: `offered` when unfinished is ON, `ml` when OFF.
    func isPresetSelected(_ preset: Int) -> Bool {
        unfinished ? offered == preset : ml == preset
    }

    /// Steps `offered` by `delta` display units; clamped `>= ml` when unfinished is ON.
    mutating func stepOffered(by delta: Double, unit: VolumeUnit) {
        let next = BottleAmount.stepped(offered, by: delta, unit: unit)
        offered = unfinished ? max(next, ml) : next
    }

    /// Steps `ml` (drank) by `delta` display units; clamped `<= offered` when unfinished is ON.
    mutating func stepDrank(by delta: Double, unit: VolumeUnit) {
        let next = BottleAmount.stepped(ml, by: delta, unit: unit)
        ml = unfinished ? min(next, offered) : next
    }

    /// Whether stepping `offered` down can decrease further.
    var canDecrementOffered: Bool {
        unfinished ? offered > ml : offered > 0
    }

    /// Whether stepping `offered` up can increase further.
    var canIncrementOffered: Bool {
        offered < BottleAmount.maxMl
    }

    /// Whether stepping `ml` (drank) down can decrease further.
    var canDecrementDrank: Bool {
        ml > 0
    }

    /// Whether stepping `ml` (drank) up can increase further.
    var canIncrementDrank: Bool {
        unfinished ? ml < offered : ml < BottleAmount.maxMl
    }

    /// Small dim leftover caption beneath the drank row when unfinished is ON; hidden when `offered <= ml`
    /// or when a sub-0.05 oz off-grid difference rounds to `"0"` in the family's unit.
    func leftoverText(unit: VolumeUnit) -> String? {
        let diff = offered - ml
        guard unfinished, diff > 0, unit.number(diff) != "0" else { return nil }
        return "\(unit.format(diff)) left over"
    }

    /// Value passed as `offered:` to `AppStore.logBottle(ml:milk:offered:at:note:)`.
    func payloadOffered(hasPrefill: Bool) -> Int? {
        unfinished ? max(offered, ml) : (hasPrefill ? ml : nil)
    }

    /// Widths below `276 pt` and `.xxxLarge` / accessibility Dynamic Type sizes fall back to stacked `BottleStepper` rows.
    static func usesStackedRows(availableWidth: CGFloat, dynamicTypeSize: DynamicTypeSize) -> Bool {
        dynamicTypeSize >= .xxxLarge || (availableWidth > 0 && availableWidth < compactRowMinInnerWidth)
    }
}
