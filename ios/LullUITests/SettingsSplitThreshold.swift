/// Mirror of `LayoutMode.secondPaneMinContent` (`720.0` pt, used by `SettingsPart.usesSplit`) for `LullUITests`,
/// which cannot `@testable import Lull`. Compiled into both `LullUITests` and `LullTests` (via `ios/project.yml`)
/// so `SettingsSplitTests.testUITestSplitThresholdMatchesProduction` enforces exact parity and prevents drift (LUL-59).
enum SettingsSplitUITestThreshold {
    static let minContentWidth: Double = 720.0
}
