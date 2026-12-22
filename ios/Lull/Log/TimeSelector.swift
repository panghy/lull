import SwiftUI

/// The state and the rules of the time selector, apart from the view so they can be tested.
/// `value` never goes past `now`, and never before `earliest` (an end is not before its start).
struct TimeSelection: Equatable {
    var value: Date
    var now: Date
    var earliest: Date?
    var calendar: Calendar = .current
    var locale: Locale = .current
    /// The date the day label and the "ago" line count from, when that is not the cap. nil: the cap (`now`), as everywhere else.
    /// The forgotten-sleep picker (LUL-112) is capped at the new sleep's start but counts from the real now.
    var reference: Date?
    /// The calendar day the surrounding section heading already names (e.g. "Add yesterday's naps"), so repeating that day word beside the time is suppressed.
    var impliedDay: Date?
    /// Set when a + press or a wheel pick would have passed now and stopped there. Cleared by the next change.
    private(set) var limitHit = false

    init(value: Date, now: Date, earliest: Date? = nil, calendar: Calendar = .current, locale: Locale = .current, reference: Date? = nil, impliedDay: Date? = nil, limitHit: Bool = false) {
        self.reference = reference; self.impliedDay = impliedDay; self.limitHit = limitHit; self.value = value; self.now = now; self.earliest = earliest; self.calendar = calendar; self.locale = locale
    }

    private var shown: Date { min(value, now) }

    /// "2:38 PM"
    /// The one style, `Fmt.time` (LUL-100/107): not the locale's own short style ("2:38 pm" in en_GB, "2:38 p.m." in en_CA), and
    /// "07:25" with no AM/PM on a 24-hour phone.
    var readout: String { Fmt.time(shown, calendar: calendar) }

    /// What the day label and the "ago" line count from: the reference when there is one, else the cap.
    private var clock: Date { reference ?? now }

    /// nil for today (or for `impliedDay` when set), "Today" if `shown` is today when `impliedDay` is another day,
    /// else the shared ladder (`Fmt.dayWord`) with a capital: "Yesterday", the weekday for 2-6 days, "Dec 14" for 7 or more.
    var dayLabel: String? {
        if let impliedDay {
            if calendar.isDate(shown, inSameDayAs: impliedDay) { return nil }
            if calendar.isDate(shown, inSameDayAs: clock) { return "Today" }
        }
        return Fmt.dayWord(shown, now: clock, calendar: calendar, locale: locale).map { $0.prefix(1).uppercased() + $0.dropFirst() }
    }

    /// "now", "12 min ago", "1 h 50 min ago", "2 h ago", "2 days ago"; "now · can't be later" right after the cap stopped a change.
    var hint: String {
        if limitHit { return "now · can't be later" }
        let minutes = Int(clock.timeIntervalSince(shown) / 60)
        if minutes < 1 { return "now" }
        if minutes < 60 { return "\(minutes) min ago" }
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: shown), to: calendar.startOfDay(for: clock)).day ?? 0
        if days >= 2 { return "\(days) days ago" }
        let h = minutes / 60, m = minutes % 60
        return m == 0 ? "\(h) h ago" : "\(h) h \(m) min ago"
    }

    /// The + buttons are off at now (to the minute).
    var canAdd: Bool { now.timeIntervalSince(value) >= 30 }
    /// The time is now (to the minute): Now gets the accent stroke.
    var isNow: Bool { !canAdd }
    /// The relative line in yellow: right after the cap stopped a change, or a time on an earlier day.
    var hintWarns: Bool { limitHit || dayLabel != nil }
    /// Under the wheel: "Only up to now (2:10 PM)".
    var wheelNote: String { "Only up to now (\(TimeSelection(value: now, now: now, calendar: calendar, locale: locale).readout))" }
    var canSubtract: Bool { earliest.map { value.timeIntervalSince($0) >= 30 } ?? true }

    /// Moves by `minutes`. Returns false when nothing moved (at the cap, or at the earliest time): a held button stops there.
    @discardableResult
    mutating func nudge(_ minutes: Int) -> Bool {
        let before = value
        let target = value.addingTimeInterval(Double(minutes) * 60)
        limitHit = false
        set(target, moving: minutes)
        return value != before
    }

    mutating func setNow() { value = now; limitHit = false }

    /// A pick on the wheel.
    mutating func pick(_ d: Date) { limitHit = false; set(d, moving: 1) }

    /// `moving` is the direction of the change: only a step or pick that goes later than now says "can't be later".
    private mutating func set(_ d: Date, moving: Int) {
        if d > now { value = now; limitHit = moving > 0; return }
        if let earliest, d < earliest { value = earliest; return }
        value = d
    }

    /// What the wheel offers: up to now, and not before `earliest`.
    /// An earliest later than now (a phone with a clock ahead) would make the range invalid, so it is held at now.
    var wheelRange: ClosedRange<Date> { min(earliest ?? .distantPast, now)...now }

    /// The cap note lasts a few seconds: a later redraw drops it.
    static func limitNoteVisible(hitAt: Date?, now: Date) -> Bool { hitAt.map { now.timeIntervalSince($0) < 20 } ?? false }

    /// Seconds between repeats while a nudge button is held: starts at 0.30 s and speeds up to 0.05 s.
    static func repeatInterval(afterRepeats n: Int) -> Double { max(0.05, 0.30 - 0.025 * Double(n)) }
}


// MARK: The view

/// The one time control of the app (option B): the label and how long ago on the left, the large serif time on the right (tap for a wheel,
/// up to now), then [−5][−1][Now][+1][+5] (hold to repeat). Now has the card's colour as a stroke when the time is now; at the cap +1 and
/// +5 are dimmed and the line reads "now · can't be later". From the accessibility sizes the time drops under its label and Now gets its
/// own row.
struct TimeSelector: View {
    let label: String
    @Binding var date: Date
    /// The clock to count from (the store's), read when the view draws.
    let now: () -> Date
    var earliest: Date?
    /// Where the day and the "ago" line count from, when that is not `now` (the cap). nil: `now`.
    var reference: (() -> Date)?
    /// Accessibility id prefix: `<id>.open`, `<id>.readout`, `<id>.hint`, `<id>.minus5`, `<id>.minus1`, `<id>.now`, `<id>.plus1`, `<id>.plus5`.
    var id: String = "time"
    /// The card's colour, for Now's stroke: lavender for sleep, mint for feeds.
    var accent: Color = Theme.lavender
    /// The label and "7 h 45 min ago" on one line, the big time below it (the night card, whose labels are long).
    var timeBelow = false
    /// The calendar day the surrounding section heading already names, so repeating that day word beside the time is suppressed.
    var impliedDay: Date? = nil

    @State private var limitAt: Date?
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var wheelOpen = false
    @State private var wheelValue = Date()

    /// "When" for an instant (diaper, bottle, note), "Fell asleep" for a sleep, "Started" for a feed with an end.
    static func startLabel(type: String) -> String {
        switch type {
        case EventKind.sleep: "Fell asleep"
        case EventKind.breast: "Started"
        default: "When"
        }
    }

    /// From the accessibility sizes the time sits under its label (beside it, it would be cut).
    static func stacksTime(_ size: DynamicTypeSize) -> Bool { Theme.stacksRows(size) }

    /// What VoiceOver says for a nudge button.
    static func spokenStep(_ minutes: Int) -> String {
        let n = abs(minutes)
        return "\(n) minute\(n == 1 ? "" : "s") \(minutes < 0 ? "earlier" : "later")"
    }

    private func selection(at t: Date) -> TimeSelection {
        TimeSelection(value: date, now: t, earliest: earliest, reference: reference?(), impliedDay: impliedDay, limitHit: TimeSelection.limitNoteVisible(hitAt: limitAt, now: t))
    }

    var body: some View {
        // Redrawn every 30 s, so the line and the + buttons follow the clock in a sheet that stays open.
        TimelineView(.periodic(from: .now, by: 30)) { _ in
            let s = selection(at: now())
            VStack(alignment: .leading, spacing: 12) {
                readout(s)
                // from the accessibility sizes up, Now gets its own row: five buttons in one row broke it to "No / w"
                if Theme.stacksRows(typeSize) {
                    HStack(spacing: 8) {
                        NudgeButton(title: "−5", spoken: Self.spokenStep(-5), enabled: s.canSubtract, id: "\(id).minus5") { nudge(-5) }
                        NudgeButton(title: "−1", spoken: Self.spokenStep(-1), enabled: s.canSubtract, id: "\(id).minus1") { nudge(-1) }
                        NudgeButton(title: "+1", spoken: Self.spokenStep(1), enabled: s.canAdd, id: "\(id).plus1") { nudge(1) }
                        NudgeButton(title: "+5", spoken: Self.spokenStep(5), enabled: s.canAdd, id: "\(id).plus5") { nudge(5) }
                    }.glassGroup(8)
                    nowButton(s)
                } else {
                    HStack(spacing: 8) {
                        NudgeButton(title: "−5", spoken: Self.spokenStep(-5), enabled: s.canSubtract, id: "\(id).minus5") { nudge(-5) }
                        NudgeButton(title: "−1", spoken: Self.spokenStep(-1), enabled: s.canSubtract, id: "\(id).minus1") { nudge(-1) }
                        nowButton(s)
                        NudgeButton(title: "+1", spoken: Self.spokenStep(1), enabled: s.canAdd, id: "\(id).plus1") { nudge(1) }
                        NudgeButton(title: "+5", spoken: Self.spokenStep(5), enabled: s.canAdd, id: "\(id).plus5") { nudge(5) }
                    }.glassGroup(8)
                }
            }
        }
        // a popover on the iPhone too: the card stays in view under it
        .popover(isPresented: $wheelOpen, arrowEdge: .top) { wheel.presentationCompactAdaptation(.popover) }
    }

    /// The label and the line on the left, the large time on the right (it opens the wheel).
    @ViewBuilder private func readout(_ s: TimeSelection) -> some View {
        let labels = VStack(alignment: .leading, spacing: 2) {
            Text(label).font(Theme.ui(17, weight: .medium)).foregroundStyle(Theme.text).fixedSize(horizontal: false, vertical: true)
            Text(s.hint).font(Theme.ui(15)).foregroundStyle(s.hintWarns ? Theme.sun : Theme.sheetDim)
                .fixedSize(horizontal: false, vertical: true).accessibilityIdentifier("\(id).hint")
        }
        if timeBelow {
            VStack(alignment: .leading, spacing: 2) {
                // One line "label · hint"; when it would wrap (the largest text sizes) two lines "label" / "hint", so no "·" dangles at a line end.
                ViewThatFits(in: .horizontal) {
                    (Text(label).font(Theme.ui(17, weight: .medium)).foregroundStyle(Theme.text) + Text(" · ").font(Theme.ui(15)).foregroundStyle(Theme.sheetDim)
                        + Text(s.hint).font(Theme.ui(15)).foregroundStyle(s.hintWarns ? Theme.sun : Theme.sheetDim))
                        .lineLimit(1).fixedSize(horizontal: true, vertical: false)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(label).font(Theme.ui(17, weight: .medium)).foregroundStyle(Theme.text)
                        Text(s.hint).font(Theme.ui(15)).foregroundStyle(s.hintWarns ? Theme.sun : Theme.sheetDim)
                    }.fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .combine).accessibilityIdentifier("\(id).hint")
                timeButton(s)
            }.frame(maxWidth: .infinity, alignment: .leading)
        } else if Self.stacksTime(typeSize) {
            VStack(alignment: .leading, spacing: 4) { labels; timeButton(s) }.frame(maxWidth: .infinity, alignment: .leading)
        } else {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .center, spacing: 0) {
                    labels.fixedSize(horizontal: true, vertical: false)
                    Spacer(minLength: 8)
                    timeButton(s, fixedReadout: true)
                }
                VStack(alignment: .leading, spacing: 4) {
                    labels
                    timeButton(s)
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private func timeButton(_ s: TimeSelection, fixedReadout: Bool = false) -> some View {
        Button { wheelValue = min(date, now()); wheelOpen = true } label: {
            // at the accessibility sizes the day sits above the time ("Yester / day" would wrap beside it)
            let dayAbove = Self.stacksTime(typeSize)
            let dayText = s.dayLabel.map {
                Text($0).font(Theme.ui(15, weight: .semibold)).foregroundStyle(Theme.sun)
                    .lineLimit(1).fixedSize(horizontal: true, vertical: false)
            }
            VStack(alignment: .leading, spacing: 0) {
                if dayAbove, let dayText { dayText }
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    if !dayAbove, let dayText { dayText }
                    if fixedReadout {
                        Text(s.readout).font(Theme.display(40, weight: .semibold)).foregroundStyle(Theme.text)
                            .lineLimit(1).fixedSize(horizontal: true, vertical: false).accessibilityIdentifier("\(id).readout")
                    } else {
                        Text(s.readout).font(Theme.display(40, weight: .semibold)).foregroundStyle(Theme.text)
                            .lineLimit(1).minimumScaleFactor(0.6).accessibilityIdentifier("\(id).readout")
                    }
                    Image(systemName: "chevron.down").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.sheetDim)
                }
            }
            .frame(minHeight: 44).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(label) \(s.dayLabel.map { $0 + " " } ?? "")\(s.readout), \(s.hint)")
        .accessibilityHint("Opens a wheel to pick a time. Swipe up or down to change it by a minute.")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: _ = nudge(1)
            case .decrement: _ = nudge(-1)
            @unknown default: break
            }
        }
        .accessibilityIdentifier("\(id).open")
    }

    private func nowButton(_ s: TimeSelection) -> some View {
        Button { var x = selection(at: now()); x.setNow(); apply(x) } label: { Text("Now").lineLimit(1).frame(maxWidth: .infinity) }
            .buttonStyle(NudgeStyle(highlight: s.isNow, accent: accent)).accessibilityIdentifier("\(id).now")
            .accessibilityValue(s.isNow ? "Selected" : "")
    }

    /// One step. False when nothing moved, which stops a held button.
    @discardableResult
    private func nudge(_ minutes: Int) -> Bool { var x = selection(at: now()); let moved = x.nudge(minutes); apply(x); return moved }
    private func apply(_ x: TimeSelection) { date = x.value; limitAt = x.limitHit ? now() : nil }

    private var wheel: some View {
        let s = selection(at: now())
        return VStack(spacing: 6) {
            HStack {
                Text(label).font(Theme.ui(15, weight: .semibold)).foregroundStyle(Theme.text)
                Spacer()
                Button("Done") { var x = selection(at: now()); x.pick(wheelValue); apply(x); wheelOpen = false }
                    .font(Theme.ui(16, weight: .semibold)).foregroundStyle(accent).accessibilityIdentifier("\(id).wheelDone")
            }
            DatePicker("", selection: $wheelValue, in: s.wheelRange, displayedComponents: [.date, .hourAndMinute])
                .datePickerStyle(.wheel).labelsHidden().accessibilityIdentifier("\(id).wheel")
            Text(s.wheelNote).font(Theme.ui(13)).foregroundStyle(Theme.sheetDim)
        }
        .padding(16).frame(width: 340)
        .preferredColorScheme(.dark)
    }
}

/// A nudge or Now: a capsule of the shared light glass; the picked one (Now at now) has the card's colour as a 1.5 pt stroke; off at 32%.
struct NudgeStyle: ButtonStyle {
    var highlight = false
    var accent: Color = Theme.lavender
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(Theme.ui(18, weight: .semibold)).foregroundStyle(Theme.text).frame(minHeight: 48)
            .glassButton(highlight ? .selected(accent) : .plain, in: Capsule())   // off: the shared disabled look
        .opacity(configuration.isPressed ? 0.7 : 1)
    }
}

/// Repeats a step while a button is held, faster the longer it is held. It stops when told to, and by itself when a step moves nothing.
@MainActor final class HoldRepeater {
    var delay: Double = 0.4
    var interval: (Int) -> Double = { TimeSelection.repeatInterval(afterRepeats: $0) }
    private(set) var task: Task<Void, Never>?
    /// True once the hold has begun to repeat: the release is then not also a short press.
    private(set) var repeated = false
    var isRunning: Bool { task != nil }

    /// Starts the hold. `step` returns false when nothing moved.
    func start(_ step: @escaping () -> Bool) {
        stop(); repeated = false
        task = Task { [weak self] in
            guard let self else { return }
            try? await Task.sleep(for: .seconds(self.delay))
            var n = 0
            while !Task.isCancelled {
                self.repeated = true
                if !step() { break }
                try? await Task.sleep(for: .seconds(self.interval(n)))
                n += 1
            }
            if !Task.isCancelled { self.task = nil }
        }
    }

    func stop() { task?.cancel(); task = nil }
}

/// A nudge button: a short press moves once (when the finger lifts on the button); holding it repeats until the touch ends for any
/// reason: lifted, taken over by a scroll, the app going to the background, the button turning off, or the view going away.
struct NudgeButton: View {
    let title: String
    let spoken: String
    let enabled: Bool
    let id: String
    /// One step; false when nothing moved.
    let action: () -> Bool
    @State private var repeater = HoldRepeater()
    @State private var size = CGSize.zero
    /// True while a finger is down on the button. It resets by itself when the gesture ends or is cancelled.
    @GestureState private var pressing = false
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        Text(title).frame(maxWidth: .infinity)
            .font(Theme.ui(18, weight: .semibold))
            .foregroundStyle(Theme.text).frame(minHeight: 48)
            .glassButton(.plain, in: Capsule(), enabled: enabled)   // off: no glass, the label at 32% (+1 and +5 at now)
            .contentShape(Capsule())
            .onGeometryChange(for: CGSize.self) { $0.size } action: { size = $0 }
            .gesture(DragGesture(minimumDistance: 0)
                .updating($pressing) { _, state, _ in state = true }
                .onEnded { value in
                    // stop first: whatever else happens below, no step follows the lift
                    let wasRepeating = repeater.repeated
                    repeater.stop()
                    // a short press counts when the finger lifts on the button
                    if !wasRepeating, enabled, CGRect(origin: .zero, size: size).contains(value.location) { _ = action() }
                })
            .onChange(of: pressing) { _, down in
                if down, enabled { repeater.start(action) } else { repeater.stop() }
            }
            .onChange(of: enabled) { _, on in if !on { repeater.stop() } }
            .onChange(of: scenePhase) { _, _ in repeater.stop() }
            .onDisappear { repeater.stop() }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(spoken)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { if enabled { _ = action() } }
            .accessibilityIdentifier(id)
            .disabled(!enabled)
    }
}
