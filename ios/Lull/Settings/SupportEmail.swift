import Darwin
import Foundation
import Observation
import UIKit

/// Pure non-PII diagnostic builder for `Settings → About → Email Support` and `Version` (LUL-179).
///
/// Strictly limited to technical app/OS/hardware/watch state: never reads user-assigned device names,
/// baby profiles or logs, caregiver names/emails, account or family identifiers, tokens, or chat text.
enum SupportEmailBuilder {
    static let recipient = "hello@lull.family"
    static let mailUnavailableNotice = "Couldn't open Mail. We copied hello@lull.family and your app info, so you can paste them into any email app."

    struct Info: Equatable, Sendable {
        let shortVersion: String
        let build: String?
        let osName: String
        let osVersion: String
        let deviceModel: String
        let watchState: String
    }

    /// Reads `(CFBundleShortVersionString, CFBundleVersion)` from `bundle`, normalizing blank values.
    static func bundleVersion(from bundle: Bundle = .main) -> (shortVersion: String, build: String?) {
        let rawShort = (bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let rawBuild = (bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let shortVersion = rawShort.flatMap { $0.isEmpty ? nil : $0 } ?? "0"
        let build = rawBuild.flatMap { $0.isEmpty ? nil : $0 }
        return (shortVersion, build)
    }

    /// Display string for the `Version` row and diagnostic `App:` line: `<shortVersion> (<build>)`,
    /// or `<shortVersion>` when the build number is absent or blank.
    static func versionDisplay(shortVersion: String, build: String?) -> String {
        let trimmedVersion = shortVersion.trimmingCharacters(in: .whitespacesAndNewlines)
        let version = trimmedVersion.isEmpty ? "0" : trimmedVersion
        let trimmedBuild = build?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmedBuild.isEmpty ? version : "\(version) (\(trimmedBuild))"
    }

    /// P&D-locked VoiceOver label for the `Version` row: `"Version <shortVersion>, build <build>"`
    /// (or `"Version <shortVersion>"` when the build number is absent or blank).
    static func versionAccessibilityLabel(shortVersion: String, build: String?) -> String {
        let trimmedVersion = shortVersion.trimmingCharacters(in: .whitespacesAndNewlines)
        let version = trimmedVersion.isEmpty ? "0" : trimmedVersion
        let trimmedBuild = build?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmedBuild.isEmpty ? "Version \(version)" : "Version \(version), build \(trimmedBuild)"
    }

    /// Hardware machine identifier from POSIX `utsname().machine` (e.g. `iPhone17,1`, `iPad14,2`).
    static func hardwareMachineIdentifier() -> String {
        var systemInfo = utsname()
        uname(&systemInfo)
        let machine = systemInfo.machine
        let raw = withUnsafePointer(to: machine) { ptr in
            ptr.withMemoryRebound(to: CChar.self, capacity: MemoryLayout.size(ofValue: machine)) {
                String(cString: $0)
            }
        }
        return sanitizeMachineIdentifier(raw)
    }

    static func sanitizeMachineIdentifier(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "unknown" : trimmed
    }

    /// Captures the live non-PII technical environment for a support email.
    @MainActor
    static func currentInfo(
        bundle: Bundle = .main,
        osName: String? = nil,
        osVersion: String? = nil,
        deviceModel: String = hardwareMachineIdentifier(),
        watchState: String
    ) -> Info {
        let version = bundleVersion(from: bundle)
        return Info(
            shortVersion: version.shortVersion,
            build: version.build,
            osName: osName ?? UIDevice.current.systemName,
            osVersion: osVersion ?? UIDevice.current.systemVersion,
            deviceModel: sanitizeMachineIdentifier(deviceModel),
            watchState: watchState
        )
    }

    static func subject(shortVersion: String) -> String {
        let trimmed = shortVersion.trimmingCharacters(in: .whitespacesAndNewlines)
        let version = trimmed.isEmpty ? "0" : trimmed
        return "Lull Support (v\(version))"
    }

    static func diagnosticBlock(for info: Info) -> String {
        let app = versionDisplay(shortVersion: info.shortVersion, build: info.build)
        let os = "\(info.osName) \(info.osVersion)".trimmingCharacters(in: .whitespacesAndNewlines)
        return [
            "App: \(app)",
            "OS: \(os)",
            "Device: \(info.deviceModel)",
            "Watch: \(info.watchState)",
        ].joined(separator: "\n")
    }

    static func body(for info: Info) -> String {
        """
        Hi Lull team,

        [Tell us what happened or how we can help]

        ---
        \(diagnosticBlock(for: info))
        """
    }

    /// Plain-text clipboard fallback copied when the system cannot open a `mailto:` handler.
    static func clipboardFallback(for info: Info) -> String {
        """
        \(recipient)

        \(subject(shortVersion: info.shortVersion))

        \(diagnosticBlock(for: info))
        """
    }

    private static let mailtoQueryValueAllowed: CharacterSet = {
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "&=+?#")
        return allowed
    }()

    static func mailtoURL(for info: Info) -> URL? {
        guard
            let encodedSubject = subject(shortVersion: info.shortVersion)
                .addingPercentEncoding(withAllowedCharacters: mailtoQueryValueAllowed),
            let encodedBody = body(for: info)
                .addingPercentEncoding(withAllowedCharacters: mailtoQueryValueAllowed)
        else { return nil }
        var components = URLComponents()
        components.scheme = "mailto"
        components.path = recipient
        components.percentEncodedQuery = "subject=\(encodedSubject)&body=\(encodedBody)"
        return components.url
    }
}

/// Manages transient UI state for `Settings → About` (`Email Support` fallback notice and `Version` copy confirmation).
@MainActor @Observable
final class AboutSupportModel {
    static let mailNoticeDuration: Duration = .seconds(6)
    static let versionCopiedDuration: Duration = .seconds(2)

    private(set) var mailUnavailableNotice: String?
    private(set) var versionCopied = false

    let shortVersion: String
    let build: String?
    @ObservationIgnored private let copyToClipboard: (String) -> Void
    @ObservationIgnored private let sleep: @Sendable (Duration) async -> Void
    @ObservationIgnored private var mailNoticeTask: Task<Void, Never>?
    @ObservationIgnored private var versionCopiedTask: Task<Void, Never>?

    init(
        shortVersion: String,
        build: String?,
        copyToClipboard: @escaping (String) -> Void = { UIPasteboard.general.string = $0 },
        sleep: @escaping @Sendable (Duration) async -> Void = { try? await Task.sleep(for: $0) }
    ) {
        self.shortVersion = shortVersion
        self.build = build
        self.copyToClipboard = copyToClipboard
        self.sleep = sleep
    }

    convenience init(
        bundle: Bundle = .main,
        copyToClipboard: @escaping (String) -> Void = { UIPasteboard.general.string = $0 },
        sleep: @escaping @Sendable (Duration) async -> Void = { try? await Task.sleep(for: $0) }
    ) {
        let v = SupportEmailBuilder.bundleVersion(from: bundle)
        self.init(shortVersion: v.shortVersion, build: v.build, copyToClipboard: copyToClipboard, sleep: sleep)
    }

    var versionDisplay: String {
        SupportEmailBuilder.versionDisplay(shortVersion: shortVersion, build: build)
    }

    var versionAccessibilityLabel: String {
        SupportEmailBuilder.versionAccessibilityLabel(shortVersion: shortVersion, build: build)
    }

    func handleMailOpenResult(accepted: Bool, info: SupportEmailBuilder.Info, autoDismiss: Bool = true) {
        mailNoticeTask?.cancel()
        mailNoticeTask = nil
        if accepted {
            mailUnavailableNotice = nil
            return
        }
        copyToClipboard(SupportEmailBuilder.clipboardFallback(for: info))
        mailUnavailableNotice = SupportEmailBuilder.mailUnavailableNotice
        guard autoDismiss else { return }
        mailNoticeTask = Task { [weak self, sleep] in
            await sleep(Self.mailNoticeDuration)
            guard !Task.isCancelled else { return }
            self?.mailUnavailableNotice = nil
        }
    }

    func copyVersion(autoDismiss: Bool = true) {
        versionCopiedTask?.cancel()
        versionCopiedTask = nil
        copyToClipboard(versionDisplay)
        versionCopied = true
        guard autoDismiss else { return }
        versionCopiedTask = Task { [weak self, sleep] in
            await sleep(Self.versionCopiedDuration)
            guard !Task.isCancelled else { return }
            self?.versionCopied = false
        }
    }

    func dismissTransientNotices() {
        mailNoticeTask?.cancel()
        mailNoticeTask = nil
        mailUnavailableNotice = nil
        versionCopiedTask?.cancel()
        versionCopiedTask = nil
        versionCopied = false
    }

    /// Waits for pending auto-dismiss tasks (tests).
    func settleTasks() async {
        await mailNoticeTask?.value
        await versionCopiedTask?.value
    }
}
