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

nonisolated enum ComplicationTimeline {
    static let step: TimeInterval = 10 * 60
    static let maxEntries = 24
    static let unboundedRefresh: TimeInterval = 30 * 60

    /// Entry dates from `now`: every ten minutes up to `trackEnd`, then `trackEnd` itself; at most 24. Just `now` when unbounded.
    static func entryDates(now: Date, snapshot: ComplicationSnapshot?) -> [Date] {
        guard let s = snapshot, let start = s.trackStart, let end = s.trackEnd, end > start, end > now else { return [now] }
        // ten-minute steps, stretched evenly on a long track (a night's sleep) so the arc keeps moving to the end within the cap
        let stride = max(step, end.timeIntervalSince(now) / Double(maxEntries - 1))
        var dates = [now]
        var next = now.addingTimeInterval(stride)
        while next < end, dates.count < maxEntries - 1 { dates.append(next); next = next.addingTimeInterval(stride) }
        dates.append(end)
        return dates
    }

    /// When WidgetKit should ask again: after the last entry for a bounded track (the app reloads on any change), else a 30 minute backstop.
    static func refreshDate(now: Date, snapshot: ComplicationSnapshot?) -> Date {
        let dates = entryDates(now: now, snapshot: snapshot)
        return dates.count > 1 ? dates[dates.count - 1].addingTimeInterval(unboundedRefresh) : now.addingTimeInterval(unboundedRefresh)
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
