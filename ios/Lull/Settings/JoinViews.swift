import SwiftUI
import AVFoundation
import AuthenticationServices

/// The sheet that joins a family: the camera (or a pasted link), the invite's confirmation, the leave question and the name.
struct JoinSheet: View {
    @Bindable var join: JoinModel
    let env: AppEnvironment
    @State private var name = ""
    @State private var pasted = ""
    @State private var rawNonce: String?
    @State private var signInError: String?
    @FocusState private var nameFocused: Bool

    var body: some View {
        NavigationStack {
            ZStack {
                Backdrop()
                content.padding(.horizontal, 24).frame(maxWidth: 560)
            }
            .navigationTitle(title).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if !isNaming { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { join.finish() }.accessibilityIdentifier("closeJoin") } }
            }
        }
        .interactiveDismissDisabled(isNaming)
    }

    private var isNaming: Bool { if case .naming = join.phase { true } else { false } }
    private var title: String {
        switch join.phase {
        case .scanning, .loading, .failed: "Join a family"
        case .preview, .confirmLeave, .accepting: "Join a family"
        case .naming: "Your name"
        }
    }

    @ViewBuilder private var content: some View {
        switch join.phase {
        case .scanning: scanning
        case .loading, .accepting: ProgressView().controlSize(.large).accessibilityIdentifier("joinBusy")
        case .preview(let p): confirmation(p)
        case .confirmLeave(let willDelete): leaveQuestion(willDelete)
        case .naming(let me): naming(me)
        case .failed(let f): failure(f)
        }
    }

    // MARK: Scanning

    private var scanning: some View {
        VStack(spacing: 16) {
            Text("Point the camera at the QR code on the other phone.").font(Theme.ui(16)).foregroundStyle(Theme.text).multilineTextAlignment(.center)
            QRScannerView { code in Task { await join.handleScan(code) } }
                .frame(maxWidth: 340).aspectRatio(1, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).stroke(Theme.accent.opacity(0.6), lineWidth: 2))
                .accessibilityLabel("Camera for the invite QR code").accessibilityIdentifier("joinScanner")
            VStack(spacing: 8) {
                Text("Or paste the invite link").font(Theme.ui(13)).foregroundStyle(Theme.textDim)
                HStack {
                    TextField("https://lull.family/join/…", text: $pasted).textInputAutocapitalization(.never).autocorrectionDisabled()
                        .keyboardType(.URL).submitLabel(.go).onSubmit { Task { await join.handleScan(pasted) } }
                        .accessibilityIdentifier("joinLinkField")
                    Button("Go") { Task { await join.handleScan(pasted) } }.disabled(pasted.isEmpty).accessibilityIdentifier("joinLinkGo")
                }
                .padding(12).background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Theme.card))
                if let e = join.scanError { Text(e).font(Theme.ui(14)).foregroundStyle(Theme.coral).accessibilityIdentifier("joinScanError") }
            }
            Spacer(minLength: 0)
        }
        .padding(.top, 16)
    }

    // MARK: The invite

    private func confirmation(_ p: InvitePreviewDTO) -> some View {
        VStack(spacing: 18) {
            Spacer(minLength: 0)
            MemberAvatar(name: p.inviterName, seed: p.inviterName ?? "").scaleEffect(1.6).frame(height: 60)
            Text(headline(p)).font(Theme.display(26, weight: .semibold)).foregroundStyle(Theme.text).multilineTextAlignment(.center)
                .accessibilityIdentifier("joinHeadline")
            if !p.babyNames.isEmpty {
                VStack(spacing: 8) {
                    Text("You will see and log for").font(Theme.ui(14)).foregroundStyle(Theme.textDim)
                    FlowChips(names: p.babyNames)
                }.accessibilityElement(children: .combine).accessibilityIdentifier("joinBabies")
            }
            if join.needsSignIn {
                SignInWithAppleButton(.continue) { req in rawNonce = AppleSignIn.configure(req) } onCompletion: { r in Task { await signIn(r) } }
                    .signInWithAppleButtonStyle(.white).frame(height: 54).clipShape(RoundedRectangle(cornerRadius: 16)).accessibilityIdentifier("joinSignInWithApple")
                if env.isMock {
                    Button("Continue without Apple (mock server)") { Task { await signIn(token: "mock") } }
                        .font(Theme.ui(15)).foregroundStyle(Theme.textDim).accessibilityIdentifier("joinMockSignIn")
                }
                if let signInError { Text(signInError).font(Theme.ui(14)).foregroundStyle(Theme.coral) }
            } else {
                Button { Task { await join.accept() } } label: { Text("Join") }
                    .buttonStyle(BigButtonStyle(tint: Theme.accent, height: 50)).accessibilityIdentifier("joinConfirm")
            }
            Spacer(minLength: 0)
        }
    }

    private func headline(_ p: InvitePreviewDTO) -> String {
        guard let n = p.inviterName, !n.isEmpty else { return "Join this family on Lull" }
        return "\(n) invited you to join their family"
    }

    private func leaveQuestion(_ willDelete: Bool) -> some View {
        VStack(spacing: 16) {
            Spacer(minLength: 0)
            Image(systemName: "exclamationmark.triangle").font(.system(size: 34)).foregroundStyle(Theme.sunset)
            Text("Leave your own family?").font(Theme.display(24, weight: .semibold)).foregroundStyle(Theme.text).accessibilityIdentifier("joinLeaveTitle")
            Text(willDelete ? "You are the only one in it. Joining deletes your babies, plans, logs and chats for good."
                            : "Joining takes you out of it. The others keep their babies, plans, logs and chats.")
                .font(Theme.ui(15)).foregroundStyle(Theme.textDim).multilineTextAlignment(.center).accessibilityIdentifier("joinLeaveBody")
            if env.billing.isPayer {
                Text(BillingCopy.payerExitWarning)
                    .font(Theme.ui(13)).foregroundStyle(Theme.sand).multilineTextAlignment(.center)
                    .padding(12).background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.card))
                    .accessibilityIdentifier("joinPayerWarning")
            }
            Button(role: .destructive) { Task { await join.accept(leaveAndDelete: true) } } label: {
                Text(willDelete ? "Delete and join" : "Leave and join").font(Theme.ui(17, weight: .semibold)).foregroundStyle(Theme.coral)
                    .frame(maxWidth: .infinity, minHeight: 48).glassButton(.plain, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            }.buttonStyle(.plain).accessibilityIdentifier("joinLeaveConfirm")
            Button("Stay in my family") { join.finish() }.accessibilityIdentifier("joinStay")
            Spacer(minLength: 0)
        }
    }

    // MARK: The name

    private func naming(_ me: MemberDTO) -> some View {
        VStack(spacing: 16) {
            Spacer(minLength: 0)
            Text("You joined").font(Theme.ui(14)).foregroundStyle(Theme.textDim)
            Text("What should the family call you?").font(Theme.display(24, weight: .semibold)).foregroundStyle(Theme.text).multilineTextAlignment(.center)
            Text("Shown to the rest of the family next to what you log.").font(Theme.ui(14)).foregroundStyle(Theme.textDim)
            if join.duplicateSubscriptionWarning {
                VStack(spacing: 8) {
                    Text(BillingCopy.duplicateSubscriptionWarning)
                        .font(Theme.ui(13)).foregroundStyle(Theme.sand).multilineTextAlignment(.center)
                    Link("Manage Apple Subscriptions", destination: BillingCopy.manageSubscriptionsURL)
                        .font(Theme.ui(13, weight: .semibold)).foregroundStyle(Theme.lavender)
                }
                .padding(12)
                .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Theme.card))
                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Theme.sand.opacity(0.45)))
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("joinDuplicateSubscriptionWarning")
            }
            TextField("Your name", text: $name).focused($nameFocused).textContentType(.givenName).submitLabel(.done)
                .onSubmit { Task { _ = await join.saveName(name) } }
                .padding(14).background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Theme.card))
                .accessibilityIdentifier("joinNameField")
            Button { Task { _ = await join.saveName(name) } } label: { Text("Continue") }
                .buttonStyle(BigButtonStyle(tint: Theme.accent, height: 50)).disabled(name.trimmingCharacters(in: .whitespaces).isEmpty).accessibilityIdentifier("joinNameContinue")
            Button("Not now") { join.finish() }.foregroundStyle(Theme.textDim).accessibilityIdentifier("joinNameSkip")
            Spacer(minLength: 0)
        }
        .onAppear { name = me.displayName ?? "" }
    }

    /// A plain glass pill, as the app's other secondary buttons.
    private func joinPill(_ title: String) -> some View {
        Text(title).font(Theme.ui(16, weight: .semibold)).foregroundStyle(Theme.text).padding(.horizontal, 20).frame(minHeight: 48)
            .glassButton(.plain, in: Capsule())
    }

    private func failure(_ f: JoinModel.Failure) -> some View {
        VStack(spacing: 16) {
            Spacer(minLength: 0)
            Image(systemName: "link.badge.plus").font(.system(size: 34)).foregroundStyle(Theme.textDim)
            Text(f.message).font(Theme.ui(17)).foregroundStyle(Theme.text).multilineTextAlignment(.center).accessibilityIdentifier("joinError")
            if f.canRetry { Button { Task { await join.retry() } } label: { joinPill("Try again") }.buttonStyle(.plain).accessibilityIdentifier("joinRetry") }
            else { Button { join.start() } label: { joinPill("Scan another code") }.buttonStyle(.plain).accessibilityIdentifier("joinScanAgain") }
            Spacer(minLength: 0)
        }
    }

    private func signIn(_ r: Result<ASAuthorization, Error>) async {
        guard let auth = try? r.get(), let cred = auth.credential as? ASAuthorizationAppleIDCredential,
              let data = cred.identityToken, let token = String(data: data, encoding: .utf8) else { return }
        await signIn(token: token, code: AppleSignIn.authorizationCode(from: cred.authorizationCode))
    }

    private func signIn(token: String, code: String? = nil) async {
        signInError = nil
        do {
            try await env.signIn(identityToken: token, nonce: rawNonce, authorizationCode: code, joining: true)
            join.signedInToJoin()
            await join.accept()
        } catch { signInError = "Sign-in failed. Try again." }
    }
}

/// The babies as chips.
struct FlowChips: View {
    let names: [String]
    var body: some View {
        HStack(spacing: 8) {
            ForEach(names, id: \.self) { n in
                Text(n).font(Theme.ui(15, weight: .medium)).foregroundStyle(Theme.text).padding(.horizontal, 14).padding(.vertical, 8)
                    .background(Capsule().fill(Theme.cardHi))
            }
        }
    }
}

/// The camera as a QR reader. Without a camera or without permission it says so; the pasted link still works.
struct QRScannerView: UIViewControllerRepresentable {
    var onCode: (String) -> Void
    func makeUIViewController(context: Context) -> ScannerController { let c = ScannerController(); c.onCode = onCode; return c }
    func updateUIViewController(_ c: ScannerController, context: Context) { c.onCode = onCode }
}

final class ScannerController: UIViewController, AVCaptureMetadataOutputObjectsDelegate {
    var onCode: (String) -> Void = { _ in }
    private let session = AVCaptureSession()
    private var preview: AVCaptureVideoPreviewLayer?
    private let note = UILabel()
    private var last: String?

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = UIColor(white: 0.08, alpha: 1)
        note.textColor = UIColor(white: 0.8, alpha: 1); note.font = .systemFont(ofSize: 14); note.numberOfLines = 0; note.textAlignment = .center
        note.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(note)
        NSLayoutConstraint.activate([note.centerYAnchor.constraint(equalTo: view.centerYAnchor), note.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 20),
                                     note.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -20)])
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: configure()
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { ok in DispatchQueue.main.async { ok ? self.configure() : self.say("Camera access is off. Allow it in Settings, or paste the link below.") } }
        default: say("Camera access is off. Allow it in Settings, or paste the link below.")
        }
    }

    private func say(_ s: String) { note.text = s }

    private func configure() {
        guard let device = AVCaptureDevice.default(for: .video), let input = try? AVCaptureDeviceInput(device: device), session.canAddInput(input) else {
            say("No camera here. Paste the link below."); return
        }
        session.addInput(input)
        let out = AVCaptureMetadataOutput()
        guard session.canAddOutput(out) else { say("No camera here. Paste the link below."); return }
        session.addOutput(out)
        out.setMetadataObjectsDelegate(self, queue: .main)
        out.metadataObjectTypes = [.qr]
        let layer = AVCaptureVideoPreviewLayer(session: session)
        layer.videoGravity = .resizeAspectFill; layer.frame = view.bounds
        view.layer.insertSublayer(layer, at: 0); preview = layer
        note.isHidden = true
        let s = session
        DispatchQueue.global(qos: .userInitiated).async { s.startRunning() }
    }

    override func viewDidLayoutSubviews() { super.viewDidLayoutSubviews(); preview?.frame = view.bounds }
    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        let s = session
        DispatchQueue.global(qos: .userInitiated).async { if s.isRunning { s.stopRunning() } }
    }

    func metadataOutput(_ output: AVCaptureMetadataOutput, didOutput objects: [AVMetadataObject], from connection: AVCaptureConnection) {
        guard let text = (objects.first as? AVMetadataMachineReadableCodeObject)?.stringValue, text != last else { return }
        last = text
        onCode(text)
        // The same code may be tried again after a moment (a wrong code, then the right one).
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in self?.last = nil }
    }
}
