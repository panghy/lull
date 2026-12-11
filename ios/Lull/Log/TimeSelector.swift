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

    mutating func nudge(_ minutes: Int) {
        let target = value.addingTimeInterval(Double(minutes) * 60)
        limitHit = false
        set(target)
    }

    mutating func setNow() { value = now; limitHit = false }

    /// A pick on the wheel.
    mutating func pick(_ d: Date) { limitHit = false; set(d) }

    private mutating func set(_ d: Date) {
        if d > now { value = now; limitHit = true; return }
        if let earliest, d < earliest { value = earliest; return }
        value = d
    }

    /// What the wheel offers: up to now, and not before `earliest`.
    var wheelRange: ClosedRange<Date> { (earliest ?? .distantPast)...now }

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

    @State private var limitNote = false
    @State private var wheelOpen = false
    @State private var wheelValue = Date()

    private var selection: TimeSelection { TimeSelection(value: date, now: now(), earliest: earliest, limitHit: limitNote) }

    var body: some View {
        let s = selection
        VStack(spacing: 10) {
            Button { wheelValue = min(date, now()); wheelOpen = true } label: {
                VStack(alignment: .leading, spacing: 4) {
                    Text(label).font(Theme.ui(14)).foregroundStyle(Theme.textDim)
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        if let day = s.dayLabel { Text(day).font(Theme.ui(16, weight: .medium)).foregroundStyle(Theme.sun) }
                        Text(s.readout).font(Theme.display(34, weight: .semibold)).foregroundStyle(Theme.text)
                            .accessibilityIdentifier("\(id).readout")
                        Spacer(minLength: 4)
                        Text(s.hint).font(Theme.ui(14)).foregroundStyle(s.limitHit ? Theme.sun : Theme.textDim)
                            .lineLimit(1).minimumScaleFactor(0.8).accessibilityIdentifier("\(id).hint")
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
            .accessibilityHint("Opens a wheel to pick a time")
            .accessibilityIdentifier("\(id).open")

            HStack(spacing: 8) {
                NudgeButton(title: "−5", enabled: s.canSubtract, id: "\(id).minus5") { nudge(-5) }
                NudgeButton(title: "−1", enabled: s.canSubtract, id: "\(id).minus1") { nudge(-1) }
                Button { var x = selection; x.setNow(); apply(x) } label: { Text("Now").frame(maxWidth: .infinity) }
                    .buttonStyle(NudgeStyle(highlight: !s.canAdd)).accessibilityIdentifier("\(id).now")
                NudgeButton(title: "+1", enabled: s.canAdd, id: "\(id).plus1") { nudge(1) }
                NudgeButton(title: "+5", enabled: s.canAdd, id: "\(id).plus5") { nudge(5) }
            }
        }
        .sheet(isPresented: $wheelOpen) { wheelSheet }
    }

    private func nudge(_ minutes: Int) { var x = selection; x.nudge(minutes); apply(x) }
    private func apply(_ x: TimeSelection) { date = x.value; limitNote = x.limitHit }

    private var wheelSheet: some View {
        let range = selection.wheelRange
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
                    Button("Done") { var x = selection; x.pick(wheelValue); apply(x); wheelOpen = false }.accessibilityIdentifier("\(id).wheelDone")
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

/// A nudge button: one press moves once; holding it repeats, faster the longer it is held.
struct NudgeButton: View {
    let title: String
    let enabled: Bool
    let id: String
    let action: () -> Void
    @State private var holding: Task<Void, Never>?

    var body: some View {
        Text(title).frame(maxWidth: .infinity)
            .font(Theme.ui(18, weight: .semibold))
            .foregroundStyle(enabled ? Theme.text : Theme.textDim.opacity(0.4))
            .frame(minHeight: 48)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Theme.card))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Theme.line))
            .contentShape(Rectangle())
            .onTapGesture { if enabled { action() } }
            .onLongPressGesture(minimumDuration: 0.4, maximumDistance: 40, perform: {}, onPressingChanged: { pressing in
                holding?.cancel(); holding = nil
                guard pressing, enabled else { return }
                holding = Task {
                    try? await Task.sleep(for: .seconds(0.4))
                    var n = 0
                    while !Task.isCancelled {
                        action()
                        try? await Task.sleep(for: .seconds(TimeSelection.repeatInterval(afterRepeats: n)))
                        n += 1
                    }
                }
            })
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(title.replacingOccurrences(of: "−", with: "minus ").replacingOccurrences(of: "+", with: "plus ") + " minutes")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { if enabled { action() } }
            .accessibilityIdentifier(id)
            .opacity(enabled ? 1 : 0.9)
    }
}
