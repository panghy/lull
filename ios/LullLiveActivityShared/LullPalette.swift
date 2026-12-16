import SwiftUI

/// Lull's dark colours for the Live Activity, the same values as the app's `Theme` and ring palette. The extension cannot read the app's
/// `TintState`, so the card uses the night-calm surfaces of the app and the colours of meaning.
nonisolated enum LullPalette {
    static func hex(_ v: UInt32, _ a: Double = 1) -> Color {
        Color(.sRGB, red: Double((v >> 16) & 0xFF) / 255, green: Double((v >> 8) & 0xFF) / 255, blue: Double(v & 0xFF) / 255, opacity: a)
    }

    /// The card: `TintPalette.night`'s background, a little lifted.
    static let bg = hex(0x0D0E1F)
    static let card = hex(0x191A30)
    static let track = hex(0xFFFFFF, 0.10)
    static let text = hex(0xF0F0FC)
    static let dim = hex(0xA8ABD6)
    static let faint = hex(0x7C7FB0)
    /// The secondary pill (dark).
    static let pill = hex(0xFFFFFF, 0.12)

    // The colours of meaning (`Theme`).
    static let lavender = Color(red: 0.71, green: 0.67, blue: 0.97)
    static let sand = Color(red: 0.90, green: 0.82, blue: 0.66)
    /// Destructive and error red; overdue is `overdue`.
    static let coral = Color(red: 1.0, green: 0.42, blue: 0.40)
    /// Overdue: the app's calm warm amber-orange (`Theme.overdue`, `RingPalette.day.overdue`).
    static let overdue = hex(0xF59342)
    static let sun = Color(red: 0.99, green: 0.83, blue: 0.40)
    /// The ring's mint (`RingPalette.day.mint`).
    static let mint = hex(0x93DCC4)
    /// What sits on a filled pill: the dark ink of `TintPalette.asleep.onAccent`.
    static let onAccent = hex(0x0E1030)
}

/// The baby colours (`BabyLook.colours`): one stable slot per baby, the same on every phone and on the Lock Screen.
nonisolated enum LullBabyColours {
    static let all: [Color] = [
        Color(red: 0.71, green: 0.67, blue: 0.97),   // lavender
        Color(red: 0.58, green: 0.86, blue: 0.77),   // mint
        Color(red: 0.99, green: 0.83, blue: 0.40),   // sun
        Color(red: 0.98, green: 0.58, blue: 0.33),   // sunset
        Color(red: 0.90, green: 0.82, blue: 0.66),   // sand
        Color(red: 1.00, green: 0.55, blue: 0.53),   // coral
        Color(red: 0.66, green: 0.67, blue: 0.84),   // slate
        Color(red: 0.93, green: 0.66, blue: 0.86),   // rose
    ]

    /// Slot `index`, or the first for a slot out of range.
    static func colour(_ index: Int) -> Color { all.indices.contains(index) ? all[index] : all[0] }
}
