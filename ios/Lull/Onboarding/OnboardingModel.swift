import Foundation
import Observation

/// What the parent types about the baby. Becomes the body of `PATCH /api/baby`.
struct BabyDraft: Equatable {
    var name = ""
    var birthDate: Date
    var hasDueDate = false
    var dueDate: Date
    /// `breast`, `formula`, `solids` (any mix; "both" is breast and formula).
    var feeding: Set<String> = []

    static let maxAgeMonths = 24
    /// A due date further than this from the birth date is probably a typo.
    static let maxDueGapWeeks = 12

    init(now: Date, calendar: Calendar) {
        birthDate = calendar.date(byAdding: .weekOfYear, value: -12, to: now) ?? now
        dueDate = birthDate
    }

    /// A calendar day as `YYYY-MM-DD`, in the phone's calendar (a birth at 11:50 pm is that day).
    static func day(_ d: Date, calendar: Calendar) -> String {
        let p = calendar.dateComponents([.year, .month, .day], from: d)
        return String(format: "%04d-%02d-%02d", p.year ?? 1970, p.month ?? 1, p.day ?? 1)
    }

    func fields(calendar: Calendar) -> BabyFields {
        BabyFields(name: name.trimmingCharacters(in: .whitespacesAndNewlines), birthDate: Self.day(birthDate, calendar: calendar),
                   dueDate: hasDueDate ? Self.day(dueDate, calendar: calendar) : nil, feedingTypes: feeding.sorted())
    }

    func validationError(now: Date, calendar: Calendar) -> String? {
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if n.isEmpty { return "Add his name." }
        if n.count > 100 { return "That name is too long." }
        if calendar.startOfDay(for: birthDate) > calendar.startOfDay(for: now) { return "His birth date cannot be in the future." }
        if let limit = calendar.date(byAdding: .month, value: -Self.maxAgeMonths, to: now), birthDate < limit {
            return "Lull plans for babies up to \(Self.maxAgeMonths) months old."
        }
        if hasDueDate {
            let gap = abs(dueDate.timeIntervalSince(birthDate))
            if gap > Double(Self.maxDueGapWeeks) * 7 * 86_400 { return "That due date is far from his birth date. Check it." }
        }
        if feeding.isEmpty { return "Pick how he is fed." }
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
        let seven = calendar.date(bySettingHour: 7, minute: 0, second: 0, of: now) ?? now
        wakeTime = seven <= now ? seven : now.addingTimeInterval(-30 * 60)
        let yesterday = calendar.date(byAdding: .day, value: -1, to: wakeTime) ?? wakeTime.addingTimeInterval(-86_400)
        bedtime = calendar.date(bySettingHour: 19, minute: 30, second: 0, of: yesterday) ?? yesterday
    }

    func validationError(now: Date, calendar: Calendar) -> String? {
        let slack: TimeInterval = 5 * 60
        if includeNight {
            if bedtime >= wakeTime { return "Bedtime has to be before the wake-up." }
            if wakeTime > now.addingTimeInterval(slack) { return "The wake-up is in the future." }
        }
        let sorted = naps.sorted { $0.start < $1.start }
        for (i, n) in sorted.enumerated() {
            if n.start > now.addingTimeInterval(slack) { return "A nap starts in the future." }
            if includeNight, n.start < wakeTime { return "A nap starts before he woke up." }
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
    enum Step: Int, CaseIterable { case baby, key, model, questions, backfill, plan, notifications }
    enum PlanState: Equatable { case idle, working, ready, notReady }

    let store: AppStore
    let api: APIClient
    let calendar: Calendar
    let now: () -> Date
    let requestNotifications: () async -> Bool
    /// Sends the tool manifest to the server. The planner gives the model only the tools a device lists, so this
    /// goes first: before the questions and the plan.
    let registerDevice: () async -> Void

    var step: Step = .baby
    var busy = false
    /// What the parent sees under the buttons. Never set for routes the server does not have yet.
    var error: String?

    var baby: BabyDraft

    var keyText = ""
    var settings: SettingsDTO?
    var chosenModel: String? { didSet { if oldValue != chosenModel { toolWarning = false } } }
    var reasoning = "medium"
    var toolWarning = false
    /// The server cannot take a key yet (no settings route): the parent may go on and add it in Settings later.
    var canSkipForNow = false

    var questionSet: QuestionDTO?
    var questionIndex = 0
    var questionAnswers: [QuestionAnswer] = []
    var questionsSkipped = false

    var backfill: BackfillDraft
    private var backfillWritten = false

    var planState: PlanState = .idle
    var planSummary: String?

    init(store: AppStore, api: APIClient, calendar: Calendar = .current, now: @escaping () -> Date = { Date() },
         requestNotifications: @escaping () async -> Bool, registerDevice: @escaping () async -> Void = {}) {
        self.store = store; self.api = api; self.calendar = calendar; self.now = now
        self.requestNotifications = requestNotifications; self.registerDevice = registerDevice
        baby = BabyDraft(now: now(), calendar: calendar)
        backfill = BackfillDraft(now: now(), calendar: calendar)
    }

    // MARK: Navigation

    var canGoBack: Bool { [.key, .model, .backfill].contains(step) }

    func back() {
        switch step {
        case .key: step = .baby
        case .model: step = .key
        case .backfill: step = .model
        default: break
        }
        error = nil
    }

    /// A nap to start from: a plausible hour in the past, after he woke up.
    func addNap() {
        let t = now()
        var start = t.addingTimeInterval(-90 * 60), end = t.addingTimeInterval(-30 * 60)
        if backfill.includeNight, start < backfill.wakeTime {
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
        guard let page = try? await api.sync(since: nil, limit: 1), let b = page.baby else { return }
        if let n = b.name { baby.name = n }
        if let d = b.birthDate, let date = Self.date(d, calendar: calendar) { baby.birthDate = date }
        if let d = b.dueDate, let date = Self.date(d, calendar: calendar) { baby.hasDueDate = true; baby.dueDate = date }
        if !b.feedingTypes.isEmpty { baby.feeding = Set(b.feedingTypes) }
    }

    static func date(_ ymd: String, calendar: Calendar) -> Date? {
        let p = ymd.split(separator: "-").compactMap { Int($0) }
        guard p.count == 3 else { return nil }
        return calendar.date(from: DateComponents(year: p[0], month: p[1], day: p[2], hour: 12))
    }

    @discardableResult
    func saveBaby() async -> Bool {
        if let problem = baby.validationError(now: now(), calendar: calendar) { error = problem; return false }
        busy = true; error = nil
        defer { busy = false }
        let epoch = store.currentEpoch
        do {
            _ = try await api.updateBaby(baby.fields(calendar: calendar))
            await registerDevice()
            step = .key
            return true
        } catch {
            if signedOutBy(error, epoch: epoch) { return false }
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

    // MARK: Key, model, reasoning

    @discardableResult
    func saveKey() async -> Bool {
        let key = keyText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { error = "Paste your OpenRouter key."; return false }
        busy = true; error = nil; canSkipForNow = false
        defer { busy = false }
        let epoch = store.currentEpoch
        do {
            let s = try await api.setKey(key)
            keyText = "" // the server keeps it, encrypted; the phone does not
            settings = s
            chosenModel = s.model
            if ["low", "medium", "high"].contains(s.reasoning) { reasoning = s.reasoning }
            step = .model
            return true
        } catch {
            if signedOutBy(error, epoch: epoch) { return false }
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
                    self.error = "OpenRouter did not accept that key. Check it and paste it again."
                    return false
                }
                if isModelOrServerDown(e) { self.error = "Lull could not reach OpenRouter. Try again in a moment."; return false }
            }
            self.error = friendly(error, what: "check that key")
            return false
        }
    }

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
            step = .questions
            return true
        } catch {
            if signedOutBy(error, epoch: epoch) { return false }
            if let e = error as? APIError, AppStore.isNotFound(e) { step = .questions; return true }
            self.error = friendly(error, what: "save the model")
            return false
        }
    }

    // MARK: Model questions

    func loadQuestions() async {
        guard questionSet == nil, !questionsSkipped else { return }
        busy = true
        defer { busy = false }
        let epoch = store.currentEpoch
        await registerDevice()
        do {
            var q = try await api.onboardingQuestions()
            if q.items.count > 6 { q.items = Array(q.items.prefix(6)) }
            if q.items.isEmpty { questionsSkipped = true } else { questionSet = q; questionIndex = 0; questionAnswers = [] }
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
        busy = true; error = nil
        defer { busy = false }
        let epoch = store.currentEpoch
        do {
            _ = try await api.answerQuestion(id: set.id, answers: questionAnswers)
            step = .backfill
            return true
        } catch {
            if signedOutBy(error, epoch: epoch) { return false }
            // The set expired, was replaced or is done already: nothing left to send.
            if case .server(409, let body)? = error as? APIError, body.contains("question_closed") { step = .backfill; return true }
            self.error = "Your answers were not sent. Check your connection and try again."
            return false
        }
    }

    func continueAfterSkippedQuestions() { step = .backfill }

    // MARK: Today

    /// Writes last night and today's naps as plain sleep events, through the normal queue. Once only.
    @discardableResult
    func writeBackfill() async -> Bool {
        if backfillWritten { step = .plan; return true }
        if let problem = backfill.validationError(now: now(), calendar: calendar) { error = problem; return false }
        busy = true; error = nil
        defer { busy = false }
        let crib: [String: JSONValue] = ["location": "crib"]
        if backfill.includeNight { store.log(EventKind.sleep, start: backfill.bedtime, end: backfill.wakeTime, payload: crib) }
        for n in backfill.naps.sorted(by: { $0.start < $1.start }) {
            store.log(EventKind.sleep, start: n.start, end: n.stillAsleep ? nil : n.end, payload: crib)
        }
        backfillWritten = true
        await store.flush()
        let line = backfill.freeText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !line.isEmpty { await store.send(line) } // a chat route that is not built yet answers calmly
        step = .plan
        return true
    }

    // MARK: First plan

    func makePlan() async {
        planState = .working; error = nil
        let epoch = store.currentEpoch
        await registerDevice()
        do {
            let u = try await api.requestPlan(reason: "onboarding")
            store.applyPlanUpdate(u)
            if store.plan?.rows.isEmpty == false { planSummary = summary(); planState = .ready } else { planState = .notReady }
        } catch {
            // Not built yet, no key, the model failed, no connection: Home shows the events and the plan comes later.
            if signedOutBy(error, epoch: epoch) { return }
            planState = .notReady
        }
    }

    /// "Next nap about 3:45 pm · Bedtime about 7:10 pm"
    private func summary() -> String? {
        guard let rows = store.plan?.rows.sorted(by: { $0.likely < $1.likely }) else { return nil }
        let t = now()
        var parts: [String] = []
        if let nap = rows.first(where: { $0.kind == PlanKind.nap && $0.likely > t }) { parts.append("Next nap about \(Fmt.clockAmPm(nap.likely, calendar: calendar))") }
        if let bed = rows.first(where: { $0.kind == PlanKind.bedtime }) { parts.append("Bedtime about \(Fmt.clockAmPm(bed.likely, calendar: calendar))") }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    // MARK: The end

    func finish(allowNotifications: Bool) async {
        if allowNotifications { _ = await requestNotifications() }
        store.finishOnboarding()
    }
}
