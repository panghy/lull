import XCTest
import UIKit
@testable import Lull

@MainActor final class AlertTintTests: XCTestCase {
    /// The default button of an alert is filled with the app's purple, not UIKit's system blue.
    func testAlertsAreFilledWithTheAppsPurple() {
        AlertTint.apply()
        let tint = UIView.appearance(whenContainedInInstancesOf: [UIAlertController.self]).tintColor
        XCTAssertEqual(tint, AlertTint.fill)
        XCTAssertNotEqual(tint, UIColor.systemBlue)
    }
}
