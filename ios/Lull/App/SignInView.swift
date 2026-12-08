import SwiftUI
import AuthenticationServices

/// The sign-in gate. Onboarding (baby, key, first plan) is a separate piece of work.
struct SignInView: View {
    let env: AppEnvironment
    @State private var error: String?
    /// The raw nonce of the sign-in in progress. Apple only ever sees its hash.
    @State private var rawNonce: String?

    var body: some View {
        ZStack {
            Backdrop()
            VStack(spacing: 24) {
                Spacer()
                Text("Lull").font(Theme.display(64, weight: .semibold)).foregroundStyle(Theme.text)
                Text("A calm plan for the rest of his day.").font(Theme.ui(17)).foregroundStyle(Theme.textDim)
                Spacer()
                SignInWithAppleButton(.signIn) { req in rawNonce = AppleSignIn.configure(req) } onCompletion: { result in
                    Task { await handle(result) }
                }
                .signInWithAppleButtonStyle(.white).frame(height: 56).clipShape(RoundedRectangle(cornerRadius: 16))
                .accessibilityIdentifier("signInWithApple")
                if let notice = env.store.expiryNotice, error == nil {
                    Text(notice).font(Theme.ui(14)).foregroundStyle(Theme.textDim).multilineTextAlignment(.center)
                        .accessibilityIdentifier("expiryNotice")
                }
                if let error { Text(error).font(Theme.ui(14)).foregroundStyle(Theme.coral) }
            }
            .padding(28)
        }
    }

    private func handle(_ result: Result<ASAuthorization, Error>) async {
        do {
            let auth = try result.get()
            guard let cred = auth.credential as? ASAuthorizationAppleIDCredential,
                  let tokenData = cred.identityToken, let token = String(data: tokenData, encoding: .utf8) else { return }
            let s = try await env.api.signIn(identityToken: token, nonce: rawNonce,
                                             authorizationCode: AppleSignIn.authorizationCode(from: cred.authorizationCode),
                                             timeZone: TimeZone.current.identifier)
            env.session.token = s.token
            env.store.expiryNotice = nil
        } catch let e as ASAuthorizationError where e.code == .canceled {
        } catch { self.error = "Sign-in failed. Try again." }
    }
}
