import SwiftUI

/// The state and the rules of the time selector, apart from the view so they can be tested.
/// `value` never goes past `now`, and never before `earliest` (an end is not before its start).
struct TimeSelection: Equatable {
    var value: Date
    var now: Date
    var earliest: Date?
    var calendar: Calendar = .current
    var locale: Locale = .current
    /// Set when a + press or a wheel pick would have passed now and stopped there. Cleared by the next change.
    private(set) var limitHit = false

    init(value: Date, now: Date, earliest: Date? = nil, calendar: Calendar = .current, locale: Locale = .current, limitHit: Bool = false) {
        self.limitHit = limitHit; self.value = value; self.now = now; self.earliest = earliest; self.calendar = calendar; self.locale = locale
    }

    private var shown: Date { min(value, now) }

    /// "2:38 PM"
    var readout: String {
        let f = DateFormatter()
        f.locale = locale; f.calendar = calendar; f.timeZone = calendar.timeZone
        f.dateStyle = .none; f.timeStyle = .short
        // The system puts a narrow no-break space before AM and PM.
        return f.string(from: shown).replacingOccurrences(of: "\u{202F}", with: " ")
    }

    /// nil for today, "Yesterday", or the weekday for older days.
    var dayLabel: String? {
        let d = shown
        if calendar.isDate(d, inSameDayAs: now) { return nil }
        if let y = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(d, inSameDayAs: y) { return "Yesterday" }
        let f = DateFormatter()
        f.locale = locale; f.calendar = calendar; f.timeZone = calendar.timeZone; f.setLocalizedDateFormatFromTemplate("EEE")
        return f.string(from: d)
    }

    /// "now", "12 min ago", "1 h 50 min ago", "2 h ago", "2 days ago"; "now · can't be later" right after the cap stopped a change.
    var hint: String {
        if limitHit { return "now · can't be later" }
        let minutes = Int(now.timeIntervalSince(shown) / 60)
        if minutes < 1 { return "now" }
        if minutes < 60 { return "\(minutes) min ago" }
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: shown), to: calendar.startOfDay(for: now)).day ?? 0
        if days >= 2 { return "\(days) days ago" }
        let h = minutes / 60, m = minutes % 60
        return m == 0 ? "\(h) h ago" : "\(h) h \(m) min ago"
    }

    /// The + buttons are off at now (to the minute).
    var canAdd: Bool { now.timeIntervalSince(value) >= 30 }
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

/// The one time control of the app: a big readout (tap for the wheel), -5 / -1 / Now / +1 / +5 (hold to repeat), never past now.
struct TimeSelector: View {
    let label: String
    @Binding var date: Date
    /// The clock to count from (the store's), read when the view draws.
    let now: () -> Date
    var earliest: Date?
    /// Accessibility id prefix: `<id>.readout`, `<id>.minus5`, `<id>.minus1`, `<id>.now`, `<id>.plus1`, `<id>.plus5`, `<id>.hint`.
    var id: String = "time"
    /// One row (−5 −1 the time +1 +5) under a small label line with Now: for the short cards (Stirring, Asleep, Awake, Back asleep).
    var compact = false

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

    /// What VoiceOver says for a nudge button.
    static func spokenStep(_ minutes: Int) -> String {
        let n = abs(minutes)
        return "\(n) minute\(n == 1 ? "" : "s") \(minutes < 0 ? "earlier" : "later")"
    }

    private func selection(at t: Date) -> TimeSelection {
        TimeSelection(value: date, now: t, earliest: earliest, limitHit: TimeSelection.limitNoteVisible(hitAt: limitAt, now: t))
    }

    var body: some View {
        // Redrawn every 30 s, so the hint and the + buttons follow the clock in a sheet that stays open.
        TimelineView(.periodic(from: .now, by: 30)) { _ in
            let s = selection(at: now())
            if compact { compactBody(s) } else {
            VStack(spacing: 10) {
                Button { wheelValue = min(date, now()); wheelOpen = true } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack {
                            Text(label).font(Theme.ui(14)).foregroundStyle(Theme.textDim)
                            Spacer(minLength: 4)
                            Text(s.hint).font(Theme.ui(14)).foregroundStyle(s.limitHit ? Theme.sun : Theme.textDim)
                                .oneLine().minimumScaleFactor(0.8).accessibilityIdentifier("\(id).hint")
                        }
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            if let day = s.dayLabel { Text(day).font(Theme.ui(16, weight: .medium)).foregroundStyle(Theme.sun) }
                            Text(s.readout).font(Theme.display(34, weight: .semibold)).foregroundStyle(Theme.text)
                                .lineLimit(1).minimumScaleFactor(0.6).accessibilityIdentifier("\(id).readout")
                            Spacer(minLength: 4)
                            Image(systemName: "chevron.down").font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.textDim)
                        }
                    }
                    .padding(.horizontal, 16).padding(.vertical, 12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Theme.card))
                    .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Theme.line))
                    .contentShape(Rectangle())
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

                // from the accessibility sizes up, Now gets its own row: five buttons in one row broke it to "No / w"
                if Theme.stacksRows(typeSize) {
                    HStack(spacing: 8) {
                        NudgeButton(title: "−5", spoken: Self.spokenStep(-5), enabled: s.canSubtract, id: "\(id).minus5") { nudge(-5) }
                        NudgeButton(title: "−1", spoken: Self.spokenStep(-1), enabled: s.canSubtract, id: "\(id).minus1") { nudge(-1) }
                        NudgeButton(title: "+1", spoken: Self.spokenStep(1), enabled: s.canAdd, id: "\(id).plus1") { nudge(1) }
                        NudgeButton(title: "+5", spoken: Self.spokenStep(5), enabled: s.canAdd, id: "\(id).plus5") { nudge(5) }
                    }
                    nowButton(s)
                } else {
                    HStack(spacing: 8) {
                        NudgeButton(title: "−5", spoken: Self.spokenStep(-5), enabled: s.canSubtract, id: "\(id).minus5") { nudge(-5) }
                        NudgeButton(title: "−1", spoken: Self.spokenStep(-1), enabled: s.canSubtract, id: "\(id).minus1") { nudge(-1) }
                        nowButton(s)
                        NudgeButton(title: "+1", spoken: Self.spokenStep(1), enabled: s.canAdd, id: "\(id).plus1") { nudge(1) }
                        NudgeButton(title: "+5", spoken: Self.spokenStep(5), enabled: s.canAdd, id: "\(id).plus5") { nudge(5) }
                    }
                }
            }
            }
        }
        .sheet(isPresented: $wheelOpen) { wheelSheet }
    }

    private func nowButton(_ s: TimeSelection) -> some View {
        Button { var x = selection(at: now()); x.setNow(); apply(x) } label: { Text("Now").lineLimit(1).frame(maxWidth: .infinity) }
            .buttonStyle(NudgeStyle(highlight: !s.canAdd)).accessibilityIdentifier("\(id).now")
    }

    /// The compact layout: "Fell asleep · 5 min ago   Now" over [−5][−1][ 2:05 AM ][+1][+5]; the time opens the wheel. From the accessibility
    /// sizes up, the time has its own row over [−5][−1][+1][+5]: squeezed between them it broke to "2:10 / PM".
    @ViewBuilder private func compactBody(_ s: TimeSelection) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text(label).font(Theme.ui(14)).foregroundStyle(Theme.textDim)
                Text("· \(s.hint)").font(Theme.ui(14)).foregroundStyle(s.limitHit ? Theme.sun : Theme.textDim)
                    .oneLine().minimumScaleFactor(0.8).accessibilityIdentifier("\(id).hint")
                Spacer(minLength: 4)
                if s.canAdd {
                    Button("Now") { var x = selection(at: now()); x.setNow(); apply(x) }
                        .font(Theme.ui(14, weight: .semibold)).foregroundStyle(Theme.lavender).accessibilityIdentifier("\(id).now")
                }
            }
            if Theme.stacksRows(typeSize) {
                compactReadout(s)
                HStack(spacing: 6) {
                    NudgeButton(title: "−5", spoken: Self.spokenStep(-5), enabled: s.canSubtract, id: "\(id).minus5") { nudge(-5) }
                    NudgeButton(title: "−1", spoken: Self.spokenStep(-1), enabled: s.canSubtract, id: "\(id).minus1") { nudge(-1) }
                    NudgeButton(title: "+1", spoken: Self.spokenStep(1), enabled: s.canAdd, id: "\(id).plus1") { nudge(1) }
                    NudgeButton(title: "+5", spoken: Self.spokenStep(5), enabled: s.canAdd, id: "\(id).plus5") { nudge(5) }
                }
            } else {
            HStack(spacing: 6) {
                NudgeButton(title: "−5", spoken: Self.spokenStep(-5), enabled: s.canSubtract, id: "\(id).minus5") { nudge(-5) }.frame(width: 52)
                NudgeButton(title: "−1", spoken: Self.spokenStep(-1), enabled: s.canSubtract, id: "\(id).minus1") { nudge(-1) }.frame(width: 52)
                compactReadout(s)
                NudgeButton(title: "+1", spoken: Self.spokenStep(1), enabled: s.canAdd, id: "\(id).plus1") { nudge(1) }.frame(width: 52)
                NudgeButton(title: "+5", spoken: Self.spokenStep(5), enabled: s.canAdd, id: "\(id).plus5") { nudge(5) }.frame(width: 52)
            }
            }
        }
    }

    /// The time between the nudges (or on its own row): it opens the wheel, and never wraps.
    private func compactReadout(_ s: TimeSelection) -> some View {
                Button { wheelValue = min(date, now()); wheelOpen = true } label: {
                    HStack(spacing: 4) {
                        if let day = s.dayLabel { Text(day).font(Theme.ui(13, weight: .medium)).foregroundStyle(Theme.sun) }
                        Text(s.readout).font(Theme.display(22, weight: .semibold)).foregroundStyle(Theme.text)
                            .lineLimit(1).minimumScaleFactor(0.6).accessibilityIdentifier("\(id).readout")
                    }
                    .frame(maxWidth: .infinity, minHeight: 48)
                    .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Theme.card))
                    .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Theme.line))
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

    /// One step. False when nothing moved, which stops a held button.
    @discardableResult
    private func nudge(_ minutes: Int) -> Bool { var x = selection(at: now()); let moved = x.nudge(minutes); apply(x); return moved }
    private func apply(_ x: TimeSelection) { date = x.value; limitAt = x.limitHit ? now() : nil }

    private var wheelSheet: some View {
        let range = selection(at: now()).wheelRange
        return NavigationStack {
            VStack(spacing: 8) {
                DatePicker("", selection: $wheelValue, in: range, displayedComponents: [.date, .hourAndMinute])
                    .datePickerStyle(.wheel).labelsHidden().accessibilityIdentifier("\(id).wheel")
                Text("Up to now, \(TimeSelection(value: now(), now: now()).readout).").font(Theme.ui(13)).foregroundStyle(Theme.textDim)
            }
            .padding(.horizontal)
            .navigationTitle(label).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { wheelOpen = false } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { var x = selection(at: now()); x.pick(wheelValue); apply(x); wheelOpen = false }.accessibilityIdentifier("\(id).wheelDone")
                }
            }
        }
        .presentationDetents([.height(360)])
        .preferredColorScheme(.dark)
    }
}

struct NudgeStyle: ButtonStyle {
    var highlight = false
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(Theme.ui(18, weight: .semibold))
            .foregroundStyle(enabled ? Theme.text : Theme.textDim.opacity(0.4))
            .frame(minHeight: 48)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(highlight ? Theme.cardHi : Theme.card))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(highlight ? Theme.lavender : Theme.line))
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
            .foregroundStyle(enabled ? Theme.text : Theme.textDim.opacity(0.4))
            .frame(minHeight: 48)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Theme.card))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Theme.line))
            .contentShape(Rectangle())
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
