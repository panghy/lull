import XCTest
import SwiftData
@testable import Lull

/// A searchable list of every OpenRouter model that can call tools, with the three recommended ones on top.
@MainActor final class ModelPickerTests: XCTestCase {
    /// The stores' contexts need their containers alive for the whole test: a container that goes out of scope crashes the next fetch.
    var containers: [ModelContainer] = []
    func info(_ id: String, _ name: String, _ provider: String, rec: Bool = false, _ p: Double? = 1, _ c: Double? = 2) -> ModelInfo {
        ModelInfo(id: id, name: name, provider: provider, contextLength: 128_000, promptUsdPerMillion: p, completionUsdPerMillion: c, recommended: rec)
    }
    var all: [ModelInfo] {
        [info("anthropic/claude-sonnet-5.5", "Claude Sonnet 5.5", "Anthropic", rec: true, 3, 15),
         info("google/gemini-3-flash", "Gemini 3 Flash", "Google", rec: true, 0.15, 0.6),
         info("openai/gpt-5-mini", "GPT-5 mini", "OpenAI", rec: true, 0.25, 2),
         info("meta-llama/llama-4-70b", "Llama 4 70B", "Meta", 0.6, 0.6),
         info("mistralai/mistral-large", "Mistral Large", "Mistral", 2, 6),
         info("x/free-model", "Free Model", "X", 0, 0),
         info("x/unknown-price", "Unknown Price", "X", nil, nil)]
    }
    let shortlist = [ModelChoice(id: "anthropic/claude-sonnet-5.5", name: "Claude Sonnet 5.5"),
                     ModelChoice(id: "google/gemini-3-flash", name: "Gemini 3 Flash"),
                     ModelChoice(id: "openai/gpt-5-mini", name: "GPT-5 mini")]

    // MARK: The wire

    func testTheListIsReadLeniently() throws {
        let json = #"{"models":[{"id":"a/b","name":"B","provider":"A","contextLength":1000000,"promptUsdPerMillion":2,"completionUsdPerMillion":10,"recommended":true},{"id":"c/d","name":"D","provider":"C","contextLength":null,"promptUsdPerMillion":null,"completionUsdPerMillion":0,"recommended":false},{"nope":1}]}"#
        let r = try LullJSON.decoder.decode(ModelsResponse.self, from: Data(json.utf8))
        XCTAssertEqual(r.models.count, 2, "a row that cannot be read is left out")
        XCTAssertEqual(r.models[0].promptUsdPerMillion, 2); XCTAssertTrue(r.models[0].recommended)
        XCTAssertNil(r.models[1].promptUsdPerMillion); XCTAssertEqual(r.models[1].completionUsdPerMillion, 0)
    }

    // MARK: The cost

    func testTheRoughCost() {
        XCTAssertEqual(ModelPicker.costText(info("a", "A", "P", 3, 15)), "$3 / $15 per 1M")
        XCTAssertEqual(ModelPicker.costText(info("a", "A", "P", 0.15, 0.6)), "$0.15 / $0.60 per 1M")
        XCTAssertEqual(ModelPicker.costText(info("a", "A", "P", 0, 0)), "Free")
        XCTAssertNil(ModelPicker.costText(info("a", "A", "P", nil, nil)), "no price known: no cost shown")
        XCTAssertEqual(ModelPicker.costText(info("a", "A", "P", 2, nil)), "$2 in per 1M")
    }

    // MARK: The rows

    func testNoSearchShowsTheRecommendedThenTheRest() {
        let s = ModelPicker.sections(all: all, shortlist: shortlist, query: "")
        XCTAssertEqual(s.recommended.map(\.id), ["anthropic/claude-sonnet-5.5", "google/gemini-3-flash", "openai/gpt-5-mini"])
        XCTAssertEqual(s.others.map(\.id), ["meta-llama/llama-4-70b", "mistralai/mistral-large", "x/free-model", "x/unknown-price"], "in the server's order, without the recommended")
    }

    func testEveryWordMustMatchTheIdTheNameOrTheProviderInAnyOrderAndCase() {
        func ids(_ q: String) -> [String] { let s = ModelPicker.sections(all: all, shortlist: shortlist, query: q); return (s.recommended + s.others).map(\.id) }
        XCTAssertEqual(ids("LLAMA"), ["meta-llama/llama-4-70b"])
        XCTAssertEqual(ids("meta 70b"), ["meta-llama/llama-4-70b"])
        XCTAssertEqual(ids("70b llama"), ["meta-llama/llama-4-70b"], "any order")
        XCTAssertEqual(ids("anthropic"), ["anthropic/claude-sonnet-5.5"], "the provider")
        XCTAssertEqual(ids("llama zzz"), [], "every word")
        XCTAssertEqual(ids("  gemini  "), ["google/gemini-3-flash"], "spaces around are nothing")
    }

    func testARecommendedModelThatMatchesStaysInRecommended() {
        let s = ModelPicker.sections(all: all, shortlist: shortlist, query: "gpt")
        XCTAssertEqual(s.recommended.map(\.id), ["openai/gpt-5-mini"]); XCTAssertTrue(s.others.isEmpty)
    }

    func testOfflineOrWithoutTheRouteOnlyTheShortlistShows() {
        let s = ModelPicker.sections(all: nil, shortlist: shortlist, query: "")
        XCTAssertEqual(s.recommended.map(\.name), ["Claude Sonnet 5.5", "Gemini 3 Flash", "GPT-5 mini"])
        XCTAssertTrue(s.others.isEmpty)
        XCTAssertNil(s.recommended.first?.cost, "no price without the list")
        XCTAssertEqual(ModelPicker.sections(all: nil, shortlist: shortlist, query: "gpt").recommended.map(\.id), ["openai/gpt-5-mini"], "still searchable")
    }

    func testTheCurrentModelIsOnEitherList() {
        XCTAssertEqual(ModelPicker.sections(all: all, shortlist: shortlist, query: "").recommended.count, 3)
        // a chosen model that is not in the lists (a custom id typed before this picker existed) is shown, so it can be seen
        let s = ModelPicker.sections(all: all, shortlist: shortlist, query: "", current: "vendor/custom-one")
        XCTAssertEqual(s.current?.id, "vendor/custom-one")
        XCTAssertNil(ModelPicker.sections(all: all, shortlist: shortlist, query: "", current: "openai/gpt-5-mini").current, "already in a list")
    }

    // MARK: The model that loads the list and saves the choice

    func testTheListIsFetchedOnceAndFilteredOnThePhone() async {
        let mock = MockAPIClient(clock: { Date() }, seed: false)
        let m = ModelPickerModel(api: mock, shortlist: shortlist, current: "anthropic/claude-sonnet-5.5")
        await m.load()
        XCTAssertEqual(mock.modelRequests, 1)
        m.query = "llama"; m.query = "llama 4"
        XCTAssertEqual(mock.modelRequests, 1, "typing does not call the server")
        XCTAssertEqual(m.sections.others.map(\.name).first, "Llama 4 70B")
        XCTAssertTrue(m.isFull)
    }

    func testOfflineKeepsTheShortlistAndSaysSo() async {
        let mock = MockAPIClient(clock: { Date() }, seed: false)
        mock.failOnce["models"] = .offline
        let m = ModelPickerModel(api: mock, shortlist: shortlist, current: "x")
        await m.load()
        XCTAssertFalse(m.isFull)
        XCTAssertEqual(m.sections.recommended.count, 3)
        XCTAssertNotNil(m.note, "says that only the recommended models are shown")
    }

    func testAServerWithoutTheRouteShowsTheShortlistQuietly() async {
        let mock = MockAPIClient(clock: { Date() }, seed: false)
        mock.missingRoutes = ["models"]
        let m = ModelPickerModel(api: mock, shortlist: shortlist, current: "x")
        await m.load()
        XCTAssertFalse(m.isFull); XCTAssertNil(m.note, "an older server: nothing to explain")
        XCTAssertEqual(m.sections.recommended.count, 3)
    }

    func testChoosingAModelSavesItWithTheSettingsCall() async throws {
        let mock = MockAPIClient(clock: { Date() }, seed: false)
        let c = try LullSchema.container(inMemory: true)
        containers.append(c)
        let store = AppStore(api: mock, context: c.mainContext, session: SessionStore(useKeychain: false))
        let s = SettingsModel(api: mock, store: store)
        await s.setModel("meta-llama/llama-4-70b")
        XCTAssertEqual(mock.lastSettingsUpdate?.model, "meta-llama/llama-4-70b")
        XCTAssertNil(s.error)
    }

    func testAModelWithoutToolsShowsTheServersWords() async throws {
        let mock = MockAPIClient(clock: { Date() }, seed: false)
        let c = try LullSchema.container(inMemory: true)
        containers.append(c)
        let store = AppStore(api: mock, context: c.mainContext, session: SessionStore(useKeychain: false))
        let s = SettingsModel(api: mock, store: store)
        mock.failOnce["settings"] = .server(400, #"{"error":{"code":"model_without_tools","message":"This model cannot call tools, so Lull cannot plan with it. Choose another one."}}"#)
        let message = await s.setModel("x/no-tools")
        XCTAssertEqual(message, "This model cannot call tools, so Lull cannot plan with it. Choose another one.")
        XCTAssertEqual(s.modelError, message, "under Model")
        XCTAssertNil(s.error, "not under the OpenRouter key")
    }

    // MARK: A model OpenRouter dropped

    func settings(listed: Bool?, tools: Bool?) throws -> SettingsDTO {
        var json = #"{"keyMasked":"sk-or-…1","model":"x/gone","reasoning":"medium","shortlist":[{"id":"a/b","name":"B"}]"#
        if let tools { json += #","toolSupport":\#(tools)"# }
        if let listed { json += #","modelListed":\#(listed)"# }
        return try LullJSON.decoder.decode(SettingsDTO.self, from: Data((json + "}").utf8))
    }

    func testADroppedModelSaysSoInsteadOfCannotCallTools() throws {
        XCTAssertEqual(try settings(listed: false, tools: false).modelNote, "This model is no longer offered. Choose another one.")
        XCTAssertEqual(try settings(listed: nil, tools: false).modelNote, "This model may not support tool calls. Plans can fail.")
        XCTAssertNil(try settings(listed: true, tools: true).modelNote)
        XCTAssertNil(try settings(listed: nil, tools: nil).modelNote, "an older server: nothing known")
        XCTAssertEqual(try settings(listed: false, tools: nil).modelNote, "This model is no longer offered. Choose another one.")
    }

    func testASettingsAnswerWithAShorterShortlistStillReads() throws {
        let s = try settings(listed: true, tools: true)
        XCTAssertEqual(s.shortlist.count, 1, "the server leaves out a recommended model that was dropped")
        let rows = ModelPicker.sections(all: nil, shortlist: s.shortlist, query: "")
        XCTAssertEqual(rows.recommended.map(\.id), ["a/b"])
    }

    // MARK: Review of the picker

    func testAFailedSaveSaysSoAndNamesNothingUnderTheKey() async throws {
        let mock = MockAPIClient(clock: { Date() }, seed: false)
        let c = try LullSchema.container(inMemory: true)
        containers.append(c)
        let store = AppStore(api: mock, context: c.mainContext, session: SessionStore(useKeychain: false))
        let s = SettingsModel(api: mock, store: store)
        mock.failOnce["settings"] = .offline
        let message = await s.setModel("meta-llama/llama-4-70b")
        XCTAssertEqual(message, "Could not save that. Try again.")
        XCTAssertEqual(s.modelError, "Could not save that. Try again.")
        XCTAssertNil(s.error)
        let ok = await s.setModel("meta-llama/llama-4-70b")
        XCTAssertNil(ok); XCTAssertNil(s.modelError, "a good save clears it")
    }

    func testOnboardingShowsTheServersWordsForARefusedModel() async throws {
        let mock = MockAPIClient(clock: { Date() }, seed: false)
        let c = try LullSchema.container(inMemory: true)
        containers.append(c)
        let session = SessionStore(useKeychain: false); session.token = "t"
        let store = AppStore(api: mock, context: c.mainContext, session: session)
        let m = OnboardingModel(store: store, api: mock, calendar: Calendar(identifier: .gregorian), now: { Date() }, requestNotifications: { true }, registerDevice: {})
        m.chosenModel = "x/no-tools"
        mock.failOnce["settings"] = .server(400, #"{"error":{"code":"model_without_tools","message":"This model cannot call tools, so Lull cannot plan with it. Choose another one."}}"#)
        _ = await m.saveModel()
        XCTAssertEqual(m.error, "This model cannot call tools, so Lull cannot plan with it. Choose another one.")
    }

    func testTheRowShowsTheChosenModelsNameNotItsId() throws {
        let rows = ModelPicker.sections(all: all, shortlist: shortlist, query: "mistral").others
        XCTAssertEqual(rows.first?.name, "Mistral Large")
        // the name of a chosen model that is outside the shortlist is kept, and the id is the last resort
        XCTAssertEqual(ModelPicker.displayName(for: "mistralai/mistral-large", shortlist: shortlist, chosen: ["mistralai/mistral-large": "Mistral Large"]), "Mistral Large")
        XCTAssertEqual(ModelPicker.displayName(for: "anthropic/claude-sonnet-5.5", shortlist: shortlist, chosen: [:]), "Claude Sonnet 5.5")
        XCTAssertEqual(ModelPicker.displayName(for: "vendor/unknown", shortlist: shortlist, chosen: [:]), "vendor/unknown")
    }

    func testAPriceUnderHalfACentIsNotWrittenAsZero() {
        XCTAssertEqual(ModelPicker.costText(info("a", "A", "P", 0.004, 0.03)), "<$0.01 / $0.03 per 1M")
        XCTAssertEqual(ModelPicker.costText(info("a", "A", "P", 0.004, 0.004)), "<$0.01 / <$0.01 per 1M")
        XCTAssertEqual(ModelPicker.costText(info("a", "A", "P", 0.01, 0.1)), "$0.01 / $0.10 per 1M")
        XCTAssertEqual(ModelPicker.costText(info("a", "A", "P", 0, 0)), "Free")
    }

    // MARK: Names after a relaunch, and the failed save in the list

    func testTheNameOfAModelOutsideTheShortlistIsLookedUpAfterARelaunch() async throws {
        let mock = MockAPIClient(clock: { Date() }, seed: false)
        let c = try LullSchema.container(inMemory: true)
        containers.append(c)
        let store = AppStore(api: mock, context: c.mainContext, session: SessionStore(useKeychain: false))
        _ = try await mock.updateSettings(model: "meta-llama/llama-4-70b", reasoning: nil)   // chosen earlier, on this or another phone
        let s = SettingsModel(api: mock, store: store)   // a fresh model: no names kept in memory
        await s.load()
        XCTAssertEqual(mock.modelRequests, 0, "loading Settings does not wait for the lookup")
        await s.resolveModelName()
        XCTAssertEqual(ModelPicker.displayName(for: "meta-llama/llama-4-70b", shortlist: s.settings?.shortlist ?? [], chosen: s.chosenNames), "Llama 4 70B")
        XCTAssertEqual(mock.modelRequests, 1, "one lookup")
        // the shortlist's own models need none
        _ = try await mock.updateSettings(model: "openai/gpt-5-mini", reasoning: nil)
        let t = SettingsModel(api: mock, store: store)
        await t.load(); await t.resolveModelName()
        XCTAssertEqual(mock.modelRequests, 1)
    }

    func testWithoutAConnectionTheRowKeepsTheId() async throws {
        let mock = MockAPIClient(clock: { Date() }, seed: false)
        let c = try LullSchema.container(inMemory: true)
        containers.append(c)
        let store = AppStore(api: mock, context: c.mainContext, session: SessionStore(useKeychain: false))
        _ = try await mock.updateSettings(model: "meta-llama/llama-4-70b", reasoning: nil)
        mock.failOnce["models"] = .offline
        let s = SettingsModel(api: mock, store: store)
        await s.load(); await s.resolveModelName()
        XCTAssertEqual(ModelPicker.displayName(for: "meta-llama/llama-4-70b", shortlist: s.settings?.shortlist ?? [], chosen: s.chosenNames), "meta-llama/llama-4-70b")
        XCTAssertNil(s.error, "a missing name is not an error")
        // the next time the page is shown the lookup is tried again
        await s.resolveModelName()
        XCTAssertEqual(ModelPicker.displayName(for: "meta-llama/llama-4-70b", shortlist: s.settings?.shortlist ?? [], chosen: s.chosenNames), "Llama 4 70B")
    }

    func testAModelChosenWhileALookupRunsIsStillLookedUp() async throws {
        let mock = MockAPIClient(clock: { Date() }, seed: false)
        let c = try LullSchema.container(inMemory: true)
        containers.append(c)
        let store = AppStore(api: mock, context: c.mainContext, session: SessionStore(useKeychain: false))
        _ = try await mock.updateSettings(model: "meta-llama/llama-4-70b", reasoning: nil)
        let s = SettingsModel(api: mock, store: store)
        await s.load()
        mock.modelsDelay = .milliseconds(300)
        let first = Task { await s.resolveModelName() }
        try await Task.sleep(for: .milliseconds(80))   // the first lookup is in flight
        _ = try await mock.updateSettings(model: "mistralai/mistral-large", reasoning: nil)   // another phone chose another model
        await s.load()
        await s.resolveModelName()
        XCTAssertEqual(s.chosenNames["mistralai/mistral-large"], "Mistral Large", "not skipped because a lookup for the old id was running")
        await first.value
        XCTAssertEqual(s.chosenNames["meta-llama/llama-4-70b"], "Llama 4 70B")
    }
}
