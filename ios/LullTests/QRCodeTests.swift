import XCTest
import CoreImage
@testable import Lull

/// The invite's QR code reads back as the invite link.
@MainActor final class QRCodeTests: XCTestCase {
    func testTheCodeReadsBackAsTheLink() throws {
        let url = "https://lull.family/join/0123456789abcdef0123456789abcdef"
        let img = try XCTUnwrap(QRCode.image(for: url, size: 250))
        XCTAssertGreaterThanOrEqual(img.size.width * img.scale, 250, "about the size asked for")
        let ci = try XCTUnwrap(CIImage(image: img))
        let det = try XCTUnwrap(CIDetector(ofType: CIDetectorTypeQRCode, context: nil, options: [CIDetectorAccuracy: CIDetectorAccuracyHigh]))
        let feature = det.features(in: ci).compactMap { $0 as? CIQRCodeFeature }.first
        XCTAssertEqual(feature?.messageString, url)
        XCTAssertEqual(InviteLink.token(fromScan: feature?.messageString ?? ""), "0123456789abcdef0123456789abcdef")
    }
}
