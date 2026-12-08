import SwiftUI

enum Theme {
    static let bg = Color(red: 0.055, green: 0.063, blue: 0.188)
    static let bgTop = Color(red: 0.11, green: 0.10, blue: 0.29)
    static let card = Color(red: 0.12, green: 0.13, blue: 0.31)
    static let cardHi = Color(red: 0.17, green: 0.18, blue: 0.40)
    static let lavender = Color(red: 0.71, green: 0.67, blue: 0.97)
    static let lavenderSolid = Color(red: 0.43, green: 0.38, blue: 0.80)
    static let sun = Color(red: 0.99, green: 0.83, blue: 0.40)
    static let sunset = Color(red: 0.98, green: 0.58, blue: 0.33)
    static let coral = Color(red: 1.0, green: 0.42, blue: 0.40)
    static let sand = Color(red: 0.90, green: 0.82, blue: 0.66)
    static let text = Color(red: 0.94, green: 0.94, blue: 0.99)
    static let textDim = Color(red: 0.66, green: 0.67, blue: 0.84)
    static let line = Color.white.opacity(0.10)

    static func display(_ size: CGFloat, weight: Font.Weight = .regular) -> Font { font("Fraunces", size, weight) }
    static func ui(_ size: CGFloat, weight: Font.Weight = .regular) -> Font { font("Inter", size, weight) }

    /// Bundled variable fonts, picked by family and weight. Falls back to the system font if a family is missing.
    private static func font(_ family: String, _ size: CGFloat, _ weight: Font.Weight) -> Font {
        let w: UIFont.Weight = switch weight {
        case .medium: .medium
        case .semibold: .semibold
        case .bold: .bold
        case .light: .light
        default: .regular
        }
        let d = UIFontDescriptor(fontAttributes: [.family: family, .traits: [UIFontDescriptor.TraitKey.weight: w]])
        let f = UIFont(descriptor: d, size: size)
        return f.familyName == family ? Font(f) : .system(size: size, weight: weight)
    }
}

struct Backdrop: View {
    var body: some View {
        LinearGradient(colors: [Theme.bgTop, Theme.bg], startPoint: .top, endPoint: .bottom)
            .overlay(StarField().opacity(0.5))
            .ignoresSafeArea()
    }
}

struct StarField: View {
    var body: some View {
        Canvas { ctx, size in
            var g = SeededGenerator(seed: 7)
            for _ in 0..<46 {
                let x = Double.random(in: 0...size.width, using: &g)
                let y = Double.random(in: 0...size.height * 0.6, using: &g)
                let r = Double.random(in: 0.5...1.4, using: &g)
                ctx.fill(Path(ellipseIn: CGRect(x: x, y: y, width: r, height: r)), with: .color(.white.opacity(Double.random(in: 0.2...0.7, using: &g))))
            }
        }
        .allowsHitTesting(false)
    }
}

struct SeededGenerator: RandomNumberGenerator {
    var state: UInt64
    init(seed: UInt64) { state = seed &* 6364136223846793005 &+ 1442695040888963407 }
    mutating func next() -> UInt64 {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return state
    }
}

struct BigButtonStyle: ButtonStyle {
    var tint: Color = Theme.lavender
    var filled = true
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(Theme.ui(19, weight: .semibold))
            .foregroundStyle(filled ? Theme.bg : Theme.text)
            .frame(maxWidth: .infinity, minHeight: 64)
            .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(filled ? tint : Theme.card))
            .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).stroke(Theme.line))
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

struct Chip: ViewModifier {
    func body(content: Content) -> some View {
        content.font(Theme.ui(15, weight: .medium)).foregroundStyle(Theme.text)
            .padding(.horizontal, 14).frame(minHeight: 44)
            .background(Capsule().fill(Theme.card)).overlay(Capsule().stroke(Theme.line))
    }
}
extension View { func chip() -> some View { modifier(Chip()) } }

enum Haptics {
    static func tap() { UIImpactFeedbackGenerator(style: .medium).impactOccurred() }
    static func ok() { UINotificationFeedbackGenerator().notificationOccurred(.success) }
}
