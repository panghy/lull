import SwiftUI

/// What the baby is doing, as the app's colour: awake is warm amber, asleep deep indigo with stars (a stir too), night near-black.
enum StateTint: Equatable {
    case awake, asleep, night

    /// By night every state keeps the night tint (a night feed does too). By day it follows the phase.
    init(home: HomeModel) {
        if home.isNight { self = .night; return }
        self = home.phase == .awake ? .awake : .asleep
    }

    var palette: TintPalette {
        switch self {
        case .awake: .awake
        case .asleep: .asleep
        case .night: .night
        }
    }
}

/// One state's colours (dark; the light theme has not shipped).
struct TintPalette {
    var bgTop: Color, bg: Color, card: Color, cardHi: Color, status: Color
    var accent: Color, onAccent: Color, text: Color, dim: Color, faint: Color, line: Color
    /// 0 to 1: how many of the stars show.
    var stars: Double

    private static func hex(_ v: UInt32, _ a: Double = 1) -> Color {
        Color(.sRGB, red: Double((v >> 16) & 0xFF) / 255, green: Double((v >> 8) & 0xFF) / 255, blue: Double(v & 0xFF) / 255, opacity: a)
    }
    static let awake = TintPalette(bgTop: hex(0x5A3B1E), bg: hex(0x1C1510), card: hex(0x30251B), cardHi: hex(0x3C2F23), status: hex(0xFCD466, 0.13),
                                   accent: hex(0xFCD466), onAccent: hex(0x2A1D08), text: hex(0xFBF4EA), dim: hex(0xF8EFE4), faint: hex(0xAE9B84),
                                   line: hex(0xFFECD2, 0.11), stars: 0)
    static let asleep = TintPalette(bgTop: hex(0x22205F), bg: hex(0x0A0B2C), card: hex(0x1D1F55), cardHi: hex(0x292C6A), status: hex(0xB5ABF7, 0.15),
                                    accent: hex(0xB5ABF7), onAccent: hex(0x0E1030), text: hex(0xF0F0FC), dim: hex(0xC4C8F5), faint: hex(0x7C7FB0),
                                    line: hex(0xFFFFFF, 0.10), stars: 1)
    static let night = TintPalette(bgTop: hex(0x0A0A18), bg: hex(0x05060E), card: hex(0x11111F), cardHi: hex(0x191930), status: hex(0x7A70B8, 0.09),
                                   accent: hex(0x968AE0), onAccent: hex(0x05060E), text: hex(0xBDB6CC), dim: hex(0x9C96BA), faint: hex(0x55516B),
                                   line: hex(0xFFFFFF, 0.06), stars: 0.35)
}

/// The tint on screen. It changes only when the state does (never with the clock alone), as a cross-fade of every colour at once.
@MainActor @Observable final class TintState {
    static let shared = TintState()
    private(set) var current: StateTint = .asleep
    var palette: TintPalette { current.palette }

    static func fadeDuration(reduceMotion: Bool) -> Double { reduceMotion ? 0.3 : 1.2 }

    func set(_ tint: StateTint, animated: Bool) {
        guard tint != current else { return }
        if animated { withAnimation(.easeInOut(duration: Self.fadeDuration(reduceMotion: UIAccessibility.isReduceMotionEnabled))) { current = tint } }
        else { current = tint }
    }
}

enum Theme {
    // The surfaces and text follow the state tint; the colours of meaning (sun, coral, lavender) do not.
    static var bg: Color { TintState.shared.palette.bg }
    static var bgTop: Color { TintState.shared.palette.bgTop }
    static var card: Color { TintState.shared.palette.card }
    static var cardHi: Color { TintState.shared.palette.cardHi }
    /// Warm dark card surface for timeline cards so scrolled text and dim metadata keep clear contrast without going flat black (LUL-140).
    static var timelineCard: Color { card.mix(with: bg, by: 0.45).opacity(0.80) }
    static var text: Color { TintState.shared.palette.text }
    static var textDim: Color { TintState.shared.palette.dim }
    static var line: Color { TintState.shared.palette.line }
    /// The status card's tint, the accent (the + button, the active tab, sent bubbles) and the colour of what sits on it.
    static var statusCard: Color { TintState.shared.palette.status }
    static var accent: Color { TintState.shared.palette.accent }
    static var onAccent: Color { TintState.shared.palette.onAccent }
    static let lavender = Color(red: 0.71, green: 0.67, blue: 0.97)
    static let lavenderSolid = Color(red: 0.43, green: 0.38, blue: 0.80)
    static let sun = Color(red: 0.99, green: 0.83, blue: 0.40)
    static let sunset = Color(red: 0.98, green: 0.58, blue: 0.33)
    /// Destructive actions, safety banners and errors. Never the overdue accent.
    static let coral = Color(red: 1.0, green: 0.42, blue: 0.40)
    /// LUL-55: the trash icon beside the × on the editors (#ED645F): deeper and calmer than coral at 3 a.m., and at least 3:1 on every
    /// state's sky (3.17:1 on the warm awake top, the lightest).
    static let destructiveRed = Color(red: 0.929, green: 0.392, blue: 0.373)
    /// Overdue (a nap or bedtime past its down-by, a feed late, asleep past must-wake): a calm warm amber-orange (#F59342), warmer than
    /// sand and with none of coral's alarm.
    static let overdue = Color(red: 0.961, green: 0.576, blue: 0.259)
    static let sand = Color(red: 0.90, green: 0.82, blue: 0.66)

    static func display(_ size: CGFloat, weight: Font.Weight = .regular) -> Font { font("Fraunces", size, weight) }

    /// The large navigation title (only Settings has one on the phone) is set in the serif display face, like the other headings.
    static func applyNavigationFonts() {
        let d = UIFontDescriptor(fontAttributes: [.family: "Fraunces", .traits: [UIFontDescriptor.TraitKey.weight: UIFont.Weight.semibold]])
        let f = UIFont(descriptor: d, size: 34)
        guard f.familyName == "Fraunces" else { return }
        UINavigationBar.appearance().largeTitleTextAttributes = [.font: UIFontMetrics(forTextStyle: .largeTitle).scaledFont(for: f), .foregroundColor: UIColor.label]
    }
    static func ui(_ size: CGFloat, weight: Font.Weight = .regular) -> Font { font("Inter", size, weight) }
    /// A UI font that scales with Dynamic Type as `style` whatever its size (a line that grows with the screen keeps one curve).
    static func ui(_ size: CGFloat, weight: Font.Weight = .regular, relativeTo style: UIFont.TextStyle) -> Font {
        font("Inter", size, weight, style: style)
    }

    /// The text style a design size belongs to: the size says the role (a caption, a body line, a title), and the style says how it scales.
    static func textStyle(forSize size: CGFloat) -> UIFont.TextStyle {
        switch size {
        case ..<12: .caption2
        case ..<13: .caption1
        case ..<15: .footnote
        case ..<16: .subheadline
        case ..<17: .callout
        case ..<20: .body
        case ..<24: .title2
        case ..<34: .title1
        default: .largeTitle
        }
    }

    /// The text style a font scales by: the one asked for, else the design size's own.
    static func textStyle(forSize size: CGFloat, relativeTo style: UIFont.TextStyle?) -> UIFont.TextStyle { style ?? textStyle(forSize: size) }

    /// The point size a design size has at a text size (what the system would scale its style to).
    static func scaledSize(_ size: CGFloat, category: UIContentSizeCategory) -> CGFloat {
        UIFontMetrics(forTextStyle: textStyle(forSize: size)).scaledValue(for: size, compatibleWith: UITraitCollection(preferredContentSizeCategory: category))
    }

    /// The ring (its centre number, labels and badges) and the zone bar grow with the text up to here: they are already sized to the screen.
    static let ringTypeLimit = DynamicTypeSize.xxxLarge

    /// Rows that sit side by side stack from the accessibility sizes up.
    static func stacksRows(_ size: DynamicTypeSize) -> Bool { size.isAccessibilitySize }

    /// Bundled variable fonts, picked by family and weight, scaling with the text size by the style of the design size.
    private static func font(_ family: String, _ size: CGFloat, _ weight: Font.Weight, style: UIFont.TextStyle? = nil) -> Font {
        let w: UIFont.Weight = switch weight {
        case .medium: .medium
        case .semibold: .semibold
        case .bold: .bold
        case .heavy: .heavy
        case .black: .black
        case .light: .light
        default: .regular
        }
        let d = UIFontDescriptor(fontAttributes: [.family: family, .traits: [UIFontDescriptor.TraitKey.weight: w]])
        let f = UIFont(descriptor: d, size: size)
        guard f.familyName == family else { return .system(size: size, weight: weight) }
        // A scaling font is a Font.custom relative to a style; the weight is the font's own variable axis, so it is set on the face.
        return Font.custom(f.fontName, size: size, relativeTo: Font.TextStyle(textStyle(forSize: size, relativeTo: style))).weight(weight)
    }
}

private extension Font.TextStyle {
    init(_ s: UIFont.TextStyle) {
        switch s {
        case .caption2: self = .caption2
        case .caption1: self = .caption
        case .footnote: self = .footnote
        case .subheadline: self = .subheadline
        case .callout: self = .callout
        case .body: self = .body
        case .title3: self = .title3
        case .title2: self = .title2
        case .title1: self = .title
        case .largeTitle: self = .largeTitle
        default: self = .body
        }
    }
}

struct Backdrop: View {
    var body: some View {
        let p = TintState.shared.palette
        // top colour to bottom colour, reached at 62% of the height, like the mock
        LinearGradient(stops: [.init(color: p.bgTop, location: 0), .init(color: p.bg, location: 0.62), .init(color: p.bg, location: 1)], startPoint: .top, endPoint: .bottom)
            .overlay(StarField().opacity(p.stars))
            .ignoresSafeArea()
    }
}

/// The mock's sky: 46 stars in the top 62%, radius 0.5 to 1.3 pt, 15 to 60% bright, the same every time. How many show is the tint's.
struct StarField: View {
    struct Star: Equatable { var x: Double, y: Double, radius: Double, opacity: Double }

    static func stars() -> [Star] {
        var seed: UInt64 = 7
        func rnd() -> Double { seed = (seed * 1664525 + 1013904223) % 4294967296; return Double(seed) / 4294967296 }
        return (0..<46).map { _ in Star(x: rnd(), y: rnd() * 0.62, radius: 0.5 + rnd() * 0.8, opacity: 0.15 + rnd() * 0.45) }
    }
    private static let sky = stars()

    var body: some View {
        Canvas { ctx, size in
            for s in Self.sky {
                let c = CGPoint(x: s.x * size.width, y: s.y * size.height)
                ctx.fill(Path(ellipseIn: CGRect(x: c.x - s.radius, y: c.y - s.radius, width: 2 * s.radius, height: 2 * s.radius)), with: .color(.white.opacity(s.opacity * AmbientSky.starBrightness)))
            }
        }
        .allowsHitTesting(false)
    }
}

struct BigButtonStyle: ButtonStyle {
    var tint: Color = Theme.lavender
    var filled = true
    /// 64 pt; the cards' one action is 56 pt, so a short card stays short.
    var height: CGFloat = 64
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(Theme.ui(19, weight: .semibold))
            .foregroundStyle(Theme.text)
            .frame(maxWidth: .infinity, minHeight: height)
            .contentShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
            .glassButton(filled ? .prominent(tint) : .plain, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

struct Chip: ViewModifier {
    func body(content: Content) -> some View {
        content.font(Theme.ui(15, weight: .medium)).foregroundStyle(Theme.text)
            .padding(.horizontal, 14).frame(minHeight: 44).glassButton(.plain, in: Capsule())
    }
}
extension View { func chip() -> some View { modifier(Chip()) } }

enum Haptics {
    static func tap() { UIImpactFeedbackGenerator(style: .medium).impactOccurred() }
    static func ok() { UINotificationFeedbackGenerator().notificationOccurred(.success) }
}

// MARK: Liquid Glass

/// The app's buttons are see-through Liquid Glass (the light tint the user chose over today's opaque fills and a stronger tint): the main
/// action and the + tinted with the accent, a picked chip or segment a little less, the rest plain. Labels stay light (Theme.text), at
/// WCAG AA on the dark app: 5.7–16 for text, 6.4 for the + by night (measured on the screens).
enum ButtonGlass {
    /// The accent's share in the tint of a main button; the sun yellow (bright) is tinted less, so its light label stays at AA.
    static let tint = 0.32, brightTint = 0.2
    /// A picked chip or segment: this share of a main button's tint, and an accent stroke this wide.
    static let selectedShare = 0.8
    static let selectedStroke: CGFloat = 1.75
    /// A disabled button: no glass (Liquid Glass is drawn in its own layer, so an opacity around it does not dim it), a faint flat shape
    /// (white 3%, a 6% rim of 0.6 pt) and the label at 32%.
    static let disabledLabelOpacity = 0.32, disabledFill = 0.03, disabledStroke = 0.06
    static let disabledStrokeWidth: CGFloat = 0.6
    static func tintOpacity(for c: Color) -> Double { luminance(c) > 0.55 ? brightTint : tint }
    /// iOS 27 draws Liquid Glass much lighter than 26 behind the same tint: the buttons turned light grey, the light labels on them fell
    /// under AA (Log bottle at 3.87:1 at night) and a picked chip stopped standing out. On 27 only, the button glass carries this much black:
    /// the plain glass a black tint, an accent tint mixed toward black and stronger by the same share. The labels and the disabled look
    /// are unchanged (the picked stroke only moves into the glass's content, see GlassButtonModifier), and 26 draws exactly as before (LUL-62).
    static let ios27Shade = 0.58
    /// Light backdrop shield placed behind iOS 27 Liquid Glass controls so bright sky/sun glow never washes out the glass while keeping warm glass see-through (LUL-140).
    static let ios27BackdropShield = 0.20
    /// Rich saturated lavender-indigo fill (#564EA2, ΔH 2.29° vs Theme.lavender) for prominent Sleep / lavender controls on iOS 27 so
    /// Asleep stays unmistakably lavender next to dark translucent Feeding while clearing ~6:1 WCAG AA contrast (LUL-140).
    static let ios27ProminentLavender = Color(.sRGB, red: 0x56 / 255.0, green: 0x4E / 255.0, blue: 0xA2 / 255.0)
    /// Hue-preserving darken factors and content-layer scrim opacities drawn inside iOS 27 Liquid Glass (above the frosted glass sheen,
    /// behind the label) tuned to ~6:1 worst-case contrast so warm Liquid Glass shines through (LUL-140).
    static let ios27ProminentDarken = 0.36
    static let ios27BrightProminentDarken = 0.48
    static let ios27NightProminentDarken = 0.60
    static let ios27ProminentScrim = 0.90
    static let ios27NightProminentScrim = 0.86
    static let ios27SelectedScrim = 0.72
    static let ios27PlainScrim = 0.34
    static let ios27ChromeScrim = 0.34
    @MainActor static func ios27AccentBase(for c: Color) -> Color {
        if TintState.shared.current == .night {
            return c.mix(with: .black, by: ios27NightProminentDarken)
        }
        if c == Theme.lavender {
            return ios27ProminentLavender
        }
        let darken = luminance(c) > 0.55 ? ios27BrightProminentDarken : ios27ProminentDarken
        return c.mix(with: .black, by: darken)
    }
    static var shade: Double { if #available(iOS 27, *) { return ios27Shade } else { return 0 } }
    /// The glass tint for an accent at opacity `o`, with the OS's shade.
    static func tint(_ c: Color, opacity o: Double, shade s: Double = shade) -> Color {
        s == 0 ? c.opacity(o) : c.mix(with: .black, by: s).opacity(o + s * (1 - o))
    }
    /// WCAG relative luminance of a colour.
    static func luminance(_ c: Color) -> Double {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        UIColor(c).getRed(&r, green: &g, blue: &b, alpha: &a)
        func lin(_ v: CGFloat) -> Double { let v = Double(v); return v <= 0.03928 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        return 0.2126 * lin(r) + 0.7152 * lin(g) + 0.0722 * lin(b)
    }
}

/// The one glass look for buttons: regular, interactive Liquid Glass over whatever is behind, tinted for the main action (`prominent`) and a
/// picked option (`selected`), plain otherwise.
enum GlassRole {
    case prominent(Color), selected(Color), plain
    var glass: Glass {
        switch self {
        case .prominent(let c): return .regular.tint(ButtonGlass.tint(c, opacity: ButtonGlass.tintOpacity(for: c))).interactive()
        case .selected(let c): return .regular.tint(ButtonGlass.tint(c, opacity: ButtonGlass.tintOpacity(for: c) * ButtonGlass.selectedShare)).interactive()
        case .plain: return ButtonGlass.shade == 0 ? .regular.interactive() : .regular.tint(.black.opacity(ButtonGlass.shade)).interactive()
        }
    }
    /// Hue-preserved scrim placed inside the iOS 27 Liquid Glass content layer (before `.glassEffect`) so prominent controls keep their
    /// saturated sleep/sun hue (~6:1) and plain/selected controls stay translucent while clearing WCAG AA contrast (LUL-140).
    @MainActor var ios27ContentScrim: Color {
        let isNight = TintState.shared.current == .night
        return switch self {
        case .prominent(let c):
            ButtonGlass.ios27AccentBase(for: c).opacity(isNight ? ButtonGlass.ios27NightProminentScrim : ButtonGlass.ios27ProminentScrim)
        case .selected(let c):
            ButtonGlass.ios27AccentBase(for: c).opacity(ButtonGlass.ios27SelectedScrim)
        case .plain:
            Theme.bg.opacity(ButtonGlass.ios27PlainScrim)
        }
    }
}
extension View {
    /// A row of glass buttons (chips, presets, a banner's choices) as one group: the glass shapes blend and morph together, rather than each
    /// sampling the glass beside it.
    func glassGroup(_ spacing: CGFloat = 8) -> some View { GlassEffectContainer(spacing: spacing) { self } }
    /// See-through glass behind a button's label, in `shape`. The whole shape is the tap target and the accessibility frame (glass does not
    /// make them, as an opaque background did: a stir chip shrank to its text).
    /// A picked option also gets a 1.75 pt accent stroke: a cue that is not colour alone (WCAG 1.4.11), clear at night and with Reduce
    /// Transparency.
    /// Off (`enabled` false, or the environment's `isEnabled` when it is nil: a `.disabled` around the button) it has no glass, only the
    /// faint flat shape of `ButtonGlass`, and the whole label at 32%.
    func glassButton<S: InsettableShape>(_ role: GlassRole, in shape: S, enabled: Bool? = nil) -> some View {
        modifier(GlassButtonModifier(role: role, shape: shape, enabled: enabled))
    }
    /// The disabled look on its own (a control drawing its own glass, as Send).
    func disabledGlass<S: InsettableShape>(in shape: S) -> some View {
        opacity(ButtonGlass.disabledLabelOpacity)
            .background(shape.fill(.white.opacity(ButtonGlass.disabledFill)))
            // the rim inside the shape: the button keeps its size (a centred stroke made Send 0.6 pt taller)
            .overlay(shape.strokeBorder(.white.opacity(ButtonGlass.disabledStroke), lineWidth: ButtonGlass.disabledStrokeWidth))
    }
}

struct GlassButtonModifier<S: InsettableShape>: ViewModifier {
    let role: GlassRole
    let shape: S
    let enabled: Bool?
    @Environment(\.isEnabled) private var envEnabled
    func body(content: Content) -> some View {
        let base = content.contentShape(.interaction, shape).contentShape(.accessibility, shape)
        if enabled ?? envEnabled {
            if ButtonGlass.shade > 0 {
                // iOS 27 draws a glass view's overlays under its glass: the picked stroke all but vanished (its edge at 2:1, LUL-62),
                // and tinted Liquid Glass washed out prominent/plain button contrast. Placing the translucent scrim and picked stroke
                // inside the content layer (before `.glassEffect`) keeps the live glass rim while guaranteeing AA contrast (LUL-140).
                base
                    .background(shape.fill(role.ios27ContentScrim))
                    .overlay { if case .selected(let c) = role { shape.stroke(c, lineWidth: ButtonGlass.selectedStroke) } }
                    .glassEffect(role.glass, in: shape)
                    .background(shape.fill(Theme.bg.opacity(ButtonGlass.ios27BackdropShield)))
            } else {
                base.glassEffect(role.glass, in: shape)
                    .overlay { if case .selected(let c) = role { shape.stroke(c, lineWidth: ButtonGlass.selectedStroke) } }
            }
        } else {
            base.disabledGlass(in: shape)
        }
    }
}

/// Glass is for the layer that floats over the content and for every button (ButtonGlass): the bottom bar and the +, the buttons, the
/// decision banner, the Ask input. The ring, the zone bar, the status card, the timeline and the message bubbles stay opaque.
enum GlassStyle {
    static var bannerTint: Color { Theme.sand.opacity(0.4) }
    static let bannerCornerRadius: CGFloat = 24
    static let actionCornerRadius: CGFloat = 22
}

/// The four big buttons of Home.
enum HomeAction: Equatable {
    case asleep, feeding, stirring, awake

    /// The action that changes the state: the one that is tinted.
    static func main(for phase: HomeModel.Phase) -> HomeAction { phase == .awake ? .asleep : .awake }
    static func buttons(for phase: HomeModel.Phase) -> [HomeAction] { phase == .awake ? [.asleep, .feeding] : [.stirring, .awake] }
    func isProminent(in phase: HomeModel.Phase) -> Bool { self == Self.main(for: phase) }
    /// The buttons that change the sleep state wait for the plan (the 15 s lock); Feeding does not.
    var isSleepControl: Bool { self != .feeding }
    /// The colours of meaning: Asleep lavender, Awake sun yellow.
    var tint: Color { self == .awake ? Theme.sun : Theme.lavender }
}

/// A big Home button as glass: the main action tinted (`.glassProminent`), the other plain (`.glass`).
struct GlassActionButton: View {
    let title: String
    let action: HomeAction
    let phase: HomeModel.Phase
    var locked = false
    let id: String
    let tap: () -> Void

    var body: some View {
        let label = Button(action: tap) {
            Text(title).font(Theme.ui(19, weight: .semibold)).frame(maxWidth: .infinity, minHeight: 56)
        }
        let shape = RoundedRectangle(cornerRadius: GlassStyle.actionCornerRadius, style: .continuous)
        label.buttonStyle(.plain).foregroundStyle(Theme.text).contentShape(shape)
            .glassButton(action.isProminent(in: phase) ? .prominent(action.tint) : .plain, in: shape)
        .hoverEffect(.lift)
        .disabled(locked)   // off: no glass and a faint label (glassButton), not an opacity the glass ignores
        .accessibilityIdentifier(id).layoutProbe(id)
    }
}

extension Theme {
    /// Dark text on the tinted main buttons (lavender and sun are light colours).
    static func onAccentFor(_ a: HomeAction) -> Color { Color(red: 0.055, green: 0.063, blue: 0.188) }
}

/// One line at the usual text sizes, and as many as it takes from the accessibility sizes up: a value or a title is never cut short there.
private struct OneLine: ViewModifier {
    @Environment(\.dynamicTypeSize) private var size
    func body(content: Content) -> some View { content.lineLimit(Theme.stacksRows(size) ? nil : 1) }
}
extension View {
    func oneLine() -> some View { modifier(OneLine()) }
}

/// A label with its value: side by side, and one above the other from the accessibility sizes up, so neither is cut or broken mid-word.
struct LabelValueRow<L: View, V: View>: View {
    let label: L
    let value: V
    @Environment(\.dynamicTypeSize) private var size
    var body: some View {
        if Theme.stacksRows(size) {
            VStack(alignment: .leading, spacing: 2) { label; value }.frame(maxWidth: .infinity, alignment: .leading)
        } else {
            HStack(spacing: 8) { label; Spacer(minLength: 8); value }
        }
    }
}

extension View {
    /// The + (Log) button: the shared glass tinted with the accent, a 64 pt circle around the 56 pt label.
    func plusButtonGlass() -> some View {
        padding(4).buttonStyle(.plain).foregroundStyle(Theme.text).contentShape(Circle()).glassButton(.prominent(Theme.accent), in: Circle())
    }
}

