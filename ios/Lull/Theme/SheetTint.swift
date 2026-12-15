import SwiftUI

/// The Liquid Glass log sheets' background: Home's sky blurred behind a tint in the state's colour, warm brown awake and indigo asleep or
/// at night, 40% at the top to 52% at the bottom. Never under 35% at the top: the sun's glow would push the secondary text under 4.5:1.
/// With Reduce Transparency the sheet is solid in the same tint.
struct SheetTint: Equatable {
    static let minimumTop = 0.35
    static let warm = Color(.sRGB, red: 0x1C / 255.0, green: 0x15 / 255.0, blue: 0x0F / 255.0, opacity: 1)
    static let indigo = Color(.sRGB, red: 0x0A / 255.0, green: 0x0B / 255.0, blue: 0x1E / 255.0, opacity: 1)

    let color: Color
    let top: Double
    let bottom: Double
    /// False with Reduce Transparency: no blur behind, a solid tint.
    let seeThrough: Bool

    init(state: StateTint, reduceTransparency: Bool) {
        color = state == .awake ? Self.warm : Self.indigo
        seeThrough = !reduceTransparency
        top = reduceTransparency ? 1 : max(Self.minimumTop, 0.40)
        bottom = reduceTransparency ? 1 : 0.52
    }
}

/// The sheet behind a log card: a blur of what is under it (Home) with the state's tint on top, a thin bright rim on the top edge.
struct TintedGlass: View {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    var body: some View {
        let t = SheetTint(state: TintState.shared.current, reduceTransparency: reduceTransparency)
        ZStack {
            if t.seeThrough { Rectangle().fill(.ultraThinMaterial) }
            LinearGradient(colors: [t.color.opacity(t.top), t.color.opacity(t.bottom)], startPoint: .top, endPoint: .bottom)
        }
        .overlay(alignment: .top) {
            LinearGradient(colors: [.white.opacity(0.22), .white.opacity(0)], startPoint: .top, endPoint: .bottom).frame(height: 1.5)
        }
        .ignoresSafeArea()
        .accessibilityHidden(true)
    }
}

/// Fields grouped in a glass card (24 pt corners, white 8.5% to 4%, a thin rim), under an optional small-caps heading ("WHERE").
struct GlassSection<Content: View>: View {
    var title: String? = nil
    var id: String? = nil
    /// The heading only: the content is its own glass (a note field).
    var bare = false
    @ViewBuilder let content: () -> Content
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let title {
                Text(title.uppercased()).font(Theme.ui(13, weight: .semibold)).tracking(0.8).foregroundStyle(Theme.sheetDim)
                    .padding(.horizontal, 6).accessibilityAddTraits(.isHeader)
            }
            if bare { content() } else {
                VStack(alignment: .leading, spacing: 14) { content() }
                    .padding(16).frame(maxWidth: .infinity, alignment: .leading)
                    .background(GlassSectionShape())
            }
        }
        .accessibilityElement(children: .contain)
        .modifier(OptionalID(id: id))
    }
}

/// A glass section's card: 24 pt corners, white 8.5% to 4%, a thin rim.
struct GlassSectionShape: View {
    var body: some View {
        RoundedRectangle(cornerRadius: 24, style: .continuous)
            .fill(LinearGradient(colors: [.white.opacity(0.085), .white.opacity(0.04)], startPoint: .top, endPoint: .bottom))
            .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).stroke(.white.opacity(0.10), lineWidth: 0.6))
    }
}

private struct OptionalID: ViewModifier {
    let id: String?
    func body(content: Content) -> some View {
        if let id { content.accessibilityIdentifier(id) } else { content }
    }
}

extension Theme {
    /// The feeds' colour, as on the ring (dimmer at night): the feed cards' selected stroke and main action.
    static var mint: Color { (TintState.shared.current == .night ? RingPalette.night : RingPalette.day).mint }
}

/// The hairline between the rows of a glass section.
struct SectionDivider: View {
    var body: some View { Rectangle().fill(.white.opacity(0.08)).frame(height: 0.6).accessibilityHidden(true) }
}

extension Theme {
    /// Secondary text on a log sheet. At night the palette's dim grey (#77728F, kept low on Home on purpose) is under 4.5:1 on the indigo
    /// glass and its sections, so the sheets use #A6A1C4 (measured 5:1 and up inside a section); by day the palette's own.
    static var sheetDim: Color {
        TintState.shared.current == .night ? Color(.sRGB, red: 0xA6 / 255.0, green: 0xA1 / 255.0, blue: 0xC4 / 255.0, opacity: 1) : textDim
    }
}
