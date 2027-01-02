import Foundation
import SwiftUI

/// The numbers and words of Home v2, apart from the views so they can be tested.

struct ZoneBarModel: Equatable {
    struct Mark: Equatable {
        var label: String; var time: Date
        /// Which label this is, whatever its place: its measured width belongs to it.
        var key: String { "\(label)@\(time.timeIntervalSinceReferenceDate)" }
    }
    var title: String
    var start: Date
    var end: Date
    var marks: [Mark]
    /// When the window opens (the sleepy cues, awake; the can-wake time, by night): before that the bar says "opens in ..." (`opensLabel`).
    var opensAt: Date? = nil
    /// What the bar says before `opensAt`: "opens in " by day, "morning in " by night.
    var opensLabel: String = "opens in "
    /// The end is a real limit (a must-wake, should-wake or down-by). False for a cached bedtime that only knows when the morning may
    /// begin (`canWakeFrom`): its end is then no limit, and the bar never says "past the limit" for it.
    var hasUpperBound = true
    /// The night's morning bar: the mark (by index) from which the morning wake zone is lit. Before it the overnight stretch is muted
    /// twilight (`ZoneBarView.morningStops`). Nil: the one-stage day bar.
    var litFrom: Int? = nil

    /// The bar shows no title; VoiceOver still names the window, and reads the time left and each mark with its time.
    func accessibilityLabel(now: Date, calendar: Calendar = .current) -> String {
        ([title, timeLeft(now: now)] + marks.map { "\($0.label) \(Fmt.zoneClock($0.time, calendar: calendar).text)" }).joined(separator: ", ")
    }

    func fraction(of t: Date) -> Double { min(1, max(0, t.timeIntervalSince(start) / max(1, end.timeIntervalSince(start)))) }

    /// Where the marks (and their labels) sit across the bar: fixed places, as in the mockup, so a label is always under its tick.
    var slots: [Double] {
        switch marks.count {
        case 4: [0, 0.34, 0.67, 1]
        case 3: [0, 0.5, 1]
        case 2: [0, 1]
        case 1: [0]
        default: marks.indices.map { marks.count > 1 ? Double($0) / Double(marks.count - 1) : 0 }
        }
    }

    /// The knob: at a mark's place when the time is that mark's, between two places in proportion, at the ends outside.
    func position(of t: Date) -> Double {
        let s = slots
        guard marks.count >= 2, s.count == marks.count else { return fraction(of: t) }
        if t <= marks[0].time { return s[0] }
        for i in 1..<marks.count {
            let a = marks[i - 1].time, b = marks[i].time
            if t <= b {
                let span = b.timeIntervalSince(a)
                return span <= 0 ? s[i] : s[i - 1] + (s[i] - s[i - 1]) * t.timeIntervalSince(a) / span
            }
        }
        return s[s.count - 1]
    }

    /// Where each label is centred under the bar, all labels `labelWidth` wide (see `labelCenters(ticks:widths:barWidth:gap:)`).
    func labelCenters(width: Double, labelWidth: Double) -> [Double] {
        Self.labelCenters(ticks: slots.map { $0 * width }, widths: Array(repeating: labelWidth, count: slots.count), barWidth: width, gap: 0)
    }

    /// Where each label is centred under the bar, from its tick and its own width: on its tick, kept on the bar (so the first label
    /// starts where the bar starts and the last ends where it ends), and moved only when it would touch a neighbour (both move apart, as
    /// little as needed, `gap` between them).
    static func labelCenters(ticks: [Double], widths: [Double], barWidth: Double, gap: Double = 6) -> [Double] {
        let n = min(ticks.count, widths.count)
        guard n > 0 else { return [] }
        func clamp(_ i: Int, _ x: Double) -> Double { min(max(x, widths[i] / 2), max(widths[i] / 2, barWidth - widths[i] / 2)) }
        func need(_ i: Int) -> Double { (widths[i - 1] + widths[i]) / 2 + gap }   // centre to centre
        var c = (0..<n).map { clamp($0, ticks[$0]) }
        guard n > 1 else { return c }
        // move overlapping neighbours apart around their middle, a few rounds (a move can make a new overlap)
        for _ in 0..<12 {
            var moved = false
            for i in 1..<n where c[i] - c[i - 1] < need(i) - 1e-9 {
                let d = (need(i) - (c[i] - c[i - 1])) / 2
                c[i - 1] = clamp(i - 1, c[i - 1] - d); c[i] = clamp(i, c[i] + d); moved = true
            }
            if !moved { return c }
        }
        // still crowded: push right from the first, then back left from the end, so all stay apart and on the bar where they fit
        for i in 1..<n where c[i] - c[i - 1] < need(i) { c[i] = c[i - 1] + need(i) }
        c[n - 1] = min(c[n - 1], barWidth - widths[n - 1] / 2)
        for i in stride(from: n - 2, through: 0, by: -1) where c[i + 1] - c[i] < need(i + 1) { c[i] = c[i + 1] - need(i + 1) }
        return c
    }

    /// Where a tick's left edge goes: centred on its place, but never past the bar's ends.
    static func tickX(slot: Double, width: Double, tickWidth: Double) -> Double { min(max(width * slot - tickWidth / 2, 0), width - tickWidth) }

    func isPastLimit(now: Date) -> Bool { hasUpperBound && end <= now }

    func timeLeft(now: Date) -> String {
        // a countdown, as the ring's centre: rounded up to the minute (LUL-52)
        if let o = opensAt, now < o { return opensLabel + HomeModel.durationText(HomeModel.countdownSeconds(o.timeIntervalSince(now))) }
        if !hasUpperBound { return "morning open" }
        let left = end.timeIntervalSince(now)
        if isPastLimit(now: now) { return "past the limit" }
        return HomeModel.durationText(HomeModel.countdownSeconds(left)) + " left"
    }
}

/// "A plan is being made": a soft light that travels along the ring, or (Reduce Motion) a still label.
enum PlanningIndicator {
    enum Mode: Equatable { case none, shimmer, label }
    /// `visible`: the ring it belongs to is on screen. Home is kept alive behind the other tabs, where the light must not draw or run.
    static func mode(planning: Bool, reduceMotion: Bool, visible: Bool = true) -> Mode {
        guard planning, visible else { return .none }
        return reduceMotion ? .label : .shimmer
    }
    static let labelText = "Updating plan…"
    /// Seconds for one trip around the ring.
    static let period = 3.2
    /// 0...1 along the ring.
    static func progress(at now: Date, since start: Date) -> Double {
        let t = now.timeIntervalSince(start).truncatingRemainder(dividingBy: period)
        return (t < 0 ? t + period : t) / period
    }
}

/// The ring is the same size in every state: it comes from the screen width, never from what is shown under it.
struct RingMetrics: Equatable {
    /// Below 390 points the feed bar's switch button shows only its arrows.
    static func isNarrow(width: Double) -> Bool { width < 390 }
    /// The ring box's width. The box is 274/360 of that tall, and everything inside scales by side / 360.
    var side: Double
    init(side: Double) { self.side = side }
    /// The iPhone: the screen's width less 20 points each side, at most 380.
    init(width: Double) { self.init(side: Self.side(mode: .compact, columnWidth: width, availableHeight: .infinity)) }

    /// On the iPhone the screen less 20 points each side (at most 380). On the iPad as large as the column and the height allow:
    /// S = min(column, height x 360 / 274, 760).
    /// The largest ring box on the iPad (the 13 inch in landscape).
    static let padMaxSide = 760.0
    static func side(mode: LayoutMode, columnWidth: Double, availableHeight: Double) -> Double {
        guard columnWidth > 0 else { return 0 }
        if mode == .compact { return max(0, min(columnWidth - 40, 380)) }
        guard availableHeight > 0 else { return 0 }
        return max(0, min(columnWidth, availableHeight * DayRingLayout.aspectRatio, padMaxSide))
    }

    var layout: DayRingLayout { DayRingLayout(boxWidth: CGFloat(side)) }
    var boxHeight: Double { Double(layout.boxSize.height) }
    /// The track's radius, and the width of the centre text block: 62% of the box, inside the 28-wide track.
    var radius: Double { Double(layout.radius) }
    var innerWidth: Double { Double(layout.centerBlockWidth) }
}

/// How the iPhone's Home fits the ring above the pinned section (the zone bar, the status or a decision, the buttons) so its anchor times
/// are never under the soft edge: the ring keeps its size when there is room; with a tall pinned section (a two-line banner, or the zone bar
/// showing) it shrinks, to 230 pt at most; if that is not enough (large text, a short phone), the zone bar scrolls under the ring instead of
/// being pinned, and the page scrolls with a hint that there is more below (`HomeScroll`).
struct HomeFit: Equatable {
    var side: Double
    var zoneBarPinned: Bool
    /// The pinned section has been measured. Until then the ring is not shown, so it never appears at one size and jumps to another.
    var measured = true

    /// The smallest ring box: below this the ring stops shrinking and the page scrolls instead.
    static let minSide = 230.0
    /// Above and below the ring box in the page: the pinned header (40) above the pages, the page dots (14) below them, the scroll's top
    /// padding (6) and bottom fade (18), and a little room so the anchor times are fully clear of the fade.
    static let overhead = 86.0
    /// The gap above the zone bar when it scrolls below the ring on a short phone: it stays 26 pt however much room the page has around the
    /// ring (it was `overhead - 74` before the header left the scroll).
    static let belowFoldGap = 26.0
    /// Between the zone bar and the rest of the pinned section.
    static let pinnedSpacing = 12.0
    /// A row for the context pill under the dome: none now the pill is inside the dome (`DayRingCenter`); the ring has that room back.
    static let externalChipHeight = 0.0

    /// `pageHeight`: Home's height above the tab bar. `zoneBarHeight`, `restHeight`: the pinned section's parts as laid out (0 until measured).
    /// The bar's height for the fit: its height while it shows (within the hour of its event), none while it is hidden. Its room is not kept:
    /// the ring is centred in the space there is, and moves up by half the bar's height when the bar comes.
    static func zoneBarHeight(shown: Bool, measured: Double) -> Double { shown ? measured : 0 }

    static func fit(widthSide: Double, pageHeight: Double, zoneBarHeight: Double, restHeight: Double) -> HomeFit {
        let clampedWidth = max(0, widthSide)
        guard clampedWidth > 0 else { return HomeFit(side: 0, zoneBarPinned: true, measured: false) }
        func side(pinned: Double) -> Double { (pageHeight - pinned - overhead - externalChipHeight) * DayRingLayout.aspectRatio }
        let floor = min(clampedWidth, minSide)
        let withBar = side(pinned: zoneBarHeight + (zoneBarHeight > 0 ? pinnedSpacing : 0) + restHeight)
        let measured = restHeight > 0
        if withBar >= clampedWidth { return HomeFit(side: clampedWidth, zoneBarPinned: true, measured: measured) }
        if withBar >= floor { return HomeFit(side: withBar, zoneBarPinned: true, measured: measured) }
        return HomeFit(side: min(clampedWidth, max(floor, side(pinned: restHeight))), zoneBarPinned: false, measured: measured)
    }
}

/// LUL-148: decides when the phone's Home view has finished its initial frame-1 layout measurements and pager alignment so the ring,
/// pinned chrome, and page dots reveal once in their final positions with zero left-to-right pager wipe or vertical ring shift.
struct HomeLaunchReadiness: Sendable, Equatable {
    static let fallbackTimeout: Duration = .milliseconds(300)

    /// Whether the horizontal pager has settled onto `homePage` on initial mount (including when `old.width == 0`).
    private(set) var pagerAligned: Bool = false
    /// Bounded fallback so zero-height or unusual harness environments never keep Home hidden indefinitely.
    private(set) var timedOut: Bool = false
    /// Latches true once Home has revealed, so subsequent live updates (e.g. zone bar appearing on the hour) never re-hide Home
    /// and can resume normal post-launch animations.
    private(set) var hasSettled: Bool = false

    /// Evaluates whether all frame-1 measurements for the pinned phone layout are complete.
    func isReady(
        pinned: Bool,
        fitMeasured: Bool,
        hasPageInsets: Bool,
        scrollVisible: Double,
        hasZoneBar: Bool,
        zoneBarHeight: Double
    ) -> Bool {
        if !pinned || hasSettled || timedOut { return true }
        return fitMeasured
            && hasPageInsets
            && scrollVisible > 0
            && (!hasZoneBar || zoneBarHeight > 0)
            && pagerAligned
    }

    /// Whether the 300 ms fallback timer still needs to run.
    var needsFallbackTimer: Bool {
        !hasSettled && !timedOut
    }

    /// Whether the zone bar's `.easeInOut(duration: 0.25)` animation is allowed (never during initial launch, never with Reduce Motion).
    func allowsZoneBarAnimation(reduceMotion: Bool) -> Bool {
        hasSettled && !reduceMotion
    }

    mutating func markPagerAligned() {
        pagerAligned = true
    }

    mutating func markSettled() {
        hasSettled = true
    }

    mutating func markTimedOut() {
        timedOut = true
        hasSettled = true
    }
}

/// The ring page's scroll: how much there is, how much shows, how far it has scrolled. It decides the ring's centring (the gap above it when
/// everything fits) and the hint that there is more below (a chevron that the first scroll dismisses).
struct HomeScroll: Equatable {
    var content = 0.0, visible = 0.0, offset = 0.0

    /// More than fits (a point of slack for rounding).
    var overflows: Bool { content > visible + 1 }
    var moreAbove: Bool { offset > 2 }
    var moreBelow: Bool { overflows && offset + visible < content - 2 }
    /// The hint: more below, nothing scrolled yet, and not dismissed before.
    func showsChevron(dismissed: Bool) -> Bool { overflows && !moreAbove && !dismissed }
    /// A real scroll (not a nudge) dismisses the chevron for good.
    var dismissesChevron: Bool { offset > 8 }

    /// What Home's body reads from the scroll: the visible height (rounded to the point) and three thresholds, never the raw offset, so an
    /// ordinary scroll frame does not invalidate Home's body (it changes only when one of these does).
    struct Signal: Equatable {
        var visible = 0.0
        var overflows = false
        /// Scrolled past a nudge (`moreAbove`).
        var scrolled = false
        /// Scrolled far enough to dismiss the chevron for good (`dismissesChevron`).
        var dismisses = false
        func showsChevron(dismissed: Bool) -> Bool { overflows && !scrolled && !dismissed }
    }
    var signal: Signal { Signal(visible: visible.rounded(), overflows: overflows, scrolled: moreAbove, dismisses: dismissesChevron) }

    /// The gap above content of `content` points in `visible` points when it is centred: half the leftover, none when it does not fit.
    static func topGap(visible: Double, content: Double) -> Double { max(0, (visible - content) / 2) }
    /// The least height of the scrolling content: the whole visible area less its own padding, so a centred ring sits in the middle of it.
    static func minContentHeight(visible: Double, padding: Double) -> Double { max(0, visible - padding) }
}

/// What the ring's centre says: within 60 minutes of the next event a countdown ("Nap in" 18 min, "Bedtime in" 42 min, "Wake in" 25 min,
/// "Dream feed in" 20 min), with the window in the chip under it; otherwise, or once the event is overdue, the elapsed time as before
/// ("Awake for", "Asleep for"; stirring is asleep). Whole minutes, rounded up, so it never says 0 before the time.
/// A planned nap (or bedtime) whose ideal put-down time passed with no sleep since its cue: it stays on Home until it is over. "Nap now"
/// until its down-by time (else 15 minutes past the ideal time), then "Nap overdue"; gone 2 hours past its down-by (else its ideal time),
/// for a nap never before its planned end (`LiveActivityProjection.putDownEnd`, as the Live Activity), once it was had (the server's
/// put-down guard: `had`), or while asleep.
struct OverdueSleep: Equatable {
    var row: PlanRow
    var ideal: Date
    /// The plan's must-down-by, when it gives one (said in the detail).
    var downBy: Date?
    var end: Date
    var pastDownBy: Bool
    /// When it turns overdue: the down-by, else 15 minutes past the ideal time.
    var overdueAt: Date { downBy ?? ideal.addingTimeInterval(LiveActivityProjection.overdueAfter) }
    var isBedtime: Bool { row.kind == PlanKind.bedtime }
    var label: String { (isBedtime ? "Bedtime" : "Nap") + (pastDownBy ? " overdue" : " now") }
    /// "was due 2:55 PM · down by 3:10 PM".
    func detail(calendar: Calendar) -> String {
        "was due \(Fmt.clockAmPm(ideal, calendar: calendar))" + (downBy.map { " · down by \(Fmt.clockAmPm($0, calendar: calendar))" } ?? "")
    }

    /// The latest planned sleep whose time has come, when it is still due or overdue.
    static func find(home h: HomeModel, plan: PlanDTO?, now: Date) -> OverdueSleep? {
        guard h.phase == .awake, h.sinceKnown else { return nil }
        let rows = plan?.rows ?? []
        // only the latest sleep whose time has come: a later one supersedes it, had or not
        guard let r = rows.filter({ $0.isSleep && ($0.gradient?.idealDown ?? $0.likely) <= now })
            .max(by: { ($0.gradient?.idealDown ?? $0.likely) < ($1.gradient?.idealDown ?? $1.likely) }) else { return nil }
        let g = r.gradient, ideal = g?.idealDown ?? r.likely
        let downBy = g?.mustDownBy ?? r.latest
        if h.pastSleeps.contains(where: { had($0, row: r, rows: rows, downBy: downBy) }) { return nil }
        let end = LiveActivityProjection.putDownEnd(r)
        guard now < end else { return nil }
        var over = OverdueSleep(row: r, ideal: ideal, downBy: g?.mustDownBy, end: end, pastDownBy: false)
        over.pastDownBy = now >= over.overdueAt
        return over
    }

    /// The server's put-down guard (`sleepSatisfiesPutDown`, #188), so the app and the alert agree: the sleep is this row's (the row the
    /// planner tied to it, else the nearest untied row: `HomeModel.row(for:)`) and is a real sleep (20 min or more) that ran until the
    /// down-by; or, for a nap (not bedtime), a real one that began at or after the cue. A catnap before bedtime, a false start, or a late
    /// earlier nap is not it. (An open sleep counts too, but then Home is asleep and nothing is overdue.)
    static func had(_ s: EventDTO, row r: PlanRow, rows: [PlanRow], downBy: Date) -> Bool {
        guard HomeModel.row(for: s, rows: rows)?.id == r.id else { return false }
        guard let end = s.end else { return true }
        guard end.timeIntervalSince(s.start) >= realSleep else { return false }
        if end >= downBy { return true }
        return r.kind == PlanKind.nap && s.start >= (r.gradient?.cueFrom ?? r.earliest)
    }
    /// Shorter ended sleeps are false starts (the server's `MIN_REAL_SLEEP_MS`).
    static let realSleep: TimeInterval = 20 * 60
}

/// Asleep past the must-wake time (a daytime nap, or the night's morning): "Must wake", counting up from it, for 2 hours
/// (`LiveActivityProjection.morningOverrun`) or until awake.
struct OverdueWake: Equatable {
    var mustWakeBy: Date
    var end: Date

    static func find(home h: HomeModel, plan: PlanDTO?, now: Date) -> OverdueWake? {
        guard h.phase == .asleep, let must = RingCentre.wakeGradient(home: h, plan: plan)?.mustWakeBy, now >= must,
              h.since < must else { return nil }
        let end = must.addingTimeInterval(LiveActivityProjection.morningOverrun)
        return now < end ? OverdueWake(mustWakeBy: must, end: end) : nil
    }
}

struct RingCentre: Equatable {
    /// How the centre reads: the plain elapsed time, a lavender countdown, a sand "now", or a warm amber stopwatch of how late.
    enum Tone: Equatable { case normal, countdown, due, overdue }
    var label: String
    /// Nil when nothing says when the day began (no plan, nothing logged).
    var seconds: TimeInterval?
    var isCountdown: Bool
    /// While counting down to a nap or bedtime, "ideal 2:55 · down by 3:10"; to the wake, "must wake by 1:10". Nil: the usual chip.
    var chip: String? = nil
    /// The chip as VoiceOver reads it after the countdown: "ideal time 2:55, down by 3:10".
    var chipSpoken: String? = nil
    /// A predicted feed is due now: the label says "Feed now" over the elapsed time (`elapsedLabel`, "Awake for" or "Asleep for").
    var isDue = false
    var elapsedLabel: String? = nil
    /// "Nap now" without a down-by: the number is the awake time, not how late; the centre names it ("Awake for") under the label. With a
    /// down-by, "Nap now" counts down to it instead (LUL-50).
    var showsElapsedWord = false
    /// "Nap overdue": no chip (the down-by passed; not the next sleep's chip either).
    var hidesChip = false
    /// Overdue: `seconds` is how late, and the chip says when it was due and the elapsed time ("was due 2:55 · awake 2h 45m").
    var isOverdue = false
    /// LUL-70: the pill is the elapsed time ("☀ Awake 2h 05m", `elapsedChip`), drawn as it is (no icon beside it) and read with the centre:
    /// `chipSpoken` is then "Awake for 2 hours 5 minutes" (or "Awake 35 minutes" after "Feed now"). `chipShort` ("☀ 2h 05m") is for the
    /// largest text sizes.
    var chipIsElapsed = false
    var chipShort: String? = nil
    /// LUL-70 #8: "Feed now" over the time since the last feed began ("Since last feed").
    var countsSinceLastFeed = false
    /// LUL-194: overdue feed with a last feed logged today: pill shows "fed {ago} · {awake|asleep} {elapsed}" with a drop icon
    /// and short form "fed {ago}".
    var chipShowsLastFeed = false
    /// LUL-70 #10: "Nap now" counting down to the down-by: when that is ("3:10"), for VoiceOver.
    var downByClock: String? = nil

    var tone: Tone { isOverdue ? .overdue : isDue ? .due : isCountdown ? .countdown : .normal }

    static let countdownWindow: TimeInterval = 60 * 60

    /// The time left to `at`, in whole minutes rounded up, when it is ahead and at most an hour away; else nil. The centre, the headline
    /// and the zone bar share it.
    static func countdown(to at: Date, now: Date) -> TimeInterval? {
        guard at > now, at.timeIntervalSince(now) <= countdownWindow else { return nil }
        return HomeModel.countdownSeconds(at.timeIntervalSince(now))
    }

    /// "Nap in 18 minutes, ideal time 2:55, down by 3:10", "Awake for 2 h 12 min", "Feed now. Awake for 2 h 12 min", "Nap now, 12 minutes
    /// until down by 3:10": what VoiceOver reads.
    var spoken: String {
        guard let seconds else { return label }
        if isOverdue {
            if chipShowsLastFeed {
                let subject = label.lowercased().hasSuffix(" overdue") ? String(label.dropLast(" overdue".count)) : label
                let lead = seconds < 60 ? "\(subject), due now." : HomeModel.spoken("\(subject), \(HomeModel.durationText(seconds)) late.")
                return lead + (chipSpoken.map { " \($0)" } ?? "")
            }
            let lead = seconds < 60 ? "\(label), due now" : HomeModel.spoken("\(label), \(HomeModel.durationText(seconds)) late")
            return lead + (chipSpoken.map { ", \($0)" } ?? "")
        }
        // LUL-70: the elapsed pill, read after the centre as its own sentence ("… Awake for 2 hours 5 minutes.")
        let pill = chipIsElapsed ? (chipSpoken.map { " \($0)." } ?? "") : ""
        let amount = HomeModel.spoken(HomeModel.durationText(seconds))
        // "Nap now. Put down within 12 minutes, by 2:35. Awake for 2 hours 23 minutes."
        if isDue, isCountdown, let by = downByClock { return "\(label). Put down within \(amount), by \(by)." + pill }
        // "Feed now. 3 hours 10 minutes since last feed. Awake 35 minutes."
        if isDue, countsSinceLastFeed { return "\(label). \(amount) since last feed." + pill }
        // "Nap now" counting down to the down-by: "Nap now, 12 minutes until down by 3:10"
        if isDue, isCountdown, let c = chipSpoken { return "\(label), \(HomeModel.spoken(HomeModel.durationText(seconds))) until \(c)" }
        if isDue, let e = elapsedLabel { return "\(label). \(e) \(HomeModel.durationText(seconds))" }
        let base = "\(label) \(HomeModel.durationText(seconds))"
        guard isCountdown else { return base }
        if chipIsElapsed { return HomeModel.spoken(base) + "." + pill }
        return HomeModel.spoken(base) + (chipSpoken.map { ", \($0)" } ?? "")
    }

    init(label: String, seconds: TimeInterval?, isCountdown: Bool, chip: String? = nil, chipSpoken: String? = nil, isDue: Bool = false, elapsedLabel: String? = nil,
         showsElapsedWord: Bool = false, hidesChip: Bool = false) {
        self.label = label; self.seconds = seconds; self.isCountdown = isCountdown; self.chip = chip; self.chipSpoken = chipSpoken
        self.isDue = isDue; self.elapsedLabel = elapsedLabel; self.showsElapsedWord = showsElapsedWord; self.hidesChip = hidesChip
    }

    /// The warm amber stopwatch: how late since `due` (whole minutes, never below 0), and a chip with the time it was due and the elapsed time.
    /// LUL-194: for an overdue feed (`isFeed == true`) when `h.lastFeedAt` is known, the chip shows `"fed {ago} · {awake|asleep} {elapsed}"`
    /// (short form `"fed {ago}"`) with a drop icon, keeping the due time once in the card headline below.
    static func overdue(_ label: String, since due: Date, home h: HomeModel, now: Date, calendar: Calendar, isFeed: Bool = false) -> RingCentre {
        let late = floor(max(0, now.timeIntervalSince(due)) / 60) * 60
        let elapsed = h.centerSeconds(now: now)
        let word = h.phase == .asleep ? "asleep" : "awake"
        if isFeed, let fed = h.lastFeedAt {
            let ago = max(0, now.timeIntervalSince(fed))
            let fedCompact = "fed \(HomeModel.durationCompact(ago)) ago"
            let chip = fedCompact + (elapsed.map { " · \(word) \(HomeModel.durationCompact($0))" } ?? "")
            let elapsedSpoken = elapsed.map { " \(h.phase == .asleep ? "Asleep" : "Awake") for \(HomeModel.spoken(HomeModel.durationText($0)))." } ?? ""
            let spoken = "Last feed \(HomeModel.spoken(HomeModel.durationText(ago))) ago.\(elapsedSpoken)"
            var c = RingCentre(label: label, seconds: late, isCountdown: false, chip: chip, chipSpoken: spoken, isDue: true, elapsedLabel: h.centerLabel)
            c.isOverdue = true
            c.chipShowsLastFeed = true
            c.chipShort = elapsed != nil ? fedCompact : nil
            return c
        }
        let at = Fmt.clock(due, calendar: calendar)
        let chip = "was due \(at)" + (elapsed.map { " · \(word) \(HomeModel.durationCompact($0))" } ?? "")
        let spoken = "was due \(at)" + (elapsed.map { ", \(word) for \(HomeModel.spoken(HomeModel.durationText($0)))" } ?? "")
        var c = RingCentre(label: label, seconds: late, isCountdown: false, chip: chip, chipSpoken: spoken, isDue: true, elapsedLabel: h.centerLabel)
        c.isOverdue = true
        return c
    }

    /// LUL-70: the pill while the centre counts something else: "☀ Awake 2h 05m", "☾ Asleep 42m" (`HomeModel.elapsed`). Nil when nothing
    /// says how long.
    static func elapsedChip(home h: HomeModel, now: Date) -> String? { elapsedPill(home: h, now: now)?.text }

    /// The pill's text, its short form for the largest text ("☀ 2h 05m"), and what VoiceOver reads: "Awake for 2 hours 5 minutes"
    /// (`saysFor` false: "Awake 35 minutes", after "… since last feed").
    static func elapsedPill(home h: HomeModel, now: Date, saysFor: Bool = true) -> (text: String, short: String, spoken: String)? {
        guard let e = h.elapsed(now: now) else { return nil }
        let length = now.timeIntervalSince(e.since)
        let glyph = h.phase == .asleep ? "☾" : "☀"
        let spoken = "\(e.word)\(saysFor ? " for" : "") \(HomeModel.spoken(HomeModel.durationText(length)))"
        return ("\(glyph) \(e.word) \(Fmt.elapsedHM(length))", "\(glyph) \(Fmt.elapsedHM(length))", spoken)
    }

    /// The pill becomes the elapsed time (when known), read with the centre.
    mutating func showElapsedPill(home h: HomeModel, now: Date, saysFor: Bool = true) {
        guard let p = RingCentre.elapsedPill(home: h, now: now, saysFor: saysFor) else { return }
        chip = p.text; chipShort = p.short; chipSpoken = p.spoken; chipIsElapsed = true
    }

    static func wakeGradient(isNight: Bool, own: Gradient?, plan: PlanDTO?) -> Gradient? { own ?? (isNight ? plan?.nightBedtimeRow?.gradient : nil) }
    /// The gradient whose wake the centre counts to while asleep: the sleep's own row, else by night the plan's bedtime row (the morning).
    static func wakeGradient(home h: HomeModel, plan: PlanDTO?) -> Gradient? {
        let own = h.sleepRow?.gradient.flatMap { $0.shouldWakeBy != nil || $0.mustWakeBy != nil ? $0 : nil }
        return wakeGradient(isNight: h.isNight, own: own, plan: plan)
    }

    /// The night's morning gradient for the zone bar: `wakeGradient`, else (a cached bedtime that knows only when the morning may begin)
    /// the sleep's own row, else the plan's bedtime row.
    /// Only a gradient whose wake end (`mustWakeBy ?? shouldWakeBy ?? canWakeFrom`) is after the sleep began counts: yesterday's cached
    /// bedtime row (its morning long past) never makes tonight's 7:35 PM bedtime "past the limit".
    static func morningGradient(home h: HomeModel, plan: PlanDTO?) -> Gradient? {
        func fresh(_ g: Gradient?) -> Gradient? {
            guard let g, let end = g.mustWakeBy ?? g.shouldWakeBy ?? g.canWakeFrom, end > h.since else { return nil }
            return g
        }
        let beds = (plan?.rows ?? []).filter { $0.kind == PlanKind.bedtime }.reversed().map(\.gradient)
        return ([wakeGradient(home: h, plan: plan), h.sleepRow?.gradient] + beds).lazy.compactMap(fresh).first
    }

    /// The soonest thing first. An overdue nap or bedtime ("Nap now") before anything; then a predicted feed that is due ("Feed now",
    /// "Dream feed now"), except during a daytime nap whose wake counts down (the wake first: a regular feed waits); then, within the hour, the soonest countdown of the nap or bedtime, the wake, the dream feed and the predicted feeds
    /// ("Feed in", awake, asleep or stirring: night feeds too), a tie going to the sleep; else the elapsed time. `feeds` nil: not known, the
    /// plan's dream feeds count down; known: only a dream feed still predicted (not fed, not due).
    init(home h: HomeModel, plan: PlanDTO?, now: Date, calendar: Calendar = .current, feeds allFeeds: [FeedPrediction]? = nil) {
        // a dream feed past its window is listed in Coming up only: the centre does not nag about it
        let feeds = allFeeds?.filter { !$0.isPastWindow }
        let ahead = Set((feeds ?? []).filter { $0.isDreamFeed && !$0.isDueNow }.map(\.id))
        let next = RingCentre.events(home: h, plan: plan, calendar: calendar)
            .filter { e in feeds == nil || e.dreamFeedRowID.map(ahead.contains) ?? true }
            .compactMap { e in RingCentre.countdown(to: e.at, now: now).map { (e, $0) } }
            .min { $0.0.at < $1.0.at }
        // a daytime nap with its wake within the hour: the wake first, before a regular feed (due or not): a napping baby is not fed; at
        // night (night feeds) and for a dream feed, the soonest still wins
        let napWake = h.phase == .asleep && !h.isNight && next?.0.isWindow == true
        // LUL-49: a dream feed belongs to the night: never counted down to or due by day (a 9 AM nap, a day awake)
        let centreFeeds = feeds?.filter { $0.isDreamFeed ? h.isNight : !napWake }
        if let over = OverdueSleep.find(home: h, plan: plan, now: now) {
            if over.pastDownBy {
                // overdue: a warm amber stopwatch of how late since the ideal time
                self = .overdue(over.label, since: over.ideal, home: h, now: now, calendar: calendar)
            } else if let downBy = over.downBy, downBy > now {
                // LUL-50: the nap (or bedtime) is due: "Nap now" counting down to the down-by in the due accent, as the Watch, the widgets
                // and the Live Activity; whole minutes rounded up (never "0 min" before it), no 60-minute cap. LUL-132 (was LUL-70 #10):
                // named "Put down within"; the pill is the awake time (the down-by stays in the zone bar)
                let by = Fmt.clock(downBy, calendar: calendar)
                self.init(label: over.label, seconds: ceil(downBy.timeIntervalSince(now) / 60) * 60, isCountdown: true, chip: "down by \(by)",
                          chipSpoken: "down by \(by)", isDue: true, elapsedLabel: "Put down within", showsElapsedWord: true)
                downByClock = by
                showElapsedPill(home: h, now: now)
            } else {
                // no down-by in the plan (overdue 15 minutes past the ideal time): "Nap now" over the awake time, as "Feed now"
                self.init(label: over.label, seconds: h.centerSeconds(now: now), isCountdown: false, isDue: true,
                          elapsedLabel: h.centerLabel, showsElapsedWord: true)
            }
        } else if let wake = OverdueWake.find(home: h, plan: plan, now: now) {
            self = .overdue("Must wake", since: wake.mustWakeBy, home: h, now: now, calendar: calendar)
        } else if let centreFeeds, let due = centreFeeds.first(where: \.isDueNow) {
            // a feed due now is sooner than any countdown; 15 minutes late, a warm amber stopwatch
            if due.isOverdue { self = .overdue(due.dueLabel, since: due.likely, home: h, now: now, calendar: calendar, isFeed: true) }
            else if let fed = h.lastFeedAt {
                // LUL-70 #8: the time since the last feed began, named; the pill is the awake (or asleep) time
                self.init(label: due.dueLabel, seconds: max(0, now.timeIntervalSince(fed)), isCountdown: false, isDue: true,
                          elapsedLabel: "Since last feed", showsElapsedWord: true)
                countsSinceLastFeed = true
                showElapsedPill(home: h, now: now, saysFor: false)
            } else {
                // no feed logged today: the awake (or asleep) time, named, and the usual pill
                self.init(label: due.dueLabel, seconds: h.centerSeconds(now: now), isCountdown: false, isDue: true, elapsedLabel: h.centerLabel,
                          showsElapsedWord: h.sinceKnown)
            }
        } else if let (f, left) = RingCentre.soonerFeed(centreFeeds, than: next?.0.at, now: now) {
            if h.isNight, h.segmentedNight, let nf = h.nextPlannedNightFeed(in: centreFeeds, now: now) {
                self.init(label: f.isDreamFeed ? "Dream feed in" : "Feed in", seconds: left, isCountdown: true,
                          chip: SegmentedNight.nextFeedText(at: nf.likely, calendar: calendar),
                          chipSpoken: SegmentedNight.nextFeedSpoken(at: nf.likely, calendar: calendar))
            } else {
                self.init(label: f.isDreamFeed ? "Dream feed in" : "Feed in", seconds: left, isCountdown: true)
            }
        } else if let (e, left) = next {
            self.init(label: e.label, seconds: left, isCountdown: true, chip: e.chip, chipSpoken: e.chipSpoken)
            // LUL-70: counting down to the nap, bedtime or wake, the pill is the elapsed time (the window's times are in the zone bar)
            if e.isWindow { showElapsedPill(home: h, now: now) }
        } else {
            if h.isNight, h.segmentedNight, let nf = h.nextPlannedNightFeed(in: centreFeeds, now: now) {
                self.init(label: h.centerLabel, seconds: h.centerSeconds(now: now), isCountdown: false,
                          chip: SegmentedNight.nextFeedText(at: nf.likely, calendar: calendar),
                          chipSpoken: SegmentedNight.nextFeedSpoken(at: nf.likely, calendar: calendar))
            } else {
                self.init(label: h.centerLabel, seconds: h.centerSeconds(now: now), isCountdown: false)
            }
        }
    }

    /// The soonest predicted feed (not due) within the hour, when it comes before `event` (a tie goes to the event: the sleep).
    static func soonerFeed(_ feeds: [FeedPrediction]?, than event: Date?, now: Date) -> (FeedPrediction, TimeInterval)? {
        guard let (f, left) = (feeds ?? []).filter({ !$0.isDueNow }).sorted(by: { $0.likely < $1.likely })
            .lazy.compactMap({ f in RingCentre.countdown(to: f.likely, now: now).map { (f, $0) } }).first else { return nil }
        if let event, event <= f.likely { return nil }
        return (f, left)
    }

    /// An event the centre can count down to.
    struct Event: Equatable {
        var label: String
        var at: Date
        var chip: String?
        var chipSpoken: String?
        /// The event the zone bar is the window of: the nap or bedtime put-down, or the wake.
        var isWindow: Bool
        /// A dream feed's countdown: its plan row.
        var dreamFeedRowID: String? = nil
    }

    /// Awake, the next nap or bedtime at its ideal put-down time. Asleep (or stirring), the should-wake time (by night, for a later sleep of
    /// the night, the bedtime row's morning), and the dream feed.
    static func events(home h: HomeModel, plan: PlanDTO?, calendar: Calendar = .current) -> [Event] {
        func clock(_ d: Date) -> String { Fmt.clock(d, calendar: calendar) }
        switch h.phase {
        case .awake:
            guard h.sinceKnown, let row = h.sleepRow else { return [] }
            let g = row.gradient, ideal = g?.idealDown ?? row.likely
            let window = g?.mustDownBy.map { ("ideal \(clock(ideal)) · down by \(clock($0))", "ideal time \(clock(ideal)), down by \(clock($0))") }
            return [Event(label: row.kind == PlanKind.bedtime ? "Bedtime in" : "Nap in", at: ideal, chip: window?.0, chipSpoken: window?.1, isWindow: true)]
        case .asleep:
            let g = wakeGradient(home: h, plan: plan)
            var out: [Event] = []
            if let wake = g?.shouldWakeBy ?? g?.mustWakeBy {
                let must = g?.mustWakeBy.map { "must wake by \(clock($0))" }
                out.append(Event(label: "Wake in", at: wake, chip: must, chipSpoken: must, isWindow: true))
            }
            // the dream feed only in the night's sleep (LUL-49): never during a daytime nap
            for r in plan?.rows ?? [] where r.kind == PlanKind.dreamFeed && h.isNight {
                out.append(Event(label: "Dream feed in", at: r.likely, chip: nil, chipSpoken: nil, isWindow: false, dreamFeedRowID: r.id))
            }
            return out
        }
    }

    /// The zone bar shows only when its event is within the hour (or has passed: the window is still running), as the countdown counts.
    /// By night it is the morning's bar: it shows from an hour before the morning may begin (`canWakeFrom`) and stays through the
    /// morning window; earlier in the night it is hidden, even when the bedtime row knows nothing but `canWakeFrom`.
    static func showsZoneBar(home h: HomeModel, plan: PlanDTO?, now: Date) -> Bool {
        if h.phase == .asleep, h.isNight {
            // no morning of this night (only a stale bedtime row): no bar
            guard let g = morningGradient(home: h, plan: plan) else { return false }
            if let can = g.canWakeFrom { return can.timeIntervalSince(now) <= countdownWindow }
        }
        guard let e = events(home: h, plan: plan).first(where: \.isWindow) else { return true }
        return e.at.timeIntervalSince(now) <= countdownWindow
    }
}

extension HomeModel {
    /// LUL-163: in night mode, a planner `statusLine` from before the night began (`nightStart`: the open night sleep's start,
    /// falling back to an open `plan.night.startedAt`) belongs to the day and is hidden until a plan made at or after `nightStart`
    /// arrives. Day mode is unchanged.
    static func isStatusLineStaleForNight(home: HomeModel, plan: PlanDTO?, now: Date) -> Bool {
        guard home.isNight else { return false }
        let openPlanNightStart = plan?.night.flatMap { $0.isOpen && now.timeIntervalSince($0.startedAt) < 18 * 3600 ? $0.startedAt : nil }
        guard let plan, let nightStart = home.openSleep?.start ?? openPlanNightStart else { return true }
        return plan.createdAt < nightStart
    }

    /// The planner's own line under the headline, when it says more than the headline; none while a nap (or bedtime) is overdue (its
    /// "Nap near 3:45" would contradict "Nap now"), or in night mode while the plan predates the start of the night (LUL-163).
    static func statusDetail(statusLine: String?, headline: String, home: HomeModel, plan: PlanDTO?, now: Date) -> String? {
        // the headline's clock has a no-break space before AM/PM (LUL-100); the planner's line has a plain one: same words, same line
        func plain(_ t: String) -> String { t.replacingOccurrences(of: "\u{00A0}", with: " ") }
        guard let s = statusLine, plain(s) != plain(headline) else { return nil }
        guard !isStatusLineStaleForNight(home: home, plan: plan, now: now) else { return nil }
        return OverdueSleep.find(home: home, plan: plan, now: now) == nil ? s : nil
    }

    /// What the centre says when nothing is logged and there is no plan.
    static func firstLogLine(_ b: BabyRef) -> String { "Log \(b.possessiveName) first sleep or feed" }

    /// "46m", "2h 12m", "3h": the same duration, shorter, for a centre that is too narrow for "2 h 12 min".
    static func durationCompact(_ s: TimeInterval) -> String {
        let m = max(0, Int(s / 60))
        if m < 60 { return "\(m)m" }
        return m % 60 == 0 ? "\(m / 60)h" : "\(m / 60)h \(m % 60)m"
    }

    /// The parts of a duration for the centre: ("46", "min"), or ("2", "h") and ("12", "min"), or ("3", "h"). No seconds.
    static func durationParts(_ s: TimeInterval) -> [(number: String, unit: String)] {
        let m = max(0, Int(s / 60))
        if m < 60 { return [("\(m)", "min")] }
        return m % 60 == 0 ? [("\(m / 60)", "h")] : [("\(m / 60)", "h"), ("\(m % 60)", "min")]
    }
    /// The short form: ("2", "h") ("12", "m").
    static func durationCompactParts(_ s: TimeInterval) -> [(number: String, unit: String)] {
        durationParts(s).map { ($0.number, $0.unit == "min" ? "m" : $0.unit) }
    }

    /// A countdown's time left in whole minutes, rounded up: "1 min" while any time remains, never "0 min left". The ring's centre and the
    /// zone bar share it; elapsed times (`durationText` alone) round down.
    static func countdownSeconds(_ s: TimeInterval) -> TimeInterval { s > 0 ? ceil(s / 60) * 60 : 0 }

    /// "46 min", "2 h 12 min", "3 h". No seconds.
    static func durationText(_ s: TimeInterval) -> String {
        let m = max(0, Int(s / 60))
        if m < 60 { return "\(m) min" }
        return m % 60 == 0 ? "\(m / 60) h" : "\(m / 60) h \(m % 60) min"
    }

    /// How long awake or asleep (LUL-70), for the ring's pill and the timeline's Now row: asleep, since the sleep began; awake, since the
    /// last wake (or the plan's day start). Nil when nothing says when the day began, awake for more than 18 hours (the server's
    /// `AWAKE_SINCE_MAX_MS` for the Live Activity: a sleep never logged), or asleep for more than 24 hours (a wake never logged).
    /// With no wake logged, awake counts from the plan's day start, as the ring's "Awake for" does; the Lock Screen (the server's
    /// `awakeSinceAt`, from ended sleeps only) may then show none.
    func elapsed(now: Date) -> (word: String, since: Date)? {
        guard sinceKnown, since <= now else { return nil }
        switch phase {
        case .asleep: return now.timeIntervalSince(since) <= Self.asleepSinceMax ? ("Asleep", since) : nil
        case .awake: return now.timeIntervalSince(since) <= Self.awakeSinceMax ? ("Awake", since) : nil
        }
    }
    static let awakeSinceMax: TimeInterval = 18 * 3600
    static let asleepSinceMax: TimeInterval = 24 * 3600

    var centerLabel: String {
        switch phase {
        case .asleep: "Asleep for"
        case .awake: sinceKnown ? "Awake for" : "Awake"
        }
    }

    /// Nil when nothing says when the day began (no plan, nothing logged).
    func centerValue(now: Date) -> String? { centerSeconds(now: now).map(Self.durationText) }
    func centerSeconds(now: Date) -> TimeInterval? {
        guard sinceKnown else { return nil }
        return now.timeIntervalSince(since)
    }

    /// LUL-111: the soonest upcoming planned feed within tonight's night span (nil if none or if it is already due/past).
    func nextPlannedNightFeed(in feeds: [FeedPrediction]?, now: Date) -> FeedPrediction? {
        guard isNight else { return nil }
        let upper = nightEndAt ?? nightCloseAt?.addingTimeInterval(2 * 3600) ?? now.addingTimeInterval(14 * 3600)
        return (feeds ?? [])
            .filter { !$0.isPastWindow && !$0.isDueNow && $0.likely > now && $0.likely <= upper }
            .min { $0.likely < $1.likely }
    }

    /// "wake by 1:10", "down by 3:10", "next nap about 2:55" before the window opens; "about" when the plan is old. Before the window, a
    /// predicted feed sooner than the nap and more than an hour away (within the hour the centre counts down to it) is named instead:
    /// "next feed about 2:15", "dream feed about 10:30".
    func chip(now: Date, calendar: Calendar = .current, approximate: Bool = false, feeds: [FeedPrediction]? = nil) -> String? {
        // LUL-111: in segmented night mode with a next planned night feed, read "Next feed ~1:30 AM" instead of "morning from ...".
        if isNight, segmentedNight, let f = nextPlannedNightFeed(in: feeds, now: now) {
            return SegmentedNight.nextFeedText(at: f.likely, calendar: calendar)
        }
        // at night, until the morning window opens: "morning from 6:30" (the close time of the night)
        if isNight, let close = nightCloseAt, now < close { return "morning from \(approximate ? "about " : "")\(Fmt.clock(close, calendar: calendar))" }
        guard sinceKnown, let z = zone, let must = z.mustPoint else { return nil }
        let about = approximate ? "about " : ""
        switch z.kind {
        case .wake: return "wake by \(about)\(Fmt.clock(must, calendar: calendar))"
        case .putDown:
            if let row = sleepRow, let cue = row.gradient?.cueFrom, now < cue {
                let sleepAt = row.gradient?.idealDown ?? row.likely
                if let f = (feeds ?? []).filter({ !$0.isPastWindow && !$0.isDueNow && $0.likely > now && (isNight || !$0.isDreamFeed) }).min(by: { $0.likely < $1.likely }),
                   f.likely < sleepAt, RingCentre.countdown(to: f.likely, now: now) == nil {
                    let fat = Fmt.clock(f.likely, calendar: calendar)
                    return f.isDreamFeed ? "dream feed about \(fat)" : "next feed about \(fat)"
                }
                let at = Fmt.clock(sleepAt, calendar: calendar)
                return row.kind == PlanKind.bedtime ? "bedtime about \(at)" : "next nap about \(at)"
            }
            return "down by \(about)\(Fmt.clock(must, calendar: calendar))"
        }
    }

    /// "Morning window" at night.
    func zoneBarTitle(base: String) -> String { isNight && base == "Wake window" ? "Morning window" : base }

    /// The sleep-zone bar: the labeled marks of the window and the time left. By night (`plan` given), the morning's: from the bedtime
    /// row when the sleep's own row has no wake (a re-settle after an overnight feed), as `RingCentre.wakeGradient`.
    func zoneBar(now: Date, approximate: Bool = false, plan: PlanDTO? = nil) -> ZoneBarModel? {
        func marks(_ items: [(String, Date?)]) -> [ZoneBarModel.Mark] {
            items.compactMap { l, d in d.map { ZoneBarModel.Mark(label: l, time: $0) } }
        }
        let suffix = approximate ? " · last plan" : ""
        if phase == .asleep, isNight {
            guard let s = openSleep, let g = RingCentre.morningGradient(home: self, plan: plan),
                  let end = g.mustWakeBy ?? g.shouldWakeBy ?? g.canWakeFrom else { return nil }
            // a re-settle after the morning opened (up at 5:20, back down at 5:35): marks before the sleep began are left out, so they stay
            // in order and the whole bar is the lit morning zone
            let after: (Date?) -> Date? = { $0.flatMap { $0 > s.start ? $0 : nil } }
            let canWake = after(g.canWakeFrom), ideal = g.mustWakeBy == nil ? g.shouldWakeBy : after(g.shouldWakeBy)
            let m = marks([("asleep", s.start), ("can wake", canWake), ("ideal", ideal), ("should wake", g.mustWakeBy)])
            return ZoneBarModel(title: zoneBarTitle(base: "Wake window") + suffix, start: s.start, end: end, marks: m,
                                opensAt: canWake, opensLabel: "morning in ",
                                hasUpperBound: g.mustWakeBy != nil || g.shouldWakeBy != nil,
                                litFrom: canWake != nil ? 1 : (g.canWakeFrom != nil ? 0 : nil))
        }
        guard let row = sleepRow, let g = row.gradient else { return nil }
        switch phase {
        case .asleep:
            guard let s = openSleep, let end = g.mustWakeBy ?? g.shouldWakeBy ?? g.canWakeFrom else { return nil }
            let m = marks([("asleep", s.start), ("can wake", g.canWakeFrom), ("should wake", g.shouldWakeBy), ("must wake", g.mustWakeBy)])
            return ZoneBarModel(title: zoneBarTitle(base: "Wake window") + suffix, start: s.start, end: end, marks: m)
        case .awake:
            guard sinceKnown, let end = g.mustDownBy ?? row.hardLimit else { return nil }
            let m = marks([("awake", since), ("sleepy cues", g.cueFrom), ("ideal", g.idealDown), ("down by", g.mustDownBy)])
            return ZoneBarModel(title: (row.kind == PlanKind.bedtime ? "Bedtime window" : "Nap window") + suffix, start: since, end: end, marks: m,
                                opensAt: g.cueFrom)
        }
    }

    /// A specific status line from the plan, for example "Wake by 1:10."
    /// The headline as VoiceOver should say it: "~" is "about", "h" and "min" are hours and minutes.
    static func spoken(_ headline: String) -> String {
        // VoiceOver reads a plain space, not the headline's no-break one (LUL-100)
        var t = headline.replacingOccurrences(of: "\u{00A0}", with: " ").replacingOccurrences(of: "~", with: "about ")
        t = t.replacingOccurrences(of: #"\b1 h\b"#, with: "1 hour", options: .regularExpression)
        t = t.replacingOccurrences(of: #"\b(\d+) h\b"#, with: "$1 hours", options: .regularExpression)
        t = t.replacingOccurrences(of: #"\b(\d+) min\b(?!utes)"#, with: "$1 minutes", options: .regularExpression)
        return t
    }

    /// The status box's line and what VoiceOver reads. Within the hour, as the centre counts, a short line that fits on one line of a
    /// phone ("Nap in 55 min · 3:35 PM · ~1 h 45 min"), so the status box never grows and the ring never shrinks for it; VoiceOver reads the
    /// sentence ("Next nap in 55 minutes, around 3:35 PM, for about 1 hour 45 minutes."). Beyond the hour, the sentence itself.
    struct HeadlineLine: Equatable {
        var text: String
        var spoken: String
        /// Shorter form with volume or start side dropped (time kept) when width is tight (LUL-136/137).
        var compactText: String? = nil
        init(_ text: String) { self.text = text; spoken = HomeModel.spoken(text) }
        init(_ text: String, sentence: String, compactText: String? = nil) { self.text = text; spoken = HomeModel.spoken(sentence); self.compactText = compactText }
    }

    /// LUL-136 / LUL-137: Home's next-feed line — nursing `"Feed ~10:30 AM"` (+ `· start right` if side shown);
    /// bottle `"Bottle ~10:30 AM · ~115 ml"` / `"· ~4 oz"` (`compactText` drops volume/side, keeping time, if tight).
    static func feedHeadlineLine(_ f: FeedPrediction, calendar: Calendar) -> HeadlineLine {
        let at = Fmt.headlineClock(f.likely, calendar: calendar)
        let isBottle = f.method == .bottle || (f.method == .unknown && f.amountMl != nil)
        let amount = isBottle ? f.amountMl : nil
        let side = isBottle ? nil : f.suggestedSide
        if f.isDueNow {
            let what = f.dueLabel
            let base = "\(what) · was due \(at)"
            if let ml = amount {
                return HeadlineLine("\(base) · ~\(f.unit.format(ml))", sentence: "\(what). It was due at \(at), about \(f.unit.spoken(ml)).", compactText: base)
            }
            if let side {
                return HeadlineLine("\(base) · start \(side)", sentence: "\(what). It was due at \(at). \(WatchNowState.spokenStartSide(side))", compactText: base)
            }
            return HeadlineLine(base, sentence: "\(what). It was due at \(at).")
        }
        let prefix = f.isDreamFeed ? "Dream feed" : (isBottle ? "Bottle" : "Feed")
        let base = "\(prefix) ~\(at)"
        if let ml = amount {
            return HeadlineLine("\(base) · ~\(f.unit.format(ml))", sentence: "\(prefix), around \(at), about \(f.unit.spoken(ml)).", compactText: base)
        }
        if let side {
            return HeadlineLine("\(base) · start \(side)", sentence: "\(prefix), around \(at). \(WatchNowState.spokenStartSide(side))", compactText: base)
        }
        return HeadlineLine(base, sentence: "\(prefix), around \(at).")
    }

    func headline(now: Date, calendar: Calendar = .current, baby: BabyRef = .they, plan: PlanDTO? = nil, feeds: [FeedPrediction] = []) -> String? {
        headlineLine(now: now, calendar: calendar, baby: baby, plan: plan, feeds: feeds)?.text
    }

    /// `plan`, `feeds`: when the ring's centre is about a predicted feed ("Feed in", "Feed now"), so is the headline.
    func headlineLine(now: Date, calendar: Calendar = .current, baby: BabyRef = .they, plan: PlanDTO? = nil, feeds: [FeedPrediction] = []) -> HeadlineLine? {
        func clock(_ d: Date) -> String { Fmt.headlineClock(d, calendar: calendar) }
        func dur(_ s: TimeInterval) -> String { Self.durationText(s) }
        // a dream feed past its window: Coming up only; by day none at all (LUL-49, as the ring centre)
        let feeds = feeds.filter { !$0.isPastWindow && (isNight || !$0.isDreamFeed) }
        if !feeds.isEmpty {
            let c = RingCentre(home: self, plan: plan, now: now, calendar: calendar, feeds: feeds)
            if c.isDue, let f = feeds.first(where: \.isDueNow), c.label == f.dueLabel {
                return Self.feedHeadlineLine(f, calendar: calendar)
            }
            if isNight, segmentedNight, !c.isOverdue, !(c.isCountdown && c.label == "Wake in"), let f = nextPlannedNightFeed(in: feeds, now: now) {
                return HeadlineLine(SegmentedNight.nextFeedText(at: f.likely, calendar: calendar),
                                    sentence: SegmentedNight.nextFeedSpoken(at: f.likely, calendar: calendar) + ".")
            }
            if c.isCountdown, c.label == "Feed in" || c.label == "Dream feed in", c.seconds != nil,
               let f = feeds.filter({ !$0.isDueNow && RingCentre.countdown(to: $0.likely, now: now) != nil }).min(by: { $0.likely < $1.likely }) {
                return Self.feedHeadlineLine(f, calendar: calendar)
            }
        }
        if isNight, let close = nightCloseAt, now < close { return HeadlineLine("Before \(clock(close)) it's still night.") }
        // A nap's status is about the nap: bedtime is named only when it is the next sleep.
        switch phase {
        case .asleep:
            if let over = OverdueWake.find(home: self, plan: plan, now: now) {
                let due = clock(over.mustWakeBy)
                return HeadlineLine("Must wake · was due \(due)", sentence: "Must wake. It was due at \(due).")
            }
            guard let g = sleepRow?.gradient, let by = g.mustWakeBy ?? g.shouldWakeBy else { return nil }
            // within the hour of the wake (the time the centre counts to): how long
            if let left = (g.shouldWakeBy ?? g.mustWakeBy).flatMap({ RingCentre.countdown(to: $0, now: now) }) {
                return HeadlineLine("Wake in \(dur(left)) · by \(clock(by))", sentence: "Wake in \(dur(left)), by \(clock(by)).")
            }
            return HeadlineLine("Wake by \(clock(by)).")
        case .awake:
            // a planned sleep whose time passed with no sleep: "Nap now · was due 2:55 · down by 3:10", "Nap overdue · was due 2:55"
            if let over = OverdueSleep.find(home: self, plan: plan, now: now) {
                let due = clock(over.ideal)
                if over.pastDownBy { return HeadlineLine("\(over.label) · was due \(due)", sentence: "\(over.label). It was due at \(due).") }
                let by = over.downBy.map { clock($0) }
                return HeadlineLine("\(over.label) · was due \(due)" + (by.map { " · down by \($0)" } ?? ""),
                                    sentence: "\(over.label). It was due at \(due)" + (by.map { ", down by \($0)" } ?? "") + ".")
            }
            guard sinceKnown, let next = sleepRow ?? upcoming.first(where: { $0.isSleep }) else { return nil }
            let g = next.gradient
            let inWindow = g?.cueFrom.map { now >= $0 } ?? false
            if inWindow, let down = g?.mustDownBy {
                let who = baby.nameOr(baby.object)
                return HeadlineLine("Put \(who) down by \(clock(down)).")
            }
            // the same time the chip says: the ideal put-down time; within the hour, how long until it (as the centre counts)
            let ideal = next.gradient?.idealDown ?? next.likely
            let at = clock(ideal)
            let left = RingCentre.countdown(to: ideal, now: now)
            guard next.kind == PlanKind.nap else {
                return left.map { HeadlineLine("Bedtime in \(dur($0)) · \(at)", sentence: "Bedtime in \(dur($0)), around \(at).") } ?? HeadlineLine("Bedtime around \(at).")
            }
            // how long the nap should be: ideal wake minus ideal down, to 5 minutes; left out when the plan does not say
            var length: TimeInterval?
            if let g, let down = g.idealDown, let wake = g.shouldWakeBy, wake > down {
                let minutes = Int((wake.timeIntervalSince(down) / 60 / 5).rounded()) * 5
                if minutes > 0 { length = TimeInterval(minutes * 60) }
            }
            // the sentence's length: "25 minutes" under an hour, "1 h 10 min" from it
            let long = length.map { dur($0).replacingOccurrences(of: "min", with: $0 < 3600 ? "minutes" : "min") }
            if let left {
                return HeadlineLine("Nap in \(dur(left)) · \(at)" + (length.map { " · ~\(dur($0))" } ?? ""),
                                    sentence: "Next nap in \(dur(left)), around \(at)" + (long.map { ", for ~\($0)" } ?? "") + ".")
            }
            return HeadlineLine("Next nap around \(at)" + (long.map { " for ~\($0)" } ?? "") + ".")
        }
    }
}

// MARK: The ring

/// The day ring: the day from wake-up to bedtime on a 230 degree sky dome, open at the bottom. At night it is the night: bedtime to the morning.
struct DayRingGeometry: Equatable {
    var start: Date
    var end: Date
    var isNight = false
    var startIsGuess = false
    var endIsGuess = false
    /// LUL-104: by day, the planned bedtime the ring's end was taken from (nil when the day fell back to 13 hours, and at night). The ring
    /// itself may run on past it; this is the one place the bedtime is derived.
    var plannedEnd: Date? = nil
    /// An anchor that is a guess, not the plan's: shown with a "~".
    var isGuess: Bool { startIsGuess || endIsGuess }
    /// The dome's sweep (230 recommended; 250 for comparison): everything else follows from it.
    static let sweep = 230.0
    static let startDegrees = 270.0 - sweep / 2.0

    /// 155 at the start (left horizon), 270 at the top, 385 at the end (right horizon): a 130 degree gap at the bottom. Outside the ring: the nearest end.
    func degrees(at t: Date) -> Double {
        let f = min(1, max(0, t.timeIntervalSince(start) / max(1, end.timeIntervalSince(start))))
        return Self.startDegrees + Self.sweep * f
    }

    /// By day: from the plan's day start and bedtime, else the first wake today (or 6:30) and 13 hours later.
    /// At night: from the plan's bedtime (else 19:30) to the next 7:00 (or the end of the morning window, if later).
    static func make(events: [EventDTO], plan: PlanDTO?, now: Date, calendar: Calendar) -> DayRingGeometry {
        let live = events.filter { !$0.deleted }
        let sleeps = live.filter { $0.type == EventKind.sleep }.sorted { $0.start < $1.start }
        let open = sleeps.last(where: { $0.end == nil && $0.start <= now })
        let isNight = HomeModel.nightState(sleeps: sleeps, openSleep: open, plan: plan, events: live, now: now, calendar: calendar)
            && !HomeModel.upForTheDay(live: live, sleeps: sleeps, openSleep: open, plan: plan, now: now, calendar: calendar)
        if isNight {
            // Tonight's ring starts when he went down, or at the plan's bedtime if that was earlier; with neither, at 7:30 PM.
            // a bedtime row from a plan more than 18 hours old is not tonight's
            let bed = plan?.rows.last(where: { $0.kind == PlanKind.bedtime && $0.likely <= now && now.timeIntervalSince($0.likely) < 18 * 3600 })?.likely
            // display rule: how long a night stays on screen (an ended sleep for 14 h from its start); not the server's 24 h night rule
            let nights = sleeps.filter {
                $0.start <= now && now.timeIntervalSince($0.start) < ($0.end == nil ? 24 : 14) * 3600
                    && (HomeModel.isNightSleep($0, plan: plan, events: live, now: now, calendar: calendar)
                        || HomeModel.runsIntoTheNight($0, plan: plan, now: $0.end ?? now, calendar: calendar))
            }
            let planNight = plan.flatMap { $0.nightKnown ? $0.night : nil }.flatMap { $0.endedAt == nil && now.timeIntervalSince($0.startedAt) < 18 * 3600 ? $0 : nil }
            let down = planNight?.startedAt ?? nights.map(\.start).min()
            var guess = calendar.date(bySettingHour: 19, minute: 30, second: 0, of: now) ?? now
            if guess > now { guess = calendar.date(byAdding: .day, value: -1, to: guess) ?? guess }
            // a down time after midnight (a night sleep that began at 2 AM) does not replace last evening's bedtime
            let evening = [down, bed].compactMap { $0 }.min()
            let start = evening ?? guess
            let morning = calendar.nextDate(after: start.addingTimeInterval(6 * 3600), matching: DateComponents(hour: 7, minute: 0), matchingPolicy: .nextTime)
                ?? start.addingTimeInterval(11.5 * 3600)
            // the ring ends at 7:00, or later when the plan's morning window closes later (a 7:15 to 7:45 window must show)
            let wakeClose = plan?.nightBedtimeRow?.gradient.flatMap { g in g.canWakeFrom != nil ? (g.mustWakeBy ?? g.shouldWakeBy) : nil }
            let end = wakeClose.flatMap { $0 > morning && $0.timeIntervalSince(start) < 18 * 3600 ? $0 : nil } ?? morning
            return DayRingGeometry(start: start, end: end, isNight: true, startIsGuess: evening == nil, endIsGuess: true)
        }
        let firstWake = sleeps.compactMap(\.end).filter { calendar.isDate($0, inSameDayAs: now) && $0 <= now }.min()
        let dayStart = plan?.dayStart ?? firstWake
        let d0 = dayStart ?? calendar.date(bySettingHour: 6, minute: 30, second: 0, of: now)!
        // the ring ends at bedtime's ideal put-down time (else its likely time): the time the chip and the bedtime card say
        let bed = plan?.rows.last(where: { $0.kind == PlanKind.bedtime }).map { $0.gradient?.idealDown ?? $0.likely }
        var d1 = bed ?? d0.addingTimeInterval(13 * 3600)
        var plannedEnd = bed
        if d1 <= d0.addingTimeInterval(3600) { d1 = d0.addingTimeInterval(13 * 3600); plannedEnd = nil }
        // LUL-104: while it is still a day ring the ring does not end before now, nor before the last thing logged today: past bedtime it
        // runs on (the bedtime marker keeps its own time), so what happens then draws at its own angle instead of piling up at the end
        let lastLogged = events.filter { !$0.deleted && $0.start >= d0 && $0.start <= now }.map { $0.end ?? $0.start }.max()
        // only while the day is today's: yesterday's plan the next morning (its day start and bedtime both yesterday) must not stretch the ring
        if now.timeIntervalSince(d0) < 18 * 3600 { d1 = max(d1, now, lastLogged ?? d1) }
        return DayRingGeometry(start: d0, end: d1, startIsGuess: dayStart == nil, endIsGuess: bed == nil, plannedEnd: plannedEnd)
    }

    /// `at`: the nap's time (its ideal put-down time, else likely), what its label says. `start`: where the pill begins, never before now.
    struct Capsule: Equatable { var id: String; var start: Date; var end: Date; var at: Date }
    /// A planned nap as the ring draws it: from its ideal put-down time (else the likely one) to its should-wake time (else 65 min later),
    /// at least 20 min. The list ("Coming up") and the nap's card say this length too.
    static func plannedNapSpan(_ r: PlanRow) -> (at: Date, end: Date) {
        let at = r.gradient?.idealDown ?? r.likely
        return (at, max(at.addingTimeInterval(20 * 60), r.gradient?.shouldWakeBy ?? at.addingTimeInterval(65 * 60)))
    }
    /// Where the rest of a nap he is in is expected to end (the ring's dotted pill after the open sleep). The planner's should-wake once
    /// it has one; until the re-plan after Asleep brings it, the planned nap's own pill: its end when he went down about on time (the pill
    /// stays in the same place), else the planned length from when he went down. Never for night sleep.
    static func openSleepExpectedEnd(open: EventDTO, row: PlanRow?) -> Date? {
        guard let row, row.kind == PlanKind.nap else { return nil }
        if let wake = row.gradient?.shouldWakeBy { return wake }
        let span = plannedNapSpan(row)
        if abs(open.start.timeIntervalSince(span.at)) <= 45 * 60, span.end > open.start.addingTimeInterval(20 * 60) { return span.end }
        return open.start.addingTimeInterval(max(20 * 60, span.end.timeIntervalSince(span.at)))
    }
    /// That length in minutes, rounded to 5.
    static func plannedNapMinutes(_ r: PlanRow) -> Int {
        let s = plannedNapSpan(r)
        return Int((s.end.timeIntervalSince(s.at) / 60 / 5).rounded()) * 5
    }
    /// Planned naps still to come: a dotted capsule from the ideal put-down time (else the expected start) to the should-wake point (else 65 min).
    /// `excluding` is the row of the nap he is already in: it is drawn as the sleep, not as a plan.
    static func plannedNaps(plan: PlanDTO?, now: Date, excluding: String? = nil) -> [Capsule] {
        // it starts at the ideal put-down time (else the likely one): the time the chip, the headline and the nap's card say
        (plan?.rows ?? []).filter { $0.kind == PlanKind.nap && $0.likely > now && $0.id != excluding }.map { r -> Capsule in
            let span = plannedNapSpan(r)
            // once the ideal time has passed (the likely one not yet) the pill starts at the now dot, not behind it
            let start = max(span.at, now)
            return Capsule(id: r.id, start: start, end: max(start.addingTimeInterval(20 * 60), span.end), at: span.at)
        }.sorted { $0.start < $1.start }
    }

    struct FeedMark: Equatable { var id: String; var at: Date; var isBreast: Bool; var tailEnd: Date? }
    /// Feeds as icons; a feed still running has a tail to now. Diapers are not on the ring.
    static func feedMarks(events: [EventDTO], now: Date) -> [FeedMark] {
        events.filter { ($0.type == EventKind.breast || $0.type == EventKind.bottle) && !$0.deleted }.sorted { $0.start < $1.start }.map {
            FeedMark(id: $0.id, at: $0.start, isBreast: $0.type == EventKind.breast, tailEnd: $0.end == nil && $0.type == EventKind.breast ? now : nil)
        }
    }
}

/// Which ring labels fit (LUL-105): when two would overlap as drawn, the label of the longer sleep stays and the other is hidden (the
/// later one on a tie). A chain is settled longest first: a label stays unless it overlaps one already kept, so a label that touches no
/// kept one is never hidden. The hidden time stays in Coming up, History and VoiceOver.
enum RingLabels {
    struct Candidate { var length: TimeInterval; var time: Date; var box: DayRingLayout.LabelBox }
    /// The indices (into `items`) of the labels that stay.
    static func kept(_ items: [Candidate]) -> Set<Int> {
        // lengths compare in whole minutes as they are shown (the app floors: 38 min 40 s reads "38 min"): it ties 38 min 00 s, and the later sleep wins
        func minutes(_ i: Int) -> Int { Int(items[i].length / 60) }
        let order = items.indices.sorted {
            minutes($0) != minutes($1) ? minutes($0) > minutes($1) : items[$0].time > items[$1].time
        }
        var kept: [Int] = []
        for i in order where !kept.contains(where: { items[$0].box.intersects(items[i].box) }) { kept.append(i) }
        return Set(kept)
    }
}

/// Home's pages on the iPhone and the iPad's portrait: Stats (the iPhone only; a rail item on the iPad), the ring, and the day's feed
/// (swipe left). Wide landscape shows the feed in its column. The ids are stable; the order is by layout.
enum HomePages {
    static let ring = 0
    static let feed = 1
    static let stats = 2
    static let initial = ring
    /// The page after Home's tab is tapped again: the ring, from Stats or the day's feed.
    static func afterRetap(_ page: Int?) -> Int? { initial }
    static func usesPages(_ mode: LayoutMode) -> Bool { mode == .compact }
    static func pages(_ mode: LayoutMode) -> [Int] { mode == .compact ? [stats, ring, feed] : [ring, feed] }
    static func name(_ page: Int) -> String { page == stats ? "stats" : page == feed ? "today's feed" : "the ring" }
    static func dotLabel(page: Int?, mode: LayoutMode) -> String {
        let ps = pages(mode), p = page ?? initial
        return "Page \((ps.firstIndex(of: p) ?? 0) + 1) of \(ps.count), \(name(p))"
    }
    /// LUL-144: the pager's initial scroll anchor for the current page so mounting opens directly on it without jumping from center.
    static func initialAnchor(page: Int?, mode: LayoutMode) -> UnitPoint {
        let p = page ?? initial
        if pages(mode).count == 3 {
            switch p {
            case stats: return .leading
            case feed: return .trailing
            default: return .center
            }
        } else {
            switch p {
            case feed: return .trailing
            default: return .leading
            }
        }
    }
    /// LUL-144: the expected horizontal scroll offset for `page` in `mode` at `pageWidth` (`nil` if `pageWidth` is non-positive/non-finite
    /// or `page` is not in `pages(mode)`).
    static func expectedOffsetX(page: Int?, mode: LayoutMode, pageWidth: CGFloat) -> CGFloat? {
        guard pageWidth.isFinite, pageWidth > 0 else { return nil }
        let target = page ?? initial
        guard let index = pages(mode).firstIndex(of: target) else { return nil }
        return CGFloat(index) * pageWidth
    }
    /// LUL-144: returns the expected horizontal offset when UIKit's paging scroll view drifted more than 1 pt away from `page`
    /// (e.g. during a background window snapshot resize), or `nil` when already aligned.
    static func resnapOffsetX(page: Int?, mode: LayoutMode, pageWidth: CGFloat, currentOffsetX: CGFloat) -> CGFloat? {
        guard currentOffsetX.isFinite, let expected = expectedOffsetX(page: page, mode: mode, pageWidth: pageWidth) else { return nil }
        return abs(currentOffsetX - expected) > 1 ? expected : nil
    }
    /// LUL-148: whether a horizontal pager geometry update should run `resnapPagerIfNeeded` and/or mark initial alignment complete.
    /// Runs on initial unaligned frames (including `oldWidth == 0` when UIKit initially lays out pages at safe width inside the
    /// wider scroll container), and preserves LUL-144's inactive/resize resnap guards after launch.
    static func shouldResnap(pagerAligned: Bool, isActive: Bool, oldWidth: CGFloat, newWidth: CGFloat) -> Bool {
        guard newWidth.isFinite, newWidth > 0 else { return false }
        if !pagerAligned { return true }
        return !isActive || (oldWidth > 0 && abs(newWidth - oldWidth) >= 1)
    }
    /// LUL-148: true only once the horizontal pager's content has reached full multi-page width (`pages(mode).count * pageWidth`)
    /// AND `offsetX` sits on `page`. Prevents latching `pagerAligned` while folded Duo pages are still measured at safe width
    /// (e.g. `3 * 382 = 1146`) before `.containerRelativeFrame(.horizontal)` widens them to `3 * 466 = 1398`.
    static func isPagerGeometryAligned(page: Int?, mode: LayoutMode, pageWidth: CGFloat, contentWidth: CGFloat, offsetX: CGFloat) -> Bool {
        guard pageWidth.isFinite, pageWidth > 0, contentWidth.isFinite, offsetX.isFinite else { return false }
        let expectedContentWidth = CGFloat(pages(mode).count) * pageWidth
        guard contentWidth >= expectedContentWidth - 1 else { return false }
        return resnapOffsetX(page: page, mode: mode, pageWidth: pageWidth, currentOffsetX: offsetX) == nil
    }
}

/// Stats left the rail for Home (a narrowing window, `TabState.statsHandoff`): the pager turns to its Stats page at once when it shows,
/// else on its next appearance, once; a return to the rail drops it. Nothing waits on to surprise a later appearance.
struct StatsHandoff: Equatable {
    enum Action: Equatable { case turnNow, wait }
    private(set) var pending = false
    mutating func handoff(pagerShown: Bool) -> Action {
        if pagerShown { pending = false; return .turnNow }
        pending = true; return .wait
    }
    /// The pager appeared: whether it turns to Stats (and the wait is over either way).
    mutating func pagerAppeared() -> Bool { defer { pending = false }; return pending }
    mutating func railShown() { pending = false }
}

/// The page dots above the bar; Stats's dot is a small bar-chart glyph.
struct HomePageDots: View {
    /// LUL-140: minimum 44 × 44 pt hit target while the dots themselves stay 7 pt / 9 × 7 pt.
    static let minHitSide: CGFloat = 44
    let page: Int?
    let mode: LayoutMode
    var body: some View {
        HStack(spacing: 7) {
            ForEach(HomePages.pages(mode), id: \.self) { i in
                let on = (page ?? HomePages.initial) == i
                if i == HomePages.stats {
                    Image(systemName: "chart.bar.fill").font(.system(size: 8, weight: .bold)).foregroundStyle(Theme.text.opacity(on ? 0.9 : 0.3))
                        .frame(width: 9, height: 7)
                } else {
                    Circle().fill(Theme.text.opacity(on ? 0.9 : 0.3)).frame(width: 7, height: 7)
                }
            }
        }
        .frame(minWidth: Self.minHitSide, minHeight: Self.minHitSide)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore).accessibilityLabel(HomePages.dotLabel(page: page, mode: mode)).accessibilityIdentifier("pageDots")
        .layoutProbe("pageDots")
    }
}

/// Home beside the rail in one column (the unfolded Duo in portrait, a one-column iPad, or a short landscape window):
/// compact-height columns (`< compactHeightThreshold`, e.g. unfolded Duo landscape) centre the hero in the first screenful;
/// taller columns (unfolded Duo portrait `~860 pt` and portrait iPads `>= 1045 pt`) anchor the ring under the top bar with
/// the status card directly underneath (LUL-174) and the cards and day's feed below.
enum RailColumnFit {
    /// The scroll's top padding, and the room kept under the status card at the foot of the first screenful.
    static let topPadding = 6.0, bottomMargin = 12.0
    /// Between the hero's parts (the ring, optional zone bar, the status card).
    static let spacing = 14.0
    /// Single height threshold for single-column rail windows (LUL-174): below 700 pt (unfolded Duo landscape ~580 pt, short Stage
    /// Manager windows) uses compact 12 pt breathing room and centres the hero in the first screenful; at or above 700 pt (unfolded
    /// Duo portrait ~860 pt, portrait iPads >= 1045 pt) uses 20 pt breathing room for ring sizing and anchors the hero near the top bar.
    static let compactHeightThreshold = 700.0
    static let compactBreathing = 12.0
    static let standardBreathing = 20.0
    static func breathing(forVisible visible: Double) -> Double {
        visible > 0 && visible < compactHeightThreshold ? compactBreathing : standardBreathing
    }
    /// A short column: the ring rides this close under the chip, with no spacer above it.
    static let compactTopGap = 6.0
    /// Shared top-gap ratio reused by `WideRingFit.topGap(slack:)`.
    static let minTopGap = 12.0, maxTopGap = 32.0, topGapShare = 0.28
    static func isCompactHeight(visible: Double) -> Bool { visible > 0 && visible < compactHeightThreshold }

    /// The gap above the ring in a centred first screenful (compact-height rail windows `< compactHeightThreshold`).
    /// 0 where the hero is not centred (not measured yet, unfolded Duo portrait, or a tall portrait iPad anchored under the top bar).
    static func topGap(visible: Double, leftover: Double) -> Double {
        guard centresHero(visible: visible) else { return 0 }
        return compactTopGap
    }

    /// The hero's fixed height besides the ring and the status card: its gaps (two on a short column, no spacer above the ring; three
    /// otherwise) and the breathing room.
    static func verticalOverhead(visible: Double) -> Double {
        (isCompactHeight(visible: visible) ? 2 : 3) * spacing + 2 * breathing(forVisible: visible)
    }
    /// The status card and buttons before they are measured.
    static let statusEstimate = 300.0

    /// An anchored single-column rail canvas (`visible >= compactHeightThreshold`): the hero's gap under the top bar, and the gap
    /// between the status card and the cards and the day's feed under it.
    static let tallTopPadding = 8.0
    static let tallTimelineGap = 20.0

    /// Whether the hero fills and centres the first screenful (measured and shorter than `compactHeightThreshold`).
    static func centresHero(visible: Double) -> Bool {
        visible > 0 && visible < compactHeightThreshold
    }

    /// The hero's least height: the visible scroll less its padding, so the status card ends the first screenful and the spacers centre the
    /// ring. When the hero needs more (large text, the zone bar on a short window) it grows and the page scrolls.
    static func heroMinHeight(visible: Double) -> Double { max(0, visible - topPadding - bottomMargin) }

    /// The ring's side: the column's width, unless the first screenful (with the status card, the gaps and the breathing room) needs it
    /// smaller; never below `HomeFit.minSide` (or the width), where the page scrolls instead. `visible` 0: not measured yet, the width.
    static func side(widthSide: Double, visible: Double, statusHeight: Double) -> Double {
        guard visible > 0 else { return widthSide }
        let status = statusHeight > 0 ? statusHeight : statusEstimate
        let room = heroMinHeight(visible: visible) - status - verticalOverhead(visible: visible) - HomeFit.externalChipHeight
        let fits = room * DayRingLayout.aspectRatio
        return min(widthSide, max(min(widthSide, HomeFit.minSide), fits))
    }
}

/// The wide Home's ring column (the iPad in landscape, the unfolded Duo's two panes): the height the ring may take, and the gap above it.
/// LUL-2: the context pill moved inside the dome (TF31), so the 210 pt once kept for it and the zone bar shrinks to what is there.
enum WideRingFit {
    /// The chip's row (40), the header's top margin (12) and the column's gaps and breathing room (60).
    static let baseOverhead = 112.0
    /// With the zone bar under the ring.
    static let zoneBarOverhead = 156.0
    static func availableHeight(sizeHeight: Double, hasZoneBar: Bool) -> Double {
        max(0, sizeHeight - (hasZoneBar ? zoneBarOverhead : baseOverhead))
    }
    /// The ring rides high, toward the chip: about 28% of the spare height above it, 12 to 36 pt (never more than there is), the rest below.
    static let minTopGap = 12.0, maxTopGap = 36.0
    static func topGap(slack: Double) -> Double {
        let s = max(0, slack)
        return min(maxTopGap, max(min(minTopGap, s), s * RailColumnFit.topGapShare))
    }
}
