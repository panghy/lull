import Foundation

/// Pure helpers behind the Watch complications: progress along the phase track, the one-word micro label, the timeline schedule and the
/// layout constants the circular and corner views share. Kept out of the widget extension so the Watch tests can reach them.
extension ComplicationSnapshot {
    /// 0...1 along `trackStart...trackEnd` at `date`; nil when the bounds are missing or inverted; 1 when overdue or past the end.
    func progress(at date: Date) -> Double? {
        guard let start = trackStart, let end = trackEnd, end > start else { return nil }
        if tint == .overdue || date >= end { return 1 }
        return min(1, max(0, date.timeIntervalSince(start) / end.timeIntervalSince(start)))
    }

    /// True when anything the face draws differs (everything but `updatedAt`); nil counts as different.
    func differsInContent(from other: ComplicationSnapshot?) -> Bool {
        guard let other else { return true }
        return phaseIcon != other.phaseIcon || targetDate != other.targetDate || phaseLabel != other.phaseLabel
            || tint != other.tint || trackStart != other.trackStart || trackEnd != other.trackEnd
    }

    /// One short uppercase word for the open mouth of the circular arc.
    var mouthLabel: String {
        switch tint {
        case .awake: return "AWAKE"
        case .cue: return phaseLabel.localizedCaseInsensitiveContains("bed") ? "BED" : "NAP"
        case .asleep: return "SLEEP"
        case .feeding: return "FEED"
        case .overdue: return "OVERDUE"
        case nil: return "LULL"
        }
    }
}

/// Compact timer text for the reduced-luminance (always-on) face, where the live `.timer` text cannot tick every second.
nonisolated enum ComplicationFormatter {
    /// Whole minutes floored for both count-up and count-down: `12:—` under an hour, `1:26` from an hour.
    static func reducedTimer(target: Date, now: Date) -> String {
        let totalMinutes = Int(abs(now.timeIntervalSince(target)) / 60)
        if totalMinutes < 60 { return "\(totalMinutes):\u{2014}" }
        return "\(totalMinutes / 60):" + String(format: "%02d", totalMinutes % 60)
    }
}

nonisolated enum ComplicationTimeline {
    static let minute: TimeInterval = 60
    static let horizon: TimeInterval = 60 * 60
    static let tailStep: TimeInterval = 10 * 60
    static let maxTailEntries = 24
    static let unboundedRefresh: TimeInterval = 30 * 60
    static let timedRefresh: TimeInterval = 60 * 60

    /// Entry dates from `now`. Without a timer target just `now`. With one: a one-minute entry on each of the target's minute boundaries for the
    /// next hour (so the always-on `12:—` text never lags), then a stretched tail (>= 10 min, <= 24 entries) to `trackEnd` so the arc keeps moving.
    static func entryDates(now: Date, snapshot: ComplicationSnapshot?) -> [Date] {
        guard let target = snapshot?.targetDate else { return [now] }
        let limit = now.addingTimeInterval(horizon)
        var candidates: [Date] = [target]
        if now < target {
            // 1 s past each whole-minute mark of the remaining time, so 12:00 -> 11:59 ticks straight to 11:—
            let count = Int(target.timeIntervalSince(now) / minute) + 2
            for m in 1...count { candidates.append(target.addingTimeInterval(-Double(m) * minute + 1)) }
        }
        let ups = Int(max(0, limit.timeIntervalSince(target)) / minute) + 1
        for k in 1...max(1, ups) { candidates.append(target.addingTimeInterval(Double(k) * minute)) }
        var dates = [now]
        for d in candidates.sorted() where d > now && d <= limit && d > dates[dates.count - 1] { dates.append(d) }
        if let end = snapshot?.trackEnd, end > limit {
            let stride = max(tailStep, end.timeIntervalSince(limit) / Double(maxTailEntries))
            var next = limit.addingTimeInterval(stride)
            var tail = 0
            while next < end, tail < maxTailEntries - 1 { dates.append(next); tail += 1; next = next.addingTimeInterval(stride) }
            dates.append(end)
        }
        return dates
    }

    /// When WidgetKit should ask again: hourly while a timer shows (the app reloads on any change), else a 30 minute backstop.
    static func refreshDate(now: Date, snapshot: ComplicationSnapshot?) -> Date {
        now.addingTimeInterval(snapshot?.targetDate == nil ? unboundedRefresh : timedRefresh)
    }
}

/// Layout numbers for the circular timer, asserted by a test so the left-rim hug cannot come back.
nonisolated enum ComplicationLayout {
    static let arcSweepDegrees = 230.0
    static let arcLineWidth = 3.8
    static let orbDiameter = 4.5
    static let orbStroke = 1.2
    static let timerHorizontalInset = 6.0
    static let timerMinimumScale = 0.55
    static let cornerTimerMinimumScale = 0.6
    static let mouthFontSize = 7.5
}
