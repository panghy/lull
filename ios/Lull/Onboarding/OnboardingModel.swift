import Foundation
import Observation

/// What the parent types about the baby. Becomes the body of `PATCH /api/baby`.
struct BabyDraft: Equatable {
    var name = ""
    /// Choosing a date (or the picker moving it) counts as choosing: the default is only a starting point,
    /// and the plan depends on his age, so an untouched date must not pass silently.
    var birthDate: Date { didSet { birthDateChosen = true } }
    var birthDateChosen = false
    var hasDueDate = false
    var dueDate: Date
    /// `breast`, `pumped`, `formula`, `solids` (any mix).
    var feeding: Set<String> = []
    /// Required: he, she or they.
    var pronoun: Pronoun?
    /// The dream feed switch on the baby's card in Settings: on is "open", off is "off" (and a baby with none shows off).
    var dreamFeedOn = false
    /// How the switch stood when the card opened: only a change is sent.
    var initialDreamFeedOn = false

    static let maxAgeMonths = 24
    /// A due date further than this from the birth date is probably a typo.
    static let maxDueGapWeeks = 12

    init(now: Date, calendar: Calendar) {
        birthDate = calendar.date(byAdding: .weekOfYear, value: -12, to: now) ?? now
        dueDate = birthDate
    }

    /// The Gregorian calendar in the phone's time zone. The server wants Gregorian `YYYY-MM-DD`: a Buddhist, Japanese,
    /// Persian or Islamic phone calendar would write the year as 2569, 0008, 1405 or 1448.
    static func gregorian(like calendar: Calendar) -> Calendar {
        var g = Calendar(identifier: .gregorian)
        g.timeZone = calendar.timeZone
        g.locale = Locale(identifier: "en_US_POSIX")
        return g
    }

    /// A calendar day as `YYYY-MM-DD`, Gregorian, in the phone's time zone (a birth at 11:50 pm is that day).
    static func day(_ d: Date, calendar: Calendar) -> String {
        let p = gregorian(like: calendar).dateComponents([.year, .month, .day], from: d)
        return String(format: "%04d-%02d-%02d", p.year ?? 1970, p.month ?? 1, p.day ?? 1)
    }

    func fields(calendar: Calendar) -> BabyFields {
        BabyFields(name: name.trimmingCharacters(in: .whitespacesAndNewlines), birthDate: Self.day(birthDate, calendar: calendar),
                   dueDate: hasDueDate ? Self.day(dueDate, calendar: calendar) : nil, feedingTypes: feeding.sorted(), pronoun: pronoun,
                   dreamFeed: dreamFeedOn == initialDreamFeedOn ? nil : (dreamFeedOn ? .open : .off))
    }

    func validationError(now: Date, calendar phone: Calendar) -> String? {
        let calendar = Self.gregorian(like: phone)
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let ref = BabyRef(name: n, pronoun: pronoun ?? .they)
        if n.isEmpty { return OnboardingText.addName(ref) }
        // The server counts UTF-16 units, not characters: 20 family emoji are 20 characters and over 100 units.
        if n.utf16.count > 100 { return "That name is too long." }
        if pronoun == nil { return OnboardingText.choosePronoun }
        if !birthDateChosen { return OnboardingText.chooseBirthDate(ref) }
        if calendar.startOfDay(for: birthDate) > calendar.startOfDay(for: now) { return OnboardingText.birthDateInFuture(ref) }
        if let limit = calendar.date(byAdding: .month, value: -Self.maxAgeMonths, to: now), birthDate < limit {
            return "Lull plans for babies up to \(Self.maxAgeMonths) months old."
        }
        if hasDueDate {
            let gap = abs(dueDate.timeIntervalSince(birthDate))
            if gap > Double(Self.maxDueGapWeeks) * 7 * 86_400 { return OnboardingText.dueFar(ref) }
        }
        if feeding.isEmpty { return OnboardingText.pickFed(ref) }
        return nil
    }
}

struct NapDraft: Identifiable, Equatable {
    var id = UUID()
    var start: Date
    var end: Date?
    var stillAsleep: Bool
}

/// "What has happened today?": last night and today's naps, written with the normal event writes.
struct BackfillDraft: Equatable {
    var includeNight = true
    var bedtime: Date
    var wakeTime: Date
    var naps: [NapDraft] = []
    /// One free-text line, sent to the chat when the server has one.
    var freeText = ""

    init(now: Date, calendar: Calendar) {
        // Just after midnight "today" has barely begun: last night is not over, so nothing is filled in for it.
        includeNight = calendar.component(.hour, from: now) >= 6
        let seven = calendar.date(bySettingHour: 7, minute: 0, second: 0, of: now) ?? now
        wakeTime = seven <= now ? seven : now.addingTimeInterval(-30 * 60)
        let yesterday = calendar.date(byAdding: .day, value: -1, to: wakeTime) ?? wakeTime.addingTimeInterval(-86_400)
        bedtime = calendar.date(bySettingHour: 19, minute: 30, second: 0, of: yesterday) ?? yesterday
    }

    static let maxNight: TimeInterval = 16 * 3600
    /// Phone clock 18:00–05:59 (the phone's time zone).
    static func isNight(now: Date, calendar: Calendar) -> Bool {
        let h = calendar.component(.hour, from: now)
        return h >= 18 || h < 6
    }

    /// The two time pickers show the hour and minute only, so they keep the day they had. Bedtime is the latest
    /// moment with that time of day before the wake-up: 00:30 is after midnight the same morning, 19:30 is yesterday.
    func settled(calendar: Calendar) -> BackfillDraft {
        var s = self
        let t = calendar.dateComponents([.hour, .minute], from: bedtime)
        if var c = calendar.date(bySettingHour: t.hour ?? 0, minute: t.minute ?? 0, second: 0, of: wakeTime) {
            if c >= wakeTime { c = calendar.date(byAdding: .day, value: -1, to: c) ?? c.addingTimeInterval(-86_400) }
            s.bedtime = c
        }
        return s
    }

    func validationError(now: Date, calendar: Calendar, baby: BabyRef = .they) -> String? {
        let slack: TimeInterval = 5 * 60
        let wakeTime = settled(calendar: calendar).wakeTime
        if includeNight {
            if wakeTime.timeIntervalSince(settled(calendar: calendar).bedtime) > Self.maxNight { return "A night is not longer than 16 hours. Check the bedtime." }
            if wakeTime > now.addingTimeInterval(slack) { return "The wake-up is in the future." }
        }
        let sorted = naps.sorted { $0.start < $1.start }
        for (i, n) in sorted.enumerated() {
            if n.start > now.addingTimeInterval(slack) { return "A nap starts in the future." }
            if includeNight, n.start < wakeTime { return OnboardingText.napBeforeWake(baby) }
            if n.stillAsleep {
                if i != sorted.count - 1 { return "Only the last nap can still be going." }
            } else {
                guard let end = n.end else { return "A nap needs an end, or mark it as still asleep." }
                if end <= n.start { return "A nap ends before it starts." }
                if end > now.addingTimeInterval(slack) { return "A nap ends in the future." }
            }
            if i > 0, let prevEnd = sorted[i - 1].end, n.start < prevEnd { return "Two naps overlap." }
        }
        return nil
    }
}

/// The first-run flow after sign-in (spec section 7, no QR): baby, key, model and reasoning, the model's questions,
/// today's back-fill, the first plan, and the notification permission. The view only shows `step`.
@MainActor @Observable final class OnboardingModel {
    enum Step: Int, CaseIterable { case baby, planPicker, key, model, questions, backfill, plan, notifications }
    enum Path: Equatable { case managed, byok, free }
    enum PlanState: Equatable { case idle, working, ready, notReady }

    let store: AppStore
    let api: APIClient
    let billing: BillingManager?
    let calendar: Calendar
    let now: () -> Date
    let requestNotifications: () async -> Bool
    /// Signs the parent out (a wrong Apple ID): there is no other way out of onboarding.
    let signOut: () async -> Void
    /// Sends the tool manifest to the server. The planner gives the model only the tools a device lists, so this
    /// goes first: before the questions and the plan.
    let registerDevice: () async -> Void

    var step: Step = .baby
    private(set) var path: Path
    private(set) var planPickerSkipped: Bool
    private(set) var subscribedInOnboarding = false
    var busy = false
    /// What the parent sees under the buttons. Never set for routes the server does not have yet.
    var error: String?

    var baby: BabyDraft

    var keyText = ""
    var settings: SettingsDTO?
    /// Names of models chosen from the full list, so the row shows the name and not the id.
    var chosenNames: [String: String] = [:]
    var chosenModel: String? { didSet { if oldValue != chosenModel { toolWarning = false } } }
    var reasoning = "medium"
    /// Onboarding offers three levels; "off" is shown too when the server already has it (the parent chose it before).
    var reasoningOptions: [String] { settings?.reasoning == "off" || reasoning == "off" ? ["off", "low", "medium", "high"] : ["low", "medium", "high"] }
    var toolWarning = false
    /// The server cannot take a key yet (no settings route): the parent may go on and add it in Settings later.
    var canSkipForNow = false

    var questionSet: QuestionDTO?
    var questionIndex = 0
    var questionAnswers: [QuestionAnswer] = []
    var questionsSkipped = false
    /// The question set was sent (or the server says it is closed): never send it again after Back and forward.
    var answersSent = false

    /// The line under "Thank you": what is happening, not "Sending…" next to an error.
    var sendingSubtitle: String { error != nil && !busy ? "Your answers were not sent." : "Sending your answers…" }

    var backfill: BackfillDraft
    private var backfillWritten = false

    // MARK: Night (LUL-121)

    /// What the "Right now" card offers. Nothing is preselected.
    enum NightChoice: String, CaseIterable {
        case asleep, awake, notInBed, upForDay
        /// 18:00–05:59 is night. Awake in the night: 18:00–04:59 (a wake at 5:00 or later closes the night on the server). Not in bed
        /// yet: 18:00–23:59. Up for the day: 04:00–05:59.
        static func visible(now: Date, calendar: Calendar) -> [NightChoice] {
            guard BackfillDraft.isNight(now: now, calendar: calendar) else { return [] }
            let h = calendar.component(.hour, from: now)
            var o: [NightChoice] = [.asleep]
            if h >= 18 || h < 5 { o.append(.awake) }
            if h >= 18 { o.append(.notInBed) }
            if h >= 4 && h < 6 { o.append(.upForDay) }
            return o
        }
    }
    /// Night by the phone's clock, and from the moment a choice is made until the step ends (05:58 Asleep, Continue at 06:00, still writes the night).
    var nightMode: Bool { nightAnchor != nil || BackfillDraft.isNight(now: now(), calendar: calendar) }
    private var nightAnchor: Date?
    var nightChoices: [NightChoice] { NightChoice.visible(now: nightAnchor ?? now(), calendar: calendar) }
    var nightChoice: NightChoice?
    /// "Down for the night at" and "Woke at".
    var downAt: Date
    var wokeAt: Date
    var lastFeed: Date?
    /// The parent opened (or closed) the feed row by hand; nil follows the baby's age.
    private var feedRowTouched: Bool?
    private var downTouched = false
    private var wokeTouched = false
    private var nightLineKept = false

    /// Babies 56 days or younger (corrected by the due date): the feed row is open by default.
    var feedRowOpenByDefault: Bool {
        let ref = baby.hasDueDate ? baby.dueDate : baby.birthDate
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: ref), to: calendar.startOfDay(for: now())).day ?? 0
        return days <= 56
    }
    var feedRowOpen: Bool { feedRowTouched ?? feedRowOpenByDefault }
    /// The "Last feed" row sits under the card for every choice except "Not in bed yet" (and beside a sleep that is already open).
    var showsFeedRow: Bool {
        guard nightMode else { return false }
        if let c = nightChoice { return c != .notInBed }
        return existingOpenSleep != nil
    }

    /// The baby's open sleep, if one exists already (Add baby after a restart, or an account with a sleep going): onboarding opens at most one.
    var existingOpenSleep: EventDTO? { currentEvents.filter { $0.type == EventKind.sleep && $0.end == nil && !$0.deleted }.max { $0.start < $1.start } }
    private var currentEvents: [EventDTO] { adding ? (addedBaby.map { store.events(ofBaby: $0.id) } ?? []) : store.events }

    var canContinueBackfill: Bool { !nightMode || nightChoice != nil || existingOpenSleep != nil }
    static let nightMaxAgo: TimeInterval = 16 * 3600
    var downAtEarliest: Date { now().addingTimeInterval(-Self.nightMaxAgo) }
    var wokeAtEarliest: Date { downAt }

    /// 7:30 PM of the evening that just passed (today's after 7:30 PM, yesterday's after midnight); earlier than 7:30 PM, 15 minutes ago.
    static func defaultDownAt(now: Date, calendar: Calendar) -> Date {
        let h = calendar.component(.hour, from: now)
        let day = h < 6 ? (calendar.date(byAdding: .day, value: -1, to: now) ?? now.addingTimeInterval(-86_400)) : now
        let seven30 = calendar.date(bySettingHour: 19, minute: 30, second: 0, of: day) ?? now
        return seven30 <= now ? seven30 : now.addingTimeInterval(-15 * 60)
    }

    /// Down and Woke follow the clock until the parent sets them: refreshed when the step shows and when a choice is made.
    func refreshNightDefaults() {
        guard nightMode else { return }
        let t = nightAnchor ?? now()
        if !downTouched { downAt = Self.defaultDownAt(now: t, calendar: calendar); defaultDownAt = downAt }
        if !wokeTouched { wokeAt = t.addingTimeInterval(-5 * 60) }
    }
    func chooseNight(_ c: NightChoice) {
        guard nightChoices.contains(c) else { return }
        if nightAnchor == nil { refreshNightDefaults(); nightAnchor = now() }
        nightChoice = c
        if c == .notInBed { napsOpen = true }
        backfill.includeNight = c == .upForDay
        error = nil
    }
    func setDownAt(_ d: Date) { downAt = d; downTouched = true; if wokeAt <= d { wokeAt = max(d, min(now(), d.addingTimeInterval(300))) } }
    func setWokeAt(_ d: Date) { wokeAt = d; wokeTouched = true }
    func setLastFeed(_ d: Date) { lastFeed = d; feedRowTouched = true }
    func feedNotSure() { lastFeed = nil }
    func feedingNow() { setLastFeed(now()) }
    /// The "Add last feed" chip of an older baby: opens the row with a starting time.
    /// "Add today's naps" is open: always for "Not in bed yet" (its only question), else when the parent opens it.
    var napsOpen = false
    /// The line under the one-line box: about the night at night (except "Not in bed yet"), else the nap example.
    var oneLineExample: String {
        nightMode && nightChoice != .notInBed ? OnboardingText.nightExample : OnboardingText.example(babyRef)
    }
    /// When the plan wants the baby up: the same field the ring's end reads (the close of the morning window).
    static func morningWake(of row: PlanRow?) -> Date? { row?.gradient.flatMap { $0.mustWakeBy ?? $0.shouldWakeBy } }
    func addLastFeed() { feedRowTouched = true; if lastFeed == nil { lastFeed = now().addingTimeInterval(-30 * 60) } }

    /// The night card's checks (before the shared nap checks). "A nap can't be after bedtime."
    private func nightValidationError() -> String? {
        let t = now(), slack: TimeInterval = 5 * 60
        var bedtime: Date?
        switch nightChoice {
        case .asleep, .awake:
            if downAt > t.addingTimeInterval(slack) { return "Bedtime is in the future." }
            if downAt < downAtEarliest.addingTimeInterval(-slack) { return "A night is not longer than 16 hours. Check the bedtime." }
            if nightChoice == .awake {
                if wokeAt <= downAt { return "The wake-up is before bedtime." }
                if wokeAt > t.addingTimeInterval(slack) { return "The wake-up is in the future." }
            }
            bedtime = existingOpenSleep?.start ?? downAt
        case .upForDay:
            let d = backfill.settled(calendar: calendar)
            if d.wakeTime.timeIntervalSince(d.bedtime) > BackfillDraft.maxNight { return "A night is not longer than 16 hours. Check the bedtime." }
            if d.wakeTime > t.addingTimeInterval(slack) { return "The wake-up is in the future." }
            bedtime = d.bedtime
        case nil: bedtime = existingOpenSleep?.start
        default: break
        }
        if nightChoice == .upForDay, backfill.naps.contains(where: { $0.start >= backfill.settled(calendar: calendar).wakeTime }) { return OnboardingText.napAfterWake(babyRef) }
        if let bed = bedtime, backfill.naps.contains(where: { $0.start >= bed || ($0.end ?? .distantFuture) > bed }) { return OnboardingText.napAfterBedtime }
        if showsFeedRow, let f = lastFeed, f > t.addingTimeInterval(slack) { return "The last feed is in the future." }
        return nil
    }

    var planState: PlanState = .idle
    var planSummary: String?

    // MARK: Adding another baby

    /// Settings → Add baby: the same card and the question and today steps, for a new baby. The key, the model and the
    /// notifications belong to the account and are skipped. Every request is about the new baby, not the one on screen.
    let adding: Bool
    @ObservationIgnored var telemetry: Telemetry = .shared
    @ObservationIgnored private var startedTracked = false
    @ObservationIgnored private var babyAddedTracked = false

    /// The first-run flow opened (once per screen; Add baby is not onboarding).
    func trackStarted() {
        guard !adding, !startedTracked else { return }
        startedTracked = true
        telemetry.track(.onboardingStarted)
    }

    private func trackBabyAdded() {
        guard !babyAddedTracked else { return }
        babyAddedTracked = true
        telemetry.track(.babyAdded(source: adding ? .addBaby : .onboarding))
    }
    /// The new baby, once the server has it.
    private(set) var addedBaby: BabyDTO?
    /// Made on the phone, so a retry of `POST /babies` returns the same baby instead of a second one. Kept on the phone until the
    /// server's answer arrives, so closing the sheet after a lost answer and adding again does not make a second baby.
    private let newBabyID: String
    static let pendingAddKey = "addingBabyID"
    var isFreeMode: Bool { billing?.isFree == true }

    /// Path-aware sequence of steps shown in the header dots and used for Back navigation.
    var activeSteps: [Step] {
        if adding {
            return isFreeMode ? [.baby] : [.baby, .questions, .backfill, .plan]
        }
        let prefix: [Step] = planPickerSkipped ? [.baby] : [.baby, .planPicker]
        switch path {
        case .managed: return prefix + [.questions, .backfill, .plan, .notifications]
        case .byok: return prefix + [.key, .model, .questions, .backfill, .plan, .notifications]
        case .free: return prefix
        }
    }

    var stepIndex: Int { activeSteps.firstIndex(of: step) ?? 0 }
    var totalSteps: Int { activeSteps.count }

    /// The steps of the add flow, as its bar shows them: 1 About the baby, 2 Questions, 3 Today so far.
    let addSteps: [Step] = [.baby, .questions, .backfill]
    var addStepNumber: Int { (addSteps.firstIndex(of: step) ?? addSteps.count - 1) + 1 }
    var canContinueBaby: Bool { baby.validationError(now: now(), calendar: calendar) == nil }
    /// Set when the new baby's first plan is ready (or could not be made): the parent says whether to show it now.
    var askShowNewBaby = false
    private(set) var addFinished = false

    private var addedName: String? { BabyLook.name(addedBaby?.name) ?? BabyLook.name(baby.name) }
    var showNewBabyTitle: String {
        if isFreeMode { return AddBabyText.title(newName: addedName, planReady: false) }
        return AddBabyText.title(newName: addedName, planReady: planState == .ready)
    }
    var showNewBabyMessage: String { AddBabyText.message(newName: addedName, current: store.ref) }
    var showNewBabyButton: String { AddBabyText.show(newName: addedName) }
    var stayTitle: String { AddBabyText.stay(current: store.ref) }

    /// Show the new baby on Home now, or stay with the one on screen.
    func finishAdding(show: Bool) {
        if show, let id = addedBaby?.id { store.switchBaby(to: id) }
        askShowNewBaby = false
        addFinished = true
    }

    /// After the plan step: the notifications (first run), or the question whether to show the new baby.
    func afterPlan() { if adding { askShowNewBaby = true } else { step = .notifications } }

    /// How the steps say the baby: the new one while adding, else the one on screen.
    var babyRef: BabyRef { adding ? BabyRef(name: BabyLook.name(baby.name), pronoun: baby.pronoun ?? .they) : store.ref }

    /// The baby the requests are about: the new one while adding, else the one on screen.
    private var scopeID: String? { adding ? addedBaby?.id : store.currentBabyID }
    private func scoped<T>(_ op: () async throws -> T) async rethrows -> T {
        try await BabyScope.$current.withValue(scopeID) { try await op() }
    }

    init(store: AppStore, api: APIClient, calendar: Calendar = .current, now: @escaping () -> Date = { Date() },
         requestNotifications: @escaping () async -> Bool, registerDevice: @escaping () async -> Void = {},
         signOut: @escaping () async -> Void = {}, billing: BillingManager? = nil, adding: Bool = false) {
        let calendar = BabyDraft.gregorian(like: calendar)
        self.adding = adding
        self.billing = billing
        if billing == nil {
            // Legacy callers without billing follow the direct BYOK sequence.
            self.path = .byok
            self.planPickerSkipped = true
        } else {
            self.path = .managed
            self.planPickerSkipped = false
        }
        if adding {
            let pending = store.blob(Self.pendingAddKey, String.self)
            newBabyID = pending ?? UUID().uuidString.lowercased()
            if pending == nil { store.saveBlob(Self.pendingAddKey, newBabyID) }
        } else { newBabyID = "" }
        self.store = store; self.api = api; self.calendar = calendar; self.now = now
        self.requestNotifications = requestNotifications; self.registerDevice = registerDevice; self.signOut = signOut
        baby = BabyDraft(now: now(), calendar: calendar)
        let fresh = BackfillDraft(now: now(), calendar: calendar)
        backfill = fresh
        defaultBackfill = fresh
        let down = Self.defaultDownAt(now: now(), calendar: calendar)
        downAt = down; defaultDownAt = down
        wokeAt = now().addingTimeInterval(-5 * 60)
    }

    // MARK: Navigation

    /// True while the answers are on the wire (up to two minutes): Back is off, so the answer cannot land on another step.
    private(set) var sendingAnswers = false
    var canGoBack: Bool {
        guard !sendingAnswers else { return false }
        // Adding: the new baby exists from the first step on, so Back stays inside the questions.
        if adding { return step == .questions && questionSet != nil && !questionsSkipped && questionIndex > 0 && !busy }
        return [.planPicker, .key, .model, .questions, .backfill].contains(step)
    }

    private var stepBeforeQuestions: Step {
        if path == .byok { return .model }
        return (planPickerSkipped || subscribedInOnboarding) ? .baby : .planPicker
    }

    func back() {
        guard !sendingAnswers else { return }
        pendingConnectedKey = nil
        switch step {
        case .planPicker: step = .baby
        case .key: step = (planPickerSkipped || subscribedInOnboarding) ? .baby : .planPicker
        case .model: step = .key
        case .questions:
            // Inside the question set, Back reopens the previous question and drops its answer. Only the first
            // question (or the wait for the set) goes back to the preceding step for this path.
            if questionSet != nil, !questionsSkipped, questionIndex > 0, !busy {
                questionIndex -= 1
                if questionAnswers.count > questionIndex { questionAnswers.removeLast(questionAnswers.count - questionIndex) }
            } else { step = stepBeforeQuestions }
        case .backfill:
            // One step at a time. Questions that were sent are not asked again: today goes back to the step before questions.
            // Unsent ones (the send failed or was skipped) are reopened, last one first.
            if let set = questionSet, !questionsSkipped, !set.items.isEmpty, !answersSent {
                questionIndex = set.items.count - 1
                if questionAnswers.count > questionIndex { questionAnswers.removeLast(questionAnswers.count - questionIndex) }
                step = .questions
            } else { step = stepBeforeQuestions }
        default: break
        }
        error = nil
    }

    // The today step changes the draft only through these, one source of truth for the time pickers and the buttons.

    /// Times count as entered once a nap is added (at night, only naps count) or the daytime night's times differ from the defaults.
    var timesEntered: Bool {
        if nightMode { return !backfill.naps.isEmpty }
        return !backfill.naps.isEmpty
            || (backfill.includeNight && (backfill.bedtime != defaultBackfill.bedtime || backfill.wakeTime != defaultBackfill.wakeTime))
    }
    /// The parent wrote a line and entered no time: the night on screen is only the default, so it is not written.
    var lineOnly: Bool { !timesEntered && !backfill.freeText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    /// Set by Continue when there is both a line and a time: the parent picks one. Nothing asks while a picker is in use.
    var askWhichToKeep = false
    func chooseTimes() async { keepTimes(); askWhichToKeep = false; await writeBackfill() }
    func chooseLine() async { keepLine(); askWhichToKeep = false; await writeBackfill() }
    /// The one-line box shows while no time was entered. With text in it and a time entered, `lineConflict` asks which to keep.
    var oneLineVisible: Bool { !timesEntered }
    var oneLineDisabledHint: String {
        nightMode
            ? "You added naps, so the one-line box is off. Remove the naps to write a line instead."
            : "You entered times, so the one-line box is off. Remove the naps or turn off last night to write a line instead."
    }
    var lineConflict: Bool { timesEntered && !nightLineKept && !backfill.freeText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    private let defaultBackfill: BackfillDraft
    private var defaultDownAt: Date

    /// "Use my times": the line goes.
    func keepTimes() { backfill.freeText = "" }
    /// "Use my line": the times go back to what they were, and no night is written next to the line.
    func keepLine() {
        let line = backfill.freeText
        // At night the choice wins: its times stay, and the line covers only the naps.
        if nightMode { backfill.naps = []; nightLineKept = true; return }
        backfill = defaultBackfill
        backfill.includeNight = false
        backfill.freeText = line
        downAt = defaultDownAt; wokeAt = now().addingTimeInterval(-5 * 60); lastFeed = nil
    }
    func nap(_ id: UUID) -> NapDraft? { backfill.naps.first { $0.id == id } }

    /// "Add today's naps" before midnight, "Add yesterday's naps" after it.
    var napsHeading: String { calendar.component(.hour, from: now()) < 6 ? "Add yesterday's naps" : "Add today's naps" }
    /// The calendar day named by `napsHeading` (yesterday before 6 AM, else today).
    var napsHeadingDay: Date {
        let t = now()
        return calendar.component(.hour, from: t) < 6
            ? (calendar.date(byAdding: .day, value: -1, to: t) ?? t.addingTimeInterval(-86_400))
            : t
    }

    func setBedtime(_ d: Date) { backfill.bedtime = d; }
    func setWakeTime(_ d: Date) { backfill.wakeTime = d; }
    func setNapStart(_ id: UUID, _ d: Date) { editNap(id) { $0.start = d; if let e = $0.end, e < d { $0.end = d } } }
    func setNapEnd(_ id: UUID, _ d: Date) { editNap(id) { $0.end = d } }
    func setNapStillAsleep(_ id: UUID, _ on: Bool) {
        editNap(id) { n in n.stillAsleep = on; n.end = on ? nil : n.start.addingTimeInterval(3600) }
    }
    func removeNap(_ id: UUID) { backfill.naps.removeAll { $0.id == id } }
    private func editNap(_ id: UUID, _ change: (inout NapDraft) -> Void) {
        guard let i = backfill.naps.firstIndex(where: { $0.id == id }) else { return }
        var n = backfill.naps[i]
        change(&n)
        backfill.naps[i] = n
    }

    /// A nap to start from: a plausible hour in the past, after he woke up.
    func addNap() {
        nightLineKept = false
        let t = now()
        var start = t.addingTimeInterval(-90 * 60), end = t.addingTimeInterval(-30 * 60)
        if nightMode {
            // At night a nap is one of the day before bedtime: it starts from an hour and a half before it.
            let bed: Date?
            switch nightChoice {
            case .asleep, .awake: bed = existingOpenSleep?.start ?? downAt
            case .upForDay: bed = backfill.settled(calendar: calendar).bedtime
            default: bed = existingOpenSleep?.start
            }
            if let bed, end > bed || start >= bed { end = bed.addingTimeInterval(-90 * 60); start = end.addingTimeInterval(-45 * 60) }
        } else if backfill.includeNight, start < backfill.wakeTime {
            start = backfill.wakeTime.addingTimeInterval(30 * 60); end = start.addingTimeInterval(45 * 60)
        }
        backfill.naps.append(NapDraft(start: start, end: end, stillAsleep: false))
    }

    func skipForNow() { canSkipForNow = false; error = nil; step = .backfill }

    // MARK: Messages

    private func isModelOrServerDown(_ e: APIError) -> Bool {
        if case .server(let code, _) = e { return [502, 503, 504].contains(code) }
        return false
    }

    private func friendly(_ error: Error, what: String) -> String {
        if let e = error as? APIError, e == .offline { return "No connection. Check it and try again." }
        return "Lull could not \(what). Try again in a moment."
    }

    /// A 401 signs the app out, whatever step this is. Returns true when it did.
    private func signedOutBy(_ error: Error, epoch: Int) -> Bool {
        guard let e = error as? APIError, e == .unauthorized else { return false }
        store.handleUnauthorized(epoch: epoch)
        return true
    }

    // MARK: Baby

    /// A returning install (killed mid-flow) starts again here, with what the server already has.
    func loadExistingBaby() async {
        guard !adding else { return }
        guard let page = try? await scoped({ try await api.sync(since: nil, limit: 1) }), let b = page.baby else { return }
        // The answer can arrive after the parent has started typing: only empty fields are filled.
        if baby.name.isEmpty, let n = b.name { baby.name = n }
        if !baby.birthDateChosen, let d = b.birthDate, let date = Self.date(d, calendar: calendar) { baby.birthDate = date }
        if !baby.hasDueDate, let d = b.dueDate, let date = Self.date(d, calendar: calendar) { baby.hasDueDate = true; baby.dueDate = date }
        if baby.feeding.isEmpty, !b.feedingTypes.isEmpty { baby.feeding = Set(b.feedingTypes) }
        if baby.pronoun == nil, let p = Pronoun(raw: b.pronoun) { baby.pronoun = p }
    }

    static func date(_ ymd: String, calendar: Calendar) -> Date? {
        let p = ymd.split(separator: "-").compactMap { Int($0) }
        guard p.count == 3 else { return nil }
        return BabyDraft.gregorian(like: calendar).date(from: DateComponents(year: p[0], month: p[1], day: p[2], hour: 12))
    }

    @discardableResult
    func saveBaby() async -> Bool {
        if let problem = baby.validationError(now: now(), calendar: calendar) { error = problem; return false }
        busy = true; error = nil
        defer { busy = false }
        let epoch = store.currentEpoch
        do {
            if adding {
                let f = baby.fields(calendar: calendar)
                let saved = try await api.createBaby(NewBaby(id: newBabyID, name: f.name, pronoun: baby.pronoun ?? .they, birthDate: f.birthDate,
                                                             dueDate: f.dueDate, feedingTypes: f.feedingTypes,
                                                             dreamFeed: baby.dreamFeedOn ? .open : .off))   // always sent: the parent answered on screen
                addedBaby = saved
                store.saveBlob(Self.pendingAddKey, String?.none)   // the server has it: the next Add baby is a new baby
                store.babyAdded(saved)
                trackBabyAdded()
                if isFreeMode {
                    askShowNewBaby = true
                } else {
                    step = .questions
                }
                return true
            }
            let saved = try await scoped { try await api.updateBaby(baby.fields(calendar: calendar)) }
            if epoch == store.currentEpoch { store.setBaby(saved) }
            trackBabyAdded()
            await registerDevice()
            if let billing {
                if billing.status == nil { await billing.refreshStatus() }
                if let s = billing.status, s.isActive {
                    if !subscribedInOnboarding { planPickerSkipped = true }
                    if s.isManaged {
                        path = .managed
                        step = answersSent ? .backfill : .questions
                    } else {
                        path = .byok
                        step = .key
                    }
                } else {
                    planPickerSkipped = false
                    path = .managed
                    step = .planPicker
                }
            } else {
                step = .key
            }
            return true
        } catch {
            if signedOutBy(error, epoch: epoch) { return false }
            if OwnerOnly.isRefusal(error) { self.error = OwnerOnly.addNote(ownerName: store.familyOwnerName); return false }
            if let e = error as? APIError, e.code == "baby_limit" {
                await store.refreshBabies()   // the list, and the server's limit, as they are now
                self.error = BabiesModel.limitMessage(store); return false
            }
            if let e = error as? APIError, AppStore.isRefusal(e), case .server(_, let body) = e, let m = Self.serverMessage(body) {
                self.error = "The server did not accept that: \(m)"
            } else {
                self.error = friendly(error, what: "save that")
            }
            return false
        }
    }

    /// `error.message` of the server's error body, when there is one.
    static func serverMessage(_ body: String) -> String? {
        guard let d = body.data(using: .utf8), let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
              let e = o["error"] as? [String: Any] else { return nil }
        return e["message"] as? String
    }

    // MARK: Plan picker

    @discardableResult
    func chooseManagedPlan(tier: BillingTier, cadence: BillingCadence) async -> Bool {
        guard let billing else { return false }
        let ok = await billing.purchase(tier: tier, cadence: cadence, source: .onboarding)
        if ok {
            subscribedInOnboarding = true
            path = .managed
            error = nil
            step = answersSent ? .backfill : .questions
        }
        return ok
    }

    @discardableResult
    func chooseBYOKPlan(cadence: BillingCadence) async -> Bool {
        guard let billing else { return false }
        let ok = await billing.purchase(tier: .byok, cadence: cadence, source: .onboarding)
        if ok {
            subscribedInOnboarding = true
            path = .byok
            error = nil
            step = .key
        }
        return ok
    }

    @discardableResult
    func restoreFromPlanPicker() async -> Bool {
        guard let billing else { return false }
        let ok = await billing.restorePurchases()
        if ok, let s = billing.status, s.isActive {
            subscribedInOnboarding = true
            error = nil
            if s.isManaged {
                path = .managed
                step = answersSent ? .backfill : .questions
            } else {
                path = .byok
                step = .key
            }
        }
        return ok
    }

    func continueFree() {
        path = .free
        error = nil
        store.finishOnboarding()
    }

    // MARK: Key, model, reasoning

    /// The server already has a key (after Back, or a restart): no need to paste it again.
    var savedKeyMasked: String?

    func checkSavedKey() async {
        let epoch = store.currentEpoch
        do {
            let s = try await api.settings()
            if let masked = s.keyMasked { settings = s; savedKeyMasked = masked }
        } catch { _ = signedOutBy(error, epoch: epoch) } // a missing route or no connection: the field is needed
    }

    func useSavedKey() {
        guard let s = settings else { return }
        chosenModel = s.model
        if let r = s.reasoning, ["off", "low", "medium", "high"].contains(r) { reasoning = r }
        error = nil; step = .model
    }

    func signOutFromOnboarding() async { await signOut() }

    /// "Connect with OpenRouter": the parent signs in to OpenRouter and the key comes back with no copy and paste.
    /// The key goes to the server and nowhere else.
    var connector: OpenRouterConnector = .system

    @discardableResult
    func connectOpenRouter() async -> Bool {
        busy = true; error = nil
        let result: Result<String, OpenRouterConnectError>
        do { result = .success(try await connector.connect()) } catch { result = .failure(error as? OpenRouterConnectError ?? .denied) }
        busy = false
        switch result {
        case .success(let key): return await saveKey(key, connected: true)
        case .failure(let e):
            if let message = e.message { error = message }
            return false
        }
    }

    @discardableResult
    func saveKey() async -> Bool {
        await saveKey(keyText.trimmingCharacters(in: .whitespacesAndNewlines), connected: false)
    }

    /// A key from Connect that the server could not take yet (no connection, a 5xx). It exists at OpenRouter already, so it
    /// is kept in memory only, for "Save again" without a new sign-in. Dropped when the step is left.
    private var pendingConnectedKey: String?
    var hasUnsavedConnectedKey: Bool { pendingConnectedKey != nil }

    @discardableResult
    func retryConnectedKeySave() async -> Bool {
        guard let key = pendingConnectedKey else { return false }
        return await saveKey(key, connected: true)
    }

    private func saveKey(_ key: String, connected: Bool) async -> Bool {
        guard !key.isEmpty else { error = "Paste your OpenRouter key."; return false }
        pendingConnectedKey = nil
        busy = true; error = nil; canSkipForNow = false
        defer { busy = false }
        let epoch = store.currentEpoch
        do {
            var saved: SettingsDTO?
            do { saved = try await api.setKey(key) }
            catch let e as APIError where e == .undecodable {
                // A 2xx the app cannot read: the server stored the key. Do not make the parent connect again.
                saved = try? await api.settings()
            }
            keyText = "" // the server keeps it, encrypted; the phone does not
            if let s = saved {
                settings = s
                chosenModel = s.model
                if let r = s.reasoning, ["off", "low", "medium", "high"].contains(r) { reasoning = r }
            }
            step = .model
            return true
        } catch {
            if signedOutBy(error, epoch: epoch) { return false }
            if connected, KeySaveFailure.isRetriable(error) { pendingConnectedKey = key }
            if let e = error as? APIError {
                if AppStore.isNotFound(e) {
                    canSkipForNow = true
                    self.error = "The server cannot take a key yet. You can go on and add it in Settings later."
                    return false
                }
                if case .server(_, let body) = e, body.contains("encryption_unavailable") {
                    self.error = "Lull's server cannot keep keys yet. That is a setup problem on our side, not yours. Try again later."
                    return false
                }
                if case .server(let code, _) = e, code == 400 || code == 422 {
                    self.error = connected ? "OpenRouter did not accept the new key. Try again, or paste a key."
                                           : "OpenRouter did not accept that key. Check it and paste it again."
                    return false
                }
                if isModelOrServerDown(e) { self.error = "Lull could not reach OpenRouter. Try again in a moment."; return false }
            }
            self.error = friendly(error, what: "check that key")
            return false
        }
    }

    /// Questions that were already sent are not asked again.
    private var stepAfterModel: Step { answersSent ? .backfill : .questions }

    @discardableResult
    func saveModel() async -> Bool {
        busy = true; error = nil
        defer { busy = false }
        let epoch = store.currentEpoch
        do {
            let s = try await api.updateSettings(model: chosenModel, reasoning: reasoning)
            settings = s
            // A model that cannot call tools cannot plan: say so once, and let the parent decide.
            if s.toolSupport == false, !toolWarning { toolWarning = true; return false }
            step = stepAfterModel
            return true
        } catch {
            if signedOutBy(error, epoch: epoch) { return false }
            if let e = error as? APIError, AppStore.isNotFound(e) { step = stepAfterModel; return true }
            // a refusal says why in the server's words
            if case .server(let code, let body)? = error as? APIError, code == 400 || code == 422, let m = Self.serverMessage(body) { self.error = m; return false }
            self.error = friendly(error, what: "save the model")
            return false
        }
    }

    // MARK: Model questions

    /// "Skip for now" while the model is still writing the questions: a late answer is ignored.
    func skipQuestionsWhileWaiting() { questionsSkipped = true; busy = false }

    func loadQuestions() async {
        guard questionSet == nil, !questionsSkipped else { return }
        busy = true
        defer { busy = false }
        let epoch = store.currentEpoch
        await registerDevice()
        do {
            var q = try await scoped { try await api.onboardingQuestions() }
            if questionsSkipped { return }
            if q.items.count > 6 { q.items = Array(q.items.prefix(6)) }
            if q.items.isEmpty { questionsSkipped = true } else { questionSet = q; questionIndex = 0; questionAnswers = []; answersSent = false }
        } catch {
            // Not built yet, no key, the model failed, no connection: the questions come later in chat. Not an error.
            if signedOutBy(error, epoch: epoch) { return }
            questionsSkipped = true
        }
    }

    var currentQuestion: QuestionItem? {
        guard let s = questionSet, questionIndex < s.items.count else { return nil }
        return s.items[questionIndex]
    }

    var questionsAnswered: Bool { questionSet.map { questionIndex >= $0.items.count } ?? false }

    func answerQuestion(option: String) { record(option: option, text: nil, skipped: false) }
    func answerQuestion(text: String) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        record(option: nil, text: t.isEmpty ? nil : t, skipped: t.isEmpty)
    }
    func skipQuestion() { record(option: nil, text: nil, skipped: true) }

    private func record(option: String?, text: String?, skipped: Bool) {
        guard let q = currentQuestion else { return }
        questionAnswers.append(QuestionAnswer(itemId: q.id, option: option, text: text, skipped: skipped))
        questionIndex += 1
    }

    @discardableResult
    func submitAnswers() async -> Bool {
        guard let set = questionSet, questionsAnswered else { return false }
        // Already sent (the parent went back and forward again): the server has them, and a second send would fail.
        if answersSent { error = nil; step = .backfill; return true }
        busy = true; error = nil; sendingAnswers = true
        defer { sendingAnswers = false }
        defer { busy = false }
        let epoch = store.currentEpoch
        do {
            let answers = questionAnswers
            let turn = try await scoped { try await api.answerQuestion(id: set.id, answers: answers) }
            // Signed out while it was on the wire: the answer is for the old account.
            guard adding || store.currentEpoch == epoch else { return false }
            // a doctor line in the answer reaches the parent (the new baby's is in its chat when it is shown)
            if !adding { store.receive(turn: turn, answeredOn: .onboarding) }
            answersSent = true
            step = .backfill
            return true
        } catch {
            if signedOutBy(error, epoch: epoch) { return false }
            // The set expired, was replaced or is done already (409), or the route is missing (404): nothing to send.
            if let e = error as? APIError, AppStore.isNotFound(e) { answersSent = true; step = .backfill; return true }
            if let e = error as? APIError, e.isSubscriptionRequired {
                self.error = "An active Lull plan is needed to continue AI planning."
                return false
            }
            if case .server(409, _)? = error as? APIError { answersSent = true; step = .backfill; return true }
            self.error = "Your answers were not sent. Check your connection and try again."
            return false
        }
    }

    func continueAfterSkippedQuestions() { step = .backfill }

    /// The answers could not be sent: go on without them (the questions come again in chat).
    func skipAnswers() { error = nil; step = .backfill }

    // MARK: Today

    /// Writes last night and today's naps as plain sleep events, through the normal queue. Once only.
    @discardableResult
    func writeBackfill() async -> Bool {
        // Never twice: after a restart the flag is saved, and an account that already has a sleep today is not filled.
        if backfillWritten || (!adding && (store.onboardingBackfillDone || todayHasASleep())) {
            backfillWritten = true; if !adding { store.markBackfillDone() }; step = .plan; return true
        }
        if nightMode && !canContinueBackfill { return false }
        if lineConflict { askWhichToKeep = true; return false }
        if nightMode {
            // the night's own checks are above; the shared ones then see the naps only (a nap of yesterday is before the wake-up)
            var napsOnly = backfill; napsOnly.includeNight = false
            if let problem = nightValidationError() ?? napsOnly.validationError(now: now(), calendar: calendar, baby: babyRef) { error = problem; return false }
        } else if let problem = backfill.validationError(now: now(), calendar: calendar, baby: babyRef) { error = problem; return false }
        busy = true; error = nil
        defer { busy = false }
        let crib: [String: JSONValue] = ["location": "crib"]
        let day = backfill.settled(calendar: calendar)
        let line = backfill.freeText.trimmingCharacters(in: .whitespacesAndNewlines)
        // Only the parent's own words, no time entered: the default night is a guess, so it is not written next to them.
        let night = nightMode
        func write(_ start: Date, _ end: Date?) {
            // At night each event is written once, also when the step runs again after a restart.
            if night, already(EventKind.sleep, start, end) { return }
            if adding, let id = addedBaby?.id { store.log(EventKind.sleep, start: start, end: end, payload: crib, forBaby: id) }
            else { store.log(EventKind.sleep, start: start, end: end, payload: crib) }
        }
        if night {
            switch nightChoice {
            case .asleep: if existingOpenSleep == nil { write(downAt, nil) }
            case .awake: write(downAt, wokeAt)
            case .upForDay:
                if day.includeNight {
                    write(day.bedtime, day.wakeTime)
                    // The server closes the night with a day start (a wake before 5:00 would leave it open).
                    if !already(EventKind.dayStart, day.wakeTime, day.wakeTime) { logPlain(EventKind.dayStart, day.wakeTime, day.wakeTime) }
                }
            case .notInBed, nil: break
            }
            if showsFeedRow, let f = lastFeed {
                let seedFeeding: [String] = !baby.feeding.isEmpty
                    ? Array(baby.feeding)
                    : (adding ? (addedBaby?.feedingTypes ?? []) : (store.baby?.feedingTypes ?? []))
                let seed = Self.seedFeedSpec(for: seedFeeding)
                if !already(seed.type, f, f) { logPlain(seed.type, f, f, payload: seed.payload) }
            }
        } else if day.includeNight, !lineOnly { write(day.bedtime, day.wakeTime) }
        for n in day.naps.sorted(by: { $0.start < $1.start }) { write(n.start, n.stillAsleep ? nil : n.end) }
        backfillWritten = true
        if !adding { store.markBackfillDone() }
        await store.flush()
        if !line.isEmpty {
            // a chat route that is not built yet answers calmly
            if adding { _ = try? await scoped { try await api.sendChat(line) } } else { await store.send(line) }
        }
        step = .plan
        return true
    }

    struct SeedFeedSpec: Equatable {
        let type: String
        let payload: [String: JSONValue]
    }

    /// Night-onboarding seed feed rule (LUL-135): nursing in any combo logs a plain `feed_breast`;
    /// bottle-only logs a volumeless `feed_bottle` (`breast_milk` for pumped-only, `formula` for formula-only,
    /// empty payload when both pumped and formula are selected so we never guess); solids-only or empty logs `feed_breast`.
    static func seedFeedSpec(for feedingTypes: some Collection<String>) -> SeedFeedSpec {
        let hasBreast = feedingTypes.contains("breast")
        let hasPumped = feedingTypes.contains("pumped")
        let hasFormula = feedingTypes.contains("formula")
        if hasBreast { return SeedFeedSpec(type: EventKind.breast, payload: [:]) }
        if hasPumped && !hasFormula { return SeedFeedSpec(type: EventKind.bottle, payload: ["milk": .string("breast_milk")]) }
        if hasFormula && !hasPumped { return SeedFeedSpec(type: EventKind.bottle, payload: ["milk": .string("formula")]) }
        if hasPumped && hasFormula { return SeedFeedSpec(type: EventKind.bottle, payload: [:]) }
        return SeedFeedSpec(type: EventKind.breast, payload: [:])
    }

    private func logPlain(_ type: String, _ start: Date, _ end: Date?, payload: [String: JSONValue] = [:]) {
        if adding, let id = addedBaby?.id { store.log(type, start: start, end: end, payload: payload, forBaby: id) }
        else { store.log(type, start: start, end: end, payload: payload) }
    }

    private func already(_ type: String, _ start: Date, _ end: Date?) -> Bool {
        currentEvents.contains { e in
            e.type == type && !e.deleted && abs(e.start.timeIntervalSince(start)) < 1
                && ((end == nil && e.end == nil) || (end != nil && e.end != nil && abs(e.end!.timeIntervalSince(end!)) < 1))
        }
    }

    /// Today is already in the log (this account, or an earlier run of this flow).
    private func todayHasASleep() -> Bool {
        let t = now()
        return store.events.contains { e in
            e.type == EventKind.sleep && (calendar.isDate(e.start, inSameDayAs: t) || (e.end.map { calendar.isDate($0, inSameDayAs: t) } ?? false))
        }
    }

    /// Today is in: written by this flow, or (first run only) by an earlier run. Adding a baby ignores the account's flag: the new
    /// baby's day is its own.
    var backfillAlreadyDone: Bool { backfillWritten || (!adding && store.onboardingBackfillDone) }

    /// The step has nothing to ask: it is passed through to the plan, never shown with a message. While the day is being written the form
    /// stays (busy), so nothing flashes in between.
    var passesBackfillThrough: Bool { (backfillAlreadyDone || (!adding && todayHasASleep())) && !busy }

    // MARK: First plan

    private var planSkipped = false

    /// "Skip for now" while the plan is being made: Home shows it when it arrives.
    func skipPlanWhileWaiting() { planSkipped = true; planState = .notReady }

    func makePlan() async {
        planState = .working; error = nil; planSkipped = false
        let epoch = store.currentEpoch
        await registerDevice()
        do {
            let u = try await scoped { try await api.requestPlan(reason: "onboarding") }
            if adding, let id = addedBaby?.id {
                store.savePlan(u, forBaby: id)
                if planSkipped { return }
                if u.plan?.rows.isEmpty == false { planSummary = summary(u.plan); planState = .ready } else { planState = .notReady }
                return
            }
            guard store.currentEpoch == epoch else { planState = .notReady; return } // signed out meanwhile
            store.applyPlanUpdate(u)
            if planSkipped { return }
            if store.plan?.rows.isEmpty == false { planSummary = summary(store.plan); planState = .ready } else { planState = .notReady }
        } catch {
            // Not built yet, no key, the model failed, no connection: Home shows the events and the plan comes later.
            if signedOutBy(error, epoch: epoch) { return }
            planState = .notReady
        }
    }

    /// "Asleep since 7:30 PM" while a sleep is open, else "Night began 7:30 PM" (awake in the night).
    static func nightLead(asleep: Bool, began: Date, calendar: Calendar) -> String {
        asleep ? OnboardingText.asleepSince(began, calendar: calendar) : "Night began \(Fmt.time(began, calendar: calendar))"
    }
    /// "Morning 6:00–7:15 AM": the ring's own range text, from the window start to the ring's end (the chip's two ends).
    /// The range is glued so it never wraps inside itself (at AX5 it wraps as "Morning" / "6:00–7:15 AM"): a word joiner (U+2060, silent) round
    /// the dash and a no-break space before AM/PM. RingText.range itself is the ring's and stays as it is.
    static func morningWindow(_ from: Date, _ to: Date, calendar: Calendar) -> String {
        let range = RingText.range(from, to, calendar: calendar)
            .replacingOccurrences(of: "–", with: "\u{2060}–\u{2060}").replacingOccurrences(of: " ", with: "\u{00A0}")
        return "Morning \(range)"
    }

    /// "Next nap about 3:45 PM · Bedtime about 7:10 PM"
    private func summary(_ plan: PlanDTO?) -> String? { planSummaryText(plan) }
    func planSummaryText(_ plan: PlanDTO?) -> String? {
        guard let rows = plan?.rows.sorted(by: { $0.likely < $1.likely }) else { return nil }
        let t = now()
        // A night in progress (only an OPEN night; never the day flow): from the night, in a fixed order, tonight's bedtime left out.
        if let plan, plan.night?.isOpen == true, let night = plan.nightBedtimeRow, night.sleepEventId != nil {
            var items: [String] = [Self.nightLead(asleep: existingOpenSleep != nil, began: plan.night?.startedAt ?? night.likely, calendar: calendar)]
            if let g = night.gradient, let from = g.canWakeFrom, let to = Self.morningWake(of: night) {
                items.append(Self.morningWindow(from, to, calendar: calendar))
            }
            if let nap = rows.first(where: { $0.kind == PlanKind.nap && $0.likely > t }) { items.append("Next nap about \(Fmt.time(nap.likely, calendar: calendar))") }
            return items.joined(separator: "\n")   // one line each, no "·": a wrapped separator would dangle at a line end
        }
        var parts: [String] = []
        if let nap = rows.first(where: { $0.kind == PlanKind.nap && $0.likely > t }) { parts.append("Next nap about \(Fmt.clockAmPm(nap.likely, calendar: calendar))") }
        if let bed = rows.first(where: { $0.kind == PlanKind.bedtime }) { parts.append("Bedtime about \(Fmt.clockAmPm(bed.likely, calendar: calendar))") }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    // MARK: The end

    func finish(allowNotifications: Bool) async {
        // Asked here (or declined here): Home does not ask again.
        store.markNotificationPromptDone()
        if allowNotifications { _ = await requestNotifications() }
        store.finishOnboarding()
    }
}

extension OnboardingModel: KeyCardModel {
    var keyError: String? { error }
    var isBusy: Bool { busy }
    func connectKey() async { _ = await connectOpenRouter() }
    func retryKey() async { _ = await retryConnectedKeySave() }
    func checkKey() async { _ = await saveKey() }
}
