import Foundation

/// LUL-34: the family's volume unit. Events and plans are always whole millilitres on the wire; this only decides how a
/// volume is shown and stepped. Pure Foundation (no UserDefaults / Required Reason APIs): one copy for the app, the
/// widgets and the Watch.
nonisolated enum VolumeUnit: String, Codable, Equatable, Hashable, Sendable, CaseIterable {
    case ml, oz

    /// US fluid ounce.
    static let mlPerOz = 29.5735

    /// Largest bottle: 1000 ml / 34 oz on the phone, 500 ml / 17 oz on the Watch.
    static let maxMl = 1000
    static let watchMaxMl = 500

    /// Millilitres to ounces, to the nearest 0.1 oz.
    static func fromMl(_ ml: Double) -> Double { (ml / mlPerOz * 10).rounded() / 10 }
    /// Ounces to whole millilitres.
    static func toMl(oz: Double) -> Int { Int((oz * mlPerOz).rounded()) }

    /// "4", "4.5", "4.1": no trailing ".0".
    static func trimmed(_ v: Double) -> String {
        let r = (v * 10).rounded() / 10
        return r == r.rounded() ? String(Int(r)) : String(r)
    }

    /// The number alone (`120`, `4.5`).
    func number(_ ml: Double) -> String {
        switch self {
        case .ml: return String(Int(ml.rounded()))
        case .oz: return Self.trimmed(Self.fromMl(ml))
        }
    }
    func number(_ ml: Int) -> String { number(Double(ml)) }

    var symbol: String { rawValue }

    /// "120 ml" / "4 oz" / "4.5 oz".
    func format(_ ml: Double) -> String { "\(number(ml)) \(symbol)" }
    func format(_ ml: Int) -> String { format(Double(ml)) }

    /// "110–130 ml" / "4–4.5 oz"; one value when both ends read the same.
    func formatRange(_ minMl: Int, _ maxMl: Int) -> String {
        let a = number(minMl), b = number(maxMl)
        return a == b ? "\(a) \(symbol)" : "\(a)–\(b) \(symbol)"
    }

    /// For VoiceOver: "4.5 fluid ounces", "1 fluid ounce", "120 millilitres", "1 millilitre".
    func spoken(_ ml: Double) -> String {
        let n = number(ml)
        switch self {
        case .ml: return "\(n) \(n == "1" ? "millilitre" : "millilitres")"
        case .oz: return "\(n) \(n == "1" ? "fluid ounce" : "fluid ounces")"
        }
    }
    func spoken(_ ml: Int) -> String { spoken(Double(ml)) }

    // MARK: Stepping

    /// The grid a value snaps to, in the unit's own terms: 5 ml, or 0.5 oz.
    var stepMl: Int { self == .ml ? 5 : Self.toMl(oz: 0.5) }

    /// The four stepper deltas, in display units: ml `−5 / +5`; oz `−1 / −0.5 / +0.5 / +1`.
    var stepDeltas: [Double] { self == .ml ? [-5, 5] : [-1, -0.5, 0.5, 1] }

    /// `ml` moved by `delta` display units (5 ml, or oz), snapped to the grid and clamped to `0...maxMl`.
    func stepped(_ ml: Int, by delta: Double, maxMl: Int = VolumeUnit.maxMl) -> Int {
        let top = max(0, maxMl)
        switch self {
        case .ml:
            return min(top, max(0, ml + Int(delta.rounded())))
        case .oz:
            let halves = (Self.fromMlExact(ml) * 2).rounded() + (delta * 2).rounded()
            let oz = halves / 2
            var out = Self.toMl(oz: max(0, oz))
            // the top of the range is not always a half-ounce (17 oz = 503 ml > 500): step back down to one that fits
            var h = max(0, halves)
            while out > top, h > 0 { h -= 1; out = Self.toMl(oz: h / 2) }
            return min(top, max(0, out))
        }
    }

    /// The amount to offer for a planned range: the middle of it, to 5 ml, or (ounces) to the nearest half ounce, so a 4 oz plan reads
    /// "4 oz" and never "4.1 oz".
    func plannedAmountMl(min lo: Double, max hi: Double) -> Int {
        let mid = (lo + hi) / 2
        switch self {
        case .ml: return Int((mid / 5).rounded()) * 5
        case .oz: return Self.toMl(oz: (mid / Self.mlPerOz * 2).rounded() / 2)
        }
    }

    /// Snaps a stored value (any ml) to this unit's grid: 5 ml, or the nearest 0.5 oz.
    func snapped(_ ml: Int, maxMl: Int = VolumeUnit.maxMl) -> Int { stepped(ml, by: 0, maxMl: maxMl) }

    /// Quick picks for the Log sheet, in ml.
    var presetsMl: [Int] { self == .ml ? [60, 90, 120, 150] : [2, 3, 4, 5, 6].map { Self.toMl(oz: Double($0)) } }

    private static func fromMlExact(_ ml: Int) -> Double { Double(ml) / mlPerOz }

    /// Parses a server / context value strictly: anything unknown is nil.
    static func parse(_ raw: String?) -> VolumeUnit? { raw.flatMap { VolumeUnit(rawValue: $0) } }
}
