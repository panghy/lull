import AppIntents
import Foundation

/// Night mode: local only (the phone's backup alerts at night). It follows the iPhone's Sleep Focus through a Focus Filter
/// (`LullNightModeFilter`), and the parent can override it in Settings. The state lives in `UserDefaults`, so the filter can
/// set it while the app is closed and the next launch shows the right mode.
enum NightMode {
    enum Override: String, CaseIterable, Identifiable {
        case auto, on, off
        var id: String { rawValue }
        var title: String {
            switch self {
            case .auto: "Follow Sleep Focus"
            case .on: "Always on"
            case .off: "Always off"
            }
        }
    }

    nonisolated(unsafe) static var defaults: UserDefaults = .standard
    static let focusKey = "nightModeFocus"
    static let overrideKey = "nightModeOverride"
    /// The plain on/off switch of the build before the Focus Filter.
    static let legacyKey = "nightMode"
    /// Posted when the effective mode may have changed, so a running app can re-plan its backup alerts.
    static let didChange = Notification.Name("lull.nightModeDidChange")

    static var focusIsOn: Bool { defaults.bool(forKey: focusKey) }

    static var override: Override {
        get {
            if let raw = defaults.string(forKey: overrideKey), let o = Override(rawValue: raw) { return o }
            return defaults.bool(forKey: legacyKey) ? .on : .auto
        }
        set {
            defaults.set(newValue.rawValue, forKey: overrideKey)
            NotificationCenter.default.post(name: didChange, object: nil)
        }
    }

    /// The mode to use now: the parent's choice if there is one, else the Sleep Focus.
    static var isOn: Bool {
        switch override {
        case .on: true
        case .off: false
        case .auto: focusIsOn
        }
    }

    static func setFocus(_ on: Bool) {
        defaults.set(on, forKey: focusKey)
        NotificationCenter.default.post(name: didChange, object: nil)
    }

    /// The system's own answer: whether a Focus with this app's filter is on now. Nil when it cannot say.
    static let defaultSystemFilter: () async throws -> Bool? = { try await LullNightModeFilter.current.nightMode }
    static var systemFilter: () async throws -> Bool? = defaultSystemFilter

    /// Reads the system's answer and stores it, so a call of the filter that was missed (the app was not running) is
    /// corrected the next time the app opens. Announces a change only when there is one.
    static func syncFromSystem() async {
        guard let answer = try? await systemFilter() else { return }
        if answer != focusIsOn { setFocus(answer) }
    }
}

/// What Settings shows for "Now": follows `NightMode.didChange`, so it is right while the screen is open.
@Observable final class NightModeState {
    private(set) var isOn = NightMode.isOn
    @ObservationIgnored private var token: NSObjectProtocol?
    init() {
        token = NotificationCenter.default.addObserver(forName: NightMode.didChange, object: nil, queue: nil) { [weak self] _ in
            MainActor.assumeIsolated { self?.isOn = NightMode.isOn }
        }
    }
    isolated deinit { if let token { NotificationCenter.default.removeObserver(token) } }
}

/// The Focus Filter: Settings > Focus > Sleep > Focus Filters > Lull. When the Focus turns on, the system runs it with the
/// parent's setting (night mode on); when the Focus ends it runs it again with the default (off).
/// (The target isolates types to the main actor by default. `nonisolated` on this struct does not compile: the compiler refuses it
/// on the stored property that `@Parameter` creates. `perform()` is `@MainActor` and everything else here is plain values.)
struct LullNightModeFilter: SetFocusFilterIntent {
    static let title: LocalizedStringResource = "Lull night mode"
    static let description: IntentDescription? = IntentDescription("Switch Lull to night mode while this Focus is on.")

    @Parameter(title: "Night mode", default: false)
    var nightMode: Bool

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "Lull night mode", subtitle: nightMode ? "On while this Focus is on" : "Off")
    }

    @MainActor func perform() async throws -> some IntentResult {
        NightMode.setFocus(nightMode)
        return .result()
    }
}
