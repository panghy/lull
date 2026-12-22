import SwiftUI
import XCTest
@testable import LullWatch

/// LUL-149: Apple Watch baby-name pill aligned directly above `WatchHero`.
/// Verifies alignment, single-line tail truncation, inline offline indicator priority,
/// >= 44 pt non-overlapping switcher tap target, full-height fit across all four Watch sizes
/// without shrinking `WatchHero`, and exact wrist-up / Always-On position parity.
final class Lul149WatchBabyPillLayoutTests: XCTestCase {
    private static let root = #filePath.replacingOccurrences(of: "LullWatchTests/Lul149WatchBabyPillLayoutTests.swift", with: "")

    private func source(_ path: String) throws -> String {
        try String(contentsOfFile: Self.root + path, encoding: .utf8)
    }

    private func section(_ s: String, from: String, to: String?) throws -> String {
        let lo = try XCTUnwrap(s.range(of: from), from)
        let rest = s[lo.lowerBound...]
        guard let to, let hi = rest.range(of: to) else { return String(rest) }
        return String(rest[..<hi.lowerBound])
    }

    func testBabyHeaderAlignsToWatchHeroLeadingEdge() {
        // WatchHero sits 4 pt inside the outer VStack's 4 pt horizontal padding = 8 pt from screen edge.
        XCTAssertEqual(NowLayout.horizontalPadding, 4)
        XCTAssertEqual(NowLayout.heroInnerLeading, 4)
        XCTAssertEqual(NowLayout.heroInnerTrailing, 10)
        XCTAssertEqual(NowLayout.heroLeading, NowLayout.horizontalPadding + NowLayout.heroInnerLeading)
        XCTAssertEqual(NowLayout.heroTrailing, NowLayout.horizontalPadding + NowLayout.heroInnerTrailing)
        XCTAssertEqual(NowLayout.heroLeading, 8)
        XCTAssertEqual(NowLayout.heroTrailing, 14)
        XCTAssertEqual(NowLayout.headerLeading(compact: true), NowLayout.heroLeading)
        XCTAssertEqual(NowLayout.headerLeading(compact: false), NowLayout.heroLeading)
    }

    func testBabyHeaderSitsInItsOwnRowBelowTheSystemClock() {
        // Clear of the top-right system clock row on every watch size (25 pt compact, 28 pt non-compact).
        XCTAssertEqual(NowLayout.babyRowHeight, 16)
        XCTAssertTrue((2...4).contains(NowLayout.babyToHeroSpacing), "spec: 2–4 pt gap above WatchHero")
        XCTAssertEqual(NowLayout.babyToHeroSpacing, 3)
        XCTAssertEqual(NowLayout.babyRowTop(compact: true), 25)
        XCTAssertEqual(NowLayout.babyRowTop(compact: false), 28)
        XCTAssertEqual(NowLayout.headerTop(compact: true), NowLayout.babyRowTop(compact: true))
        XCTAssertEqual(NowLayout.headerTop(compact: false), NowLayout.babyRowTop(compact: false))
    }

    func testBabyTapTargetReclaimsAtLeast44PointsWithoutOverlappingWatchHero() {
        for compact in [true, false] {
            let heroTop = NowLayout.heroTop(compact: compact)
            let expectedHeroTop = NowLayout.babyRowTop(compact: compact) + NowLayout.babyRowHeight + NowLayout.babyToHeroSpacing
            XCTAssertEqual(heroTop, expectedHeroTop)
            let tapHeight = NowLayout.babyTapTargetHeight(compact: compact)
            XCTAssertGreaterThanOrEqual(tapHeight, 44, "switcher tap target must be >= 44 pt tall")
            XCTAssertEqual(tapHeight, heroTop, "reclaims top space down to WatchHero without overlapping it")
        }
        XCTAssertEqual(NowLayout.babyTapTargetHeight(compact: true), 44)
        XCTAssertEqual(NowLayout.babyTapTargetHeight(compact: false), 47)
    }

    func testNowPaneFitsAllWatchSizesWithoutShrinkingWatchHero() {
        XCTAssertFalse(NowLayout.usesScrollView)

        // WatchHero must NOT shrink to make room for the baby-name row.
        XCTAssertEqual(WatchHero.headerRowHeight(compact: true), 34)
        XCTAssertEqual(WatchHero.headerRowHeight(compact: false), 38)
        XCTAssertEqual(WatchHero.clockSize(compact: true), 22)
        XCTAssertEqual(WatchHero.clockSize(compact: false), 26)
        XCTAssertEqual(WatchHero.clockHeight(compact: true), 30)
        XCTAssertEqual(WatchHero.clockHeight(compact: false), 34)
        XCTAssertEqual(WatchHero.clockWidth(compact: true), 76)
        XCTAssertEqual(WatchHero.clockWidth(compact: false), 98)
        XCTAssertEqual(WatchHero.barHeight, 3)
        XCTAssertEqual(WatchHero.barSpacing, 4)

        // Primary pill and tile heights stay intact.
        XCTAssertEqual(NowLayout.primaryHeight(compact: true), 38)
        XCTAssertEqual(NowLayout.primaryHeight(compact: false), 42)
        XCTAssertEqual(NowLayout.tileHeight(compact: true), 36)
        XCTAssertEqual(NowLayout.tileHeight(compact: false), 42)

        // Compact (41 mm 215 pt, 42 mm 223 pt): 44 + 41 + 4 + 38 + 4 + (36*2 + 4) = 207 pt.
        XCTAssertEqual(NowLayout.totalHeight(screenHeight: 215, compact: true), 207, accuracy: 0.001)
        XCTAssertEqual(NowLayout.totalHeight(screenHeight: 223, compact: true), 207, accuracy: 0.001)
        // Non-compact (46 mm 248 pt, 49 mm 251 pt, 49 mm Ultra 3 257 pt): 47 + 45 + 5 + 42 + 5 + (42*2 + 5) = 233 pt.
        XCTAssertEqual(NowLayout.totalHeight(screenHeight: 248, compact: false), 233, accuracy: 0.001)
        XCTAssertEqual(NowLayout.totalHeight(screenHeight: 251, compact: false), 233, accuracy: 0.001)
        XCTAssertEqual(NowLayout.totalHeight(screenHeight: 257, compact: false), 233, accuracy: 0.001)

        for (height, compact) in [(CGFloat(215), true), (223, true), (248, false), (251, false), (257, false)] {
            XCTAssertLessThanOrEqual(NowLayout.totalHeight(screenHeight: height, compact: compact), height, "screen height \(height)")
        }
    }

    func testBabyHeaderTruncatesAtTailOfflineKeepsPriorityAndTapTargetReclaimsTopSpace() throws {
        let now = try source("LullWatch/Views/NowView.swift")
        let wristUp = try section(now, from: "private var wristUp: some View {", to: "private func primary(")
        let offline = try section(now, from: "private var offlineIndicator: some View {", to: "enum NowLayout {")
        let header = try section(now, from: "struct BabyHeader: View {", to: nil)

        XCTAssertFalse(wristUp.contains("clockClearance"), "baby row sits below the system clock, no clockClearance truncation")
        XCTAssertTrue(wristUp.contains("NowLayout.heroInnerLeading"), "baby row shares WatchHero's leading edge")
        XCTAssertTrue(wristUp.contains("NowLayout.babyTapTargetHeight(compact: compact)"), "switcher button reclaims >= 44 pt height")
        XCTAssertTrue(wristUp.contains("NowLayout.babyToHeroSpacing"), "baby row keeps 3 pt gap above WatchHero")

        XCTAssertTrue(offline.contains(".fixedSize()"), "offline indicator never shrinks")
        XCTAssertTrue(offline.contains(".layoutPriority(1)"), "offline indicator stays visible when a long name truncates")

        XCTAssertTrue(header.contains(".truncationMode(.tail)"), "long baby names truncate cleanly at the end")
        XCTAssertTrue(header.contains(".privacySensitive()"), "baby name stays redacted wrist down")
        XCTAssertTrue(header.contains("if store.hasSeveralBabies && interactive {"), "button exists only when multi-baby and interactive")
        XCTAssertTrue(header.contains(".contentShape(Rectangle())"), "full reclaimed top-left frame is tappable")
    }

    func testWatchAODCompactBottomInsetPreserves153PointRingDiameter() {
        XCTAssertEqual(NowLayout.aodRingBottomPadding(compact: true), 26)
        XCTAssertEqual(NowLayout.aodRingBottomPadding(compact: false), 2)
        // 42 mm Series 11 (223 pt tall) ignores bottom safe area and uses 26 pt bottom padding: 223 - 44 - 26 = 153 pt exact.
        XCTAssertEqual(223 - NowLayout.heroTop(compact: true) - NowLayout.aodRingBottomPadding(compact: true), 153)
    }

    func testWatchAODScreenSharesExactBabyHeaderPositionAndDimming() throws {
        let src = try source("LullWatch/Views/WatchAODRingView.swift")
        let aod = try section(src, from: "struct WatchAODScreen: View {", to: nil)

        XCTAssertFalse(aod.contains("clockClearance"), "AOD baby header uses full hero width, not clockClearance")
        XCTAssertFalse(aod.contains("screen.height * 0.165"), "AOD ring starts at NowLayout.heroTop(compact:)")
        XCTAssertTrue(aod.contains("GeometryReader"), "AOD wraps ZStack in GeometryReader matching NowView.wristUp for exact X parity")
        XCTAssertTrue(aod.contains("BabyHeader(store: store, interactive: false)"), "AOD keeps non-interactive BabyHeader")
        XCTAssertTrue(aod.contains(".padding(.top, NowLayout.heroTop(compact: compact))"), "AOD ring starts right below baby row")
        XCTAssertTrue(aod.contains(".padding(.bottom, NowLayout.aodRingBottomPadding(compact: compact))"), "AOD ring preserves 153 pt compact budget")
        XCTAssertTrue(aod.contains(".ignoresSafeArea(edges: compact ? [.top, .bottom] : .top)"), "compact reclaims bottom safe area without changing 49 mm")
        XCTAssertTrue(aod.contains("NowLayout.horizontalPadding"), "AOD baby header matches NowView.wristUp outer horizontal inset")
        XCTAssertTrue(aod.contains("NowLayout.heroInnerLeading"), "AOD baby header matches NowView.wristUp leading inset")
        XCTAssertTrue(aod.contains("NowLayout.heroInnerTrailing"), "AOD baby header matches NowView.wristUp trailing inset")
        XCTAssertTrue(aod.contains("NowLayout.babyToHeroSpacing"), "AOD baby header shares exact vertical alignment with wrist-up")
        XCTAssertTrue(aod.contains(".opacity(0.6)"), "AOD baby header is dimmed with the rest of the screen")
    }
}
