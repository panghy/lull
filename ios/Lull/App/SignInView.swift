import SwiftUI
import AuthenticationServices

/// The landing screen's time of day (LUL-45), from the local clock alone (no account, no baby): day from 06:00 to 18:59, night from
/// 19:00 to 05:59. It picks the sky, the ring's colours, the tint of the words and the horizon's fixed line.
struct SignInScene: Equatable {
    var isNight: Bool

    static let day = SignInScene(isNight: false)
    static let night = SignInScene(isNight: true)
    static let dayHours = 6..<19

    static func of(date: Date, calendar: Calendar) -> SignInScene {
        dayHours.contains(calendar.component(.hour, from: date)) ? .day : .night
    }

    /// `of(date:calendar:)`, except that a debug build can be held on one scene for screenshots: LULL_SIGNIN_SCENE=day or night.
    static func current(date: Date, calendar: Calendar, environment: [String: String] = ProcessInfo.processInfo.environment) -> SignInScene {
        #if DEBUG
        switch environment["LULL_SIGNIN_SCENE"] {
        case "day": return .day
        case "night": return .night
        default: break
        }
        #endif
        return of(date: date, calendar: calendar)
    }

    var ambientState: AmbientState { isNight ? .nightAsleep : .dayAwake }
    var tintPalette: TintPalette { isNight ? .asleep : .awake }
    var ringPalette: RingPalette { isNight ? .night : .day }
    var quote: String { isNight ? "Morning always arrives." : "Meet the day as it unfolds." }
}

/// The landing screen's sizes: a centred column at most 420 pt wide, and a ring sized from the column's width and the window's height so
/// the buttons below it always have room (iPhone, iPhone SE, the unfolded iPhone Duo both ways, the iPad).
enum SignInLayout {
    static let maxColumn: CGFloat = 420
    static let sideMargin: CGFloat = 28
    static let minRing: CGFloat = 220
    static let maxRing: CGFloat = 340
    /// The window height kept for everything but the ring: the safe areas, the margins, Sign in with Apple, Join a family, and a notice.
    static let ctaReserve: CGFloat = 320

    static func columnWidth(size: CGSize) -> CGFloat { max(0, min(maxColumn, size.width - 2 * sideMargin)) }

    static func ringSide(size: CGSize) -> CGFloat {
        let byHeight = (size.height - ctaReserve) * DayRingLayout.designWidth / DayRingLayout.designHeight
        let side = min(columnWidth(size: size), maxRing, byHeight)
        return min(maxRing, max(minRing, side.rounded(.down)))
    }

    /// The tagline breaks in two balanced lines, "A calm plan for the / rest of the day.", as on the concept board.
    static func taglineWidth(ringSide: CGFloat) -> CGFloat { 0.48 * ringSide }
    /// The most room between the water and Sign in with Apple; the rest of a tall window goes to the sky above the ring.
    static let maxGapBelowRing: CGFloat = 200

    /// "Lull" inside the ring: 58 pt on the full 340 pt ring.
    static func wordmarkSize(ringSide: CGFloat) -> CGFloat { 0.17 * ringSide }
}

/// The sign-in gate, under a living sky: the empty day ring with the wordmark framed inside it, the water and the day's (or night's)
/// line below, and the buttons. Onboarding (baby, key, first plan) is a separate piece of work.
struct SignInView: View {
    let env: AppEnvironment
    @State private var error: String?
    /// The raw nonce of the sign-in in progress. Apple only ever sees its hash.
    @State private var rawNonce: String?
    @State private var windowSize = CGSize(width: 402, height: 874)
    @State private var safeInsets = EdgeInsets()
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        // the scene is checked once a minute, so a screen left open across dusk or dawn turns with it (the sky and the water then
        // run their own calm Day ↔ Night change); in the background nothing is drawn
        TimelineView(.periodic(from: .now, by: 60)) { tl in
            content(scene: SignInScene.current(date: tl.date, calendar: .current))
        }
        .onGeometryChange(for: CGSize.self) { $0.size } action: { windowSize = $0 }
        .onGeometryChange(for: EdgeInsets.self) { $0.safeAreaInsets } action: { safeInsets = $0 }
        .debugWindow()
    }

    private func content(scene: SignInScene) -> some View {
        let full = CGSize(width: windowSize.width, height: windowSize.height + safeInsets.top + safeInsets.bottom)
        let side = SignInLayout.ringSide(size: full)
        let tint = scene.tintPalette
        return ZStack {
            AmbientBackdrop(state: scene.ambientState)
                .ignoresSafeArea()
                .accessibilityHidden(true)
            VStack(spacing: 0) {
                Spacer(minLength: 16)
                ringHero(scene: scene, side: side)
                // a calm gap under the water: never so wide on a tall iPad that the buttons drift away from the ring
                Color.clear.frame(minHeight: 24, maxHeight: SignInLayout.maxGapBelowRing)
                VStack(spacing: 18) {
                    SignInWithAppleButton(.signIn) { req in rawNonce = AppleSignIn.configure(req) } onCompletion: { result in
                        Task { await handle(result) }
                    }
                    .signInWithAppleButtonStyle(.white).frame(height: 56).clipShape(RoundedRectangle(cornerRadius: 16))
                    .accessibilityIdentifier("signInWithApple")
                    if env.isMock {
                        // The Sign in with Apple sheet cannot be driven by a UI test: the mock build has a stand-in.
                        Button("Continue without Apple (mock server)") { Task { await signIn(identityToken: "mock") } }
                            .font(Theme.ui(15)).foregroundStyle(tint.dim).accessibilityIdentifier("mockSignIn")
                    }
                    Button("Join a family") { env.join.start() }
                        .font(Theme.ui(16, weight: .medium)).foregroundStyle(tint.accent).frame(minHeight: 44).accessibilityIdentifier("joinFamily")
                    if let notice = env.store.expiryNotice, error == nil {
                        Text(notice).font(Theme.ui(14)).foregroundStyle(tint.dim).multilineTextAlignment(.center)
                            .accessibilityIdentifier("expiryNotice")
                    }
                    if let error { Text(error).font(Theme.ui(14)).foregroundStyle(Theme.coral) }
                }
            }
            .frame(maxWidth: SignInLayout.maxColumn)
            .frame(maxWidth: .infinity)
            .padding(.horizontal, SignInLayout.sideMargin)
            .padding(.vertical, 20)
        }
        .animation(.easeInOut(duration: 1.2), value: scene)
        // outside RootView: the sky needs the window's layout to put the sun or the moon in the open upper-right sky
        .environment(\.layoutMode, LayoutMode.pick(size: full))
        .environment(\.contentWidth, Double(full.width))
        .environment(\.windowSafeInsets, safeInsets)
        .environment(\.ambientChromeless, true)
    }

    /// Home's ring block, empty: the water behind the ring, the dawn and the moon over it, the wordmark inside, the line under the water.
    private func ringHero(scene: SignInScene, side: CGFloat) -> some View {
        let ring = DayRingModel.landing(isNight: scene.isNight)
        let l = DayRingLayout(boxWidth: side)
        let paused = scenePhase != .active
        return ZStack {
            HorizonWaveView(model: ring, palette: scene.ringPalette, boxWidth: side, paused: paused, layer: .water)
            DayRing(model: ring, palette: scene.ringPalette, boxWidth: side)
            HorizonWaveView(model: ring, palette: scene.ringPalette, boxWidth: side, paused: paused, layer: .celestials)
            HorizonQuoteView(boxWidth: side, isNight: scene.isNight, now: .now, palette: scene.ringPalette, fixedText: scene.quote)
            VStack(spacing: 8 * l.u) {
                Text("Lull").font(Theme.display(SignInLayout.wordmarkSize(ringSide: side), weight: .semibold))
                    .foregroundStyle(scene.tintPalette.text)
                    .accessibilityAddTraits(.isHeader)
                Text("A calm plan for the rest of the day.").font(Theme.ui(15.5)).foregroundStyle(scene.tintPalette.dim)
                    .multilineTextAlignment(.center)
                    .minimumScaleFactor(0.8)
                    .frame(maxWidth: SignInLayout.taglineWidth(ringSide: side))
            }
            .frame(width: l.centerBlockWidth)
            .dynamicTypeSize(...Theme.ringTypeLimit)
            .position(l.centerBlockPosition)
        }
        .frame(width: l.boxSize.width, height: l.boxSize.height)
    }

    private func handle(_ result: Result<ASAuthorization, Error>) async {
        do {
            let auth = try result.get()
            guard let cred = auth.credential as? ASAuthorizationAppleIDCredential,
                  let tokenData = cred.identityToken, let token = String(data: tokenData, encoding: .utf8) else { return }
            await signIn(identityToken: token, authorizationCode: AppleSignIn.authorizationCode(from: cred.authorizationCode))
        } catch let e as ASAuthorizationError where e.code == .canceled {
        } catch { self.error = "Sign-in failed. Try again." }
    }

    private func signIn(identityToken: String, authorizationCode: String? = nil) async {
        do {
            try await env.signIn(identityToken: identityToken, nonce: rawNonce, authorizationCode: authorizationCode)
        } catch { self.error = "Sign-in failed. Try again." }
    }
}
