import Darwin
import Foundation
import UIKit
import XCTest
@testable import Lull

/// LUL-179: Settings → About (`Email Support` with non-PII diagnostic prefill + `Version` row with VoiceOver & tap-to-copy).
@MainActor final class Lul179SettingsAboutSupportTests: XCTestCase {
    private static let iosRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()

    private func makeBridge(transport: WatchTransport) -> PhoneWatchBridge {
        let defaults = UserDefaults(suiteName: "lull.test.lul179.\(UUID().uuidString)")!
        return PhoneWatchBridge(
            transport: transport,
            api: MockAPIClient(clock: { Date() }, seed: false),
            defaults: defaults,
            appBuild: "1.1.2 (1)",
            isSignedIn: { true },
            hints: {
                PhoneWatchBridge.Hints(
                    activeBabyId: nil,
                    lastMl: 120,
                    lastMilk: "formula",
                    lastLocation: "crib"
                )
            }
        )
    }

    // MARK: 1. mailto: URL, subject, and body formatting

    func testMailtoURLAndExactSubjectAndBodyFormat() throws {
        let info = SupportEmailBuilder.Info(
            shortVersion: "1.1.2",
            build: "2604151200",
            osName: "iOS",
            osVersion: "26.0",
            deviceModel: "iPhone17,1",
            watchState: "installed"
        )

        XCTAssertEqual(SupportEmailBuilder.recipient, "hello@lull.family")
        XCTAssertEqual(SupportEmailBuilder.subject(shortVersion: info.shortVersion), "Lull Support (v1.1.2)")

        let expectedBody = """
        Hi Lull team,

        [Tell us what happened or how we can help]

        ---
        App: 1.1.2 (2604151200)
        OS: iOS 26.0
        Device: iPhone17,1
        Watch: installed
        """
        XCTAssertEqual(SupportEmailBuilder.body(for: info), expectedBody)

        let url = try XCTUnwrap(SupportEmailBuilder.mailtoURL(for: info))
        XCTAssertEqual(url.scheme, "mailto")
        XCTAssertTrue(url.absoluteString.hasPrefix("mailto:hello@lull.family?"), url.absoluteString)
        XCTAssertFalse(url.absoluteString.contains(" "), "spaces must be percent-encoded")
        XCTAssertFalse(url.absoluteString.contains("\n"), "newlines must be percent-encoded")

        let components = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false))
        XCTAssertEqual(components.path, "hello@lull.family")
        let items = try XCTUnwrap(components.queryItems)
        let subjectItem = items.first { $0.name == "subject" }?.value
        let bodyItem = items.first { $0.name == "body" }?.value
        XCTAssertEqual(subjectItem, "Lull Support (v1.1.2)")
        XCTAssertEqual(bodyItem, expectedBody)
    }

    func testMailtoURLEncodesSpecialCharactersSafely() throws {
        let info = SupportEmailBuilder.Info(
            shortVersion: "1.1.2+rc1",
            build: "42&debug=1#top",
            osName: "iPadOS",
            osVersion: "26.1",
            deviceModel: "iPad14,2",
            watchState: "unavailable"
        )

        let url = try XCTUnwrap(SupportEmailBuilder.mailtoURL(for: info))
        let query = try XCTUnwrap(url.query)
        XCTAssertFalse(query.contains("+"), "plus sign must be percent-encoded so mail clients do not turn it into a space")

        let components = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false))
        let items = try XCTUnwrap(components.queryItems)
        XCTAssertEqual(items.count, 2, "reserved characters inside values must not split query items")
        XCTAssertEqual(items.first { $0.name == "subject" }?.value, "Lull Support (v1.1.2+rc1)")
        XCTAssertEqual(items.first { $0.name == "body" }?.value, SupportEmailBuilder.body(for: info))
    }

    // MARK: 2. POSIX utsname().machine hardware identifier (never UIDevice.current.name)

    func testHardwareMachineIdentifierUsesPosixUtsnameNotDeviceName() throws {
        var systemInfo = utsname()
        uname(&systemInfo)
        let rawMachine = systemInfo.machine
        let expected = withUnsafePointer(to: rawMachine) { ptr in
            ptr.withMemoryRebound(to: CChar.self, capacity: MemoryLayout.size(ofValue: rawMachine)) {
                String(cString: $0)
            }
        }.trimmingCharacters(in: .whitespacesAndNewlines)

        let machine = SupportEmailBuilder.hardwareMachineIdentifier()
        XCTAssertFalse(machine.isEmpty)
        XCTAssertEqual(machine, expected)
        XCTAssertNotEqual(machine, "Parent's iPhone")
        XCTAssertEqual(SupportEmailBuilder.sanitizeMachineIdentifier("  iPhone17,1\n"), "iPhone17,1")
        XCTAssertEqual(SupportEmailBuilder.sanitizeMachineIdentifier("   "), "unknown")

        // Static guardrail: SupportEmail.swift must use utsname and must never touch UIDevice.current.name.
        let sourceURL = Self.iosRoot.appendingPathComponent("Lull/Settings/SupportEmail.swift")
        if FileManager.default.fileExists(atPath: sourceURL.path) {
            let source = try String(contentsOf: sourceURL, encoding: .utf8)
            XCTAssertTrue(source.contains("utsname"), "SupportEmail.swift must read hardware model via POSIX utsname()")
            XCTAssertFalse(source.contains("UIDevice.current.name"), "SupportEmail.swift must NEVER read UIDevice.current.name")
            XCTAssertFalse(source.contains("current.name"), "SupportEmail.swift must not read user-assigned device name")
        }
    }

    // MARK: 3. PhoneWatchBridge.watchSupportState (all 4 states + NullWatchTransport)

    func testPhoneWatchBridgeWatchSupportStateCoversAllFourStatesAndNullTransport() {
        let fake = FakeWatchTransport()

        // 1. Not activated (also how SystemWatchTransport represents unsupported devices like iPad) -> "unavailable"
        fake.isActivated = false
        fake.isPaired = true
        fake.isWatchAppInstalled = true
        XCTAssertEqual(makeBridge(transport: fake).watchSupportState, "unavailable")

        fake.isActivated = false
        fake.isPaired = false
        fake.isWatchAppInstalled = false
        XCTAssertEqual(makeBridge(transport: fake).watchSupportState, "unavailable")

        // 2. Activated, not paired -> "not paired"
        fake.isActivated = true
        fake.isPaired = false
        fake.isWatchAppInstalled = false
        XCTAssertEqual(makeBridge(transport: fake).watchSupportState, "not paired")

        fake.isActivated = true
        fake.isPaired = false
        fake.isWatchAppInstalled = true
        XCTAssertEqual(makeBridge(transport: fake).watchSupportState, "not paired")

        // 3. Activated, paired, watch app not installed -> "paired (not installed)"
        fake.isActivated = true
        fake.isPaired = true
        fake.isWatchAppInstalled = false
        XCTAssertEqual(makeBridge(transport: fake).watchSupportState, "paired (not installed)")

        // 4. Activated, paired, watch app installed -> "installed"
        fake.isActivated = true
        fake.isPaired = true
        fake.isWatchAppInstalled = true
        XCTAssertEqual(makeBridge(transport: fake).watchSupportState, "installed")

        // 5. NullWatchTransport (mock / unit tests) -> clean non-crashing "not paired", zero WCSession calls
        let nullBridge = makeBridge(transport: NullWatchTransport())
        XCTAssertEqual(nullBridge.watchSupportState, "not paired")
    }

    // MARK: 4. Version display & VoiceOver formatters

    func testVersionDisplayAndVoiceOverFormattersWithAndWithoutBuild() {
        XCTAssertEqual(
            SupportEmailBuilder.versionDisplay(shortVersion: "1.1.2", build: "2604151200"),
            "1.1.2 (2604151200)"
        )
        XCTAssertEqual(
            SupportEmailBuilder.versionAccessibilityLabel(shortVersion: "1.1.2", build: "2604151200"),
            "Version 1.1.2, build 2604151200"
        )

        // Missing or blank build falls back cleanly with no empty parentheses or trailing comma.
        XCTAssertEqual(SupportEmailBuilder.versionDisplay(shortVersion: "1.1.2", build: nil), "1.1.2")
        XCTAssertEqual(SupportEmailBuilder.versionDisplay(shortVersion: "1.1.2", build: ""), "1.1.2")
        XCTAssertEqual(SupportEmailBuilder.versionDisplay(shortVersion: "1.1.2", build: "   "), "1.1.2")

        XCTAssertEqual(SupportEmailBuilder.versionAccessibilityLabel(shortVersion: "1.1.2", build: nil), "Version 1.1.2")
        XCTAssertEqual(SupportEmailBuilder.versionAccessibilityLabel(shortVersion: "1.1.2", build: ""), "Version 1.1.2")
        XCTAssertEqual(SupportEmailBuilder.versionAccessibilityLabel(shortVersion: "1.1.2", build: "   "), "Version 1.1.2")

        // Diagnostic block also omits empty parentheses if build is absent.
        let noBuildInfo = SupportEmailBuilder.Info(
            shortVersion: "1.1.2",
            build: nil,
            osName: "iOS",
            osVersion: "26.0",
            deviceModel: "iPhone17,1",
            watchState: "not paired"
        )
        XCTAssertTrue(SupportEmailBuilder.diagnosticBlock(for: noBuildInfo).contains("App: 1.1.2\n"))
        XCTAssertFalse(SupportEmailBuilder.diagnosticBlock(for: noBuildInfo).contains("()"))

        let bundleVersion = SupportEmailBuilder.bundleVersion(from: .main)
        XCTAssertFalse(bundleVersion.shortVersion.isEmpty)
    }

    // MARK: 5. Clipboard fallback & privacy guardrail

    func testClipboardFallbackMatchesExactNonPIIStructure() {
        let info = SupportEmailBuilder.Info(
            shortVersion: "1.1.2",
            build: "2604151200",
            osName: "iOS",
            osVersion: "26.0",
            deviceModel: "iPhone17,1",
            watchState: "paired (not installed)"
        )

        let expected = """
        hello@lull.family

        Lull Support (v1.1.2)

        App: 1.1.2 (2604151200)
        OS: iOS 26.0
        Device: iPhone17,1
        Watch: paired (not installed)
        """
        XCTAssertEqual(SupportEmailBuilder.clipboardFallback(for: info), expected)
    }

    func testPrivacyGuardrailExcludesAllPIISecretsAndModelIDs() throws {
        let info = SupportEmailBuilder.Info(
            shortVersion: "1.1.2",
            build: "2604151200",
            osName: "iOS",
            osVersion: "26.0",
            deviceModel: "iPhone17,1",
            watchState: "installed"
        )

        let body = SupportEmailBuilder.body(for: info)
        let diagnostics = SupportEmailBuilder.diagnosticBlock(for: info)
        let clipboard = SupportEmailBuilder.clipboardFallback(for: info)
        let mailto = try XCTUnwrap(SupportEmailBuilder.mailtoURL(for: info)).absoluteString

        // Diagnostic block has strictly the 4 allowed non-PII lines.
        let diagLines = diagnostics.components(separatedBy: "\n")
        XCTAssertEqual(diagLines.count, 4)
        XCTAssertEqual(diagLines.map { String($0.prefix(while: { $0 != ":" })) }, ["App", "OS", "Device", "Watch"])

        // None of the generated payloads contain PII, identifiers, secrets, model IDs, or chat text.
        let forbiddenTokens = [
            "Theo", "Mia", "2026-05-12", "birthDate", "Clement", "Jordan", "caregiver",
            "lull_dt_", "sk-or-", "receipt", "subscription", "familyId", "family_id",
            "apple_sub", "deviceId", "device_id", "openrouter", "Parent's iPhone", "chat"
        ]
        for surface in [body, diagnostics, clipboard, mailto] {
            for token in forbiddenTokens {
                XCTAssertFalse(
                    surface.localizedCaseInsensitiveContains(token),
                    "Support email surface must never contain forbidden token `\(token)`"
                )
            }
        }

        // Source-level guardrail: SupportEmail.swift must not pull data from user/family/auth/chat models.
        let sourceURL = Self.iosRoot.appendingPathComponent("Lull/Settings/SupportEmail.swift")
        if FileManager.default.fileExists(atPath: sourceURL.path) {
            let source = try String(contentsOf: sourceURL, encoding: .utf8)
            for forbiddenSymbol in ["AppStore", "FamilyModel", "SessionStore", "BabyDTO", "ChatMessage", "OpenRouter", "BillingStatusDTO", "UIDevice.current.name"] {
                XCTAssertFalse(source.contains(forbiddenSymbol), "SupportEmail.swift must not reference \(forbiddenSymbol)")
            }
        }
    }

    // MARK: 6. No-Mail fallback state & Version tap-to-copy state

    func testAboutSupportModelMailUnavailableFallbackCopiesAndAutoDismisses() async {
        var copied: [String] = []
        let info = SupportEmailBuilder.Info(
            shortVersion: "1.1.2",
            build: "2604151200",
            osName: "iOS",
            osVersion: "26.0",
            deviceModel: "iPhone17,1",
            watchState: "not paired"
        )

        let model = AboutSupportModel(
            shortVersion: "1.1.2",
            build: "2604151200",
            copyToClipboard: { copied.append($0) },
            sleep: { _ in }
        )

        // When Mail opens cleanly (accepted == true), nothing is copied and no error notice shows.
        model.handleMailOpenResult(accepted: true, info: info)
        XCTAssertTrue(copied.isEmpty)
        XCTAssertNil(model.mailUnavailableNotice)

        // When Mail cannot open (accepted == false), fallback is copied and exact calm inline note shows.
        model.handleMailOpenResult(accepted: false, info: info, autoDismiss: false)
        XCTAssertEqual(copied, [SupportEmailBuilder.clipboardFallback(for: info)])
        XCTAssertEqual(
            model.mailUnavailableNotice,
            "Couldn't open Mail. We copied hello@lull.family and your app info, so you can paste them into any email app."
        )

        // Dismissing on next appear clears the notice cleanly.
        model.dismissTransientNotices()
        XCTAssertNil(model.mailUnavailableNotice)

        // With autoDismiss enabled, notice clears automatically after the wait finishes.
        model.handleMailOpenResult(accepted: false, info: info, autoDismiss: true)
        XCTAssertNotNil(model.mailUnavailableNotice)
        await model.settleTasks()
        XCTAssertNil(model.mailUnavailableNotice)
    }

    func testAboutSupportModelCopyVersionCopiesAndConfirmsBriefly() async {
        var copied: [String] = []
        let model = AboutSupportModel(
            shortVersion: "1.1.2",
            build: "2604151200",
            copyToClipboard: { copied.append($0) },
            sleep: { _ in }
        )

        XCTAssertEqual(model.versionDisplay, "1.1.2 (2604151200)")
        XCTAssertEqual(model.versionAccessibilityLabel, "Version 1.1.2, build 2604151200")
        XCTAssertFalse(model.versionCopied)

        model.copyVersion(autoDismiss: false)
        XCTAssertEqual(copied, ["1.1.2 (2604151200)"])
        XCTAssertTrue(model.versionCopied)

        model.dismissTransientNotices()
        XCTAssertFalse(model.versionCopied)

        model.copyVersion(autoDismiss: true)
        XCTAssertTrue(model.versionCopied)
        await model.settleTasks()
        XCTAssertFalse(model.versionCopied)

        // Missing build fallback.
        var noBuildCopied: [String] = []
        let noBuild = AboutSupportModel(
            shortVersion: "1.1.2",
            build: nil,
            copyToClipboard: { noBuildCopied.append($0) },
            sleep: { _ in }
        )
        noBuild.copyVersion(autoDismiss: false)
        XCTAssertEqual(noBuildCopied, ["1.1.2"])
        XCTAssertEqual(noBuild.versionAccessibilityLabel, "Version 1.1.2")
    }

    // MARK: 7. SettingsView About section structure guard

    func testSettingsViewAboutSectionHasLockedIdentifiersAndVoiceOver() throws {
        let path = Self.iosRoot.appendingPathComponent("Lull/Settings/SettingsView.swift")
        try XCTSkipUnless(FileManager.default.fileExists(atPath: path.path), "SettingsView.swift not available on runner")
        let source = try String(contentsOf: path, encoding: .utf8)

        let aboutRange = try XCTUnwrap(source.range(of: "case .about:"))
        let endRange = source.range(of: "private func form(", range: aboutRange.upperBound..<source.endIndex)
        let aboutSlice = String(source[aboutRange.lowerBound..<(endRange?.lowerBound ?? source.endIndex)])

        for id in ["about.privacy", "about.terms", "about.support", "about.emailSupport", "about.rateLull", "about.version", "settings.nonMedicalDisclosure"] {
            XCTAssertTrue(aboutSlice.contains("\"\(id)\""), "SettingsView About section must contain identifier \(id)")
        }
        XCTAssertTrue(aboutSlice.contains("Double-tap to copy"), "Version row must set P&D locked VoiceOver hint")
        XCTAssertTrue(aboutSlice.contains("monospacedDigit()"), "Version value must use monospacedDigit()")

        // Order: Support -> Email Support -> Rate Lull -> Version -> nonMedicalDisclosure footer
        let supportPos = try XCTUnwrap(aboutSlice.range(of: "\"about.support\"")?.lowerBound)
        let emailPos = try XCTUnwrap(aboutSlice.range(of: "\"about.emailSupport\"")?.lowerBound)
        let ratePos = try XCTUnwrap(aboutSlice.range(of: "\"about.rateLull\"")?.lowerBound)
        let versionPos = try XCTUnwrap(aboutSlice.range(of: "\"about.version\"")?.lowerBound)
        let footerPos = try XCTUnwrap(aboutSlice.range(of: "\"settings.nonMedicalDisclosure\"")?.lowerBound)

        XCTAssertLessThan(supportPos, emailPos, "Email Support sits right after Support")
        XCTAssertLessThan(emailPos, ratePos, "Email Support sits before Rate Lull")
        XCTAssertLessThan(ratePos, versionPos, "Version sits at the bottom of About")
        XCTAssertLessThan(versionPos, footerPos, "Version sits above the non-medical disclosure footer")
    }
}
