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

/// The landing screen's sizes (LUL-45, LUL-56): the buttons in a centred column at most 420 pt wide; above them, a ring that keeps its
/// 340 pt phone size, grows with the window's width on the unfolded iPhone Duo and the iPad (up to 520 pt on a 13" iPad), and is held
/// by the window's height so the buttons always have room. The ring sits a tight 22–36 pt above Sign in with Apple; a calm floor under
/// the buttons grounds them on a tall iPad, and the rest of the window is open sky above the ring.
enum SignInLayout {
    static let maxColumn: CGFloat = 420
    static let sideMargin: CGFloat = 28
    static let minRing: CGFloat = 220
    static let phoneRing: CGFloat = 340
    static let maxRing: CGFloat = 520
    /// On a window wider than a phone the ring is this share of its width (about 394 pt on the Duo, 438 pt on the iPad mini), never less
    /// than the phone's ring, so it only grows as a window widens (Split View, Stage Manager).
    static let ringWidthShare: CGFloat = 0.59
    /// The window height kept for everything but the ring when the buttons are their usual height: the safe areas, the margins, Sign in
    /// with Apple, Join a family, and a one-line notice.
    static let ctaReserve: CGFloat = 320
    /// The button stack's height that `ctaReserve` covers. A taller stack (an expiry notice over several lines, accessibility text sizes)
    /// adds what it needs above this to the reserve, so a short window's ring gives the room back.
    static let ctaAllowance: CGFloat = 160
    /// The vertical margin of the content, top and bottom.
    static let verticalPadding: CGFloat = 20
    /// The least sky above the ring (the top spacer's minimum).
    static let minSky: CGFloat = 16
    /// The usual top and bottom safe areas together (an iPad's 24 + 20); a phone's are larger, so on a phone the sky is a little smaller
    /// than `topSky` says. Only the floor and the sky's share use this approximation; the view lays out with the real safe areas.
    static let typicalSafeVertical: CGFloat = 44
    /// Everything that is not the ring, its gap, the floor or open sky: the safe areas, the margins, the least sky and the buttons.
    static let ctaBlock: CGFloat = typicalSafeVertical + 2 * verticalPadding + minSky + ctaAllowance
    /// The calm floor under Join a family on a phone, the Duo and in landscape.
    static let minFloor: CGFloat = 20
    /// Taller windows than this (the iPad in portrait) grow the floor so the buttons are not pressed onto the bottom edge.
    static let floorRampStart: CGFloat = 950
    /// The floor's share of the height left once the ring, its gap and the buttons are placed (the rest is sky).
    static let floorShare: CGFloat = 0.19
    /// The tagline is never wider than this, so it breaks "A calm plan for the rest / of the day." on the largest rings too.
    static let taglineMaxWidth: CGFloat = 220
    /// The tagline scales with Dynamic Type as one style at every ring size.
    static let taglineTextStyle: UIFont.TextStyle = .subheadline

    static func columnWidth(size: CGSize) -> CGFloat { max(0, min(maxColumn, size.width - 2 * sideMargin)) }

    /// The height kept for everything but the ring, given the button stack's measured height (0 before it is measured).
    static func ctaReserve(ctaHeight: CGFloat) -> CGFloat { ctaReserve + max(0, ctaHeight - ctaAllowance) }

    static func ringSide(size: CGSize, ctaHeight: CGFloat = 0) -> CGFloat {
        let byWidth = min(size.width - 2 * sideMargin, max(phoneRing, (size.width * ringWidthShare).rounded(.down)))
        let byHeight = (size.height - ctaReserve(ctaHeight: ctaHeight)) * DayRingLayout.designWidth / DayRingLayout.designHeight
        return min(maxRing, max(minRing, min(byWidth, byHeight).rounded(.down)))
    }

    /// The fixed gap between the water and Sign in with Apple: 24 pt on an iPhone, 27 pt on the unfolded Duo, 32 pt on the iPad mini,
    /// 36 pt on a 13" iPad (never the old 200 pt void on a tall window).
    static func gapBelowRing(height: CGFloat) -> CGFloat { min(36, max(22, (height * 0.028).rounded())) }

    /// The height left for the sky and the floor once the ring, its gap and the buttons are placed.
    static func leftover(size: CGSize, ringSide: CGFloat, ctaHeight: CGFloat = 0) -> CGFloat {
        max(0, size.height - DayRingLayout(boxWidth: ringSide).boxSize.height - gapBelowRing(height: size.height) - ctaBlock
            - max(0, ctaHeight - ctaAllowance))
    }

    /// The floor under the buttons, in whole points (a fractional one would make the layout wobble): the smallest of
    /// - `floorShare` of the leftover height (the sky keeps the rest, so it always outweighs the floor),
    /// - 10% of the window's height,
    /// - a ramp of 0.6 pt per point of height above `floorRampStart` (nothing on a phone or the Duo, so they keep the calm minimum),
    /// but at least `minFloor`, and never more than the leftover height. About 96 pt on the iPad mini and 130 pt on a 13" iPad.
    static func bottomFloor(size: CGSize, ringSide: CGFloat, ctaHeight: CGFloat = 0) -> CGFloat {
        let room = leftover(size: size, ringSide: ringSide, ctaHeight: ctaHeight)
        let grown = min(size.height * 0.10, room * floorShare, (size.height - floorRampStart) * 0.6)
        return min(room, max(minFloor, grown)).rounded(.down)
    }

    /// The open sky above the ring (approximately: see `typicalSafeVertical`): everything the floor does not take.
    static func topSky(size: CGSize, ringSide: CGFloat) -> CGFloat {
        leftover(size: size, ringSide: ringSide) - bottomFloor(size: size, ringSide: ringSide)
    }

    /// The tagline breaks in two balanced lines, "A calm plan for the / rest of the day.", as on the concept board.
    static func taglineWidth(ringSide: CGFloat) -> CGFloat { min(0.48 * ringSide, taglineMaxWidth) }
    /// The tagline's size grows a little with the ring, so its two lines stay balanced inside a 520 pt ring.
    static func taglineFontSize(ringSide: CGFloat) -> CGFloat { min(20, max(15, 0.045 * ringSide)) }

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
    /// The button stack's height, in whole points: it depends on the window's width and the text, never on the ring, so it cannot loop.
    @State private var ctaHeight: CGFloat = 0
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        // the scene is checked once a minute, so a screen left open across dusk or dawn turns with it (the sky and the water then
        // run their own calm Day ↔ Night change); in the background nothing is drawn
        // the window is measured by a GeometryReader, whose size is the window's alone: the content inside can never make it taller, so
        // a ring sized by the height cannot feed back into a taller "window" and grow
        GeometryReader { proxy in
            TimelineView(.periodic(from: .now, by: 60)) { tl in
                content(scene: SignInScene.current(date: tl.date, calendar: .current), window: proxy.size, safeInsets: proxy.safeAreaInsets)
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
        }
        .debugWindow()
    }

    private func content(scene: SignInScene, window: CGSize, safeInsets: EdgeInsets) -> some View {
        let full = CGSize(width: window.width, height: window.height + safeInsets.top + safeInsets.bottom)
        let side = SignInLayout.ringSide(size: full, ctaHeight: ctaHeight)
        let tint = scene.tintPalette
        return ZStack {
            AmbientBackdrop(state: scene.ambientState)
                .ignoresSafeArea()
                .accessibilityHidden(true)
            VStack(spacing: 0) {
                Spacer(minLength: SignInLayout.minSky)
                ringHero(scene: scene, side: side)
                // a tight, fixed gap under the water: the ring rests just above Sign in with Apple on every window
                Color.clear.frame(height: SignInLayout.gapBelowRing(height: full.height))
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
                // the buttons stay in the 420 pt column; only the ring above them grows past it on a large iPad
                .frame(maxWidth: SignInLayout.columnWidth(size: full))
                // the stack keeps its full height (a long notice, accessibility text sizes) and is measured at it: the ring, not the
                // buttons, gives way in a short window
                .fixedSize(horizontal: false, vertical: true)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { h in
                    let whole = h.rounded(.up)
                    if whole != ctaHeight { ctaHeight = whole }
                }
                // a calm floor under the buttons; the spacer above the ring takes the rest, as open sky
                Color.clear.frame(height: SignInLayout.bottomFloor(size: full, ringSide: side, ctaHeight: ctaHeight))
            }
            .frame(maxWidth: .infinity)
            .padding(.horizontal, SignInLayout.sideMargin)
            .padding(.vertical, SignInLayout.verticalPadding)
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
                Text("A calm plan for the rest of the day.")
                    .font(Theme.ui(SignInLayout.taglineFontSize(ringSide: side), relativeTo: SignInLayout.taglineTextStyle)).foregroundStyle(scene.tintPalette.dim)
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
