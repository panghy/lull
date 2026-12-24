import SwiftData
import SwiftUI
import UIKit
import XCTest
@testable import Lull

/// LUL-140: Home accessibility audit fixes — WCAG AA contrast across day/night palettes, timeline card backing,
/// liquid glass backdrop shields, HorizonQuoteView visibility & contrast, HomePageDots >= 44 × 44 pt hit area,
/// and exact P&D Dynamic Type cap allowlist (DayRingCenter AX1, NavRail AX3, uncapped DayRingChip/BabyChip/HorizonQuote).
@MainActor final class Lul140AccessibilityAuditTests: XCTestCase {
    var cal: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }()
    var harness: LayoutHarness?

    override func tearDown() async throws {
        if let h = harness { await h.close() }
        harness = nil
    }

    // MARK: - WCAG 2.1 Color Helpers (0.04045 sRGB linearization threshold)

    private struct RGB {
        let r, g, b: Double
    }

    private func rgb(_ hex: UInt32) -> RGB {
        RGB(
            r: Double((hex >> 16) & 0xFF) / 255.0,
            g: Double((hex >> 8) & 0xFF) / 255.0,
            b: Double(hex & 0xFF) / 255.0
        )
    }

    private func rgb(_ color: Color) -> RGB {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        UIColor(color).getRed(&r, green: &g, blue: &b, alpha: &a)
        return RGB(r: Double(r), g: Double(g), b: Double(b))
    }

    private func alpha(_ color: Color) -> Double {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        UIColor(color).getRed(&r, green: &g, blue: &b, alpha: &a)
        return Double(a)
    }

    private func composite(_ fg: RGB, alpha a: Double, over bg: RGB) -> RGB {
        RGB(
            r: fg.r * a + bg.r * (1 - a),
            g: fg.g * a + bg.g * (1 - a),
            b: fg.b * a + bg.b * (1 - a)
        )
    }

    private func luminance(_ c: RGB) -> Double {
        func linearize(_ v: Double) -> Double {
            v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linearize(c.r) + 0.7152 * linearize(c.g) + 0.0722 * linearize(c.b)
    }

    private func contrastRatio(_ a: RGB, _ b: RGB) -> Double {
        let la = luminance(a), lb = luminance(b)
        return (max(la, lb) + 0.05) / (min(la, lb) + 0.05)
    }

    private func hueDegrees(_ c: RGB) -> Double {
        let maxV = max(c.r, c.g, c.b)
        let minV = min(c.r, c.g, c.b)
        let d = maxV - minV
        guard d > 1e-6 else { return 0 }
        var h: Double
        if maxV == c.r { h = ((c.g - c.b) / d).truncatingRemainder(dividingBy: 6) }
        else if maxV == c.g { h = (c.b - c.r) / d + 2 }
        else { h = (c.r - c.g) / d + 4 }
        h *= 60
        return h < 0 ? h + 360 : h
    }

    private func hueDelta(_ a: RGB, _ b: RGB) -> Double {
        let d = abs(hueDegrees(a) - hueDegrees(b))
        return min(d, 360 - d)
    }

    // MARK: - 1. WCAG AA Contrast & Hue Preservation

    func testAllUpdatedDimAndAccentSwatchesMeetWCAGAAAndPreserveHue() {
        // Day-awake dim (#F8EFE4, ΔH 1.50° vs #D4C3AC) vs warm sky top (0x5A3B1E -> 8.88:1), card (0x30251B -> 13.13:1),
        // typical sky+sun+cloud wash (#7A5731 -> 5.69:1), and extreme 30% peak sun glow (#8C6434 -> 4.64:1)
        let awakeText = rgb(StateTint.awake.palette.text)
        let awakeDim = rgb(StateTint.awake.palette.dim)
        let awakeCard = rgb(StateTint.awake.palette.card)
        let awakeBgTop = rgb(StateTint.awake.palette.bgTop)
        let warmSkyGlow = rgb(0x3D2D21)
        let warmWashTypical = rgb(0x7A5731)
        let warmWashExtreme = rgb(0x8C6434)
        XCTAssertLessThan(luminance(awakeDim), luminance(awakeText), "awake.dim stays visibly calmer than awake.text")
        XCTAssertGreaterThanOrEqual(contrastRatio(awakeDim, awakeBgTop), 8.5, "awake.dim on awake.bgTop")
        XCTAssertGreaterThanOrEqual(contrastRatio(awakeDim, awakeCard), 12.5, "awake.dim on awake.card")
        XCTAssertGreaterThanOrEqual(contrastRatio(awakeDim, warmSkyGlow), 11.0, "awake.dim over warm sun glow")
        XCTAssertGreaterThanOrEqual(contrastRatio(awakeDim, warmWashTypical), 5.5, "awake.dim over warm awake sky+sun+cloud wash")
        XCTAssertGreaterThanOrEqual(contrastRatio(awakeDim, warmWashExtreme), 4.5, "awake.dim clears WCAG AA even at 30% peak sun glow")
        XCTAssertLessThan(hueDelta(awakeDim, rgb(0xD4C3AC)), 2.0, "awake.dim preserves warm sand hue")

        // Day-asleep dim & RingPalette.day.dim (#C4C8F5, ΔH 0.98° vs #A8ABD6) vs bgTop (0x22205F -> 8.98:1), card (0x1D1F55 -> 9.37:1), and cool sky glow (7.56:1)
        let asleepDim = rgb(StateTint.asleep.palette.dim)
        let dayRingDim = rgb(RingPalette.day.dim)
        let asleepCard = rgb(StateTint.asleep.palette.card)
        let asleepBgTop = rgb(StateTint.asleep.palette.bgTop)
        let coolSkyGlow = rgb(0x2A325C)
        XCTAssertGreaterThanOrEqual(contrastRatio(asleepDim, asleepBgTop), 8.5, "asleep.dim on asleep.bgTop")
        XCTAssertGreaterThanOrEqual(contrastRatio(asleepDim, asleepCard), 9.0, "asleep.dim on asleep.card")
        XCTAssertGreaterThanOrEqual(contrastRatio(dayRingDim, coolSkyGlow), 7.0, "RingPalette.day.dim over bright sky")
        XCTAssertLessThan(hueDelta(asleepDim, rgb(0xA8ABD6)), 1.0, "asleep.dim preserves periwinkle hue")

        // Night dim (#9C96BA, ΔH 0.35° vs #77728F) & night accent (#968AE0, ΔH 0.04° vs #7A70B8) vs night bg (0x05060E) and card (0x11111F)
        let nightDim = rgb(StateTint.night.palette.dim)
        let nightRingDim = rgb(RingPalette.night.dim)
        let nightAccent = rgb(StateTint.night.palette.accent)
        let nightRingLavender = rgb(RingPalette.night.lavender)
        let nightBg = rgb(StateTint.night.palette.bg)
        let nightCard = rgb(StateTint.night.palette.card)
        XCTAssertGreaterThanOrEqual(contrastRatio(nightDim, nightBg), 7.0, "night.dim on night.bg")
        XCTAssertGreaterThanOrEqual(contrastRatio(nightDim, nightCard), 6.0, "night.dim on night.card")
        XCTAssertGreaterThanOrEqual(contrastRatio(nightRingDim, nightBg), 7.0, "RingPalette.night.dim on night.bg")
        XCTAssertGreaterThanOrEqual(contrastRatio(nightAccent, nightBg), 6.5, "night.accent on night.bg")
        XCTAssertGreaterThanOrEqual(contrastRatio(nightAccent, nightCard), 6.0, "night.accent on night.card")
        XCTAssertGreaterThanOrEqual(contrastRatio(nightRingLavender, nightCard), 6.0, "RingPalette.night.lavender on night.card")
        XCTAssertLessThan(hueDelta(nightDim, rgb(0x77728F)), 1.0, "night.dim preserves twilight lavender-gray hue")
        XCTAssertLessThan(hueDelta(nightAccent, rgb(0x7A70B8)), 1.0, "night.accent preserves indigo-lavender hue")

        // Ring chip backgrounds provide opaque dark shields so sand/amber/text pills clear WCAG AA over sun glow
        XCTAssertGreaterThanOrEqual(alpha(RingPalette.day.chipBg), 0.65, "day chipBg dark shield")
        XCTAssertGreaterThanOrEqual(alpha(RingPalette.night.chipBg), 0.70, "night chipBg dark shield")
        let dayChipComposite = composite(rgb(RingPalette.day.chipBg), alpha: alpha(RingPalette.day.chipBg), over: warmSkyGlow)
        let nightChipComposite = composite(rgb(RingPalette.night.chipBg), alpha: alpha(RingPalette.night.chipBg), over: nightCard)
        XCTAssertGreaterThanOrEqual(contrastRatio(rgb(RingPalette.day.sand), dayChipComposite), 10.0, "day sand on day chipBg over glow")
        XCTAssertGreaterThanOrEqual(contrastRatio(rgb(RingPalette.day.text), dayChipComposite), 14.0, "day text on day chipBg over glow")
        XCTAssertGreaterThanOrEqual(contrastRatio(rgb(RingPalette.night.sand), nightChipComposite), 6.0, "night sand on night chipBg")
        XCTAssertGreaterThanOrEqual(contrastRatio(rgb(RingPalette.night.text), nightChipComposite), 9.5, "night text on night chipBg")

        // Opaque timer units & overdue subtitles pass pixel contrast audit on day and night skies
        XCTAssertEqual(DayRingCenter.subtitleOpacity(increasedContrast: false), 1.0)
        XCTAssertEqual(DayRingCenter.unitOpacity(increasedContrast: false), 1.0)
        XCTAssertGreaterThanOrEqual(contrastRatio(rgb(RingPalette.day.text), warmSkyGlow), 11.0, "opaque day 'min' over sky glow")
        XCTAssertGreaterThanOrEqual(contrastRatio(rgb(RingPalette.night.text), nightCard), 9.0, "opaque night 'min' over night sky")

        // Liquid glass iOS 27 lavender-indigo prominent fill, dialed-back translucent chrome/plain scrims, & Timeline card backing
        XCTAssertGreaterThanOrEqual(ButtonGlass.ios27Shade, 0.55)
        XCTAssertLessThanOrEqual(ButtonGlass.ios27Shade, 0.65, "keep glass edges warm and airy, not murky black")
        XCTAssertGreaterThanOrEqual(ButtonGlass.ios27BackdropShield, 0.18)
        XCTAssertLessThanOrEqual(ButtonGlass.ios27BackdropShield, 0.25, "subtle backdrop shield preserves warm sky glass")
        XCTAssertGreaterThanOrEqual(ButtonGlass.ios27ProminentScrim, 0.85)
        XCTAssertGreaterThanOrEqual(ButtonGlass.ios27PlainScrim, 0.30)
        XCTAssertLessThanOrEqual(ButtonGlass.ios27PlainScrim, 0.40, "plain glass stays translucent and distinct from prominent Asleep")
        XCTAssertGreaterThanOrEqual(ButtonGlass.ios27ChromeScrim, 0.30)
        XCTAssertLessThanOrEqual(ButtonGlass.ios27ChromeScrim, 0.40, "NavRail/TabBar glass stays warm and see-through, not opaque black")
        XCTAssertEqual(NavRail.pillVerticalPadding(for: .large), 6)
        XCTAssertGreaterThanOrEqual(NavRail.pillVerticalPadding(for: .accessibility5), 10, "AX rail pill lifts Settings clear of curved bottom glass rim")

        TintState.shared.set(.awake, animated: false)
        defer { TintState.shared.set(.asleep, animated: false) }
        let tlCard = Theme.timelineCard
        XCTAssertLessThanOrEqual(alpha(tlCard), 0.85, "Timeline card stays warm and layered, not opaque black")
        let tlOverExtreme = composite(rgb(tlCard), alpha: alpha(tlCard), over: warmWashExtreme)
        XCTAssertGreaterThanOrEqual(contrastRatio(awakeText, tlOverExtreme), 11.5, "Timeline text on Theme.timelineCard over extreme sun wash")
        XCTAssertGreaterThanOrEqual(contrastRatio(awakeDim, tlOverExtreme), 11.0, "Timeline dim text on Theme.timelineCard over extreme sun wash")

        // Asleep prominent lavender-indigo (#564EA2, ΔH 2.29° vs Theme.lavender) stays unmistakably lavender AND clears ~6:1
        let promLavender = rgb(ButtonGlass.ios27ProminentLavender)
        XCTAssertLessThan(hueDelta(promLavender, rgb(Theme.lavender)), 3.0, "prominent lavender preserves Theme.lavender hue")
        XCTAssertGreaterThanOrEqual(contrastRatio(awakeText, promLavender), 6.0, "solid lavender-indigo Asleep >= 6:1")
        let promScrim = GlassRole.prominent(HomeAction.asleep.tint).ios27ContentScrim
        let promOverBrightGlass = composite(rgb(promScrim), alpha: alpha(promScrim), over: rgb(0x9A96B8))
        XCTAssertGreaterThanOrEqual(contrastRatio(awakeText, promOverBrightGlass), 5.5, "Asleep prominent lavender clears AA with margin over bright frosted glass")

        // NavRail dialed-back chrome scrim holds ~6:1 over bright warm glass while letting 66% of warm Liquid Glass shine through
        let chromeOverBrightGlass = composite(rgb(StateTint.awake.palette.bg), alpha: ButtonGlass.ios27ChromeScrim, over: rgb(0x8F7C66))
        XCTAssertGreaterThanOrEqual(contrastRatio(awakeDim, chromeOverBrightGlass), 5.5, "NavRail Log/Settings label clears ~6:1 over bright frosted glass")

        // zoneChip inner text clears WCAG AA even over extreme 30% sun glow and bright sunInk
        let zoneChipOverExtreme = composite(rgb(RingPalette.day.chipBg), alpha: alpha(RingPalette.day.chipBg), over: warmWashExtreme)
        let zoneChipOverSunInk = composite(rgb(RingPalette.day.chipBg), alpha: alpha(RingPalette.day.chipBg), over: rgb(RingPalette.day.sunInk))
        XCTAssertGreaterThanOrEqual(contrastRatio(rgb(RingPalette.day.text), zoneChipOverExtreme), 11.5, "zoneChip text over extreme sun glow")
        XCTAssertGreaterThanOrEqual(contrastRatio(rgb(RingPalette.day.text), zoneChipOverSunInk), 6.5, "zoneChip text even over bright sunInk")

        // Add baby Cancel toolbar button uses Theme.text (#FBF4EA) >= 7.5:1 over frosted toolbar glass (#5A4A3B)
        XCTAssertGreaterThanOrEqual(contrastRatio(awakeText, rgb(0x5A4A3B)), 7.5, "addBabyCancel Theme.text on frosted toolbar glass")
    }

    func testGlassScrimsSitBeforeGlassEffectAndTimelineUsesOpaqueToken() throws {
        let root = #filePath.replacingOccurrences(of: "LullTests/Lul140AccessibilityAuditTests.swift", with: "")
        let themeSrc = try String(contentsOfFile: root + "Lull/Theme/Theme.swift", encoding: .utf8)
        let modStart = try XCTUnwrap(themeSrc.range(of: "struct GlassButtonModifier"))
        let modEnd = try XCTUnwrap(themeSrc.range(of: "enum GlassStyle"))
        let modBody = String(themeSrc[modStart.lowerBound..<modEnd.lowerBound])
        let scrimPos = try XCTUnwrap(modBody.range(of: "role.ios27ContentScrim"))
        let glassPos = try XCTUnwrap(modBody.range(of: ".glassEffect(role.glass"))
        XCTAssertLessThan(scrimPos.lowerBound, glassPos.lowerBound, "iOS 27 content scrim must be placed before .glassEffect so it renders above the glass wash")

        let layoutSrc = try String(contentsOfFile: root + "Lull/App/LayoutMode.swift", encoding: .utf8)
        let railStart = try XCTUnwrap(layoutSrc.range(of: "struct NavRailView"))
        let railEnd = try XCTUnwrap(layoutSrc.range(of: "enum RingPopover"))
        let railBody = String(layoutSrc[railStart.lowerBound..<railEnd.lowerBound])
        let railScrimPos = try XCTUnwrap(railBody.range(of: "ButtonGlass.ios27ChromeScrim"))
        let railGlassPos = try XCTUnwrap(railBody.range(of: ".glassEffect(GlassRole.plain.glass"))
        XCTAssertLessThan(railScrimPos.lowerBound, railGlassPos.lowerBound, "NavRail iOS 27 chrome scrim must sit before .glassEffect")
        XCTAssertTrue(railBody.contains("NavRail.pillVerticalPadding(for: dynamicTypeSize)"), "NavRail applies AX vertical padding to clear the bottom glass rim")

        let timelineSrc = try String(contentsOfFile: root + "Lull/Home/TodayTimeline.swift", encoding: .utf8)
        let tlStart = try XCTUnwrap(timelineSrc.range(of: "struct TodayTimelineView"))
        let tlBody = String(timelineSrc[tlStart.lowerBound...])
        XCTAssertTrue(tlBody.contains("Theme.timelineCard"), "TodayTimelineView uses Theme.timelineCard backing token")
        XCTAssertFalse(tlBody.contains(".regularMaterial"), "TodayTimelineView avoids .regularMaterial vibrancy wash over bright scrolled skies")

        let babiesSrc = try String(contentsOfFile: root + "Lull/Babies/BabiesViews.swift", encoding: .utf8)
        let cancelLine = try XCTUnwrap(babiesSrc.range(of: "addBabyCancel"))
        let lineStart = babiesSrc.index(cancelLine.lowerBound, offsetBy: -120, limitedBy: babiesSrc.startIndex) ?? babiesSrc.startIndex
        let cancelSnippet = String(babiesSrc[lineStart..<cancelLine.upperBound])
        XCTAssertTrue(cancelSnippet.contains(".foregroundStyle(Theme.text)"), "addBabyCancel uses Theme.text for AA contrast on frosted toolbar glass")
    }

    // MARK: - 2. HomePageDots >= 44 × 44 pt Hit Area

    func testHomePageDotsMeetMinimum44PointTouchTarget() async throws {
        XCTAssertGreaterThanOrEqual(HomePageDots.minHitSide, 44)
        for typeSize in [DynamicTypeSize.large, .accessibility5] {
            let view = HomePageDots(page: HomePages.initial, mode: .compact)
            let h = try LayoutHarness(view, device: .iPhone17Pro, typeSize: typeSize)
            harness = h
            let settled = await h.settle(["pageDots"])
            XCTAssertTrue(settled, "pageDots settled at \(typeSize): \(h.frames)")
            let rect = h.frame("pageDots")
            await h.close()
            harness = nil
            XCTAssertGreaterThanOrEqual(rect.width, 44 - 0.5, "\(typeSize): pageDots width \(rect)")
            XCTAssertGreaterThanOrEqual(rect.height, 44 - 0.5, "\(typeSize): pageDots height \(rect)")
        }
    }

    // MARK: - 3. HorizonQuoteView Accessibility & No Clipping

    func testHorizonQuoteIsAccessibleAndNotHiddenOrCapped() throws {
        let root = #filePath.replacingOccurrences(of: "LullTests/Lul140AccessibilityAuditTests.swift", with: "")
        let source = try String(contentsOfFile: root + "Lull/Home/HorizonWave.swift", encoding: .utf8)
        let start = try XCTUnwrap(source.range(of: "struct HorizonQuoteView"))
        let end = try XCTUnwrap(source.range(of: "struct HorizonWaveView"))
        let body = String(source[start.lowerBound..<end.lowerBound])

        XCTAssertFalse(body.contains(".accessibilityHidden(true)"), "HorizonQuoteView must not hide visible text from accessibility")
        XCTAssertFalse(body.contains("Theme.ringTypeLimit"), "HorizonQuoteView must not apply a Dynamic Type cap (it hides cleanly at AX1+ via HorizonQuote.isShown)")
        XCTAssertFalse(body.contains(".opacity("), "HorizonQuoteView must render at full palette.dim opacity for WCAG AA contrast")
        XCTAssertTrue(body.contains(".accessibilityIdentifier(\"horizonQuote\")"), "HorizonQuoteView exposes horizonQuote identifier")
        XCTAssertTrue(body.contains(".minimumScaleFactor("), "HorizonQuoteView shrinks safely inside quoteMaxWidth so it never clips")
    }

    // MARK: - 4. HomeView Does Not Clamp DayRingCenter & Allowlist Policy

    func testHomeViewDoesNotClampDayRingCenterAndAllowlistsMatchPolicy() throws {
        let root = #filePath.replacingOccurrences(of: "LullTests/Lul140AccessibilityAuditTests.swift", with: "")
        let homeSource = try String(contentsOfFile: root + "Lull/Home/HomeView.swift", encoding: .utf8)
        let ringStart = try XCTUnwrap(homeSource.range(of: "DayRingCenter("))
        let ringSnippet = String(homeSource[ringStart.lowerBound..<homeSource.index(ringStart.lowerBound, offsetBy: min(400, homeSource.distance(from: ringStart.lowerBound, to: homeSource.endIndex)))])
        XCTAssertFalse(ringSnippet.contains(".dynamicTypeSize(...Theme.ringTypeLimit)"),
                       "HomeView must not clamp DayRingCenter to Theme.ringTypeLimit (.xxxLarge), which broke AX1 scaling and capped DayRingChip")

        // Exact P&D capped accessibility identifier allowlists
        XCTAssertEqual(DayRingCenter.centerTypeLimit, .accessibility1)
        XCTAssertEqual(DayRingCenter.cappedAccessibilityIdentifiers, [
            "ring.title", "ring.subtitle", "ring.elapsed", "ring.timer.number", "ring.timer.unit",
        ])
        XCTAssertEqual(NavRail.labelTypeLimit, .accessibility3)
        XCTAssertEqual(NavRail.cappedAccessibilityIdentifiers, [
            "rail.label.home", "rail.label.stats", "rail.label.chat", "rail.label.history", "rail.label.settings",
        ])

        // DayRingChip is NOT capped inside DayRingCenter
        let dayRingSource = try String(contentsOfFile: root + "Lull/Home/DayRing.swift", encoding: .utf8)
        let chipStart = try XCTUnwrap(dayRingSource.range(of: "struct DayRingChip"))
        let chipBody = String(dayRingSource[chipStart.lowerBound...])
        XCTAssertFalse(chipBody.contains(".dynamicTypeSize("), "DayRingChip must scale freely to AX5 with no Dynamic Type cap")
    }

    // MARK: - 5. DayRingCenter AX1 Cap vs Uncapped DayRingChip & Dome Clearance

    private func t(_ h: Int, _ m: Int = 0) -> Date {
        cal.date(from: DateComponents(year: 2026, month: 12, day: 11, hour: h, minute: m))!
    }

    private func dayPlan() -> PlanDTO {
        let nap = PlanRow(id: "n2", kind: PlanKind.nap, earliest: t(14, 55), likely: t(14, 55), latest: t(15, 10),
                          gradient: Lull.Gradient(cueFrom: t(14, 35), idealDown: t(14, 55), mustDownBy: t(15, 10), canWakeFrom: t(15, 40), shouldWakeBy: t(15, 45)))
        return PlanDTO(rows: [nap, PlanRow(id: "bed", kind: PlanKind.bedtime, earliest: t(19), likely: t(19), latest: t(19, 20))], dayStart: t(7, 5), createdAt: t(7))
    }

    func testDayRingCenterScalesTitleToAX1AndChipUncappedToAX5WhileClearingDome() async throws {
        let s1 = EventDTO(id: "s1", type: EventKind.sleep, start: t(8, 56), end: t(9, 50), updatedAt: t(8, 56))
        let s2 = EventDTO(id: "s2", type: EventKind.sleep, start: t(11, 4), end: t(12, 38), updatedAt: t(11, 4))
        let now = t(14, 37)
        let home = HomeModel.make(events: [s1, s2], plan: dayPlan(), now: now, calendar: cal)
        let ring = DayRingModel.make(events: [s1, s2], plan: dayPlan(), now: now, calendar: cal, home: home, feedPaused: false, planIsStale: false)

        func measure(side: Double, typeSize: DynamicTypeSize) async throws -> (title: CGRect, chip: CGRect, totalHeight: CGFloat) {
            let metrics = RingMetrics(side: side)
            let view = DayRingCenter(home: home, ring: ring, palette: .day, now: now, stale: false, metrics: metrics, calendar: cal, plan: dayPlan())
            let h = try LayoutHarness(view, device: side >= 700 ? .iPadPro13 : .iPhone17Pro, typeSize: typeSize)
            harness = h
            let settled = await h.settle(["stateTitle.text", "zoneChip"])
            XCTAssertTrue(settled, "DayRingCenter settled at side=\(side) \(typeSize): \(h.frames)")
            let title = h.frame("stateTitle.text")
            let chip = h.frame("zoneChip")
            await h.close()
            harness = nil
            let fitted = UIHostingController(rootView: view.dynamicTypeSize(typeSize))
                .sizeThatFits(in: CGSize(width: metrics.layout.boxSize.width, height: 2000))
            return (title, chip, fitted.height)
        }

        // On 17 Pro (side=362): title grows from .large to AX1 and caps at AX1; zoneChip keeps growing past AX1 to AX5.
        let def = try await measure(side: 362, typeSize: .large)
        let ax1 = try await measure(side: 362, typeSize: .accessibility1)
        let ax5 = try await measure(side: 362, typeSize: .accessibility5)
        XCTAssertGreaterThan(ax1.title.height, def.title.height, "title scales from .large to AX1")
        XCTAssertEqual(ax5.title.height, ax1.title.height, accuracy: 0.5, "title caps at AX1")
        XCTAssertGreaterThan(ax1.chip.height, def.chip.height, "zoneChip scales from .large to AX1")
        XCTAssertGreaterThan(ax5.chip.height, ax1.chip.height, "zoneChip is uncapped and scales from AX1 to AX5")

        // Scaled timer frame height increases cleanly from .large to AX1 and holds at AX5
        let base: CGFloat = 76
        let hLarge = DayRingCenter.timerFrameHeight(baseSize: base, dynamicTypeSize: .large)
        let hAX1 = DayRingCenter.timerFrameHeight(baseSize: base, dynamicTypeSize: .accessibility1)
        let hAX5 = DayRingCenter.timerFrameHeight(baseSize: base, dynamicTypeSize: .accessibility5)
        XCTAssertGreaterThan(hAX1, hLarge, "timer frame height scales up with AX1 numerals")
        XCTAssertEqual(hAX5, hAX1, accuracy: 0.01, "timer frame height caps with AX1 numerals")

        // Dome clearance holds at .xxxLarge and .accessibility5 across 17 Pro and iPad 13"
        for side in [362.0, 760.0] {
            let l = DayRingLayout(boxWidth: side)
            let winTop = l.center.y - l.windowRadius
            for size in [DynamicTypeSize.xxxLarge, .accessibility5] {
                let m = try await measure(side: side, typeSize: size)
                let top = l.centerBlockPosition.y - m.totalHeight / 2
                let bottom = l.centerBlockPosition.y + m.totalHeight / 2
                XCTAssertGreaterThanOrEqual(top, winTop, "side=\(side) \(size): top \(top) clears winTop \(winTop)")
                XCTAssertLessThan(bottom, l.horizonY, "side=\(side) \(size): bottom \(bottom) clears horizonY \(l.horizonY)")
            }
        }
    }

    // MARK: - 6. BabyChip Uncapped Scaling (.large -> AX1 -> AX5)

    func testBabyChipScalesFromLargeToAX1ToAX5WithoutOverlap() async throws {
        let base = t(14, 10)
        let mock = MockAPIClient(clock: { base })
        mock.baby = BabyDTO(id: mock.baby.id, name: "Baby", birthDate: "2026-05-12", dueDate: nil, feedingTypes: ["breast"], pronoun: "they")
        let container = try LullSchema.container(inMemory: true)
        HomeLayoutTests.containers.append(container)
        let session = SessionStore(useKeychain: false)
        session.token = "mock-token"
        let store = AppStore(api: mock, context: container.mainContext, session: session, clock: { base })
        store.prefs = LogPrefs(defaults: try XCTUnwrap(UserDefaults(suiteName: "lull.lul140.chip.\(UUID().uuidString)")))
        await store.refresh()

        func measure(_ typeSize: DynamicTypeSize) async throws -> (avatar: CGRect, name: CGRect) {
            let view = BabyChip(store: store, onSwitch: { _ in }, openSettings: {})
            let h = try LayoutHarness(view, device: .iPhone17Pro, typeSize: typeSize)
            harness = h
            let settled = await h.settle(["babyChip.avatar", "babyChip.name"])
            XCTAssertTrue(settled, "BabyChip settled at \(typeSize)")
            let avatar = h.frame("babyChip.avatar")
            let name = h.frame("babyChip.name")
            await h.close()
            harness = nil
            return (avatar, name)
        }

        let def = try await measure(.large)
        let ax1 = try await measure(.accessibility1)
        let ax5 = try await measure(.accessibility5)
        XCTAssertGreaterThan(ax1.name.height, def.name.height, "BabyChip name grows from .large to AX1")
        XCTAssertGreaterThan(ax5.name.height, ax1.name.height, "BabyChip name keeps growing uncapped to AX5")
        XCTAssertLessThanOrEqual(ax5.avatar.maxX, ax5.name.minX + 0.5, "BabyChip avatar and name never overlap at AX5")
    }
}
