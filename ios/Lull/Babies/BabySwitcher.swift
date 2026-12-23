import SwiftUI

/// Switching babies outside Settings: the state each baby is in, and "Now showing Mia" with Undo.
enum BabySwitcher {
    /// "Asleep · 46 min", "Awake · 42 min" (stirring is asleep), or the state alone when the start is not known. Nil for a baby
    /// this phone has never pulled.
    static func stateText(_ h: HomeModel?, now: Date) -> String? {
        guard let h else { return nil }
        guard let value = h.centerValue(now: now) else { return h.title }
        return "\(h.title) · \(value)"
    }

    struct Toast: Equatable {
        var from: String
        var to: String
        var text: String
        var at: Date
        static let seconds: TimeInterval = 5
        func visible(at now: Date) -> Bool { now.timeIntervalSince(at) < Self.seconds }
        func undo(_ store: AppStore) { store.switchBaby(to: from) }
    }

    /// Shows baby `id` and returns the toast that says so, or nil when it is already on screen.
    @discardableResult
    static func switchTo(_ id: String, store: AppStore) -> Toast? {
        let id = id.lowercased()
        guard let from = store.currentBabyID, from != id, let b = store.babies.first(where: { $0.id == id }) else { return nil }
        store.switchBaby(to: id)
        return Toast(from: from, to: id, text: toastText(to: b.name), at: store.now)
    }

    static func toastText(to name: String?) -> String { "Now showing \(BabyLook.name(name) ?? "your other baby")" }
}

/// Home's name chip, top left: the baby's initial and name with a ▾. It opens the switcher.
///
/// LUL-98, at large text: the chip's text stops growing at accessibility1 (`.dynamicTypeSize(...DynamicTypeSize.accessibility1)`), so
/// from there up it is the size it is at AX1, never taller. The avatar and the name never overlap: the avatar keeps its size and the
/// name takes what is left of the row. The name is one line and truncates at its tail ("Maximilia…"); VoiceOver still reads it whole,
/// and a long press shows it whole and large (the Large Content Viewer).
struct BabyChip: View {
    @Bindable var store: AppStore
    var onSwitch: (BabySwitcher.Toast) -> Void
    var openSettings: () -> Void
    /// The name its probes report under (LUL-98: History's chip is "historyChip", as Home's stays alive behind the other tabs).
    var probe = "babyChip"
    /// LUL-141: in narrow iPad sidebars (History), allow the baby name to wrap up to 2 lines at AX sizes before truncating.
    var allowsAccessibilityWrap = false
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var open = false

    static func nameLineLimit(for size: DynamicTypeSize, allowsAccessibilityWrap: Bool) -> Int {
        allowsAccessibilityWrap && size.isAccessibilitySize ? 2 : 1
    }

    var body: some View {
        if let b = store.babies.first(where: { $0.id == store.currentBabyID }) {
            let lineLimit = Self.nameLineLimit(for: dynamicTypeSize, allowsAccessibilityWrap: allowsAccessibilityWrap)
            Button { open = true } label: {
                HStack(spacing: 6) {
                    // the initial shrinks to stay inside its circle (BabyAvatar's own rule, LUL-98)
                    BabyAvatar(baby: b, babies: store.babies, size: 24, probe: "\(probe).initial")
                        .fixedSize()
                        .layoutProbe("\(probe).avatar")   // LUL-98: LullTests' layout harness (debug only)
                    // one line by default (up to 2 lines in the iPad History sidebar at AX sizes), cut at its tail
                    Text(BabyLook.label(b.name)).font(Theme.ui(15, weight: .semibold)).foregroundStyle(Theme.text)
                        .lineLimit(lineLimit).truncationMode(.tail)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: lineLimit > 1)
                        .layoutProbe("\(probe).name")
                    Image(systemName: "chevron.down").font(.system(size: 11, weight: .bold)).foregroundStyle(Theme.textDim)
                        .fixedSize()
                }
                .padding(.leading, 4).padding(.trailing, 10)
                .padding(.vertical, lineLimit > 1 ? 6 : 0)
                .frame(minHeight: 32)
                .dynamicTypeSize(...DynamicTypeSize.accessibility1)   // LUL-98: the chip stops growing at AX1
                .background {
                    if lineLimit > 1 {
                        RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Theme.card.opacity(0.85))
                    } else {
                        Capsule().fill(Theme.card.opacity(0.85))
                    }
                }
                .overlay {
                    if lineLimit > 1 {
                        RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(Theme.line)
                    } else {
                        Capsule().stroke(Theme.line)
                    }
                }
                .frame(minHeight: 44).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(BabyLook.label(b.name)).accessibilityHint("Switch baby").accessibilityIdentifier("babyChip")
            // LUL-98: the name stops growing at AX1 and truncates; a long press shows it whole and large
            .accessibilityShowsLargeContentViewer { Text(BabyLook.label(b.name)) }
            .layoutProbe(probe)   // LUL-84: LullTests' layout harness (debug only)
            .popover(isPresented: $open, arrowEdge: .top) {
                BabyMenu(store: store, onPick: { id in
                    open = false
                    if let t = BabySwitcher.switchTo(id, store: store) { onSwitch(t) }
                }, onManage: { open = false; openSettings() })
                .presentationCompactAdaptation(.popover)
            }
        }
    }
}

/// The switcher: each baby with its state (asleep or awake, and how long), a check on the one shown, and Manage babies.
struct BabyMenu: View {
    @Bindable var store: AppStore
    var onPick: (String) -> Void
    var onManage: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            ForEach(store.babies) { b in
                Button { onPick(b.id) } label: { row(b) }
                    .buttonStyle(.plain).accessibilityIdentifier("switchTo.\(b.name ?? "")")
                Divider().overlay(Theme.line)
            }
            Button(action: onManage) {
                Label("Manage babies", systemImage: "gearshape").font(Theme.ui(15, weight: .medium)).foregroundStyle(Theme.accent)
                    .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading).padding(.horizontal, 16).contentShape(Rectangle())
            }
            .buttonStyle(.plain).accessibilityIdentifier("manageBabies")
        }
        .frame(width: 290)
        .background(Theme.card)
        // the other babies' states come from their caches: pull them when the menu opens
        .task { for b in store.babies where b.id != store.currentBabyID { await store.pullOther(b.id) } }
    }

    private func row(_ b: BabyDTO) -> some View {
        let h = store.homeModel(forBaby: b.id)
        let state = BabySwitcher.stateText(h, now: store.now)
        return HStack(spacing: 12) {
            BabyAvatar(baby: b, babies: store.babies, size: 36, probe: "babyMenu.initial.\(b.id)")
                .layoutProbe("babyMenu.avatar.\(b.id)")   // LUL-98: LullTests' layout harness (debug only)
            VStack(alignment: .leading, spacing: 2) {
                Text(BabyLook.label(b.name)).font(Theme.ui(16, weight: .medium)).foregroundStyle(Theme.text)
                if let state {
                    HStack(spacing: 5) {
                        Circle().fill(h?.phase == .awake ? Theme.sun : Theme.lavender).frame(width: 6, height: 6)
                        Text(state).font(Theme.ui(13)).foregroundStyle(Theme.textDim)
                    }
                }
            }
            Spacer(minLength: 8)
            if b.id == store.currentBabyID {
                Image(systemName: "checkmark").font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.accent)
            }
        }
        .padding(.horizontal, 16).frame(minHeight: 58).contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(b.id == store.currentBabyID ? .isSelected : [])
    }
}

/// "Now showing Mia · Undo", for 5 seconds after a switch.
struct BabyToastView: View {
    let toast: BabySwitcher.Toast
    @Bindable var store: AppStore
    var onUndo: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        // the same capsule as Home's header (UndoCapsule)
        UndoCapsule(text: toast.text, textID: "babyToast", undoID: "babyToastUndo", mark: {
            if let b = store.babies.first(where: { $0.id == toast.to }) { BabyAvatar(baby: b, babies: store.babies, size: 24) }
        }, onUndo: onUndo)
        .transition(.undoCapsule(reduceMotion: reduceMotion))
    }
}

/// Manage babies, from a switcher outside Home: the Babies section of Settings. Set by the root for its pages.
private struct OpenBabySettingsKey: EnvironmentKey { static let defaultValue: () -> Void = {} }
extension EnvironmentValues {
    var openBabySettings: () -> Void {
        get { self[OpenBabySettingsKey.self] }
        set { self[OpenBabySettingsKey.self] = newValue }
    }
}

/// "Now showing Mia" with Undo for 5 seconds, for a page that is not Home (Chat, History).
struct BabyToastSlot: View {
    @Binding var toast: BabySwitcher.Toast?
    @Bindable var store: AppStore
    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            if let t = toast, t.visible(at: store.now) {
                BabyToastView(toast: t, store: store) { t.undo(store); withAnimation { toast = nil } }
                    .padding(.horizontal, 16)
            }
        }
    }
}

/// LUL-98: the baby chip in a navigation bar (History's), beside the inline title. Its ideal width up to `max`, and that width offered
/// to the chip, so a long name truncates at its tail as on Home. `.fixedSize()` gave the bar the chip's ideal width whatever the name:
/// for a long name at AX1 on the SE (400 pt) the bar pushed the chip off the screen, folded it into an overflow button and dropped the
/// title. The bar's own offer is ignored, as it was: it would squeeze the name away.
struct BabyChipBarWidth: Layout {
    let max: CGFloat

    /// The widest a bar chip can be on a `paneWidth`-wide page and stay clear of an inline title of about 70 pt, centred, at AX1 (the
    /// bar's own 16 pt margin and an 8 pt gap): 123 pt on the SE, enough for "Theo" (110). Never under 88 pt (the avatar, a few
    /// letters and the ▾), as before the page is measured.
    static func max(paneWidth: CGFloat) -> CGFloat { Swift.max(88, paneWidth / 2 - 64) }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let chip = subviews.first else { return .zero }
        let w = Swift.min(chip.sizeThatFits(.unspecified).width, max)
        return chip.sizeThatFits(ProposedViewSize(width: w, height: nil))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let chip = subviews.first else { return }
        let w = Swift.min(chip.sizeThatFits(.unspecified).width, max)
        chip.place(at: bounds.origin, anchor: .topLeading, proposal: ProposedViewSize(width: w, height: bounds.height))
    }
}
