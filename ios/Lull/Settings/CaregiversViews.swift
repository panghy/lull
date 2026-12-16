import SwiftUI
import CoreImage.CIFilterBuiltins

/// A QR code of a text, as a crisp black-on-white image (cameras read it in the dark off a white card).
enum QRCode {
    static func image(for text: String, size: CGFloat = 250) -> UIImage? {
        let f = CIFilter.qrCodeGenerator()
        f.message = Data(text.utf8); f.correctionLevel = "M"
        guard let out = f.outputImage, out.extent.width > 0 else { return nil }
        let scale = (size * UIScreen.main.scale / out.extent.width).rounded(.down)
        let scaled = out.transformed(by: CGAffineTransform(scaleX: max(1, scale), y: max(1, scale)))
        guard let cg = CIContext().createCGImage(scaled, from: scaled.extent) else { return nil }
        return UIImage(cgImage: cg, scale: UIScreen.main.scale, orientation: .up)
    }
}

/// A member's initial on a colour, like the babies' avatars.
struct MemberAvatar: View {
    let name: String?
    let seed: String
    var body: some View {
        let colours = [Theme.lavender, Color(red: 0.55, green: 0.85, blue: 0.75), Theme.sand, Theme.sunset]
        let c = colours[abs(seed.hashValue) % colours.count]
        Text((name?.first.map { String($0).uppercased() }) ?? "?").font(Theme.display(17, weight: .semibold)).foregroundStyle(Theme.bg)
            .frame(width: 36, height: 36).background(Circle().fill(c)).accessibilityHidden(true)
    }
}

/// Settings → Caregivers: you, the invite that is waiting, the members, Add a caregiver, and Leave.
struct CaregiversSection: View {
    @Bindable var family: FamilyModel
    var addCaregiver: () -> Void
    var leave: () -> Void
    @State private var removing: MemberDTO?

    var body: some View {
        Section {
            ForEach(family.rows) { r in row(r) }
            if let expiry = family.pendingExpiry, family.isOwner {
                HStack(spacing: 12) {
                    Image(systemName: "questionmark").font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.textDim)
                        .frame(width: 36, height: 36).background(Circle().fill(Theme.cardHi)).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Invite pending").font(Theme.ui(16, weight: .medium)).foregroundStyle(Theme.text)
                        Text(family.expiryText(expiry)).font(Theme.ui(13)).foregroundStyle(Theme.textDim).accessibilityIdentifier("pendingExpiry")
                    }
                    Spacer(minLength: 8)
                    Button("Cancel") { Task { await family.cancelPending() } }.foregroundStyle(Theme.coral).buttonStyle(.borderless)
                        .accessibilityIdentifier("cancelInvite")
                }
                .contentShape(Rectangle()).onTapGesture { addCaregiver() }
                .accessibilityElement(children: .contain).accessibilityIdentifier("pendingInvite")
            }
            if family.canAddCaregiver {
                Button(action: addCaregiver) {
                    HStack(spacing: 12) {
                        Image(systemName: "plus").font(.system(size: 15, weight: .semibold)).frame(width: 36, height: 36)
                            .overlay(Circle().stroke(Theme.accent.opacity(0.8), lineWidth: 1.5))
                        Text("Add a caregiver").font(Theme.ui(16, weight: .medium))
                    }.foregroundStyle(Theme.accent)
                }.accessibilityIdentifier("addCaregiver")
            }
            if family.isShared {
                Button(role: .destructive, action: leave) { Text("Leave this family").frame(maxWidth: .infinity) }.accessibilityIdentifier("leaveFamily")
            }
            if let e = family.errorMessage {
                Text(e).font(Theme.ui(13)).foregroundStyle(Theme.coral).accessibilityIdentifier("familyError")
            }
        } header: { SettingsGlass.header("Caregivers", id: "caregivers") } footer: {
            Text("Caregivers see and log for every baby in the family. Invites last 24 hours.").accessibilityIdentifier("caregiversFootnote")
        }
        .settingsCard()
        .confirmationDialog(removing.map { family.removeConfirmation(for: $0) } ?? "Remove this caregiver?",
                            isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), titleVisibility: .visible) {
            Button("Remove", role: .destructive) { if let m = removing { Task { await family.remove(m) } } }.accessibilityIdentifier("confirmRemoveMember")
        }
    }

    @ViewBuilder private func row(_ r: FamilyModel.Row) -> some View {
        HStack(spacing: 12) {
            MemberAvatar(name: r.member.displayName, seed: r.id)
            VStack(alignment: .leading, spacing: 2) {
                Text(r.title).font(Theme.ui(16, weight: .medium)).foregroundStyle(Theme.text)
                Text(r.isYou ? "Signed in with Apple" : (r.member.role == .owner ? "Owner" : "Caregiver")).font(Theme.ui(13)).foregroundStyle(Theme.textDim)
            }
            Spacer(minLength: 8)
            if r.canMakeOwner {
                Menu {
                    Button("Make owner") { Task { await family.makeOwner(r.member) } }.accessibilityIdentifier("makeOwner.\(r.id)")
                    Button("Remove", role: .destructive) { removing = r.member }.accessibilityIdentifier("removeMember.\(r.id)")
                } label: { Text("Manage").font(Theme.ui(15, weight: .medium)).foregroundStyle(Theme.accent) }
                    .accessibilityIdentifier("manageMember.\(r.id)")
            } else if r.canRemove {
                Button("Remove") { removing = r.member }.foregroundStyle(Theme.coral).buttonStyle(.borderless).accessibilityIdentifier("removeMember.\(r.id)")
            } else if r.member.role == .owner && !r.isYou {
                EmptyView()
            }
        }
        .accessibilityElement(children: .contain).accessibilityIdentifier("member.\(r.id)")
    }
}

/// "Add a caregiver": the invite as a QR code, when it expires, and a link to share.
struct AddCaregiverSheet: View {
    @Bindable var family: FamilyModel
    var familyBabies: [String]
    @Environment(\.dismiss) private var dismiss
    @State private var invite: InviteDTO?
    @State private var failed = false
    @State private var qrTracked = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    Text("Scan with the iPhone camera. They then sign in with Apple and join \(familyName) family.")
                        .font(Theme.ui(15)).foregroundStyle(Theme.text).multilineTextAlignment(.center).accessibilityIdentifier("addCaregiverIntro")
                    if let invite {
                        Group {
                            if let img = QRCode.image(for: invite.url.absoluteString) {
                                Image(uiImage: img).interpolation(.none).resizable().scaledToFit().frame(width: 250, height: 250)
                                    .padding(16).background(RoundedRectangle(cornerRadius: 22, style: .continuous).fill(.white))
                                    .accessibilityLabel("QR code for the invite").accessibilityIdentifier("caregiverQR")
                                    .onAppear {
                                        guard !qrTracked else { return }
                                        qrTracked = true
                                        Telemetry.shared.track(.qrInviteShared(method: .qrDisplayed))
                                    }
                            }
                        }
                        Label(family.expiryText(invite.expiresAt), systemImage: "timer").font(Theme.ui(15)).foregroundStyle(Theme.text)
                            .accessibilityIdentifier("caregiverExpiry")
                        ShareLink(item: invite.url, message: Text("Join our family on Lull")) {
                            Label("Share link", systemImage: "square.and.arrow.up").font(Theme.ui(16, weight: .semibold)).foregroundStyle(Theme.text)
                                .frame(maxWidth: .infinity, minHeight: 48).glassButton(.plain, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                        }
                        .buttonStyle(.plain).accessibilityIdentifier("shareInvite")
                        .simultaneousGesture(TapGesture().onEnded { Telemetry.shared.track(.qrInviteShared(method: .shareLink)) })
                        Text("Anyone with this code or link can join until it expires. It works once.")
                            .font(Theme.ui(13)).foregroundStyle(Theme.textDim).multilineTextAlignment(.center)
                    } else if failed {
                        Text(family.errorMessage ?? "Something went wrong. Try again.").font(Theme.ui(15)).foregroundStyle(Theme.coral).accessibilityIdentifier("addCaregiverError")
                        Button("Try again") { Task { await make() } }.accessibilityIdentifier("addCaregiverRetry")
                    } else {
                        ProgressView().padding(40)
                    }
                }
                .padding(.horizontal, 24).padding(.bottom, 24)
            }
            .background(Backdrop())
            .navigationTitle("Add a caregiver").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.accessibilityIdentifier("closeAddCaregiver") } }
        }
        .task { await make() }
        .presentationDetents([.large])
    }

    private var familyName: String {
        switch familyBabies.count {
        case 0: "the"
        default: FamilyModel.list(familyBabies) + "’s"
        }
    }

    private func make() async {
        failed = false
        invite = await family.invitationToShow()
        failed = invite == nil
    }
}

/// The quiet one-time banner on Home: "Sam joined · Can see and log for Theo and Mia".
struct FamilyNoticeBanner: View {
    let notice: FamilyModel.Notice
    let initial: String
    var dismiss: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Text(initial).font(Theme.display(16, weight: .semibold)).foregroundStyle(Theme.bg)
                .frame(width: 32, height: 32).background(Circle().fill(Color(red: 0.55, green: 0.85, blue: 0.75))).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(notice.title).font(Theme.ui(15, weight: .semibold)).foregroundStyle(Theme.text)
                Text(notice.detail).font(Theme.ui(13)).foregroundStyle(Theme.textDim)
            }
            Spacer(minLength: 8)
            Button(action: dismiss) { Image(systemName: "xmark").font(.system(size: 13, weight: .semibold)).frame(width: 44, height: 44) }
                .foregroundStyle(Theme.textDim).accessibilityLabel("Close").accessibilityIdentifier("closeJoinNotice")
        }
        .padding(.leading, 14).padding(.trailing, 2).padding(.vertical, 6)
        .glassEffect(.regular, in: .rect(cornerRadius: 20))
        .accessibilityElement(children: .contain).accessibilityIdentifier("joinNotice")
    }
}
