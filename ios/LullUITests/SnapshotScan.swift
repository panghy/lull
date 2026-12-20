import XCTest

/// LUL-62 (P5): one accessibility snapshot per scan. Walking `allElementsBoundByIndex` asks the app again for every element and every
/// property (`exists`, `frame`, `identifier`, `isHittable`): hundreds of round trips for one screen. A snapshot is one.
struct ScannedElement {
    let type: XCUIElement.ElementType
    /// Its index among the app's descendants of its type: `allElementsBoundByIndex`'s order (a depth-first walk, as here).
    let index: Int
    let frame: CGRect
    let identifier: String
    let label: String
}

extension XCUIApplication {
    /// Every element of these types on the screen now, from one snapshot; nil if the snapshot fails (callers then use their
    /// element-by-element loop: a failed snapshot never reads as an empty screen).
    @MainActor func scan(_ types: [XCUIElement.ElementType]) -> [ScannedElement]? {
        guard let root = try? snapshot() else { return nil }
        var counts: [XCUIElement.ElementType: Int] = [:]
        var out: [ScannedElement] = []
        func walk(_ s: XCUIElementSnapshot, isRoot: Bool) {
            if !isRoot, types.contains(s.elementType) {
                let i = counts[s.elementType, default: 0]
                counts[s.elementType] = i + 1
                out.append(ScannedElement(type: s.elementType, index: i, frame: s.frame, identifier: s.identifier, label: s.label))
            }
            for c in s.children { walk(c, isRoot: false) }
        }
        walk(root, isRoot: true)
        return out
    }

    /// The live element for a scanned one, or nil when it is not the same element any more (the screen changed since the scan, or the
    /// order differs): callers then fall back to the element-by-element loop, so a scan never changes an answer.
    @MainActor func element(for s: ScannedElement) -> XCUIElement? {
        let e = descendants(matching: s.type).element(boundBy: s.index)
        guard e.exists, e.frame == s.frame, e.identifier == s.identifier else { return nil }
        return e
    }
}
