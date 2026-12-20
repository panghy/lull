import XCTest

final class LullUITests: XCTestCase {
    override func setUp() async throws { continueAfterFailure = false }

    @MainActor func launch(now: String = "2026-12-08T14:10", extra: [String: String] = [:]) -> XCUIApplication {
        // these tests were written for the phone's portrait: on an iPad they start upright too (the device keeps the last test's orientation)
        if UIDevice.current.userInterfaceIdiom == .pad { XCUIDevice.shared.orientation = .portrait }
        let app = XCUIApplication()
        app.launchEnvironment = ["LULL_MOCK": "1", "LULL_NOW": now].merging(extra) { $1 }
        app.launch()
        return app
    }

    /// Closes the open card (Asleep, Awake, Stirring, Feeding) as a person does: a swipe down. The cards have no Cancel.
    @MainActor func closeCard(_ app: XCUIApplication) {
        let card = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'card.'")).firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 5), "a card is open")
        let id = card.identifier
        let top = card.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.02))
        top.press(forDuration: 0.05, thenDragTo: top.withOffset(CGVector(dx: 0, dy: 600)))
        XCTAssertFalse(app.descendants(matching: .any)[id].firstMatch.waitForExistence(timeout: 2), "the card closed")
    }

    @MainActor func tap(_ app: XCUIApplication, _ id: String, file: StaticString = #filePath, line: UInt = #line) {
        let el = app.descendants(matching: .any)[id].firstMatch
        XCTAssertTrue(el.waitForExistence(timeout: 8), "\(id) not found", file: file, line: line)
        // the sleep buttons are locked for up to 15 s while the plan for the last change is on its way: wait for them
        let deadline = Date().addingTimeInterval(16)
        while !el.isEnabled && Date() < deadline { usleep(200_000) }
        el.tap()
    }

    @MainActor func testLogCueAndSleepFlow() {
        let app = launch()
        XCTAssertEqual(app.staticTexts["stateTitle"].label, "Awake")
        // state buttons
        tap(app, "btn.asleep"); tap(app, "confirm.asleep")
        XCTAssertTrue(app.staticTexts["Asleep"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["btn.stirring"].exists)
        tap(app, "btn.awake"); tap(app, "confirm.awake")
        XCTAssertTrue(app.staticTexts["Awake"].waitForExistence(timeout: 5))
        // log a diaper
        tap(app, "logButton")
        tap(app, "tile.diaper")
        tap(app, "diaper.wet")
        tap(app, "tab.history")
        XCTAssertTrue(app.buttons["logRow.diaper"].waitForExistence(timeout: 5))
    }

    /// After a stir Home shows the model's own line, not a fixed ladder text written by the app.
    @MainActor func testAStirShowsTheModelsLineNotALadder() {
        let app = launch()
        tap(app, "btn.asleep"); tap(app, "confirm.asleep")
        tap(app, "btn.stirring")
        tap(app, "stir.log")
        let line = app.staticTexts["statusCard"]
        XCTAssertTrue(line.waitForExistence(timeout: 8))
        let deadline = Date().addingTimeInterval(8)
        while !line.label.contains("normal") && Date() < deadline { usleep(200_000) }
        XCTAssertEqual(line.label, "A short stir mid-nap is normal. Give him a few minutes to settle.")
        XCTAssertFalse(app.staticTexts.containing(NSPredicate(format: "label CONTAINS 'min in.'")).firstMatch.exists, "no ladder text")
    }

    /// Stirring opens the same modal as Feeding, Awake and Asleep, with the time control: −5 then Log records a stir 5 minutes ago.
    @MainActor func testStirringCanBeLoggedAtAPastTime() {
        let app = launch()   // 2:10 pm
        tap(app, "btn.asleep")
        tap(app, "start.minus5"); tap(app, "start.minus5")   // asleep since 2:00
        tap(app, "confirm.asleep")
        tap(app, "btn.stirring")
        XCTAssertTrue(app.otherElements["card.stir"].waitForExistence(timeout: 5), "the shared card, as the others")
        XCTAssertFalse(app.buttons["stir.cancel"].exists, "no Cancel: a swipe down closes it")
        tap(app, "start.minus5")
        tap(app, "stir.log")
        tap(app, "tab.history")
        let row = app.buttons.matching(identifier: "logRow.stir").firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        XCTAssertTrue(row.label.contains("2:05 pm"), row.label)
    }

    /// Stirring opens a card first: details, then Log stirring. Cancel logs nothing; the Log row says the details in plain words.
    @MainActor func testStirringAsksForDetailsBeforeItLogs() {
        let app = launch()
        tap(app, "btn.asleep"); tap(app, "confirm.asleep")
        XCTAssertTrue(app.staticTexts["Asleep"].waitForExistence(timeout: 5))
        tap(app, "btn.stirring")
        XCTAssertTrue(app.staticTexts["stir.question"].waitForExistence(timeout: 5))
        tap(app, "stirDetail.crying")
        closeCard(app)
        XCTAssertFalse(app.staticTexts["savedLine"].waitForExistence(timeout: 2), "Cancel logs nothing")
        XCTAssertEqual(app.staticTexts["stateTitle"].label, "Asleep")
        tap(app, "btn.stirring")
        XCTAssertTrue(app.buttons["stirDetail.crying"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["stirDetail.crying"].isSelected, "a new card starts empty")
        tap(app, "stirDetail.crying"); tap(app, "stirDetail.eyes_open")
        XCTAssertTrue(app.buttons["stirDetail.crying"].isSelected)
        tap(app, "stir.log")
        XCTAssertTrue(app.staticTexts["savedLine"].waitForExistence(timeout: 5), "the stir is logged")
        tap(app, "tab.history")
        let row = app.buttons.matching(identifier: "logRow.stir").firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        XCTAssertTrue(row.label.contains("Crying · eyes open"), row.label)   // Crying is the level
        XCTAssertFalse(row.label.contains("_"), row.label)
    }

    /// Every field of a feed can be edited from History: a bottle's amounts and milk, a breast feed's sides, the side it ended on,
    /// the minutes on each side and its times.
    @MainActor func testHistoryEditsEveryFieldOfAFeed() {
        let app = launch()
        // a bottle from the Log sheet: 90 ml of formula (the seeded events' ids are not UUIDs, so the mock server refuses edits to them)
        tap(app, "logButton"); tap(app, "tile.feed")
        app.buttons["Bottle"].firstMatch.tap(); tap(app, "ml.90")
        app.buttons["milk.formula"].firstMatch.tap()
        tap(app, "bottle.save")
        tap(app, "tab.history")
        let bottle = app.buttons.matching(NSPredicate(format: "identifier == 'logRow.feed_bottle' AND label CONTAINS '90 ml'")).firstMatch
        XCTAssertTrue(bottle.waitForExistence(timeout: 8))
        bottle.tap()
        XCTAssertTrue(app.descendants(matching: .any)["feedType"].firstMatch.waitForExistence(timeout: 5), "breast or bottle can be changed")
        tap(app, "editTaken.plus"); tap(app, "editTaken.plus")
        XCTAssertEqual(app.staticTexts["editTaken.value"].label, "100 ml")
        let unfinished = app.switches["editUnfinished"]
        XCTAssertTrue(unfinished.waitForExistence(timeout: 5))
        unfinished.switches.firstMatch.exists ? unfinished.switches.firstMatch.tap() : unfinished.tap()
        XCTAssertEqual(unfinished.value as? String, "1")
        if !app.buttons["editOffered.plus"].isHittable { app.swipeUp() }
        tap(app, "editOffered.plus")
        XCTAssertEqual(app.staticTexts["editOffered.value"].label, "105 ml")
        let milk = app.segmentedControls["milk"]
        // on a short phone the milk control is under the floating Delete button until the form is scrolled
        var scrolls = 0
        while milk.frame.maxY > app.windows.firstMatch.frame.height - 150 && scrolls < 4 { app.swipeUp(); scrolls += 1 }
        milk.buttons["Breast Milk"].tap()
        tap(app, "saveEvent")
        let saved = app.buttons.matching(NSPredicate(format: "identifier == 'logRow.feed_bottle' AND label CONTAINS '100 ml'")).firstMatch
        XCTAssertTrue(saved.waitForExistence(timeout: 5), "the amount was saved")
        XCTAssertTrue(saved.label.contains("breast milk"), saved.label)
        // a past breast feed on the left, from the Log sheet
        tap(app, "logButton"); tap(app, "tile.feed")
        app.buttons["Breast"].firstMatch.tap(); tap(app, "feed.past")
        for _ in 0..<4 { tap(app, "pastStart.minus5") }
        tap(app, "pastSave")
        let breast = app.buttons.matching(identifier: "logRow.feed_breast").firstMatch
        XCTAssertTrue(breast.waitForExistence(timeout: 5))
        XCTAssertTrue(breast.label.contains("Left"), breast.label)
        let before = breast.label
        breast.tap()
        app.segmentedControls["side"].buttons["Both"].tap()
        app.segmentedControls["endedOn"].buttons["Left"].tap()
        // a past feed has no minutes per side: each says so, and Add minutes starts from what the 20 minute feed leaves
        XCTAssertEqual(app.staticTexts["minutes.right.value"].label, "Not timed")
        XCTAssertFalse(app.buttons["minutes.right.minus"].exists, "no stepper on a side without minutes")
        tap(app, "minutes.right.add")
        XCTAssertEqual(app.staticTexts["minutes.right.value"].label, "20 min")
        for _ in 0..<14 { tap(app, "minutes.right.minus") }
        tap(app, "minutes.left.add")
        XCTAssertEqual(app.staticTexts["minutes.left.value"].label, "14 min", "the 14 minutes the right side leaves")
        XCTAssertTrue(app.staticTexts["feedSummary"].label.hasPrefix("Feeding 20 min"), app.staticTexts["feedSummary"].label)
        // the time card is under the Delete bar now: the form shows through the bar's fade, so XCUITest would call it hittable and
        // tap Delete; scroll it up first, as a person would
        app.swipeUp()
        tap(app, "start.minus5")
        tap(app, "saveEvent")
        let edited = app.buttons.matching(identifier: "logRow.feed_breast").firstMatch
        XCTAssertTrue(edited.waitForExistence(timeout: 5))
        XCTAssertTrue(edited.label.contains("Right + Left"), "it ended on the left: \(edited.label)")
        XCTAssertNotEqual(edited.label, before, "the start moved")
    }

    /// A refused edit says why on History, in the server's words (the mock refuses the seeded events: their ids are not UUIDs).
    @MainActor func testARefusedEditSaysWhyOnHistory() {
        let app = launch()
        tap(app, "tab.history")
        let bottle = app.buttons.matching(identifier: "logRow.feed_bottle").firstMatch
        XCTAssertTrue(bottle.waitForExistence(timeout: 8))
        bottle.tap()
        tap(app, "editTaken.plus")
        tap(app, "saveEvent")
        let err = app.descendants(matching: .any)["logError"].firstMatch
        XCTAssertTrue(err.waitForExistence(timeout: 8))
        XCTAssertTrue(err.label.contains("Lull could not save that change: id: must be a UUID"), err.label)
        err.tap()
        XCTAssertFalse(app.descendants(matching: .any)["logError"].firstMatch.waitForExistence(timeout: 2), "a tap dismisses it")
    }

    /// Chat and History show whose log and chat they are: the same name chip and switcher as Home.
    /// The chip on the page that shows (a page kept alive behind it can still be in the query).
    @MainActor func shownChip(_ app: XCUIApplication) -> XCUIElement {
        let chips = app.buttons.matching(identifier: "babyChip")
        XCTAssertTrue(chips.firstMatch.waitForExistence(timeout: 8))
        let end = Date().addingTimeInterval(5)
        while Date() < end {
            if let c = chips.allElementsBoundByIndex.first(where: { $0.exists && $0.isHittable }) { return c }
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
        return chips.firstMatch
    }

    /// Chat and History show whose log and chat they are: the same name chip and switcher as Home.
    @MainActor func testChatAndHistoryHaveTheBabyChip() {
        let app = launch(extra: ["LULL_BABIES": "2"])
        tap(app, "tab.chat")
        XCTAssertEqual(shownChip(app).label, "Theo")
        tap(app, "tab.history")
        XCTAssertEqual(shownChip(app).label, "Theo")
        XCTAssertTrue(app.buttons["logRow.feed_bottle"].waitForExistence(timeout: 5), "Theo's bottle")
        shownChip(app).tap()
        tap(app, "switchTo.Mia")
        XCTAssertTrue(app.staticTexts["babyToast"].waitForExistence(timeout: 5))
        XCTAssertEqual(shownChip(app).label, "Mia")
        XCTAssertFalse(app.buttons["logRow.feed_bottle"].waitForExistence(timeout: 3), "Mia's log has no bottle")
        tap(app, "tab.chat")
        XCTAssertEqual(shownChip(app).label, "Mia", "the same baby everywhere")
        shownChip(app).tap()
        tap(app, "manageBabies")
        XCTAssertTrue(app.descendants(matching: .any)["babyRow.Mia"].firstMatch.waitForExistence(timeout: 8), "Manage babies opens Settings")
    }

    // MARK: History's week row

    /// History opens on today; a day chip shows only that day, newest first, under its heading and counts.
    @MainActor func testHistoryOpensOnTodayAndADayChipShowsThatDay() {
        let app = launch()   // Tuesday 8 December 2026
        tap(app, "tab.history")
        let title = app.staticTexts["dayTitle"]
        XCTAssertTrue(title.waitForExistence(timeout: 8))
        XCTAssertEqual(title.label, "Tuesday 8 December")
        XCTAssertTrue(app.buttons["dayChip.2026-12-08"].isSelected, "today is picked")
        XCTAssertFalse(app.buttons["dayChip.2026-12-09"].isEnabled, "days to come cannot be picked")
        XCTAssertEqual(app.staticTexts["dayCounts"].label, "2 naps · 1 feed (120 ml)")
        // newest first
        let rows = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'logRow.'")).allElementsBoundByIndex.map(\.frame.minY)
        XCTAssertEqual(rows, rows.sorted())
        XCTAssertEqual(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'logRow.'")).firstMatch.identifier, "logRow.feed_bottle", "1:40 pm, the latest")
        // the day before: nothing logged
        tap(app, "dayChip.2026-12-07")
        XCTAssertEqual(app.staticTexts["dayTitle"].label, "Monday 7 December")
        XCTAssertTrue(app.staticTexts["emptyDay"].waitForExistence(timeout: 3))
        XCTAssertFalse(app.buttons["logRow.sleep"].exists, "today's entries are not on Monday")
    }

    /// At 2 AM, the night that began last evening and is still going shows at the top of today, so today is not empty.
    @MainActor func testASleepStillGoingShowsOnTodayAtNight() {
        let app = launch(now: "2026-12-08T02:00", extra: ["LULL_PLAN_NIGHT": "open", "LULL_OPEN_NIGHT": "1"])
        tap(app, "tab.history")
        let row = app.buttons["logRow.ongoing"]
        XCTAssertTrue(row.waitForExistence(timeout: 8))
        XCTAssertTrue(row.label.contains("Asleep since 7:45 pm"), row.label)
        XCTAssertFalse(app.staticTexts["emptyDay"].exists, "today is not empty")
        // on the evening it began it is an ordinary row
        tap(app, "dayChip.2026-12-07")
        XCTAssertTrue(app.buttons["logRow.sleep"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["logRow.ongoing"].exists)
    }

    /// ‹ and › move a week (on the same weekday); › stops at this week.
    @MainActor func testTheArrowsMoveAWeek() {
        let app = launch()
        tap(app, "tab.history")
        let label = app.staticTexts["weekLabel"]
        XCTAssertTrue(label.waitForExistence(timeout: 8))
        XCTAssertEqual(label.label, "6 – 12 December")
        XCTAssertFalse(app.buttons["weekNext"].isEnabled)
        tap(app, "weekPrev")
        XCTAssertEqual(app.staticTexts["weekLabel"].label, "29 Nov – 5 Dec")
        XCTAssertEqual(app.staticTexts["dayTitle"].label, "Tuesday 1 December")
        XCTAssertTrue(app.buttons["weekNext"].isEnabled)
        tap(app, "weekNext")
        XCTAssertEqual(app.staticTexts["weekLabel"].label, "6 – 12 December")
        XCTAssertEqual(app.staticTexts["dayTitle"].label, "Tuesday 8 December")
        // a swipe on the row goes back too
        app.otherElements["weekRow"].firstMatch.swipeRight()
        XCTAssertTrue(app.staticTexts["weekLabel"].label == "29 Nov – 5 Dec", app.staticTexts["weekLabel"].label)
    }

    /// The calendar jumps to a day and its week; days to come cannot be picked.
    @MainActor func testTheCalendarJumpsToADay() {
        let app = launch()
        tap(app, "tab.history")
        tap(app, "weekCalendar")
        let today = app.buttons["calDay.2026-12-08"]
        XCTAssertTrue(today.waitForExistence(timeout: 5))
        XCTAssertTrue(today.isSelected)
        XCTAssertTrue(today.label.contains("has entries"), today.label)
        XCTAssertFalse(app.buttons["calDay.2026-12-20"].isEnabled, "the future is dimmed")
        tap(app, "calPrev")
        XCTAssertEqual(app.staticTexts["calTitle"].label, "November 2026")
        tap(app, "calDay.2026-11-19")
        XCTAssertTrue(app.staticTexts["dayTitle"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts["dayTitle"].label, "Thursday 19 November")
        XCTAssertEqual(app.staticTexts["weekLabel"].label, "15 – 21 November")
        XCTAssertFalse(app.buttons["calDay.2026-11-19"].exists, "the calendar closed")
    }

    /// An empty day offers to add an entry on that day: the Log sheet opens there, and the entry lands on that day.
    @MainActor func testAnEmptyDayAddsAnEntryOnThatDay() {
        let app = launch()
        tap(app, "tab.history")
        tap(app, "dayChip.2026-12-07")
        let add = app.buttons["addForDay"]
        XCTAssertTrue(add.waitForExistence(timeout: 5))
        XCTAssertEqual(add.label, "Add an entry for 7 December")
        add.tap()
        tap(app, "tile.diaper")
        tap(app, "diaper.dirty")
        let row = app.buttons["logRow.diaper"]
        XCTAssertTrue(row.waitForExistence(timeout: 5), "the diaper is on Monday")
        XCTAssertTrue(row.label.contains("2:10 pm"), "at the time it is now: \(row.label)")
        XCTAssertEqual(app.staticTexts["dayTitle"].label, "Monday 7 December")
        XCTAssertFalse(app.staticTexts["emptyDay"].exists)
        XCTAssertTrue(app.buttons["dayChip.2026-12-07"].label.contains("has entries"))
        tap(app, "dayChip.2026-12-08")
        XCTAssertFalse(app.buttons["logRow.diaper"].exists, "and not today")
    }

    // MARK: One card style (Asleep, Awake, Stirring, Feeding)

    /// A stir logged 5 minutes ago can be undone like any other.
    @MainActor func testAPastTimeStirCanBeUndone() {
        let app = launch()
        tap(app, "btn.asleep")
        tap(app, "start.minus5"); tap(app, "start.minus5")
        tap(app, "confirm.asleep")
        waitEnabled(app.buttons["btn.stirring"]); app.buttons["btn.stirring"].tap()
        tap(app, "start.minus5")
        tap(app, "stir.log")
        XCTAssertTrue(app.staticTexts["savedLine"].waitForExistence(timeout: 5))
        tap(app, "undo")
        XCTAssertFalse(app.staticTexts["savedLine"].waitForExistence(timeout: 2))
        tap(app, "tab.history")
        XCTAssertTrue(app.buttons["logRow.sleep"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["logRow.stir"].exists, "undone")
    }

    /// Waits out the 15 s lock after a sleep change, as the Home buttons do.
    @MainActor func waitEnabled(_ e: XCUIElement) {
        XCTAssertTrue(e.waitForExistence(timeout: 8))
        let deadline = Date().addingTimeInterval(16)
        while !e.isEnabled && Date() < deadline { usleep(200_000) }
    }

    /// Asleep, Awake and Stirring open the same card: the eyebrow with the time, the title, Cancel and the main action side by side.
    /// Cancel logs nothing; the main button logs at the time picked.
    @MainActor func testTheSleepCardsAreOneCardAndLogAtThePickedTime() {
        let app = launch()   // 2:10 pm
        tap(app, "btn.asleep")
        XCTAssertTrue(app.otherElements["card.asleep"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["card.eyebrow"].label.hasPrefix("ASLEEP · "), app.staticTexts["card.eyebrow"].label)
        let card = app.otherElements["card.asleep"]
        XCTAssertFalse(app.buttons["confirm.cancel"].exists, "no Cancel")
        XCTAssertGreaterThan(app.buttons["confirm.asleep"].frame.width, card.frame.width * 0.8, "one full-width main action")
        closeCard(app)
        XCTAssertTrue(app.buttons["btn.asleep"].waitForExistence(timeout: 5), "Cancel logs nothing: still awake")
        tap(app, "btn.asleep")
        tap(app, "start.minus5"); tap(app, "start.minus5")
        XCTAssertEqual(app.staticTexts["card.eyebrow"].label, "ASLEEP · 2:00")
        tap(app, "confirm.asleep")
        // Stirring, the same card
        waitEnabled(app.buttons["btn.stirring"]); app.buttons["btn.stirring"].tap()
        XCTAssertTrue(app.otherElements["card.stir"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["card.eyebrow"].label.hasPrefix("STIRRING · "))
        // as tall as its content: well under half the screen on an iPhone 17 Pro, and at most half on the shorter SE (667 pt, the
        // same content)
        let stirCard = app.otherElements["card.stir"].frame, screen = app.windows.firstMatch.frame
        let share: CGFloat = screen.height >= 812 ? 0.45 : 0.5
        XCTAssertLessThan(stirCard.height, screen.height * share, "the Stirring card is \(stirCard.height) of \(screen.height)")
        XCTAssertGreaterThan(stirCard.minY, screen.height * 0.5, "it rises from the bottom")
        closeCard(app)
        // Awake, the same card, in sun
        waitEnabled(app.buttons["btn.awake"]); app.buttons["btn.awake"].tap()
        XCTAssertTrue(app.otherElements["card.awake"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["card.eyebrow"].label.hasPrefix("AWAKE · "))
        tap(app, "start.minus5")
        tap(app, "confirm.awake")
        tap(app, "tab.history")
        let sleep = app.buttons.matching(identifier: "logRow.sleep").firstMatch
        XCTAssertTrue(sleep.waitForExistence(timeout: 5))
        XCTAssertTrue(sleep.label.contains("2:00 pm – 2:05 pm"), sleep.label)
        XCTAssertFalse(app.buttons["logRow.stir"].exists, "the cancelled stir was not logged")
    }

    /// Feeding opened from the + Log menu has a way back to the menu; opened from the Feeding button it has none. The card's main action
    /// sits clear of the home indicator (its height counts the bottom safe area), and the stir signs are 44 pt tap targets.
    @MainActor func testFeedingFromTheLogMenuGoesBackToTheMenu() {
        let app = launch()
        tap(app, "logButton"); tap(app, "tile.feed")
        XCTAssertTrue(app.otherElements["card.feed"].waitForExistence(timeout: 5))
        tap(app, "card.back")
        XCTAssertTrue(app.buttons["tile.diaper"].waitForExistence(timeout: 5), "back on the menu")
        tap(app, "tile.feed")
        XCTAssertTrue(app.buttons["card.back"].waitForExistence(timeout: 5))
        closeCard(app)
        tap(app, "btn.feeding")
        XCTAssertTrue(app.otherElements["card.feed"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["card.back"].exists, "from Feeding: no menu to go back to")
        closeCard(app)
        tap(app, "btn.asleep")
        let action = app.buttons["confirm.asleep"], window = app.windows.firstMatch.frame
        XCTAssertTrue(action.waitForExistence(timeout: 5))
        let clear = Self.bottomClearance(window)
        XCTAssertLessThan(action.frame.maxY, window.maxY - clear, "above the home indicator: \(action.frame.maxY) of \(window.maxY)")
        tap(app, "confirm.asleep")
        let stirring = app.buttons["btn.stirring"]
        XCTAssertTrue(stirring.waitForExistence(timeout: 8))
        let deadline = Date().addingTimeInterval(16)
        while !stirring.isEnabled && Date() < deadline { usleep(200_000) }
        stirring.tap()
        let chip = app.buttons["stirDetail.crying"]
        XCTAssertTrue(chip.waitForExistence(timeout: 5))
        sleep(1)   // the sheet has settled
        XCTAssertGreaterThanOrEqual(chip.frame.height, 44, "a 44 pt tap target")
        XCTAssertLessThan(app.buttons["stir.log"].frame.maxY, window.maxY - clear)
    }

    /// How far a card's main action must stay above the screen's bottom edge: 30 pt, clear of the home indicator, on a phone that has
    /// one (812 pt tall or more); the card's own 12 pt padding on one without (the SE, 667 pt tall, whose bottom inset is 0).
    static func bottomClearance(_ window: CGRect) -> CGFloat { window.height >= 812 ? 30 : 12 }

    /// Feeding opens the same card: "FEEDING · h:mm", the fields scroll, Cancel and Log feed stay pinned; Log feed records every field.
    @MainActor func testTheFeedingCardIsTheSharedCardAndLogsEveryField() {
        let app = launch()
        tap(app, "btn.feeding")
        XCTAssertTrue(app.otherElements["card.feed"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["card.eyebrow"].label.hasPrefix("FEEDING · "), app.staticTexts["card.eyebrow"].label)
        app.segmentedControls["feedKind"].buttons["Bottle"].tap()
        tap(app, "ml.90")
        tap(app, "milk.breast milk")
        let unfinished = app.switches["didntFinish"]
        if !unfinished.isHittable { app.swipeUp() }
        unfinished.switches.firstMatch.exists ? unfinished.switches.firstMatch.tap() : unfinished.tap()
        if !app.buttons["offered.plus"].isHittable { app.swipeUp() }
        // Offered starts from the last amount used (remembered between runs): read it, then two steps of 5 ml
        let start = Int(app.staticTexts["offered.value"].label.replacingOccurrences(of: " ml", with: "")) ?? 0
        tap(app, "offered.plus"); tap(app, "offered.plus")
        if !app.buttons["when.minus5"].isHittable { app.swipeDown() }
        tap(app, "when.minus5")
        let log = app.buttons["bottle.save"]
        XCTAssertTrue(log.isHittable, "pinned: visible after scrolling")
        XCTAssertEqual(log.label, "Log bottle · 90 ml", "the main action says what it logs")
        XCTAssertGreaterThan(log.frame.width, app.otherElements["card.feed"].frame.width * 0.8, "one full-width main action")
        log.tap()
        tap(app, "tab.history")
        let row = app.buttons.matching(NSPredicate(format: "identifier == 'logRow.feed_bottle' AND label CONTAINS '90 ml'")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        XCTAssertTrue(row.label.contains("breast milk") && row.label.contains("2:05 pm"), row.label)
        row.tap()   // what was offered is in the editor
        if !app.staticTexts["editOffered.value"].waitForExistence(timeout: 3) { app.swipeUp() }
        XCTAssertEqual(app.staticTexts["editOffered.value"].label, "\(start + 10) ml")
    }

    // MARK: Back asleep, Night waking and Up for the day

    /// A stir is a moment: Home stays asleep, the status card says "Stirred at 1:26 AM" with Back asleep, which logs the settle.
    @MainActor func testAfterAStirBackAsleepLogsTheSettle() {
        let app = launch(now: "2026-12-08T01:26", extra: ["LULL_PLAN_NIGHT": "open", "LULL_OPEN_NIGHT": "1"])
        tap(app, "btn.stirring")
        tap(app, "stir.log")
        let line = app.staticTexts["nightLine"]
        XCTAssertTrue(line.waitForExistence(timeout: 8))
        XCTAssertEqual(line.label, "Stirred at 1:26 AM")
        XCTAssertTrue(app.buttons["btn.stirring"].exists && app.buttons["btn.awake"].exists, "still asleep: Stirring and the wake button")
        tap(app, "backAsleep")
        XCTAssertTrue(app.otherElements["card.settled"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.buttons["settled.log"].label, "Back asleep · 1:26 AM")
        tap(app, "settled.log")
        XCTAssertFalse(app.staticTexts["nightLine"].waitForExistence(timeout: 3), "back asleep: the line goes")
        tap(app, "tab.history")
        XCTAssertTrue(app.buttons["logRow.settled"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["logRow.settled"].label.contains("Back asleep"), app.buttons["logRow.settled"].label)
    }

    /// A stir has its badge on the ring: its card says when and what, with Back asleep, after which the badge reads as settled.
    @MainActor func testAStirsBadgeOpensItsCardAndBackAsleepSettlesIt() {
        let app = launch(now: "2026-12-08T01:26", extra: ["LULL_PLAN_NIGHT": "open", "LULL_OPEN_NIGHT": "1"])
        tap(app, "btn.stirring")
        tap(app, "stirDetail.fussing")
        tap(app, "stir.log")
        let badge = app.descendants(matching: .any)["ring.stir"].firstMatch
        XCTAssertTrue(badge.waitForExistence(timeout: 8))
        XCTAssertEqual(badge.label, "Stirred, 1:26 AM, fussing")
        badge.tap()
        // the ring cards' one look: a bottom card with Back asleep as its one main action, Edit as a quiet link
        let card = app.descendants(matching: .any)["card.stirRecord"].firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["stirCard.edit"].exists)
        XCTAssertTrue(app.staticTexts["stirCard.subtitle"].label.hasPrefix("1:26 AM · 0 min ago · 5 h 41 into the sleep"), app.staticTexts["stirCard.subtitle"].label)
        XCTAssertTrue(app.staticTexts["Fussing"].exists)
        tap(app, "stirCard.backAsleep")
        XCTAssertTrue(app.otherElements["card.settled"].waitForExistence(timeout: 5))
        tap(app, "settled.log")
        let settled = app.descendants(matching: .any)["ring.stir"].firstMatch
        let deadline = Date().addingTimeInterval(6)
        while !settled.label.contains("back asleep") && Date() < deadline { usleep(300_000) }
        XCTAssertEqual(settled.label, "Stirred at 1:26 AM, back asleep at 1:26 AM")
    }

    /// At 2:10 AM the wake button is Night waking: it ends the sleep, not the night.
    @MainActor func testNightWakingEndsTheSleepNotTheNight() {
        let app = launch(now: "2026-12-08T02:10", extra: ["LULL_PLAN_NIGHT": "open", "LULL_OPEN_NIGHT": "1"])
        let wake = app.buttons["btn.awake"]
        XCTAssertTrue(wake.waitForExistence(timeout: 8))
        XCTAssertEqual(wake.label, "Night waking")
        wake.tap()
        XCTAssertTrue(app.staticTexts["card.eyebrow"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["card.eyebrow"].label.hasPrefix("NIGHT WAKING · "), app.staticTexts["card.eyebrow"].label)
        tap(app, "confirm.awake")
        XCTAssertTrue(app.buttons["btn.asleep"].waitForExistence(timeout: 5), "awake: Asleep and Feeding")
        XCTAssertFalse(app.buttons["upForTheDay"].exists, "too early in the night for Up for the day")
        tap(app, "tab.history")
        XCTAssertFalse(app.buttons["logRow.day_start"].waitForExistence(timeout: 2), "the night goes on")
    }

    /// Awake late in the night: "Awake since …. Up for good?" with Up for the day, which ends the night.
    @MainActor func testUpForTheDayFromTheStatusLineEndsTheNight() {
        // the night ended at 12:10 AM: awake since. The Dream feed switch is off: at 4:10 the 3:30 dream feed would be overdue, and its card
        // (#242: shown through the overdue window, to 6:00) asks in place of the night line and the buttons
        let app = launch(now: "2026-12-08T04:10", extra: ["LULL_PLAN_NIGHT": "open", "LULL_DREAM_FEED": "off"])
        let line = app.staticTexts["nightLine"]
        XCTAssertTrue(line.waitForExistence(timeout: 8))
        XCTAssertTrue(line.label.hasSuffix("Up for good?"), line.label)
        tap(app, "upForTheDay")
        XCTAssertTrue(app.otherElements["card.dayStart"].waitForExistence(timeout: 5))
        tap(app, "dayStart.log")
        XCTAssertFalse(app.staticTexts["nightLine"].waitForExistence(timeout: 3))
        tap(app, "tab.history")
        let row = app.buttons["logRow.day_start"]
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        XCTAssertTrue(row.label.contains("Up for the day"), row.label)
    }

    /// Asleep late in the night, the wake button is Up for the day: it ends the sleep and the night.
    @MainActor func testAsleepLateInTheNightTheButtonIsUpForTheDay() {
        // the Dream feed switch is off: at 4:10 the 3:30 dream feed would be overdue, and its card (#242: shown through the overdue window,
        // to 6:00) asks in place of the buttons
        let app = launch(now: "2026-12-08T04:10", extra: ["LULL_PLAN_NIGHT": "open", "LULL_OPEN_NIGHT": "1", "LULL_DREAM_FEED": "off"])
        let wake = app.buttons["btn.awake"]
        XCTAssertTrue(wake.waitForExistence(timeout: 8))
        XCTAssertEqual(wake.label, "Up for the day")
        wake.tap()
        XCTAssertTrue(app.staticTexts["card.eyebrow"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["card.eyebrow"].label.hasPrefix("UP FOR THE DAY · "))
        tap(app, "confirm.awake")
        tap(app, "tab.history")
        XCTAssertTrue(app.buttons["logRow.day_start"].waitForExistence(timeout: 5))
    }

    /// #242 on screen: at 4:10 with the Dream feed switch on, the 3:30 dream feed is overdue, and its card (shown through the overdue
    /// window, to 6:00) asks Feeding or Skip in place of the night line ("Awake since …. Up for good?") and its button. The two tests above
    /// switch it off to reach the night line; this pins what a parent with the switch on sees instead.
    @MainActor func testAt410WithTheDreamFeedOnItsOverdueCardReplacesTheNightLineAndButtons() {
        let app = launch(now: "2026-12-08T04:10", extra: ["LULL_PLAN_NIGHT": "open"])
        let banner = app.descendants(matching: .any)["decisionBanner"].firstMatch
        XCTAssertTrue(banner.waitForExistence(timeout: 8), "the overdue dream feed's card")
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'dream feed'")).firstMatch.exists, "it is the dream feed's")
        XCTAssertTrue(app.buttons["decision.feeding"].exists, "Feeding")
        XCTAssertTrue(app.buttons["decision.skip"].exists, "Skip")
        XCTAssertFalse(app.staticTexts["nightLine"].exists, "no night line under it")
        XCTAssertFalse(app.descendants(matching: .any)["upForTheDay"].firstMatch.exists, "nor its Up for the day")
    }

    /// The same at 4:10 while asleep: the dream feed's card asks in place of the buttons (Up for the day among them).
    @MainActor func testAt410AsleepWithTheDreamFeedOnItsOverdueCardReplacesTheButtons() {
        let app = launch(now: "2026-12-08T04:10", extra: ["LULL_PLAN_NIGHT": "open", "LULL_OPEN_NIGHT": "1"])
        let banner = app.descendants(matching: .any)["decisionBanner"].firstMatch
        XCTAssertTrue(banner.waitForExistence(timeout: 8), "the overdue dream feed's card")
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'dream feed'")).firstMatch.exists, "it is the dream feed's")
        XCTAssertTrue(app.buttons["decision.feeding"].exists && app.buttons["decision.skip"].exists, "Feeding and Skip")
        XCTAssertFalse(app.buttons["btn.awake"].exists, "no Up for the day button under it")
    }

    // MARK: Notes and "Logged by"

    /// A note typed in the bottle sheet: one line in History, and in the editor (your own entry carries no name).
    @MainActor func testANoteFromTheLogSheetShowsInHistoryAndTheEditor() {
        let app = launch()
        tap(app, "logButton"); tap(app, "tile.feed")
        app.buttons["Bottle"].firstMatch.tap(); tap(app, "ml.90")
        let note = app.textFields["logNote"]
        XCTAssertTrue(note.waitForExistence(timeout: 5))
        note.tap(); note.typeText("slow feeder today\n")
        tap(app, "bottle.save")
        tap(app, "tab.history")
        let row = app.buttons.matching(NSPredicate(format: "identifier == 'logRow.feed_bottle' AND label CONTAINS '90 ml'")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 8))
        XCTAssertTrue(row.label.contains("Note: slow feeder today"), row.label)
        XCTAssertFalse(row.label.contains("Logged by"), "your own entry carries no name: \(row.label)")
        row.tap()
        let edit = app.textFields["editNote"]
        if !edit.waitForExistence(timeout: 2) { app.swipeUp() }   // below the times on a small phone
        XCTAssertTrue(edit.waitForExistence(timeout: 5))
        XCTAssertEqual(edit.value as? String, "slow feeder today")
        XCTAssertFalse(app.staticTexts["loggedBy"].exists, "your own entry carries no name")
    }

    /// Your name, in Settings → Account: saved on Done; an empty name is refused on the phone.
    @MainActor func testYourNameIsSavedInSettings() {
        let app = launch()
        tap(app, "tab.settings")
        // Account is near the end of Settings (under Subscription since #197, and Notifications' Live Activities since #220): scroll to it
        let field = settingsRow(app, "yourName")
        // the family's name for this phone (the mock's "Clement"), replaced
        let deadline = Date().addingTimeInterval(5)
        while (field.value as? String) != "Clement" && Date() < deadline { usleep(200_000) }
        XCTAssertEqual(field.value as? String, "Clement", "the name the family knows")
        field.coordinate(withNormalizedOffset: CGVector(dx: 0.97, dy: 0.5)).tap()   // the cursor at the end
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 10) + "Alex\n")
        XCTAssertTrue(app.descendants(matching: .any)["yourNameSaved"].waitForExistence(timeout: 5))
        XCTAssertEqual(field.value as? String, "Alex")
        field.coordinate(withNormalizedOffset: CGVector(dx: 0.97, dy: 0.5)).tap()   // the cursor at the end
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 6) + "\n")
        XCTAssertTrue(app.staticTexts["yourNameError"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts["yourNameError"].label, "Add your name.")
    }

    /// Another member's entry says who logged it, with its note, in History and in the ring's group popover.
    @MainActor func testAPartnersEntryShowsTheirNameAndNote() {
        let app = launch(extra: ["LULL_RING_FEEDS": "1", "LULL_PARTNER": "1"])
        let group = app.descendants(matching: .any)["ring.entries"].firstMatch
        XCTAssertTrue(group.waitForExistence(timeout: 8))
        group.tap()
        let rows = app.descendants(matching: .any).matching(identifier: "ringEntries.row")
        XCTAssertTrue(rows.firstMatch.waitForExistence(timeout: 5))
        XCTAssertTrue(rows.element(boundBy: 2).label.contains("Took it slowly, burped twice"), rows.element(boundBy: 2).label)
        XCTAssertTrue(rows.element(boundBy: 2).label.contains("Logged by Sam"), "VoiceOver reads the bare name with its prefix: \(rows.element(boundBy: 2).label)")
        XCTAssertFalse(rows.element(boundBy: 3).label.contains("Clement"), "your own entry: no name")
        // outside: closes the popover (the system's dismiss region; the pinned header takes a tap at the very top)
        let outside = app.otherElements["PopoverDismissRegion"]
        if outside.exists { outside.tap() } else { app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.97)).tap() }
        XCTAssertFalse(app.staticTexts["ringEntries.header"].waitForExistence(timeout: 2))
        tap(app, "tab.history")
        let row = app.buttons.matching(NSPredicate(format: "identifier == 'logRow.feed_bottle' AND label CONTAINS '60 ml'")).firstMatch
        if !row.waitForExistence(timeout: 3) { app.swipeUp() }
        XCTAssertTrue(row.waitForExistence(timeout: 8))
        XCTAssertTrue(row.label.contains("Logged by Sam") && row.label.contains("Took it slowly"), row.label)
    }

    /// LUL-55: the editor's bar reads [ × ] [ 🗑 ]  Edit  [ Save ]. The trash is in reach without scrolling, asks before it deletes, and
    /// the × (labelled Cancel) still closes the editor.
    @MainActor func testTheEditorsTrashSitsBesideTheCloseAndAsksBeforeDeleting() {
        let app = launch()
        tap(app, "logButton"); tap(app, "tile.diaper"); tap(app, "diaper.wet")
        tap(app, "tab.history")
        let rows = app.buttons.matching(identifier: "logRow.diaper")
        XCTAssertTrue(rows.firstMatch.waitForExistence(timeout: 5))
        let before = rows.count
        rows.firstMatch.tap()
        let cancel = app.buttons["closeEvent"], trash = app.buttons["deleteEvent"], save = app.buttons["saveEvent"]
        XCTAssertTrue(save.waitForExistence(timeout: 5))
        XCTAssertTrue(trash.exists); XCTAssertTrue(trash.isHittable, "in the bar: no scrolling to reach it")
        XCTAssertEqual(trash.label, "Delete")
        XCTAssertLessThan(cancel.frame.maxX, trash.frame.minX + 1, "× far left, the trash right beside it")
        XCTAssertLessThan(trash.frame.maxX, save.frame.minX, "on the left, opposite Save")
        XCTAssertEqual(trash.frame.midY, save.frame.midY, accuracy: 6, "in the same bar")
        XCTAssertEqual(cancel.label, "Cancel", "the × reads Cancel to VoiceOver")
        // the time sits in a glass card: "When" is inset well clear of the section's rounded clip (flush, it lost the left of its "W")
        let when = app.staticTexts["When"].firstMatch, form = app.descendants(matching: .any)["eventForm"].firstMatch
        XCTAssertTrue(when.waitForExistence(timeout: 5))
        XCTAssertGreaterThanOrEqual(when.frame.minX - form.frame.minX, 28, "When \(when.frame) in the form \(form.frame)")
        // the × closes without deleting
        cancel.tap()
        XCTAssertTrue(save.waitForNonExistence(timeout: 5), "closed")
        XCTAssertEqual(rows.count, before)
        // the trash asks first; Delete deletes and closes
        rows.firstMatch.tap()
        XCTAssertTrue(trash.waitForExistence(timeout: 5))
        trash.tap()
        let confirm = app.buttons["confirmDelete"].firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 5), "never deletes silently")
        XCTAssertTrue(save.exists, "still open while it asks")
        confirm.tap()
        XCTAssertTrue(save.waitForNonExistence(timeout: 5), "the editor closed")
        XCTAssertEqual(rows.count, before - 1, "deleted")
    }

    @MainActor func testEditAcrossMidnight() {
        let app = launch(now: "2026-12-08T00:30")
        tap(app, "logButton")
        tap(app, "tile.diaper")
        tap(app, "diaper.wet")
        tap(app, "tab.history")
        // the new diaper is under Today
        let row = app.buttons["logRow.diaper"]
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts["dayTitle"].label, "Tuesday 8 December")
        row.tap()
        for _ in 0..<12 { tap(app, "start.minus5") } // an hour back
        tap(app, "saveEvent")
        // it is now on Monday, 11:30 pm, with the night sleep that began that evening
        XCTAssertFalse(app.buttons["logRow.diaper"].waitForExistence(timeout: 2), "no longer today")
        tap(app, "dayChip.2026-12-07")
        let moved = app.buttons.matching(identifier: "logRow.diaper").firstMatch
        XCTAssertTrue(moved.waitForExistence(timeout: 5))
        XCTAssertTrue(moved.label.contains("11:30 pm"), moved.label)
        XCTAssertTrue(app.buttons["logRow.sleep"].exists)
    }

    @MainActor func testChatLogsEventWithReceiptAndUndo() {
        let app = launch()
        tap(app, "tab.chat")
        let input = app.textFields["chatInput"]
        XCTAssertTrue(input.waitForExistence(timeout: 5))
        input.tap()
        input.typeText("he fell asleep at 2:10")
        tap(app, "chatSend")
        XCTAssertTrue(app.descendants(matching: .any)["receipt"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["Logged sleep from 2:10"].exists)
        // the Undo in the chat's own receipt (the iPad keeps Home's saved line in the tree too)
        let chatUndo = app.scrollViews["chatScroll"].buttons["undo"].firstMatch
        XCTAssertTrue(chatUndo.waitForExistence(timeout: 5)); chatUndo.tap()
        XCTAssertTrue(app.staticTexts["Undone"].waitForExistence(timeout: 5))
        app.staticTexts["Undone"].tap()   // a tap on the messages: the keyboard goes, and the bar comes back
        tap(app, "tab.home")
        XCTAssertTrue(app.staticTexts["Awake"].waitForExistence(timeout: 5))
    }

    @MainActor func testPuttingDownOpensTheSleepSheetFirstAndCancelKeepsTheBanner() {
        let app = launch(extra: ["LULL_DECISION": "putdown"])
        XCTAssertTrue(app.descendants(matching: .any)["decisionBanner"].waitForExistence(timeout: 8))
        tap(app, "decision.putting_down")
        XCTAssertTrue(app.buttons["confirm.asleep"].waitForExistence(timeout: 5), "the normal sleep sheet opens, nothing is logged yet")
        XCTAssertTrue(app.staticTexts["Awake"].exists || app.buttons["btn.asleep"].exists, "still awake behind the sheet")
        closeCard(app)
        XCTAssertTrue(app.descendants(matching: .any)["decisionBanner"].waitForExistence(timeout: 5), "cancel leaves the banner")
        tap(app, "decision.putting_down"); tap(app, "confirm.asleep")
        XCTAssertFalse(app.descendants(matching: .any)["decisionBanner"].waitForExistence(timeout: 2), "answered once the sleep is confirmed")
        XCTAssertTrue(app.staticTexts["stateTitle"].waitForExistence(timeout: 5)); XCTAssertEqual(app.staticTexts["stateTitle"].label, "Asleep")
        // the sleep it logged shows in History; the decision row would only repeat it
        tap(app, "tab.history")
        XCTAssertTrue(app.buttons["logRow.sleep"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["logRow.decision"].exists, "an action-logged decision is hidden")
    }

    @MainActor func testReturningWithAnOldPlanShowsThePlanningLightNotTheStaleMessageWhileItLoads() {
        let app = launch(extra: ["LULL_START_STALE": "1", "LULL_SLOW_PULL": "4"])
        XCTAssertTrue(app.descendants(matching: .any)["updating"].waitForExistence(timeout: 3), "the planning light while the first pull runs")
        XCTAssertFalse(app.staticTexts["planStale"].exists, "no 'plan not refreshed' while it loads")
        // then it settles: the light goes, and the pull worked, so there is no stale message either
        let gone = NSPredicate(format: "exists == false")
        expectation(for: gone, evaluatedWith: app.descendants(matching: .any)["updating"].firstMatch)
        // the slow pull alone is 4 s; on a loaded machine (a load average in the hundreds) the settle took over 15 s
        waitForExpectations(timeout: 30)
        XCTAssertFalse(app.staticTexts["planStale"].exists)
    }

    @MainActor func testWhenTheBackendFailsThePlanningLightStaysAndThereIsNoMessage() {
        let app = launch(extra: ["LULL_START_STALE": "1", "LULL_OFFLINE": "1"])
        XCTAssertTrue(app.descendants(matching: .any)["updating"].waitForExistence(timeout: 8), "the light while the plan is old")
        sleep(4)
        XCTAssertTrue(app.descendants(matching: .any)["updating"].exists, "still there after the pull failed")
        XCTAssertFalse(app.staticTexts["planStale"].exists, "no 'plan not refreshed' message")
        XCTAssertFalse(app.buttons["planRetry"].exists)
    }

    @MainActor func testDecisionBannerAndSettings() {
        let app = launch(extra: ["LULL_DECISION": "1"])
        XCTAssertTrue(app.descendants(matching: .any)["decisionBanner"].waitForExistence(timeout: 8))
        // the big buttons are hidden while it asks (a sleep change answering it: DecisionSheetsTests); an answer closes it, and they are back
        XCTAssertFalse(app.buttons["btn.asleep"].exists)
        tap(app, "decision.let_sleep")
        XCTAssertFalse(app.descendants(matching: .any)["decisionBanner"].waitForExistence(timeout: 2))
        XCTAssertTrue(app.buttons["btn.asleep"].waitForExistence(timeout: 5))
        // a non-redundant answer stays in History as a read-only detail with one action
        tap(app, "tab.history")
        let row = app.buttons["logRow.decision"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        XCTAssertFalse(row.label.contains("let_sleep") || row.label.contains("promptId"), row.label)
        row.tap()
        XCTAssertTrue(app.descendants(matching: .any)["decisionDetail"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.datePickers.firstMatch.exists, "no time to change")
        XCTAssertFalse(app.buttons["saveEvent"].exists)
        // LUL-55: [ × ] [ 🗑 ] at the top left, no bar at the bottom: within reach without scrolling
        let trash = app.buttons["deleteEvent"], close = app.buttons["closeDecision"]
        XCTAssertEqual(close.label, "Close", "the × reads Close (there is nothing to save)")
        XCTAssertTrue(trash.waitForExistence(timeout: 5)); XCTAssertTrue(trash.isHittable, "the trash is in the bar, no scrolling")
        XCTAssertLessThan(close.frame.maxX, trash.frame.minX + 1, "× far left, the trash beside it")
        XCTAssertLessThan(trash.frame.maxY, app.windows.firstMatch.frame.midY, "at the top")
        tap(app, "deleteEvent")
        XCTAssertTrue(app.buttons["confirmDelete"].firstMatch.waitForExistence(timeout: 5), "asks first")
        tap(app, "confirmDelete")
        XCTAssertTrue(app.buttons["logRow.decision"].waitForNonExistence(timeout: 5), "deleted")
        tap(app, "tab.settings")
        settingsRow(app, "keyRow")
        // slow swipes until the cost shows: one fast swipe flings a small screen (the SE) past it
        let cost = app.staticTexts["todayCost"], amount = app.staticTexts["$0.083"]
        for _ in 0..<6 where !(cost.exists || amount.exists) { app.swipeUp(velocity: .slow) }
        XCTAssertTrue(cost.waitForExistence(timeout: 5) || amount.waitForExistence(timeout: 5))
    }

    // MARK: The model picker

    @MainActor func testSettingsTurnsOnTheBottleReminderAndChoosesHowEarly() {
        let app = launch(extra: ["LULL_FEED_PREDICTIONS": "1"])
        tap(app, "tab.settings")
        let toggle = app.switches["prepare.toggle"]
        for _ in 0..<5 where !(toggle.exists && toggle.isHittable) { app.swipeUp() }
        XCTAssertTrue(toggle.isHittable, "in Notifications")
        XCTAssertEqual(toggle.value as? String, "0", "off until turned on")
        XCTAssertFalse(app.buttons["prepare.lead"].exists, "How early shows once it is on")
        toggle.switches.firstMatch.tap()
        XCTAssertEqual(toggle.value as? String, "1")
        let lead = app.buttons["prepare.lead"]
        // the list is lazy: the new row may be just below the screen until scrolled to
        for _ in 0..<3 where !(lead.waitForExistence(timeout: 1) && lead.isHittable) { app.swipeUp() }
        XCTAssertTrue(lead.waitForExistence(timeout: 3))
        XCTAssertTrue(lead.label.contains("15 min"), "15 minutes by default: \(lead.label)")
        lead.tap()
        for m in [5, 10, 15, 20, 30, 45] { XCTAssertTrue(app.buttons["\(m) min"].waitForExistence(timeout: 2), "\(m) min") }
        app.buttons["30 min"].tap()
        XCTAssertTrue(app.buttons["prepare.lead"].label.contains("30 min"), app.buttons["prepare.lead"].label)
    }

    @MainActor func testTheModelPickerSearchesChoosesAndSaves() {
        let app = launch()
        tap(app, "tab.settings")
        settingsRow(app, "modelPicker").tap()   // below Babies, Stats and Subscription since #197: scroll to it
        XCTAssertTrue(app.buttons["model.anthropic/claude-sonnet-5.5"].waitForExistence(timeout: 8), "Recommended on top")
        XCTAssertTrue(app.staticTexts["Recommended"].exists && app.staticTexts["All models"].exists)
        let search = app.searchFields.firstMatch
        search.tap(); search.typeText("llama")
        XCTAssertTrue(app.buttons["model.meta-llama/llama-4-70b"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["model.anthropic/claude-sonnet-5.5"].exists, "filtered as you type")
        XCTAssertTrue(app.staticTexts["Meta · $0.60 / $0.60 per 1M"].exists, "name, provider and a rough cost")
        app.buttons["model.meta-llama/llama-4-70b"].tap()
        XCTAssertTrue(app.buttons["modelPicker"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Llama 4 70B"].exists || app.buttons["modelPicker"].label.contains("meta-llama/llama-4-70b") || app.buttons["modelPicker"].label.contains("Llama"), "the row shows the choice")
    }

    @MainActor func testAFailedModelSaveKeepsTheListOpenAndSaysSoThenASecondTapSaves() {
        let app = launch(extra: ["LULL_FAIL_MODEL_SAVE": "1"])
        tap(app, "tab.settings")
        settingsRow(app, "modelPicker").tap()   // below Babies, Stats and Subscription since #197: scroll to it
        let llama = app.buttons["model.meta-llama/llama-4-70b"]
        XCTAssertTrue(llama.waitForExistence(timeout: 8))
        llama.tap()
        XCTAssertTrue(app.staticTexts["Could not save that. Try again."].waitForExistence(timeout: 5), "the failure is shown, pinned above the list")
        XCTAssertTrue(llama.exists, "the list stays open")
        llama.tap()   // the second try works
        XCTAssertTrue(app.buttons["modelPicker"].waitForExistence(timeout: 5))
        XCTAssertFalse(llama.waitForExistence(timeout: 2), "the list closed after a good save")
        XCTAssertTrue(app.buttons["modelPicker"].label.contains("Llama 4 70B"), "the row shows the name")
    }

    @MainActor func testOfflineThePickerShowsOnlyTheRecommendedModels() {
        let app = launch(extra: ["LULL_MISSING_ROUTES": "models"])
        tap(app, "tab.settings")
        settingsRow(app, "modelPicker").tap()   // below Babies, Stats and Subscription since #197: scroll to it
        XCTAssertTrue(app.buttons["model.google/gemini-3-flash"].waitForExistence(timeout: 8))
        XCTAssertFalse(app.staticTexts["All models"].exists, "no full list without the route")
    }

    // MARK: Settings is never a dead end

    /// Settings has no inline text field now (the model search and the key card are sheets), but the page must never be a dead end:
    /// type in the model search, close it, check the title and the bar, go Home.
    @MainActor func testSettingsFieldKeyboardAndTabBar() {
        let app = launch()
        tap(app, "tab.settings")
        settingsRow(app, "modelPicker").tap()   // below Babies, Stats and Subscription since #197: scroll to it
        let search = app.searchFields.firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 8))
        search.tap(); search.typeText("abc")
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        app.keyboards.buttons["Search"].tap()   // the keyboard's own key closes it
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5), "the keyboard goes")
        // the search field's own close button (the phone shows one; an iPad form sheet may not), then the sheet's Cancel
        let close = app.buttons["Close"].firstMatch
        if UIDevice.current.userInterfaceIdiom == .pad {
            if close.waitForExistence(timeout: 2) { close.tap() }
        } else {
            XCTAssertTrue(close.waitForExistence(timeout: 2), "the phone's sheet has Close")
            close.tap()
        }
        tap(app, "modelPickerCancel")
        XCTAssertTrue(app.buttons["modelPicker"].waitForExistence(timeout: 5), "back on Settings")
        let homeTab = app.buttons["tab.home"]
        XCTAssertTrue(homeTab.waitForExistence(timeout: 5))
        let hittable = NSPredicate(format: "isHittable == true")
        XCTAssertEqual(XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: hittable, object: homeTab)], timeout: 8), .completed, "tab bar is back")
        // The title stays below the status bar, and the bar takes us Home.
        let title = app.navigationBars["Settings"]
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        if UIDevice.current.userInterfaceIdiom == .phone {
            // a Dynamic Island phone (tall screen) has a 50 pt status area, the SE a 20 pt one; an iPad has neither
            let statusArea: Double = app.windows.firstMatch.frame.height >= 800 ? 40 : 18
            XCTAssertGreaterThan(title.frame.minY, statusArea, "the Settings bar runs under the status bar")
        }
        tap(app, "tab.home")
        XCTAssertTrue(app.descendants(matching: .any)["btn.asleep"].waitForExistence(timeout: 5))
    }

    // MARK: Settings has one key card

    @MainActor func testSettingsHasOneKeyCardLikeOnboarding() {
        let app = launch()
        tap(app, "tab.settings")
        settingsRow(app, "keyRow")
        XCTAssertFalse(app.buttons["Save key"].exists, "the old Save key button is gone")
        XCTAssertFalse(app.secureTextFields["Or paste a new key"].exists, "and the old paste field")
        tap(app, "keyRow")     // the one row for the key leads to Change key
        tap(app, "keyCardOpen")
        XCTAssertTrue(app.buttons["connectOpenRouter"].waitForExistence(timeout: 5), "Connect with OpenRouter first")
        let field = app.secureTextFields["keyField"]
        XCTAssertTrue(field.waitForExistence(timeout: 5), "a pasted key second")
        field.tap(); field.typeText("nope")
        tap(app, "keyCheck")
        XCTAssertTrue(app.staticTexts["OpenRouter did not accept that key. Check it and paste it again."].waitForExistence(timeout: 5)
                      || app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'did not accept'")).firstMatch.waitForExistence(timeout: 5), "the same error as onboarding")
        field.tap(); field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 8) + "sk-or-v1-abcd7777")
        tap(app, "keyCheck")
        XCTAssertTrue(app.buttons["keyCardOpen"].waitForExistence(timeout: 8), "the card closes once the key is saved")
        XCTAssertTrue(app.staticTexts["Connected, ends 7777"].waitForExistence(timeout: 5) || app.descendants(matching: .any)["keyMasked"].firstMatch.label.contains("7777"))
    }

    // MARK: Onboarding

    @MainActor func launchOnboarding(extra: [String: String] = [:]) -> XCUIApplication {
        launch(extra: ["LULL_ONBOARDING": "1", "LULL_TIER": "byok"].merging(extra) { $1 })
    }

    /// Public onboarding (Standard managed path): Baby → Plan Picker → Questions → Backfill → Plan → Notifications → Home,
    /// with zero OpenRouter or model-picker UI and visible non-medical-advice disclosure.
    @MainActor func testPublicManagedOnboardingSkipsOpenRouterAndModel() {
        let app = launchOnboarding(extra: ["LULL_TIER": "free"])
        tap(app, "mockSignIn")
        let name = app.textFields["babyName"]
        XCTAssertTrue(name.waitForExistence(timeout: 8))
        XCTAssertTrue(exists(app, "nonMedicalDisclosure"))
        name.tap(); name.typeText("Mika")
        tap(app, "pronoun.she")
        tap(app, "birthDateChoose")
        tap(app, "feeding.breast")
        tap(app, "babyContinue")
        XCTAssertTrue(exists(app, "planPicker.standard"))
        XCTAssertTrue(exists(app, "planPicker.pro"))
        tap(app, "planPicker.subscribe")
        XCTAssertFalse(app.buttons["connectOpenRouter"].exists)
        XCTAssertFalse(exists(app, "modelStep", timeout: 1))
        var guardCount = 0
        while !app.descendants(matching: .any)["backfillTitle"].exists && guardCount < 8 {
            let option = app.descendants(matching: .any)["q.option.0"].firstMatch
            if option.waitForExistence(timeout: 4) { option.tap() }
            guardCount += 1
        }
        XCTAssertTrue(exists(app, "backfillTitle"))
        tap(app, "addNap")
        tap(app, "backfillContinue")
        XCTAssertTrue(exists(app, "planReady", timeout: 20))
        tap(app, "planContinue")
        tap(app, "notifAllow")
        XCTAssertTrue(app.staticTexts["stateTitle"].waitForExistence(timeout: 10))
    }

    /// Free manual-logging path: Baby → Plan Picker → Continue free → Home (with Resume AI pill, no AI steps).
    @MainActor func testPublicFreeOnboardingLandsOnHome() {
        let app = launchOnboarding(extra: ["LULL_TIER": "free"])
        tap(app, "mockSignIn")
        let name = app.textFields["babyName"]
        XCTAssertTrue(name.waitForExistence(timeout: 8))
        name.tap(); name.typeText("Mika")
        tap(app, "pronoun.she")
        tap(app, "birthDateChoose")
        tap(app, "feeding.breast")
        tap(app, "babyContinue")
        XCTAssertTrue(exists(app, "planPicker.free"))
        tap(app, "planPicker.free")
        XCTAssertTrue(app.staticTexts["stateTitle"].waitForExistence(timeout: 10))
        XCTAssertTrue(exists(app, "homeResumeAI"))
    }

    /// Screenshots of the new public onboarding & Plan Picker flow (LULL_SHOTS_DIR=/path); skipped otherwise.
    @MainActor func testScreenshotsOfOnboardingMonetization() throws {
        guard let dir = ProcessInfo.processInfo.environment["LULL_SHOTS_DIR"], !dir.isEmpty else {
            throw XCTSkip("no LULL_SHOTS_DIR")
        }
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        func shot(_ app: XCUIApplication, _ name: String) {
            sleep(1)
            try? app.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: dir + "/" + name + ".png"))
        }

        // 1. Managed onboarding flow: Baby → Plan Picker (Annual / bottom / Monthly) → Questions (no OpenRouter/Model)
        let app = launchOnboarding(extra: ["LULL_TIER": "free"])
        tap(app, "mockSignIn")
        let name = app.textFields["babyName"]
        XCTAssertTrue(name.waitForExistence(timeout: 8))
        name.tap(); name.typeText("Mika")
        tap(app, "pronoun.she")
        tap(app, "birthDateChoose")
        tap(app, "feeding.breast")
        app.swipeUp()
        shot(app, "1-onboarding-baby")
        tap(app, "babyContinue")
        XCTAssertTrue(exists(app, "planPicker.standard"))
        shot(app, "2-plan-picker-annual")
        app.swipeUp()
        shot(app, "3-plan-picker-bottom")
        app.swipeDown()
        let monthly = app.segmentedControls["planPicker.cadence"].buttons["Monthly"]
        if monthly.waitForExistence(timeout: 4) { monthly.tap() }
        shot(app, "4-plan-picker-monthly")
        tap(app, "planPicker.subscribe")
        _ = app.descendants(matching: .any)["q.option.0"].firstMatch.waitForExistence(timeout: 8)
        shot(app, "5-onboarding-managed-questions")
        app.terminate()

        // 2. Free manual-logging flow: Plan Picker → Continue free → Home
        let freeApp = launchOnboarding(extra: ["LULL_TIER": "free"])
        tap(freeApp, "mockSignIn")
        let freeName = freeApp.textFields["babyName"]
        XCTAssertTrue(freeName.waitForExistence(timeout: 8))
        freeName.tap(); freeName.typeText("Mika")
        tap(freeApp, "pronoun.she")
        tap(freeApp, "birthDateChoose")
        tap(freeApp, "feeding.breast")
        tap(freeApp, "babyContinue")
        XCTAssertTrue(exists(freeApp, "planPicker.free"))
        tap(freeApp, "planPicker.free")
        XCTAssertTrue(freeApp.staticTexts["stateTitle"].waitForExistence(timeout: 10))
        freeApp.swipeUp()
        shot(freeApp, "6-free-mode-home")
    }

    @MainActor func exists(_ app: XCUIApplication, _ id: String, timeout: TimeInterval = 8) -> Bool {
        app.descendants(matching: .any)[id].firstMatch.waitForExistence(timeout: timeout)
    }

    /// Settings has opened: its first section (Babies, with Add baby) shows.
    @MainActor func settingsOpened(_ app: XCUIApplication) -> Bool { exists(app, "addBaby") }

    /// A Settings row below the first screenful: Model & key sits under Babies, Stats and Subscription (#197), and the list builds a row only
    /// near the screen, so scroll down to it (slowly: a fast swipe flings a small screen past it).
    @MainActor @discardableResult func settingsRow(_ app: XCUIApplication, _ id: String, file: StaticString = #filePath, line: UInt = #line) -> XCUIElement {
        let el = app.descendants(matching: .any)[id].firstMatch
        XCTAssertTrue(settingsOpened(app), "Settings opened", file: file, line: line)
        for _ in 0..<8 where !(el.exists && el.isHittable) { app.swipeUp(velocity: .slow) }
        XCTAssertTrue(el.exists && el.isHittable, "\(id) in Settings", file: file, line: line)
        return el
    }

    /// Sign in, baby, key, model, model questions, back-fill, first plan, notifications, then Home with a plan.
    @MainActor func testOnboardingFromSignInToHomeWithAPlan() {
        let app = launchOnboarding()
        // The Sign in with Apple sheet cannot be driven by XCUITest: the mock build shows a stand-in button.
        tap(app, "mockSignIn")
        // Baby
        let name = app.textFields["babyName"]
        XCTAssertTrue(name.waitForExistence(timeout: 8))
        name.tap(); name.typeText("Mika")
        tap(app, "pronoun.she")
        tap(app, "birthDateChoose")
        tap(app, "feeding.breast")
        tap(app, "babyContinue")
        // Key
        // "Connect with OpenRouter" (the mock build answers the sign-in sheet by itself)
        XCTAssertTrue(app.buttons["connectOpenRouter"].waitForExistence(timeout: 8))
        tap(app, "connectOpenRouter")
        // Model and reasoning (medium is the default)
        XCTAssertTrue(exists(app, "modelStep"))
        tap(app, "modelContinue")
        // Model questions: tap the first option of each one until the back-fill shows
        var guardCount = 0
        while !app.descendants(matching: .any)["backfillTitle"].exists && guardCount < 8 {
            let option = app.descendants(matching: .any)["q.option.0"].firstMatch
            if option.waitForExistence(timeout: 4) { option.tap() }
            guardCount += 1
        }
        // Today's back-fill: one nap, then on
        XCTAssertTrue(exists(app, "backfillTitle"))
        tap(app, "addNap")
        tap(app, "backfillContinue")
        // First plan
        XCTAssertTrue(exists(app, "planReady", timeout: 20))
        tap(app, "planContinue")
        // Notifications, with a reason
        XCTAssertTrue(exists(app, "notifReason"))
        tap(app, "notifAllow")
        // Home, with a plan
        XCTAssertTrue(app.staticTexts["stateTitle"].waitForExistence(timeout: 10))
        XCTAssertTrue(exists(app, "headline"), "a line about the plan's next nap and bedtime is on Home")
        XCTAssertFalse(app.descendants(matching: .any)["headline"].firstMatch.label.isEmpty)
    }

    /// Forward to the today step, back to the model step, and forward again: no error, and the answers are not sent
    /// a second time (which would fail).
    @MainActor func testBackAndForwardOverTheQuestionsHasNoError() {
        let app = launchOnboarding()
        tap(app, "mockSignIn")
        let name = app.textFields["babyName"]
        XCTAssertTrue(name.waitForExistence(timeout: 8))
        name.tap(); name.typeText("Mika")
        tap(app, "pronoun.she")
        tap(app, "birthDateChoose")
        tap(app, "feeding.breast")
        tap(app, "babyContinue")
        let key = app.secureTextFields["keyField"]
        XCTAssertTrue(key.waitForExistence(timeout: 8))
        key.tap(); key.typeText("sk-or-v1-abcdef123456")
        tap(app, "keyCheck")
        XCTAssertTrue(exists(app, "modelStep"))
        tap(app, "modelContinue")
        func answerAll() {
            var n = 0
            while !app.descendants(matching: .any)["backfillTitle"].exists && n < 8 {
                let option = app.descendants(matching: .any)["q.option.0"].firstMatch
                if option.waitForExistence(timeout: 4) { option.tap() }
                n += 1
            }
        }
        answerAll()
        XCTAssertTrue(exists(app, "backfillTitle"))
        // The answers were sent: Back from today goes to the model step (nothing to ask again), and forward comes back to today
        tap(app, "onboardingBack")
        XCTAssertTrue(exists(app, "modelStep"))
        tap(app, "modelContinue")
        XCTAssertTrue(exists(app, "backfillTitle"))
        XCTAssertFalse(app.descendants(matching: .any)["questionsRetry"].exists, "no failed send")
        XCTAssertFalse(app.staticTexts["Your answers were not sent. Check your connection and try again."].exists)
    }

    /// The controls of the today step respond: toggles switch, a picked time sticks the first time, and the one-line box
    /// goes once a time is entered.
    @MainActor func testTodayStepControlsRespond() {
        let app = launchOnboarding()
        tap(app, "mockSignIn")
        let name = app.textFields["babyName"]
        XCTAssertTrue(name.waitForExistence(timeout: 8))
        name.tap(); name.typeText("Mika")
        tap(app, "pronoun.she")
        tap(app, "birthDateChoose")
        tap(app, "feeding.breast")
        tap(app, "babyContinue")
        let key = app.secureTextFields["keyField"]
        XCTAssertTrue(key.waitForExistence(timeout: 8))
        key.tap(); key.typeText("sk-or-v1-abcdef123456")
        tap(app, "keyCheck")
        tap(app, "modelContinue")
        var n = 0
        while !app.descendants(matching: .any)["backfillTitle"].exists && n < 8 {
            let option = app.descendants(matching: .any)["q.option.0"].firstMatch
            if option.waitForExistence(timeout: 4) { option.tap() }
            n += 1
        }
        XCTAssertTrue(exists(app, "backfillTitle"))
        XCTAssertTrue(exists(app, "backfillText"), "the one-line box is there before any time is entered")
        // toggles switch
        let night = app.switches["includeNight"]
        XCTAssertTrue(night.waitForExistence(timeout: 5))
        let before = night.value as? String
        night.tap()
        XCTAssertNotEqual(night.value as? String, before, "the toggle switched")
        night.tap()
        XCTAssertEqual(night.value as? String, before)
        // a nap: add it, switch Still asleep, remove it
        tap(app, "addNap")
        XCTAssertFalse(app.descendants(matching: .any)["backfillText"].exists, "a time was entered: the box is gone")
        let still = app.switches.matching(NSPredicate(format: "identifier BEGINSWITH 'stillAsleep.'")).firstMatch
        XCTAssertTrue(still.waitForExistence(timeout: 5))
        let stillBefore = still.value as? String
        still.tap()
        XCTAssertNotEqual(still.value as? String, stillBefore)
        app.buttons["Remove nap"].firstMatch.tap()
        XCTAssertTrue(exists(app, "backfillText"), "no time left: the box is back")
        // the time selector: a nudge sticks the first time, and the one-line box goes
        XCTAssertTrue(exists(app, "bedtime.readout"))
        let hint = app.staticTexts["bedtime.hint"]
        let hintBefore = hint.label
        tap(app, "bedtime.minus5")
        XCTAssertNotEqual(hint.label, hintBefore, "the first nudge was kept")
        XCTAssertFalse(app.descendants(matching: .any)["backfillText"].waitForExistence(timeout: 2), "a time was entered: the box is gone")
    }

    /// Holding a nudge button repeats it (it is one of the things the selector is for).
    @MainActor func testHoldingANudgeButtonRepeats() {
        let app = launch()
        tap(app, "logButton")
        tap(app, "tile.diaper")
        let hint = app.staticTexts["start.hint"]
        XCTAssertTrue(hint.waitForExistence(timeout: 5))
        app.descendants(matching: .any)["start.minus1"].firstMatch.press(forDuration: 2.5)
        let minutes = Int(hint.label.split(separator: " ").first ?? "") ?? 0
        XCTAssertGreaterThanOrEqual(minutes, 4, "a 2.5 s hold gave several steps: \(hint.label)")
        // and it stopped when the finger lifted
        let after = hint.label
        sleep(1)
        XCTAssertEqual(hint.label, after)
    }

    /// A hold ends when the touch is taken away too (dragged off the button, as a scroll would): no steps after that.
    @MainActor func testADragThatLeavesTheButtonStopsTheRepeat() {
        let app = launch()
        tap(app, "logButton")
        tap(app, "tile.diaper")
        let hint = app.staticTexts["start.hint"]
        XCTAssertTrue(hint.waitForExistence(timeout: 5))
        let button = app.descendants(matching: .any)["start.minus1"].firstMatch
        let away = app.staticTexts["start.hint"]
        button.press(forDuration: 1.6, thenDragTo: away)
        let after = hint.label
        sleep(2)
        XCTAssertEqual(hint.label, after, "the repeat stopped when the finger left: \(hint.label)")
    }

    /// The selector in the Log sheet: nudges, the wheel, the cap at now.
    @MainActor func testTimeSelectorNudgesAndStopsAtNow() {
        let app = launch()
        tap(app, "logButton")
        tap(app, "tile.diaper")
        let hint = app.staticTexts["start.hint"]
        XCTAssertTrue(hint.waitForExistence(timeout: 5))
        XCTAssertEqual(hint.label, "now")
        tap(app, "start.minus5"); tap(app, "start.minus5")
        XCTAssertEqual(hint.label, "10 min ago")
        tap(app, "start.minus1")
        XCTAssertEqual(hint.label, "11 min ago")
        tap(app, "start.plus5"); tap(app, "start.plus5"); tap(app, "start.plus5") // 11 -> 6 -> 1 -> the cap
        XCTAssertTrue(hint.label.contains("can't be later"), hint.label)
        tap(app, "start.minus5")
        tap(app, "start.now")
        XCTAssertEqual(hint.label, "now")
        // the wheel
        tap(app, "start.open")
        XCTAssertTrue(app.pickerWheels.firstMatch.waitForExistence(timeout: 5))
        tap(app, "start.wheelDone")
        XCTAssertTrue(app.buttons["diaper.wet"].waitForExistence(timeout: 5))
    }

    // MARK: The Log sheet and the confirm sheets

    @MainActor func testBottleFromThePlusSheetWithUndo() {
        let app = launch()
        tap(app, "logButton")
        tap(app, "tile.feed")
        tap(app, "feedKind")  // the switch: Breast | Bottle
        app.buttons["Bottle"].firstMatch.tap()
        tap(app, "ml.90")
        tap(app, "ml.plus")
        XCTAssertEqual(app.staticTexts["ml.value"].label, "95 ml")
        tap(app, "bottle.save")
        XCTAssertTrue(app.staticTexts["savedLine"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts["savedLine"].label, "Bottle saved")
        tap(app, "undo")
        XCTAssertFalse(app.staticTexts["savedLine"].waitForExistence(timeout: 2))
    }

    @MainActor func testFeedingOpensOnTheKindUsedLast() {
        let app = launch()
        tap(app, "btn.feeding")
        XCTAssertTrue(app.buttons["side.left"].waitForExistence(timeout: 5), "the first time: Breast")
        closeCard(app)
        tap(app, "logButton"); tap(app, "tile.feed")
        app.buttons["Bottle"].firstMatch.tap()
        tap(app, "bottle.save")
        XCTAssertTrue(app.staticTexts["savedLine"].waitForExistence(timeout: 5))
        tap(app, "btn.feeding")
        XCTAssertTrue(app.staticTexts["ml.value"].waitForExistence(timeout: 5), "Feeding opens on Bottle, as it was used last")
        app.buttons["Breast"].firstMatch.tap()
        XCTAssertTrue(app.buttons["side.left"].waitForExistence(timeout: 5), "and Breast is one tap away")
    }

    @MainActor func testBreastTimerFromFeedingSwitchPauseAndDone() {
        let app = launch()
        tap(app, "btn.feeding")
        tap(app, "side.left")
        XCTAssertTrue(app.staticTexts["feed.timer"].waitForExistence(timeout: 5))
        tap(app, "side.right")   // switch side
        tap(app, "side.right")   // the running side: pause
        XCTAssertTrue(app.staticTexts["feed.paused"].waitForExistence(timeout: 5))
        tap(app, "side.right")   // go on
        XCTAssertFalse(app.staticTexts["feed.paused"].waitForExistence(timeout: 2))
        tap(app, "feed.done")
        XCTAssertTrue(app.staticTexts["stateTitle"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts["stateTitle"].label, "Awake")
    }

    @MainActor func testTheTimerOpensTheSameFromThePlusTile() {
        let app = launch()
        tap(app, "btn.feeding")
        tap(app, "side.left")
        XCTAssertTrue(app.staticTexts["feed.timer"].waitForExistence(timeout: 5))
        closeCard(app)
        XCTAssertEqual(app.staticTexts["stateTitle"].label, "Awake", "Home stays Awake: the feed adds its bar")
        XCTAssertTrue(app.descendants(matching: .any)["feedBar"].firstMatch.waitForExistence(timeout: 5))
        tap(app, "logButton")
        XCTAssertTrue(app.buttons["tile.feed"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["tile.feed"].label.contains("timer running"), "the Feed tile says the timer runs: \(app.buttons["tile.feed"].label)")
        tap(app, "tile.feed")
        XCTAssertTrue(app.staticTexts["feed.timer"].waitForExistence(timeout: 5), "the same timer")
    }

    @MainActor func testAsleepAndAwakeConfirmSheetsLogNothingUntilConfirmed() {
        let app = launch()
        tap(app, "btn.asleep")
        XCTAssertTrue(app.buttons["confirm.asleep"].waitForExistence(timeout: 5))
        closeCard(app)
        XCTAssertEqual(app.staticTexts["stateTitle"].label, "Awake", "cancel logs nothing")
        tap(app, "btn.asleep")
        tap(app, "start.minus5")
        tap(app, "confirm.asleep")
        XCTAssertTrue(app.staticTexts["Asleep"].waitForExistence(timeout: 5))
        tap(app, "btn.awake")
        closeCard(app)
        XCTAssertEqual(app.staticTexts["stateTitle"].label, "Asleep", "cancel logs nothing")
        tap(app, "btn.awake")
        tap(app, "confirm.awake")
        XCTAssertTrue(app.staticTexts["Awake"].waitForExistence(timeout: 5))
    }

    @MainActor func testDiaperIsOneTapWithUndo() {
        let app = launch()
        tap(app, "logButton")
        tap(app, "tile.diaper")
        tap(app, "diaper.dirty")
        XCTAssertEqual(app.staticTexts["savedLine"].label, "Diaper saved")
        tap(app, "undo")
        tap(app, "tab.history")
        XCTAssertFalse(app.buttons["logRow.diaper"].waitForExistence(timeout: 2), "undone")
    }

    @MainActor func testStirringLogsFromTheCardWithUndo() {
        let app = launch()
        tap(app, "btn.asleep"); tap(app, "confirm.asleep")
        tap(app, "btn.stirring")
        tap(app, "stir.log")
        XCTAssertTrue(app.staticTexts["savedLine"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts["savedLine"].label, "Stirring saved")
        tap(app, "undo")
        XCTAssertFalse(app.staticTexts["savedLine"].waitForExistence(timeout: 2))
    }

    // MARK: Pronoun

    @MainActor func testBabyStepNeedsAPronounAndReturnClosesTheKeyboard() {
        let app = launchOnboarding()
        tap(app, "mockSignIn")
        let name = app.textFields["babyName"]
        XCTAssertTrue(name.waitForExistence(timeout: 8))
        name.tap(); name.typeText("Mika\n")   // Return closes the keyboard
        XCTAssertEqual(app.keyboards.count, 0, "the keyboard is gone")
        tap(app, "birthDateChoose")
        tap(app, "feeding.breast")
        tap(app, "babyContinue")
        XCTAssertFalse(app.secureTextFields["keyField"].waitForExistence(timeout: 2), "no pronoun: Continue says so and stays")
        tap(app, "pronoun.they")
        tap(app, "babyContinue")
        XCTAssertTrue(app.secureTextFields["keyField"].waitForExistence(timeout: 8))
    }

    /// The keyboard goes with a tap on the page too, and the chips still work after that.
    @MainActor func testATapOutsideTheNameFieldClosesTheKeyboardWithoutBlockingChips() {
        let app = launchOnboarding()
        tap(app, "mockSignIn")
        let name = app.textFields["babyName"]
        XCTAssertTrue(name.waitForExistence(timeout: 8))
        name.tap(); name.typeText("Mika")
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5), "the keyboard came up")
        app.staticTexts["Tell me about them"].tap()   // a tap outside the field
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5), "a tap outside closes it")
        tap(app, "pronoun.she")                        // not blocked
        XCTAssertEqual(app.descendants(matching: .any)["pronoun.she"].firstMatch.isSelected, true)
        name.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5), "the keyboard came back")
        name.tap()                                     // a tap inside the focused field moves the cursor
        XCTAssertTrue(app.keyboards.firstMatch.exists, "a tap inside the field leaves the keyboard up")
        Thread.sleep(forTimeInterval: 1)
        // a scroll closes it too: dragged from above the keyboard (on a short phone it covers the middle of the screen, and the tap in the field leaves an edit menu higher up)
        let top = app.windows.firstMatch
        top.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.55)).press(forDuration: 0.05, thenDragTo: top.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.1)))
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5), "a scroll closes it")
        tap(app, "birthDateChoose")                    // the picker still takes its tap
        XCTAssertTrue(app.datePickers.firstMatch.waitForExistence(timeout: 5))
        name.tap(); XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        tap(app, "hasDueDate")                         // and the toggle takes its own
        XCTAssertTrue(app.descendants(matching: .any)["dueDate"].firstMatch.waitForExistence(timeout: 5))
    }

    /// A tall pinned section (the pronoun card) must not set the layout cycling: the zone bar's height is measured in one place, so whether it
    /// is pinned cannot change the height that decides it. The card stays clear of the status box, and nothing moves once laid out.
    @MainActor func testATallPinnedSectionSettlesAndThePronounCardIsNotHidden() {
        for now in ["2026-12-08T14:40", "2026-12-08T14:10"] {   // the bar shown, and hidden with its room kept
            let app = launch(now: now, extra: ["LULL_BABY": "1"])
            let card = app.descendants(matching: .any)["pronounCard"].firstMatch
            XCTAssertTrue(card.waitForExistence(timeout: 10), now)
            let ring = app.descendants(matching: .any)["dayRing"].firstMatch
            sleep(1)
            var frames: [CGRect] = []
            for _ in 0..<3 { frames.append(ring.frame); usleep(400_000) }
            XCTAssertEqual(Set(frames.map { "\($0)" }).count, 1, "the ring settled at \(now): \(frames)")
            XCTAssertTrue(card.isHittable, "the pronoun card is not hidden at \(now)")
            let status = app.staticTexts["headline"]
            if status.exists { XCTAssertFalse(card.frame.intersects(status.frame), "the card and the status box do not overlap at \(now)") }
            app.terminate()
        }
    }

    /// On a short phone (an SE) the pronoun question is one row: its title fits on one line beside the chips, and the ring's anchor times
    /// stay above the card.
    @MainActor func testOnAShortPhoneThePronounCardIsOneRowAndTheRingsAnchorsStayClear() throws {
        let app = launch(now: "2026-12-08T14:40", extra: ["LULL_BABY": "1"])
        let card = app.descendants(matching: .any)["pronounCard"].firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 10))
        guard app.windows.firstMatch.frame.width < 380 else { throw XCTSkip("a short phone's layout (the SE)") }
        sleep(1)
        let title = app.staticTexts["pronounCard.title"], he = app.buttons["pronounCard.he"], they = app.buttons["pronounCard.they"]
        XCTAssertTrue(title.isHittable)
        XCTAssertEqual(title.label, "Lull says they for now. Which fits?", "VoiceOver still reads the whole question")
        XCTAssertLessThan(title.frame.height, 26, "one line")
        XCTAssertLessThanOrEqual(title.frame.maxX, he.frame.minX, "beside the chips, not under them")
        XCTAssertEqual(he.frame.midY, title.frame.midY, accuracy: 6, "one row")
        XCTAssertEqual(they.frame.midY, he.frame.midY, accuracy: 1)
        XCTAssertLessThan(card.frame.height, 80, "a compact card")
        let ring = app.descendants(matching: .any)["dayRing"].firstMatch
        XCTAssertLessThanOrEqual(ring.frame.maxY, card.frame.minY + 0.5, "the ring's anchor times are above the card")
    }

    @MainActor func testHomeAsksForAPronounOnceAndTheBabysCardChangesIt() {
        let app = launch(extra: ["LULL_BABY": "1"])
        XCTAssertTrue(app.descendants(matching: .any)["pronounCard"].firstMatch.waitForExistence(timeout: 10))
        tap(app, "pronounCard.she")
        XCTAssertFalse(app.descendants(matching: .any)["pronounCard"].firstMatch.waitForExistence(timeout: 3), "the card goes once chosen")
        // the pronoun is in the baby's card now: Settings → Babies → Mika
        tap(app, "tab.settings")
        tap(app, "babyRow.Mika")
        XCTAssertTrue(app.descendants(matching: .any)["pronoun.she"].firstMatch.waitForExistence(timeout: 8))
        XCTAssertEqual(app.descendants(matching: .any)["pronoun.she"].firstMatch.isSelected, true)
        tap(app, "pronoun.he")
        tap(app, "babySave")
        XCTAssertTrue(app.staticTexts["Mika"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.descendants(matching: .any)["babyRow.Mika"].firstMatch.label.contains("he/him"))
    }

    // MARK: Babies

    @MainActor func testSettingsListsTheBabiesAndACardMakesCurrentAndRemoves() {
        let app = launch(extra: ["LULL_BABIES": "2"])
        tap(app, "tab.settings")
        let theo = app.descendants(matching: .any)["babyRow.Theo"].firstMatch
        XCTAssertTrue(theo.waitForExistence(timeout: 8))
        XCTAssertTrue(app.descendants(matching: .any)["babyRow.Mia"].firstMatch.exists)
        XCTAssertTrue(app.descendants(matching: .any)["currentPill"].firstMatch.exists)
        XCTAssertFalse(app.descendants(matching: .any)["pronoun.he"].firstMatch.exists, "no pronoun control in Settings")
        // the current baby's card: a note, and Remove too (another baby shows first)
        theo.tap()
        XCTAssertTrue(app.descendants(matching: .any)["babyCurrentNote"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["babyRemove"].exists)
        XCTAssertFalse(app.buttons["babySave"].isEnabled, "Save is off until something changes")
        tap(app, "babyCancel")
        // another baby: Make current
        tap(app, "babyRow.Mia")
        tap(app, "babyMakeCurrent")
        let rows = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'babyRow.'"))
        XCTAssertTrue(rows.firstMatch.waitForExistence(timeout: 5))
        XCTAssertEqual(rows.firstMatch.identifier, "babyRow.Mia", "the current baby is first")
        // and Remove the other one, with a confirm
        tap(app, "babyRow.Theo")
        tap(app, "babyRemove")
        let confirm = app.buttons["Remove Theo"].firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        confirm.tap()
        // the row goes once the removal is through (it can still be leaving just after the confirm, LUL-61), and does not come back
        XCTAssertTrue(app.descendants(matching: .any)["babyRow.Theo"].firstMatch.waitForNonExistence(timeout: 3), "Theo is removed")
        XCTAssertFalse(app.descendants(matching: .any)["babyRow.Theo"].firstMatch.waitForExistence(timeout: 3))
        XCTAssertTrue(app.descendants(matching: .any)["babyRow.Mia"].firstMatch.exists)
    }

    /// Removing the baby on screen: the usual confirm (it names the baby shown next), then Home shows the other baby. No "switch first".
    @MainActor func testRemovingTheCurrentBabyConfirmsAndHomeShowsTheOther() {
        let app = launch(extra: ["LULL_BABIES": "2"])
        tap(app, "tab.settings")
        tap(app, "babyRow.Theo")
        XCTAssertTrue(app.descendants(matching: .any)["babyCurrentNote"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts.containing(NSPredicate(format: "label CONTAINS[c] 'current first'")).firstMatch.exists, "no 'make another baby current first'")
        tap(app, "babyRemove")
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS 'Lull then shows Mia.'")).firstMatch.waitForExistence(timeout: 5),
                      "the confirm says which baby shows next")
        let confirm = app.buttons["Remove Theo"].firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        confirm.tap()
        // the row goes once the removal is through (it can still be leaving just after the confirm, LUL-61), and does not come back
        XCTAssertTrue(app.descendants(matching: .any)["babyRow.Theo"].firstMatch.waitForNonExistence(timeout: 3), "Theo is removed")
        XCTAssertFalse(app.descendants(matching: .any)["babyRow.Theo"].firstMatch.waitForExistence(timeout: 3))
        tap(app, "tab.home")
        let chip = app.buttons["babyChip"].firstMatch
        XCTAssertTrue(chip.waitForExistence(timeout: 5))
        XCTAssertTrue(chip.label.contains("Mia"), chip.label)
        XCTAssertFalse(app.staticTexts.containing(NSPredicate(format: "label CONTAINS 'removed on another'")).firstMatch.exists, "removed here: no notice")
    }

    @MainActor func testAddBabyAsksForTheFactsThenQuestionsTodayAndWhetherToShowIt() {
        let app = launch(extra: ["LULL_BABIES": "2"])
        tap(app, "tab.settings")
        tap(app, "addBaby")
        XCTAssertTrue(app.descendants(matching: .any)["addBabyProgress"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["addBabyNext"].isEnabled, "Next is off until the card is filled")
        let name = app.textFields["babyName"]
        name.tap(); name.typeText("Ava\n")
        tap(app, "pronoun.she"); tap(app, "birthDateChoose"); tap(app, "feeding.breast")
        tap(app, "addBabyNext")
        // the questions for Ava, then today so far
        let skip = app.buttons["q.skip"]
        XCTAssertTrue(skip.waitForExistence(timeout: 10))
        while app.buttons["q.skip"].waitForExistence(timeout: 3) { app.buttons["q.skip"].tap() }
        tap(app, "backfillContinue")
        tap(app, "planContinue")
        let show = app.buttons["Show Ava"].firstMatch
        XCTAssertTrue(show.waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["Stay with Theo"].exists)
        show.tap()
        let rows = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'babyRow.'"))
        XCTAssertTrue(app.descendants(matching: .any)["babyRow.Ava"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertEqual(rows.firstMatch.identifier, "babyRow.Ava", "Ava is current now")
        XCTAssertEqual(rows.count, 3)
    }

    /// On the iPhone, History's "Now showing" toast sits above the floating tab bar, so its Undo can be tapped.
    @MainActor func testTheHistoryToastIsAboveTheTabBarAndUndoWorks() {
        let app = launch(extra: ["LULL_BABIES": "2"])
        tap(app, "tab.history")
        XCTAssertTrue(app.buttons["logRow.sleep"].firstMatch.waitForExistence(timeout: 8))
        let chip = app.buttons.matching(identifier: "babyChip").allElementsBoundByIndex.first { $0.isHittable }
        XCTAssertEqual(chip?.label, "Theo")
        chip?.tap()
        tap(app, "switchTo.Mia")
        let undo = app.buttons["babyToastUndo"]
        XCTAssertTrue(undo.waitForExistence(timeout: 5))
        XCTAssertTrue(undo.isHittable, "Undo is not behind the tab bar")
        XCTAssertLessThanOrEqual(undo.frame.maxY, app.buttons["tab.history"].frame.minY, "the toast is above the bar")
        undo.tap()
        let back = app.buttons.matching(identifier: "babyChip").allElementsBoundByIndex.first { $0.isHittable }
        XCTAssertEqual(back?.label, "Theo", "Undo went back to Theo")
    }

    /// A baby without a name reads as "Baby" on the chip and as "the other baby" when another one is added: no empty gaps.
    @MainActor func testAddingABabyNextToOneWithNoNameHasNoGaps() {
        let app = launch(extra: ["LULL_BABIES": "2", "LULL_UNNAMED": "1"])
        let chip = app.buttons["babyChip"]
        XCTAssertTrue(chip.waitForExistence(timeout: 10))
        XCTAssertEqual(chip.label, "Baby")
        tap(app, "tab.settings")
        tap(app, "addBaby")
        let name = app.textFields["babyName"]
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        name.tap(); name.typeText("Ava\n")
        tap(app, "pronoun.she"); tap(app, "birthDateChoose"); tap(app, "feeding.breast")
        tap(app, "addBabyNext")
        XCTAssertTrue(app.buttons["q.skip"].waitForExistence(timeout: 10))
        while app.buttons["q.skip"].waitForExistence(timeout: 3) { app.buttons["q.skip"].tap() }
        tap(app, "backfillContinue")
        tap(app, "planContinue")
        XCTAssertTrue(app.buttons["Show Ava"].firstMatch.waitForExistence(timeout: 10))
        let stay = app.buttons["Stay with the other baby"].firstMatch   // an alert's buttons match twice
        XCTAssertTrue(stay.exists)
        let message = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Show Ava on Home now?'")).firstMatch
        XCTAssertTrue(message.exists)
        XCTAssertTrue(message.label.contains("The other baby’s plan keeps running"), message.label)
        XCTAssertFalse(message.label.contains(" ’"), message.label)
        stay.tap()
        XCTAssertTrue(app.descendants(matching: .any)["babyRow.Ava"].firstMatch.waitForExistence(timeout: 5))
    }

    @MainActor func testTheHomeChipSwitchesBabiesWithUndoAndManageOpensSettings() {
        let app = launch(extra: ["LULL_BABIES": "2"])
        let chip = app.buttons["babyChip"]
        XCTAssertTrue(chip.waitForExistence(timeout: 10))
        XCTAssertEqual(chip.label, "Theo")
        chip.tap()
        let mia = app.buttons["switchTo.Mia"]
        XCTAssertTrue(mia.waitForExistence(timeout: 5))
        XCTAssertTrue(mia.label.contains("Awake"), mia.label)
        mia.tap()
        XCTAssertTrue(app.staticTexts["babyToast"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts["babyToast"].label, "Now showing Mia")
        XCTAssertEqual(app.buttons["babyChip"].label, "Mia")
        // Mia's log, not Theo's: one nap and no bottle
        tap(app, "tab.history")
        XCTAssertTrue(app.buttons["logRow.sleep"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["logRow.feed_bottle"].exists)
        tap(app, "tab.home")
        // Undo goes back to Theo
        if app.buttons["babyToastUndo"].waitForExistence(timeout: 2) { app.buttons["babyToastUndo"].tap() } else {
            app.buttons["babyChip"].tap(); tap(app, "switchTo.Theo")
        }
        XCTAssertTrue(app.buttons["babyChip"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.buttons["babyChip"].label, "Theo")
        app.buttons["babyChip"].tap()
        tap(app, "manageBabies")
        XCTAssertTrue(app.descendants(matching: .any)["babyRow.Theo"].firstMatch.waitForExistence(timeout: 8))
    }

    // MARK: Home v2

    @MainActor func testHomeHasTheTabBarAndNoCueChips() {
        let app = launch()
        for id in ["tab.home", "tab.chat", "logButton", "tab.history", "tab.settings"] {
            XCTAssertTrue(app.descendants(matching: .any)[id].firstMatch.waitForExistence(timeout: 8), id)
        }
        XCTAssertFalse(app.buttons["cue.yawning"].exists, "no cue chips")
        XCTAssertFalse(app.buttons["settingsButton"].exists, "Settings moved into the bar")
        tap(app, "tab.settings"); XCTAssertTrue(settingsOpened(app))
        tap(app, "tab.history"); XCTAssertTrue(app.descendants(matching: .any)["logList"].firstMatch.waitForExistence(timeout: 8))
        tap(app, "tab.chat"); XCTAssertTrue(app.textFields["chatInput"].waitForExistence(timeout: 8))
        tap(app, "tab.home"); XCTAssertTrue(app.staticTexts["stateTitle"].waitForExistence(timeout: 8))
    }

    @MainActor func testWithLastNightInTheLogTheAfternoonIsTheDayRing() {
        for now in ["2026-12-08T14:35", "2026-12-08T19:20"] {
            let app = launch(now: now, extra: ["LULL_LAST_NIGHT": "1"])
            let ring = app.descendants(matching: .any)["dayRing"].firstMatch
            XCTAssertTrue(ring.waitForExistence(timeout: 8))
            XCTAssertEqual(ring.value as? String, "day", "\(now): last night's ring does not show")
            app.terminate()
        }
    }

    @MainActor func testHomeShowsTheNightExactlyWhenThePlanSaysSo() {
        // 12:30 AM, a sleep since 7:45 PM: the clock says night; with the field, the plan decides
        let open = launch(now: "2026-12-08T00:30", extra: ["LULL_PLAN_NIGHT": "open"])
        XCTAssertEqual(open.descendants(matching: .any)["dayRing"].firstMatch.value as? String, "night")
        open.terminate()
        let none = launch(now: "2026-12-08T00:30", extra: ["LULL_PLAN_NIGHT": "none"])
        XCTAssertTrue(none.descendants(matching: .any)["dayRing"].firstMatch.waitForExistence(timeout: 8))
        XCTAssertEqual(none.descendants(matching: .any)["dayRing"].firstMatch.value as? String, "day", "the plan says no night")
        none.terminate()
        let older = launch(now: "2026-12-08T00:30")   // an older server: no field, the clock rule
        XCTAssertEqual(older.descendants(matching: .any)["dayRing"].firstMatch.value as? String, "night")
    }

    @MainActor func testTheRingKeepsItsSizeAndTheActionsStayPinned() throws {
        try XCTSkipIf(UIDevice.current.userInterfaceIdiom == .pad, "phone only: on the iPad the status and the zone bar scroll with the ring (they are not pinned): covered by IPadUITests")
        // 55 minutes before the nap's ideal 3:35: the zone bar shows
        let app = launch(now: "2026-12-08T14:40", extra: ["LULL_DECISION": "1"])
        let ring = app.descendants(matching: .any)["dayRing"].firstMatch
        XCTAssertTrue(ring.waitForExistence(timeout: 8))
        let full = min(Double(app.windows.firstMatch.frame.width) - 40, 380)   // the ring's own size: the screen less 20 each side
        // the zone bar, with its time marks, is shown once and is pinned with the status: it stays in place when the page scrolls
        let bars = app.descendants(matching: .any).matching(identifier: "zoneBar")
        XCTAssertEqual(bars.count, 1, "one zone bar")
        XCTAssertEqual(app.descendants(matching: .any).matching(identifier: "zoneBarCompact").count, 0, "no second, compact one")
        // a banner or the bar may shrink the ring (never below 230 pt) so its anchor times stay above the pinned section and its soft edge
        let floor = min(full, 230)
        XCTAssertGreaterThanOrEqual(ring.frame.width, floor - 0.5); XCTAssertLessThanOrEqual(ring.frame.width, full + 0.5)
        if bars.firstMatch.isHittable && bars.firstMatch.frame.minY > ring.frame.maxY {
            // there is room: the bar is pinned with the status, under the ring, and stays in place when the page scrolls
            XCTAssertLessThanOrEqual(ring.frame.maxY, bars.firstMatch.frame.minY - 12, "the anchors' times are clear of the pinned section")
            let barY = bars.firstMatch.frame.minY
            app.scrollViews["homeScroll"].swipeUp()
            XCTAssertEqual(bars.firstMatch.frame.minY, barY, accuracy: 1, "the zone bar did not move with the scroll")
            app.scrollViews["homeScroll"].swipeDown()
        } else {
            // a short phone (an SE): the bar scrolls under the ring, below the fold, and the ring's times are above the banner
            XCTAssertLessThan(app.windows.firstMatch.frame.height, 700, "only a short phone moves the bar")
            let banner = app.descendants(matching: .any)["decisionBanner"].firstMatch
            XCTAssertLessThanOrEqual(ring.frame.maxY, banner.frame.minY + 0.5, "the anchors' times are clear of the pinned section")
            app.scrollViews["homeScroll"].swipeUp()
            XCTAssertTrue(bars.firstMatch.waitForExistence(timeout: 2))
            app.scrollViews["homeScroll"].swipeDown()
        }

        // a running feed adds its bar; the actions stay pinned, and the ring's anchors stay clear of what is pinned. The big buttons are hidden
        // while the decision asks: answered, they are back
        tap(app, "decision.let_sleep")
        tap(app, "btn.feeding"); tap(app, "side.left"); closeCard(app)
        XCTAssertTrue(app.descendants(matching: .any)["feedBar"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertGreaterThanOrEqual(ring.frame.width, floor - 0.5); XCTAssertLessThanOrEqual(ring.frame.width, full + 0.5)
        XCTAssertTrue(app.buttons["btn.asleep"].isHittable, "the actions are pinned above the tab bar")
        XCTAssertTrue(app.buttons["feedBar.stop"].isHittable)
        let pinnedTop = [app.descendants(matching: .any)["decisionBanner"].firstMatch, app.descendants(matching: .any)["headline"].firstMatch]
            .filter(\.exists).map(\.frame.minY).min() ?? app.buttons["btn.asleep"].frame.minY
        XCTAssertLessThanOrEqual(ring.frame.maxY, pinnedTop, "the anchors are above the pinned section")
        app.scrollViews["homeScroll"].swipeUp()
        XCTAssertTrue(app.buttons["btn.asleep"].isHittable, "still there after a scroll")
    }

    /// On any phone: a two-line banner. Where the zone bar is pinned it says the time left; where it scrolls under the ring (a short
    /// phone) it does not, so no half-faded line peeks out above the banner. The ring's anchor times stay above the pinned section.
    @MainActor func testWithATallBannerTheRingsTimesShowAndAScrolledZoneBarHasNoTimeLeft() {
        let app = launch(now: "2026-12-08T14:35", extra: ["LULL_DECISION": "putdown"])
        let banner = app.descendants(matching: .any)["decisionBanner"].firstMatch
        XCTAssertTrue(banner.waitForExistence(timeout: 8))
        let ring = app.descendants(matching: .any)["dayRing"].firstMatch
        let bar = app.descendants(matching: .any)["zoneBar"].firstMatch
        XCTAssertTrue(bar.exists)
        XCTAssertLessThanOrEqual(ring.frame.maxY, min(banner.frame.minY, bar.frame.minY) + 0.5, "the anchors are above what is pinned")
        if app.windows.firstMatch.frame.width < 380 {   // an SE (375 wide): the bar scrolls under the ring and says no time left
            XCTAssertFalse(app.staticTexts["zoneLeft"].exists, "no half-faded 'opens in' above the banner")
        } else {
            XCTAssertTrue(app.staticTexts["zoneLeft"].exists, "a pinned bar says the time left")
        }
    }

    /// Offline the pulls fail, so the plan is stale: one quiet line, "Plan not refreshed · Try again", its note saying offline. The offline
    /// line steps aside for it.
    @MainActor func testOfflineHomeHasOneQuietLineUnderTheStatus() {
        let app = launch(extra: ["LULL_OFFLINE": "1"])
        let line = app.descendants(matching: .any)["staleLine"].firstMatch
        XCTAssertTrue(line.waitForExistence(timeout: 8))
        XCTAssertEqual(app.staticTexts["replanNote"].label, "You're offline. The plan refreshes once you're back.", "VoiceOver reads it")
        XCTAssertFalse(app.staticTexts["offlineLine"].exists, "one line, not two")
        // under the status (the mock offline has no plan, so no status card: under the ring) and above the buttons
        let status = app.descendants(matching: .any)["headline"].firstMatch
        XCTAssertGreaterThan(line.frame.minY, status.exists ? status.frame.maxY - 1 : app.descendants(matching: .any)["dayRing"].firstMatch.frame.minY)
        XCTAssertLessThan(line.frame.maxY, app.buttons["btn.asleep"].frame.minY, "above the buttons")
        XCTAssertFalse(app.descendants(matching: .any)["planStale"].exists, "no banner")
        // a change made offline is kept, and the line stays
        tap(app, "btn.feeding"); tap(app, "side.left"); closeCard(app)
        XCTAssertTrue(app.descendants(matching: .any)["staleLine"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["offlineLine"].exists)
    }

    @MainActor func testOnlineHomeHasNoOfflineLine() {
        let app = launch()
        XCTAssertTrue(app.buttons["btn.asleep"].waitForExistence(timeout: 8))
        sleep(2)
        XCTAssertFalse(app.staticTexts["offlineLine"].exists)
    }

    @MainActor func testWithoutTheBarTheRingKeepsItsSizeAndTheStatusBoxStaysAboveTheButtons() {
        // the status box is the decision banner, the same text at both times (the countdown headline is longer than the other one, and a
        // taller status box shrinks the ring on its own)
        let near = launch(now: "2026-12-08T14:40", extra: ["LULL_DECISION": "1"])   // 55 minutes before the nap's ideal 3:35: the bar
        let ring = near.descendants(matching: .any)["dayRing"].firstMatch
        XCTAssertTrue(ring.waitForExistence(timeout: 8))
        sleep(1)
        XCTAssertTrue(near.descendants(matching: .any)["zoneBar"].firstMatch.exists)
        // the big buttons are hidden while the decision asks: the card is the bottom of the pinned section
        XCTAssertFalse(near.buttons["btn.asleep"].exists)
        let withBar = ring.frame, boxBottom = near.descendants(matching: .any)["decisionBanner"].firstMatch.frame.maxY
        near.terminate()
        let far = launch(now: "2026-12-08T14:10", extra: ["LULL_DECISION": "1"])   // 85 minutes before it: no bar
        let farRing = far.descendants(matching: .any)["dayRing"].firstMatch
        XCTAssertTrue(farRing.waitForExistence(timeout: 8))
        sleep(1)
        XCTAssertFalse(far.descendants(matching: .any)["zoneBar"].firstMatch.exists, "no bar")
        let f = farRing.frame
        // the bar's room is not kept: without it the ring is centred in the space there is, so it sits lower (by about half the bar) and
        // never smaller; it stays centred across the page
        XCTAssertEqual(f.midX, withBar.midX, accuracy: 0.5)
        XCTAssertGreaterThanOrEqual(f.width, withBar.width - 0.5, "no smaller without the bar")
        XCTAssertGreaterThanOrEqual(f.minY, withBar.minY - 0.5, "the ring moves down, not up, when the bar goes")
        // the status box (the decision card: the buttons are hidden while it asks) stays where it was, at the bottom of the pinned section
        let box = far.descendants(matching: .any)["decisionBanner"].firstMatch
        XCTAssertTrue(box.exists)
        XCTAssertGreaterThanOrEqual(box.frame.minY, f.maxY, "under the ring, not over it")
        XCTAssertEqual(box.frame.maxY, boxBottom, accuracy: 0.5, "the status box does not move")
        // and no bar below the fold either (a short phone scrolls it under the ring when it shows)
        far.scrollViews["homeScroll"].swipeUp()
        XCTAssertFalse(far.descendants(matching: .any)["zoneBar"].firstMatch.exists)
    }

    @MainActor func testTheCountdownHeadlineIsOneLineAndTheRingDoesNotShrinkForIt() {
        let far = launch(now: "2026-12-08T14:30")   // 65 minutes before the nap's ideal 3:35
        let farRing = far.descendants(matching: .any)["dayRing"].firstMatch
        XCTAssertTrue(farRing.waitForExistence(timeout: 8))
        sleep(1)
        let farFrame = farRing.frame, farHeadline = far.staticTexts["headline"].frame
        let farBar = far.descendants(matching: .any)["zoneBar"].firstMatch.exists
        far.terminate()
        let near = launch(now: "2026-12-08T14:40")   // 55 minutes: the countdown, the longest case (a nap with its length)
        let headline = near.staticTexts["headline"]
        XCTAssertTrue(headline.waitForExistence(timeout: 8))
        sleep(1)
        XCTAssertTrue(headline.label.hasPrefix("Next nap in 55 minutes, around 3:35"), "VoiceOver reads the sentence: \(headline.label)")
        let ring = near.descendants(matching: .any)["dayRing"].firstMatch.frame
        if near.windows.firstMatch.frame.width >= 400 {   // a 17 Pro and wider: one line, as the line beyond the hour
            XCTAssertEqual(headline.frame.height, farHeadline.height, accuracy: 0.5, "one line: \(headline.frame.height) vs \(farHeadline.height)")
            XCTAssertLessThan(headline.frame.height, 30)
        }
        // the zone bar comes within the hour too, and the ring is centred in the space left (it moves up by half the bar): compare the ring
        // where only the headline differs
        let nearBar = near.descendants(matching: .any)["zoneBar"].firstMatch.exists
        if abs(headline.frame.height - farHeadline.height) < 0.5 {
            if nearBar == farBar {
                XCTAssertEqual(ring.width, farFrame.width, accuracy: 0.5, "the ring does not shrink for the countdown")
                XCTAssertEqual(ring.minY, farFrame.minY, accuracy: 0.5)
            } else {
                XCTAssertGreaterThanOrEqual(ring.width, min(farFrame.width, 230) - 0.5, "only the bar may shrink it, never below 230 pt")
            }
        }
    }

    @MainActor func testTheRingsSummaryReadsTheTimeAsTheRingHasNoNowKnob() {
        let app = launch(now: "2026-12-08T14:40")
        let summary = app.descendants(matching: .any)["ringSummary"].firstMatch
        XCTAssertTrue(summary.waitForExistence(timeout: 8))
        // the mock's clock runs on from 2:40
        XCTAssertNotNil(summary.label.range(of: #"^2:4\d PM$"#, options: .regularExpression), "the time only: \(summary.label)")
        // above the centre's own elements, which read the rest once
        XCTAssertLessThanOrEqual(summary.frame.minY, app.staticTexts["stateTitle"].frame.minY)
        // the knob is gone: nothing on the ring stands for now but the summary (and the drawn shading's edge)
        XCTAssertFalse(app.descendants(matching: .any)["ring.now"].exists)
    }

    @MainActor func testWithinAnHourOfTheNextNapTheCentreCountsDownAndVoiceOverReadsIt() {
        // the mock's next nap: ideal put-down 3:35; at 2:40 that is 55 minutes away
        let app = launch(now: "2026-12-08T14:40")
        let title = app.staticTexts["stateTitle"]
        XCTAssertTrue(title.waitForExistence(timeout: 8))
        XCTAssertEqual(title.label, "Nap in")
        XCTAssertEqual(app.descendants(matching: .any)["stateTimer"].firstMatch.label, "Nap in 55 minutes, ideal time 3:35, down by 4:00")
        XCTAssertTrue(app.staticTexts["headline"].label.hasPrefix("Next nap in 55 minutes, around 3:35"), app.staticTexts["headline"].label)
        app.terminate()
        // more than an hour before it: the elapsed time, as before
        let earlier = launch(now: "2026-12-08T14:10")
        XCTAssertTrue(earlier.staticTexts["stateTitle"].waitForExistence(timeout: 8))
        XCTAssertNotEqual(earlier.staticTexts["stateTitle"].label, "Nap in")
        XCTAssertFalse(earlier.descendants(matching: .any)["stateTimer"].firstMatch.label.hasPrefix("Nap in"))
    }

    @MainActor func testAPredictedBottlesLogItOpensTheFeedingCardPrefilledAndLogFeedLogsIt() {
        let app = launch(extra: ["LULL_FEED_PREDICTIONS": "1"])
        let ghosts = app.descendants(matching: .any).matching(identifier: "ring.predicted")
        XCTAssertTrue(ghosts.firstMatch.waitForExistence(timeout: 8))
        XCTAssertEqual(ghosts.count, 2, "the bottle and the breast feed")
        let bottle = ghosts.element(boundBy: 0)
        XCTAssertEqual(bottle.label, "Predicted bottle, about 120 millilitres, most likely 2:35 PM", "no window: no between")
        XCTAssertEqual(app.staticTexts["stateTitle"].label, "Feed in", "no nap within the hour: the centre counts down to the feed")
        bottle.tap()
        XCTAssertTrue(app.descendants(matching: .any)["predictedFeed.title"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertEqual(app.descendants(matching: .any)["predictedFeed.title"].firstMatch.label, "Bottle, in about 25 min")
        // the ring cards' one look: the time and the amount (no window), the reason, and one action
        XCTAssertTrue(app.descendants(matching: .any)["card.predicted"].firstMatch.exists)
        XCTAssertEqual(app.staticTexts["predictedFeed.summary"].label, "~2:35 pm for ~120 ml")
        XCTAssertTrue(app.descendants(matching: .any)["predictedFeed.why"].firstMatch.exists)
        XCTAssertFalse(app.buttons["predictedFeed.notNow"].exists, "no Not now: drag it down")
        XCTAssertFalse(app.buttons["Not now"].exists)
        let log = app.buttons["predictedFeed.log"]
        XCTAssertEqual(log.label, "Log this bottle")
        log.tap()
        // the usual Feeding card, prefilled: on Bottle, with the amount to offer; nothing logged yet
        XCTAssertTrue(app.descendants(matching: .any)["card.feed"].firstMatch.waitForExistence(timeout: 5), "the Feeding card")
        XCTAssertTrue(app.segmentedControls["feedKind"].buttons["Bottle"].isSelected, "on Bottle")
        XCTAssertEqual(app.staticTexts["ml.value"].label, "120 ml", "the predicted amount")
        XCTAssertEqual(ghosts.count, 2, "nothing logged until Log feed")
        tap(app, "bottle.save")
        // logged: the bottle's ghost is gone (the feed covers it), a real badge is there
        XCTAssertFalse(app.descendants(matching: .any)["card.feed"].firstMatch.waitForExistence(timeout: 2))
        let deadline = Date().addingTimeInterval(5)
        while ghosts.count != 1 && Date() < deadline { usleep(300_000) }
        XCTAssertEqual(ghosts.count, 1, "the bottle's ghost goes")
        XCTAssertTrue(app.descendants(matching: .any)["ring.entry"].firstMatch.exists || app.descendants(matching: .any)["ring.entries"].firstMatch.exists)
    }

    @MainActor func testDismissingThePrefilledFeedingCardLogsNothing() {
        let app = launch(extra: ["LULL_FEED_PREDICTIONS": "1"])
        let ghosts = app.descendants(matching: .any).matching(identifier: "ring.predicted")
        XCTAssertTrue(ghosts.firstMatch.waitForExistence(timeout: 8))
        let entriesBefore = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'ring.entr'")).count
        ghosts.element(boundBy: 0).tap()
        tap(app, "predictedFeed.log")
        let card = app.descendants(matching: .any)["card.feed"].firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 5))
        card.swipeDown(velocity: .fast)
        XCTAssertFalse(card.waitForExistence(timeout: 2) && card.isHittable, "closed")
        sleep(1)
        XCTAssertEqual(ghosts.count, 2, "the ghost stays: nothing was logged")
        XCTAssertEqual(app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'ring.entr'")).count, entriesBefore, "no new feed")
    }

    @MainActor func testAnOverdueFeedSaysFeedNow() {
        let app = launch(extra: ["LULL_FEED_PREDICTIONS": "due"])
        let title = app.staticTexts["stateTitle"]
        XCTAssertTrue(title.waitForExistence(timeout: 8))
        XCTAssertEqual(title.label, "Feed now")
        let ghost = app.descendants(matching: .any).matching(identifier: "ring.predicted").firstMatch
        XCTAssertTrue(ghost.label.hasPrefix("Feed now: bottle"), ghost.label)
        ghost.tap()
        XCTAssertEqual(app.descendants(matching: .any)["predictedFeed.title"].firstMatch.waitForExistence(timeout: 5) ? app.descendants(matching: .any)["predictedFeed.title"].firstMatch.label : "", "Bottle, now")
    }

    @MainActor func testLogItOnAPredictedBreastFeedOpensTheFeedSheet() {
        let app = launch(extra: ["LULL_FEED_PREDICTIONS": "1"])
        let ghosts = app.descendants(matching: .any).matching(identifier: "ring.predicted")
        XCTAssertTrue(ghosts.firstMatch.waitForExistence(timeout: 8))
        ghosts.element(boundBy: 1).tap()   // it sits on the planned nap: the badge takes the tap
        XCTAssertTrue(app.descendants(matching: .any)["predictedFeed.title"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertTrue(app.descendants(matching: .any)["predictedFeed.title"].firstMatch.label.hasPrefix("Breast feed, in about"))
        XCTAssertEqual(app.buttons["predictedFeed.log"].label, "Log this breast feed")
        app.buttons["predictedFeed.log"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["feedKind"].waitForExistence(timeout: 5), "the feed sheet, to start the timer")
    }

    /// At 2:50 AM, asleep since 7:45 PM: the plan's dream feed (about 120 ml around 3:30) is a ghost with a moon on the night ring. Its card
    /// says Dream feed, the time and the amount; Log it opens the Feeding card prefilled; saved, the ghost goes. Coming up lists it.
    @MainActor func testTheDreamFeedIsAGhostOnTheNightRingWithItsCardAndComingUpRow() {
        let app = launch(now: "2026-12-08T02:50", extra: ["LULL_PLAN_NIGHT": "open", "LULL_OPEN_NIGHT": "1"])
        let ghost = app.descendants(matching: .any).matching(identifier: "ring.predicted").firstMatch
        XCTAssertTrue(ghost.waitForExistence(timeout: 8), "the dream feed's ghost")
        XCTAssertEqual(ghost.label, "Predicted dream feed, about 120 millilitres, most likely 3:30 AM")
        XCTAssertEqual(app.staticTexts["stateTitle"].label, "Dream feed in", "one countdown, not a second Feed in")
        ghost.tap()
        let title = app.descendants(matching: .any)["predictedFeed.title"].firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        XCTAssertEqual(title.label, "Dream feed, in about 40 min")
        XCTAssertEqual(app.staticTexts["predictedFeed.summary"].label, "~3:30 am for ~120 ml")
        XCTAssertTrue(app.descendants(matching: .any)["predictedFeed.why"].firstMatch.exists)
        let log = app.buttons["predictedFeed.log"]
        XCTAssertEqual(log.label, "Log this dream feed")
        log.tap()
        XCTAssertTrue(app.descendants(matching: .any)["card.feed"].firstMatch.waitForExistence(timeout: 5), "the Feeding card")
        XCTAssertTrue(app.segmentedControls["feedKind"].buttons["Bottle"].isSelected, "on Bottle")
        XCTAssertEqual(app.staticTexts["ml.value"].label, "120 ml")
        tap(app, "bottle.save")
        XCTAssertFalse(app.descendants(matching: .any)["card.feed"].firstMatch.waitForExistence(timeout: 2))
        let ghosts = app.descendants(matching: .any).matching(identifier: "ring.predicted")
        let deadline = Date().addingTimeInterval(5)
        while ghosts.count != 0 && Date() < deadline { usleep(300_000) }
        XCTAssertEqual(ghosts.count, 0, "fed: the dream feed's ghost goes")
        XCTAssertNotEqual(app.staticTexts["stateTitle"].label, "Dream feed in", "and its countdown")
    }

    @MainActor func testComingUpListsTheDreamFeed() {
        let app = launch(now: "2026-12-08T02:50", extra: ["LULL_PLAN_NIGHT": "open", "LULL_OPEN_NIGHT": "1"])
        XCTAssertTrue(app.descendants(matching: .any)["dayRing"].firstMatch.waitForExistence(timeout: 8))
        app.swipeLeft()
        let row = app.descendants(matching: .any)["timeline.predicted-p-df"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5), "the dream feed is coming up")
        XCTAssertEqual(row.label, "Dream feed, around 3:30 am, about 120 ml")
    }

    /// The Dream feed switch was turned off after the plan was made: its stale dream feed row shows nowhere (no ghost, no countdown, no
    /// Coming up row), without waiting for a re-plan.
    @MainActor func testWithTheDreamFeedSwitchOffTheStaleRowShowsNowhere() {
        let app = launch(now: "2026-12-08T02:50", extra: ["LULL_PLAN_NIGHT": "open", "LULL_OPEN_NIGHT": "1", "LULL_DREAM_FEED": "off"])
        XCTAssertTrue(app.descendants(matching: .any)["dayRing"].firstMatch.waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["stateTitle"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["stateTitle"].label.hasPrefix("Dream feed"), app.staticTexts["stateTitle"].label)
        XCTAssertEqual(app.descendants(matching: .any).matching(identifier: "ring.predicted").count, 0, "no ghost")
        app.swipeLeft()
        XCTAssertFalse(app.descendants(matching: .any)["timeline.predicted-p-df"].firstMatch.waitForExistence(timeout: 3), "no Coming up row")
    }

    @MainActor func testAsleepHomeShowsTheCentreTheChipAndTheZoneBar() {
        // asleep at 4:30, the wake at 5:20 is within the hour: the bar shows
        let app = launch(now: "2026-12-08T16:30")
        // past the nap's ideal put-down time (3:35): Home's own put-down card asks in place of the buttons; Putting down opens the Asleep card
        tap(app, "decision.putting_down"); tap(app, "confirm.asleep")
        XCTAssertTrue(app.staticTexts["stateTitle"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts["stateTitle"].label, "Wake in", "50 minutes to the wake: a countdown")
        XCTAssertTrue(app.staticTexts["stateTimer"].label.hasPrefix("Wake in 50 minutes, must wake by"), app.staticTexts["stateTimer"].label)
        XCTAssertNil(app.staticTexts["stateTimer"].label.range(of: #"^Wake in \d+:"#, options: .regularExpression), "whole minutes, no seconds")
        XCTAssertTrue(exists(app, "headline"))
        let zoneLabel = app.descendants(matching: .any).matching(identifier: "zoneBar").firstMatch.label
        XCTAssertTrue(zoneLabel.contains("window"), "VoiceOver names the window: \(zoneLabel)")
        XCTAssertTrue(zoneLabel.contains("can wake ") && zoneLabel.contains("must wake "), "and still reads the marks: \(zoneLabel)")
        XCTAssertNotNil(zoneLabel.range(of: #"must wake \d{1,2}:\d{2}"#, options: .regularExpression), "with their times: \(zoneLabel)")
        let shown = app.staticTexts.matching(NSPredicate(format: "label CONTAINS[c] 'window' AND identifier != 'zoneBar'")).allElementsBoundByIndex.map { "\($0.identifier): \($0.label)" }
        XCTAssertTrue(shown.isEmpty, "the bar shows no title text: \(shown)")
    }

    @MainActor func testTheRunningFeedBarSwitchPauseStopAndUndo() {
        let app = launch()
        tap(app, "btn.feeding")
        tap(app, "side.left")
        closeCard(app)   // "Close": the timer keeps running
        XCTAssertTrue(app.descendants(matching: .any)["feedBar"].firstMatch.waitForExistence(timeout: 5), "the bar shows while a feed runs")
        tap(app, "feedBar.switch")
        tap(app, "feedBar.pause")
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS[c] 'paused'")).firstMatch.waitForExistence(timeout: 5))
        tap(app, "feedBar.pause") // go on
        tap(app, "feedBar.stop")
        XCTAssertEqual(app.staticTexts["savedLine"].label, "Feed saved")
        XCTAssertFalse(app.descendants(matching: .any)["feedBar"].firstMatch.exists, "stopped")
        tap(app, "undo")
        XCTAssertTrue(app.descendants(matching: .any)["feedBar"].firstMatch.waitForExistence(timeout: 5), "undo puts the feed back to running")
    }

    /// The Ask page always shows the newest message: on open, after a send, and when the keyboard comes up.
    @MainActor func testChatAlwaysShowsTheNewestMessage() {
        let app = launch(extra: ["LULL_SEED_CHAT": "long"])
        tap(app, "tab.chat")
        let newest = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Answer 12:'")).firstMatch
        XCTAssertTrue(newest.waitForExistence(timeout: 8))
        XCTAssertTrue(waitHittable(newest), "the page opens on the newest message")
        let oldest = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Question 1:'")).firstMatch
        XCTAssertFalse(oldest.exists && oldest.isHittable, "the oldest is scrolled away")
        let input = app.textFields["chatInput"]
        input.tap()
        // the keyboard is up and still before anything is checked against it: on a fresh simulator it can come up seconds after the field
        // has the focus, and Send rides up with it, so a tap aimed at Send mid-rise lands where it was (LUL-61)
        XCTAssertTrue(waitKeyboardSettled(app), "the keyboard came up")
        XCTAssertTrue(waitHittable(newest), "the keyboard does not cover the newest message")
        input.typeText("he fell asleep at 2:10")
        tap(app, "chatSend")
        let receipt = app.staticTexts["Logged sleep from 2:10"]
        XCTAssertTrue(receipt.waitForExistence(timeout: 8))
        XCTAssertTrue(waitHittable(receipt), "a new message scrolls into view")
        // away and back: still at the newest
        receipt.tap()   // a tap on the messages puts the keyboard away
        tap(app, "tab.home"); tap(app, "tab.chat")
        XCTAssertTrue(waitHittable(app.staticTexts["Logged sleep from 2:10"]))
        XCTAssertTrue(app.descendants(matching: .any)["chatStatePill"].firstMatch.label.hasPrefix("Asleep"), "the pill follows the logged sleep")
    }

    /// LUL-63: on iOS 26.5 a send with the keyboard up could set the thread's lazy stack and its bottom scroll anchor re-anchoring each
    /// other on every pass: the main thread at 100%, memory climbing, the page frozen as the sent message came in, and XCUITest timing
    /// out after 60 s waiting for the app to idle. It happened on about one run in three, so this sends several in a row with the
    /// keyboard up, each also moving the state pill to a new text, and checks each lands promptly.
    @MainActor func testTheChatStaysResponsiveWhenEachSendChangesTheStatePill() {
        let app = launch(extra: ["LULL_SEED_CHAT": "long"])
        tap(app, "tab.chat")
        let input = app.textFields["chatInput"]
        XCTAssertTrue(input.waitForExistence(timeout: 8))
        input.tap()
        XCTAssertTrue(waitKeyboardSettled(app), "the keyboard came up")
        let pill = app.descendants(matching: .any)["chatStatePill"].firstMatch
        var seen: Set<String> = [pill.label]
        for time in ["11:15", "12:05", "12:40", "1:05", "1:50", "2:10"] {
            input.typeText("he fell asleep at \(time)")
            tap(app, "chatSend")
            let start = Date()
            let receipt = app.staticTexts["Logged sleep from \(time)"]
            XCTAssertTrue(receipt.waitForExistence(timeout: 8), "the reply to \(time) arrives")
            // a hung app answers this only after XCUITest's 60 s wait for it to idle
            XCTAssertLessThan(Date().timeIntervalSince(start), 20, "the app answered promptly after sending \(time)")
            XCTAssertTrue(pill.label.hasPrefix("Asleep"), "the pill follows the logged sleep: \(pill.label)")
            seen.insert(pill.label)
            XCTAssertTrue(input.waitForExistence(timeout: 2))
        }
        XCTAssertGreaterThanOrEqual(seen.count, 4, "each send moved the pill to a new text: \(seen)")
    }

    /// The on-screen keyboard is up and has stopped moving (the same frame on two looks in a row).
    @MainActor func waitKeyboardSettled(_ app: XCUIApplication, timeout: TimeInterval = 8) -> Bool {
        let keyboard = app.keyboards.firstMatch
        guard keyboard.waitForExistence(timeout: timeout) else { return false }
        let end = Date().addingTimeInterval(timeout)
        var last = CGRect.null
        while Date() < end {
            let f = keyboard.exists ? keyboard.frame : .null
            if !f.isEmpty, f == last { return true }
            last = f
            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
        }
        return false
    }

    @MainActor func waitHittable(_ el: XCUIElement, timeout: TimeInterval = 5) -> Bool {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end { if el.exists && el.isHittable { return true }; RunLoop.current.run(until: Date().addingTimeInterval(0.2)) }
        return false
    }

    @MainActor func testChatKeepsItsDraftAndTheBarGoesWithTheKeyboard() throws {
        try XCTSkipIf(UIDevice.current.userInterfaceIdiom == .pad, "phone only: not applicable on the iPad, where the keyboard and the bar behave differently (the draft is covered by IPadUITests)")
        let app = launch()
        tap(app, "tab.chat")
        let input = app.textFields["chatInput"]
        XCTAssertTrue(input.waitForExistence(timeout: 5))
        input.tap()
        XCTAssertTrue(waitKeyboardSettled(app), "the keyboard came up")   // it can come up late on a simulator (LUL-61)
        input.typeText("a half written message")
        XCTAssertFalse(app.descendants(matching: .any)["logButton"].firstMatch.isHittable, "no tab bar between the keyboard and the input")
        app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Ask about'")).firstMatch.tap()
        tap(app, "tab.home")
        XCTAssertTrue(app.staticTexts["stateTitle"].waitForExistence(timeout: 5))
        tap(app, "tab.chat")
        XCTAssertEqual(app.textFields["chatInput"].value as? String, "a half written message", "the draft survived the switch")
    }

    /// Screenshots of every Home state (set TEST_RUNNER_LULL_SHOTS_DIR); does nothing otherwise.
    @MainActor func testScreenshotsOfHome() throws {
        guard let dir = ProcessInfo.processInfo.environment["LULL_SHOTS_DIR"] else { throw XCTSkip("no LULL_SHOTS_DIR") }
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        func shot(_ app: XCUIApplication, _ name: String) { try? app.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: dir + "/" + name + ".png")) }
        var app = launch(now: "2026-12-08T14:35")
        shot(app, "home-1-awake-window")
        tap(app, "btn.asleep"); tap(app, "confirm.asleep"); sleep(1)
        shot(app, "home-2-asleep")
        app.terminate()
        app = launch(now: "2026-12-08T10:30")
        shot(app, "home-3-awake-far")
        tap(app, "btn.feeding"); tap(app, "side.right"); closeCard(app); sleep(1)
        shot(app, "home-4-running-feed")
        tap(app, "feedBar.pause"); shot(app, "home-5-paused-feed")
        app.terminate()
        app = launch(now: "2026-12-08T14:35", extra: ["LULL_DECISION": "1"])
        _ = app.descendants(matching: .any)["decisionBanner"].firstMatch.waitForExistence(timeout: 8)
        shot(app, "home-6-decision")
        app.terminate()
        app = launch(now: "2026-12-08T02:14")
        tap(app, "btn.asleep"); tap(app, "confirm.asleep"); sleep(1)
        shot(app, "home-7-night")
        app.terminate()
        app = launch(now: "2026-12-08T14:35", extra: ["LULL_OFFLINE": "1"])
        sleep(2)
        shot(app, "home-8-plan-not-refreshed")
        tap(app, "tab.history"); sleep(1); shot(app, "home-9-history")
        tap(app, "tab.settings"); sleep(1); shot(app, "home-11-settings")
        tap(app, "tab.chat"); sleep(1); shot(app, "home-10-chat")
        let chatInput = app.textFields["chatInput"]
        _ = chatInput.waitForExistence(timeout: 5); chatInput.tap(); chatInput.typeText("he is a bit grumpy today")
        shot(app, "home-12-chat-keyboard")
    }

    /// Screenshots for review (set TEST_RUNNER_LULL_SHOTS_DIR); does nothing otherwise.
    @MainActor func testScreenshotsOfTheTimeSelector() throws {
        guard let dir = ProcessInfo.processInfo.environment["LULL_SHOTS_DIR"] else { throw XCTSkip("no LULL_SHOTS_DIR") }
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        func shot(_ app: XCUIApplication, _ name: String) {
            try? app.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: dir + "/" + name + ".png"))
        }
        let app = launch(now: "2026-12-08T14:50")
        tap(app, "logButton")
        tap(app, "tile.sleep")
        XCTAssertTrue(app.staticTexts["start.hint"].waitForExistence(timeout: 5))
        shot(app, "time-1-default")
        tap(app, "start.minus5"); tap(app, "start.minus5"); tap(app, "start.minus1"); tap(app, "start.minus1")
        shot(app, "time-2-nudged")
        tap(app, "start.now"); tap(app, "start.minus1"); tap(app, "start.plus5") // would pass now: stops there
        shot(app, "time-3-now-limit")
        tap(app, "start.open")
        _ = app.pickerWheels.firstMatch.waitForExistence(timeout: 5)
        shot(app, "time-4-wheel")
        tap(app, "start.wheelDone")
        for _ in 0..<36 { tap(app, "start.minus5") }
        shot(app, "time-5-three-hours-back")
        app.terminate()
        // yesterday, and the onboarding today step (the cases the review asked to see)
        let late = launch(now: "2026-12-08T00:30")
        tap(late, "logButton"); tap(late, "tile.sleep")
        for _ in 0..<12 { tap(late, "start.minus5") }
        shot(late, "time-6-yesterday")
        late.terminate()
        let onb = launchOnboarding()
        tap(onb, "mockSignIn")
        let name = onb.textFields["babyName"]
        _ = name.waitForExistence(timeout: 8)
        name.tap(); name.typeText("Mika")
        tap(onb, "pronoun.she")
        tap(onb, "birthDateChoose"); tap(onb, "feeding.breast"); tap(onb, "babyContinue")
        let key = onb.secureTextFields["keyField"]
        _ = key.waitForExistence(timeout: 8)
        key.tap(); key.typeText("sk-or-v1-abcdef123456"); tap(onb, "keyCheck")
        tap(onb, "modelContinue")
        var n = 0
        while !onb.descendants(matching: .any)["backfillTitle"].exists && n < 8 {
            let option = onb.descendants(matching: .any)["q.option.0"].firstMatch
            if option.waitForExistence(timeout: 4) { option.tap() }
            n += 1
        }
        _ = onb.descendants(matching: .any)["backfillTitle"].waitForExistence(timeout: 8)
        shot(onb, "time-7-onboarding-today")
    }

    @MainActor func testScreenshotsOfTheLogSheet() throws {
        guard let dir = ProcessInfo.processInfo.environment["LULL_SHOTS_DIR"] else { throw XCTSkip("no LULL_SHOTS_DIR") }
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        func shot(_ app: XCUIApplication, _ name: String) { try? app.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: dir + "/" + name + ".png")) }
        let app = launch(now: "2026-12-08T14:50")
        shot(app, "log-0-home")
        tap(app, "logButton"); shot(app, "log-1-tiles")
        tap(app, "tile.feed")
        shot(app, "log-2-feed-breast")
        app.buttons["Bottle"].firstMatch.tap(); tap(app, "ml.90"); shot(app, "log-3-feed-bottle")
        tap(app, "didntFinish"); shot(app, "log-4-bottle-not-finished")
        app.buttons["Breast"].firstMatch.tap(); tap(app, "feed.past"); shot(app, "log-5-past-feed")
        tap(app, "feed.timerMode"); tap(app, "side.left"); sleep(2); shot(app, "log-6-breast-running")
        tap(app, "side.right"); tap(app, "side.right"); shot(app, "log-7-breast-paused")
        tap(app, "feed.done")
        tap(app, "logButton"); tap(app, "tile.diaper"); shot(app, "log-8-diaper")
        tap(app, "logBack"); tap(app, "tile.sleep"); shot(app, "log-9-sleep")
        tap(app, "stillAsleep"); shot(app, "log-10-sleep-past")
        tap(app, "card.back"); app.descendants(matching: .any)["logMenu"].firstMatch.swipeDown()   // no Cancel: a swipe closes it
        tap(app, "btn.asleep"); shot(app, "log-11-confirm-asleep"); tap(app, "confirm.asleep")
        tap(app, "btn.awake"); shot(app, "log-12-confirm-awake"); tap(app, "confirm.awake")
        shot(app, "log-13-home-after")
    }

    @MainActor func testOnboardingWithNoPlannerYetStillReachesHome() {
        let app = launchOnboarding(extra: ["LULL_MISSING_ROUTES": "settings,onboarding,plan,chat"])
        tap(app, "mockSignIn")
        let name = app.textFields["babyName"]
        XCTAssertTrue(name.waitForExistence(timeout: 8))
        name.tap(); name.typeText("Mika")
        tap(app, "pronoun.she")
        tap(app, "birthDateChoose")
        tap(app, "feeding.formula")
        tap(app, "babyContinue")
        let key = app.secureTextFields["keyField"]
        XCTAssertTrue(key.waitForExistence(timeout: 8))
        key.tap(); key.typeText("sk-or-v1-abcdef123456")
        tap(app, "keyCheck")
        tap(app, "keySkip") // the server cannot take a key yet
        XCTAssertTrue(exists(app, "backfillTitle"))
        tap(app, "backfillContinue")
        XCTAssertTrue(exists(app, "planNotReady", timeout: 20))
        tap(app, "planContinue")
        tap(app, "notifLater")
        XCTAssertTrue(app.staticTexts["stateTitle"].waitForExistence(timeout: 10))
        XCTAssertEqual(app.staticTexts["stateTitle"].label, "Awake")
    }

    // MARK: Planner fields

    @MainActor func testDoctorLineShowsInChat() {
        let app = launch()
        tap(app, "tab.chat")
        let input = app.textFields["chatInput"]
        XCTAssertTrue(input.waitForExistence(timeout: 5))
        input.tap()
        XCTAssertTrue(waitKeyboardSettled(app), "the keyboard came up")   // Send rides up with it: tap it once still (LUL-61)
        input.typeText("he has a fever")
        tap(app, "chatSend")
        XCTAssertTrue(exists(app, "doctorLine", timeout: 8))
    }

    @MainActor func testFlaggedPlanNoteShowsOnHome() {
        let app = launch(extra: ["LULL_PLAN_NOTE": "Wake windows look long for his age."])
        XCTAssertTrue(exists(app, "planNote", timeout: 8))
    }

    @MainActor func testTappingABadgeEditsItAndAGroupListsItsEntriesInAPopover() {
        let app = launch(extra: ["LULL_RING_FEEDS": "1"])
        // one entry: its badge opens its editor directly
        let badge = app.descendants(matching: .any)["ring.entry"].firstMatch
        XCTAssertTrue(badge.waitForExistence(timeout: 8))
        XCTAssertEqual(badge.label, "Bottle, 120 millilitres, 1:40 PM")
        badge.tap()
        XCTAssertTrue(app.buttons["saveEvent"].waitForExistence(timeout: 5), "the bottle's own editor")
        app.buttons["Cancel"].firstMatch.tap()

        // a "…" group: a popover at the marker (not a sheet), one row per entry, no Add buttons; a row opens that entry's editor
        let group = app.descendants(matching: .any)["ring.entries"].firstMatch
        XCTAssertTrue(group.waitForExistence(timeout: 5))
        XCTAssertEqual(group.label, "4 entries, 10:40 to 11:05 AM: 2 bottles, a breast feed and a diaper")
        group.tap()
        let header = app.staticTexts["ringEntries.header"]
        XCTAssertTrue(header.waitForExistence(timeout: 5))
        XCTAssertEqual(header.label, "4 entries · 10:40 AM – 11:05 AM")
        XCTAssertLessThan(header.frame.minY, app.buttons["btn.asleep"].frame.minY - 100, "a popover near the ring, not a sheet from the bottom")
        let rows = app.descendants(matching: .any).matching(identifier: "ringEntries.row")
        XCTAssertEqual(rows.count, 4)
        XCTAssertTrue(rows.element(boundBy: 0).label.contains("Bottle"), rows.element(boundBy: 0).label)
        XCTAssertTrue(rows.element(boundBy: 0).label.contains("90 ml formula"))
        XCTAssertTrue(rows.element(boundBy: 1).label.contains("left, 15 min"), rows.element(boundBy: 1).label)
        XCTAssertTrue(rows.element(boundBy: 3).label.contains("wet and dirty"), rows.element(boundBy: 3).label)
        XCTAssertFalse(app.buttons["Add feed"].exists); XCTAssertFalse(app.buttons["Add diaper"].exists)
        rows.element(boundBy: 3).tap()
        XCTAssertTrue(app.buttons["saveEvent"].waitForExistence(timeout: 5), "a row opens that entry's editor")
        app.buttons["Cancel"].firstMatch.tap()
        XCTAssertFalse(app.staticTexts["ringEntries.header"].waitForExistence(timeout: 1), "back on Home")
        // the buttons under the ring still work: the tap areas take only their own spots
        tap(app, "btn.feeding")
        XCTAssertTrue(app.descendants(matching: .any)["feedKind"].waitForExistence(timeout: 5))
    }

    @MainActor func testTappingSleepsOnTheRingOpensTheEditorOrACard() {
        let app = launch()
        // a logged nap: its editor
        tap(app, "ring.sleep")
        XCTAssertTrue(app.buttons["saveEvent"].waitForExistence(timeout: 5))
        app.buttons["Cancel"].firstMatch.tap()
        // the planned nap: a read-only card with the plan's reason, and a message to edit in Chat
        let planned = app.descendants(matching: .any)["ring.planned"].firstMatch
        XCTAssertTrue(planned.waitForExistence(timeout: 5))
        XCTAssertEqual(planned.label, "Planned nap about 3:35 PM")
        planned.tap()
        // the ring cards' one look: the time and the length, no put-down window, the reason, Ask as a quiet link, no Done
        XCTAssertTrue(app.descendants(matching: .any)["card.planned"].firstMatch.waitForExistence(timeout: 5))
        let summary = app.staticTexts["ringCard.summary"]
        XCTAssertTrue(summary.label.hasPrefix("~3:35 pm for ~"), summary.label)
        XCTAssertFalse(summary.label.contains("–"), "no window: \(summary.label)")
        XCTAssertTrue(app.staticTexts["ringCard.why"].exists)
        XCTAssertFalse(app.buttons["ringCard.wakeUp"].exists, "a plan has no sleep actions")
        XCTAssertFalse(app.buttons["ringCard.done"].exists, "no Done: drag it down")
        tap(app, "ringCard.ask")
        let input = app.textFields["chatInput"]
        XCTAssertTrue(input.waitForExistence(timeout: 5))
        let text = (input.value as? String) ?? ""
        XCTAssertTrue(text.hasPrefix("About the nap at about 3:35 PM (about"), text)
        XCTAssertFalse(app.descendants(matching: .any)["card.planned"].exists)
    }

    @MainActor func testTheCurrentSleepsCardWakesUpAndEditsTheStart() {
        let app = launch()
        tap(app, "btn.asleep"); tap(app, "confirm.asleep")
        tap(app, "ring.sleepNow")
        XCTAssertTrue(app.descendants(matching: .any)["card.sleepNow"].firstMatch.waitForExistence(timeout: 5), "the ring cards' one look")
        XCTAssertTrue(app.descendants(matching: .any)["ringCard.lines"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["ringCard.done"].exists)
        tap(app, "ringCard.editStart")
        XCTAssertTrue(app.buttons["saveEvent"].waitForExistence(timeout: 5), "the sleep's editor, where the start can change")
        app.buttons["Cancel"].firstMatch.tap()
        tap(app, "ring.sleepNow")
        let wake = app.buttons["ringCard.wakeUp"]
        XCTAssertTrue(wake.waitForExistence(timeout: 5))
        XCTAssertTrue(NSPredicate(format: "isEnabled == true").evaluate(with: wake) || wake.waitForEnabled(timeout: 20))
        wake.tap()
        XCTAssertTrue(app.buttons["confirm.awake"].waitForExistence(timeout: 5), "the normal Awake sheet")
    }

    /// Screenshots of what a tap on the ring opens (set TEST_RUNNER_LULL_SHOTS_DIR); does nothing otherwise.
    @MainActor func testScreenshotsOfTheRingTaps() throws {
        guard let dir = ProcessInfo.processInfo.environment["LULL_SHOTS_DIR"] else { throw XCTSkip("no LULL_SHOTS_DIR") }
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        func shot(_ app: XCUIApplication, _ name: String) { try? app.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: dir + "/" + name + ".png")) }
        let app = launch(extra: ["LULL_RING_FEEDS": "1"])
        _ = app.descendants(matching: .any)["ring.entries"].firstMatch.waitForExistence(timeout: 8)
        shot(app, "ring-1-markers")
        tap(app, "ring.entries"); sleep(1)
        shot(app, "ring-2-group-popover")
        app.descendants(matching: .any).matching(identifier: "ringEntries.row").element(boundBy: 0).tap(); sleep(1)
        shot(app, "ring-2b-row-editor")
        app.buttons["Cancel"].firstMatch.tap(); sleep(1)
        tap(app, "ring.entry"); sleep(1)
        shot(app, "ring-3-entry-editor")
        app.buttons["Cancel"].firstMatch.tap(); sleep(1)
        tap(app, "ring.planned"); sleep(1)
        shot(app, "ring-4-planned-nap-card")
        app.descendants(matching: .any)["card.planned"].firstMatch.swipeDown(); sleep(1)
        tap(app, "ring.bedtime"); sleep(1)
        shot(app, "ring-5-bedtime-card")
        app.descendants(matching: .any)["card.planned"].firstMatch.swipeDown(); sleep(1)
        tap(app, "btn.asleep"); tap(app, "confirm.asleep"); sleep(2)
        tap(app, "ring.sleepNow"); sleep(1)
        shot(app, "ring-6-current-nap-card")
        tap(app, "ringCard.ask"); sleep(2)
        shot(app, "ring-7-ask-prefilled")
    }

    @MainActor func testThePlanningLightShowsOnHomeAndAgainAfterAnotherTab() {
        let app = launch(extra: ["LULL_SLOW_PULL": "90"])
        let light = app.descendants(matching: .any)["updating"].firstMatch
        XCTAssertTrue(light.waitForExistence(timeout: 8), "a pull is running: Home's ring shows the light")
        tap(app, "tab.chat")
        XCTAssertTrue(app.textFields["chatInput"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.descendants(matching: .any)["updating"].exists, "not on the Chat page")
        tap(app, "tab.home")
        XCTAssertTrue(light.waitForExistence(timeout: 5), "back on Home it shows again")
    }

    /// Screenshots of the planning light: on Home while a pull runs, and the other tabs meanwhile (set TEST_RUNNER_LULL_SHOTS_DIR).
    @MainActor func testScreenshotsOfThePlanningLight() throws {
        guard let dir = ProcessInfo.processInfo.environment["LULL_SHOTS_DIR"] else { throw XCTSkip("no LULL_SHOTS_DIR") }
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        func shot(_ app: XCUIApplication, _ name: String) { try? app.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: dir + "/" + name + ".png")) }
        let app = launch(extra: ["LULL_SLOW_PULL": "90"])
        _ = app.descendants(matching: .any)["updating"].firstMatch.waitForExistence(timeout: 8)
        shot(app, "planning-1-home")
        for t in ["chat", "history", "settings"] { tap(app, "tab.\(t)"); usleep(600_000); shot(app, "planning-2-\(t)") }
        tap(app, "tab.home"); usleep(600_000); shot(app, "planning-3-home-again")
    }


    // MARK: Settings in glass

    /// The four sections in one list (phone), each with its header, and the account's warning under Delete account.
    @MainActor func testSettingsHasTheFourSectionsAndTheDeleteWarning() {
        let app = launch()
        tap(app, "tab.settings")
        XCTAssertTrue(settingsOpened(app))
        let heads = ["babies", "modelKey", "notifications", "account"]
        var seen = Set<String>()
        for _ in 0..<14 {
            for h in heads where app.descendants(matching: .any)["settingsSection.\(h)"].exists { seen.insert(h) }
            if app.staticTexts["How hard it thinks"].exists { seen.insert("reasoningLabel") }
            app.swipeUp()
        }
        for h in heads + ["reasoningLabel"] { XCTAssertTrue(seen.contains(h), "\(h) was in the list") }
        for _ in 0..<12 { app.swipeUp() }
        let note = app.staticTexts["accountFootnote"]
        XCTAssertTrue(note.exists, "the warning is under Delete account")
        XCTAssertLessThanOrEqual(note.frame.maxY, app.buttons["tab.settings"].frame.minY, "the warning clears the bar too")
        XCTAssertGreaterThan(note.frame.minY, app.buttons["deleteAccount"].frame.maxY - 1, "and sits under the button")
    }

    // MARK: Settings cleanup

    /// No night mode, and no explanatory footer under the babies (it only speaks at the 8-baby limit).
    @MainActor func testSettingsHasNoNightModeAndNoBabiesFootnote() {
        let app = launch()
        tap(app, "tab.settings")
        XCTAssertTrue(settingsOpened(app))
        XCTAssertFalse(app.descendants(matching: .any)["nightMode"].exists, "no night mode picker")
        XCTAssertFalse(app.staticTexts["Night"].exists, "no Night section")
        XCTAssertFalse(app.descendants(matching: .any)["babiesFootnote"].exists, "no footer under the babies")
        XCTAssertFalse(app.staticTexts["Each baby has a separate plan, log and chat. Up to 8 babies."].exists)
    }

    /// Delete account can be scrolled fully above the floating tab bar (the SE's short screen is the hard case).
    @MainActor func testDeleteAccountScrollsAboveTheTabBar() {
        let app = launch()
        tap(app, "tab.settings")
        let del = app.buttons["deleteAccount"]
        XCTAssertTrue(settingsOpened(app))
        var n = 0
        while !del.isHittable && n < 12 { app.swipeUp(); n += 1 }
        XCTAssertTrue(del.isHittable, "Delete account can be reached")
        let bar = app.buttons["tab.settings"].frame
        // at the end of the list the row clears the bar; scroll again to settle
        app.swipeUp(); app.swipeUp()
        XCTAssertLessThanOrEqual(del.frame.maxY, bar.minY, "Delete account is fully above the tab bar: row \(del.frame), bar \(bar)")
    }

    // MARK: Settings polish

    /// A stale plan: after two failed pulls in a row, "Plan not refreshed · Try again" under the status (VoiceOver: "Try again", hint
    /// "Refreshes the plan"). Once the pulls work, Try again pulls and asks for a new plan (the server's is shifted): the first call fails
    /// (a model timeout) and the note says so; the second works and the line goes.
    @MainActor func testTryAgainOnAStalePlanFailsThenRefreshes() {
        let app = launch(extra: ["LULL_STALE_PLAN": "1", "LULL_REPLAN_FAIL": "1", "LULL_REPLAN_DELAY": "1"])
        let retry = app.buttons["staleTryAgain"]
        XCTAssertTrue(retry.waitForExistence(timeout: 15), "two pulls failed: the plan is stale")
        XCTAssertEqual(retry.label, "Try again", "Voice Control: Tap Try again")
        retry.tap()
        let note = app.staticTexts["replanNote"]
        XCTAssertTrue(note.waitForExistence(timeout: 15), "the re-plan failed")
        XCTAssertTrue(note.label.hasPrefix("Still couldn't refresh"), note.label)
        XCTAssertTrue(app.buttons["staleTryAgain"].exists, "still stale: Try again stays")
        sleep(3)   // past the debounce
        app.buttons["staleTryAgain"].tap()
        let line = app.descendants(matching: .any)["staleLine"].firstMatch
        let deadline = Date().addingTimeInterval(15)
        while line.exists && Date() < deadline { usleep(300_000) }
        XCTAssertFalse(line.exists, "a new plan: the line goes")
        XCTAssertFalse(app.staticTexts["replanNote"].exists)
    }

    /// Pull to refresh on a stale plan re-plans too.
    @MainActor func testPullToRefreshOnAStalePlanRefreshesIt() {
        let app = launch(extra: ["LULL_STALE_PLAN": "1"])
        XCTAssertTrue(app.buttons["staleTryAgain"].waitForExistence(timeout: 15))
        let scroll = app.scrollViews["homeScroll"].firstMatch
        scroll.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.15)).press(forDuration: 0.05, thenDragTo: scroll.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.9)))
        let line = app.descendants(matching: .any)["staleLine"].firstMatch
        let deadline = Date().addingTimeInterval(15)
        while line.exists && Date() < deadline { usleep(300_000) }
        XCTAssertFalse(line.exists, "the pull re-planned: the line goes")
    }

    /// The key is one row that leads to Change key and Debug; neither is on the main list.
    @MainActor func testTheKeyIsOneRowThatLeadsToChangeKeyAndDebug() {
        let app = launch()
        tap(app, "tab.settings")
        settingsRow(app, "keyRow")
        XCTAssertFalse(app.buttons["keyCardOpen"].exists, "Change key is behind the row")
        XCTAssertFalse(app.descendants(matching: .any)["debugLink"].exists, "and so is Debug")
        let row = app.descendants(matching: .any)["keyRow"].firstMatch
        XCTAssertTrue(row.label.contains("OpenRouter key") && row.label.contains("Connected"), "the row reads OpenRouter key and its status: \(row.label)")
        tap(app, "keyRow")
        XCTAssertTrue(app.buttons["keyCardOpen"].waitForExistence(timeout: 5)); XCTAssertTrue(exists(app, "debugLink"))
    }

    /// Settings → Debug: each call says when it ran (today's time, Yesterday, then the date), which kind of timeout timed out, and its
    /// cached tokens.
    @MainActor func testDebugCallsShowTheirTimeAndTheTimeoutKind() {
        let app = launch(now: "2026-12-08T14:10")
        tap(app, "tab.settings"); settingsRow(app, "keyRow").tap(); tap(app, "debugLink")
        let whens = app.staticTexts.matching(identifier: "debugCall.when")
        XCTAssertTrue(whens.firstMatch.waitForExistence(timeout: 5))
        XCTAssertTrue(whens.firstMatch.label.hasPrefix("2:10"), whens.firstMatch.label)
        XCTAssertTrue(app.staticTexts["timeout · idle"].exists)
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label BEGINSWITH 'Yesterday 12:10'")).firstMatch.exists)
        // the newest call's numbers, with the tokens read from the prompt cache
        let tokens = app.staticTexts.matching(identifier: "debugCall.tokens").firstMatch
        XCTAssertTrue(tokens.label.hasPrefix("2,400 tok · 1,800 cached · $0.0040"), tokens.label)
    }

    // MARK: Home: pinned header, ring higher, swipe to today's feed

    /// The header (the baby chip) stays put, there is no "Today" heading, and the ring sits under the chip.
    @MainActor func testHomeHeaderIsPinnedWithNoTodayHeadingAndTheRingIsHigh() {
        let app = launch(extra: ["LULL_BABIES": "2"])
        let chip = app.buttons["babyChip"].firstMatch
        XCTAssertTrue(chip.waitForExistence(timeout: 8))
        XCTAssertFalse(app.staticTexts["Today"].exists, "no Today heading")
        XCTAssertFalse(app.descendants(matching: .any)["todayTitle"].exists)
        let before = chip.frame
        app.scrollViews["homeScroll"].swipeUp()
        XCTAssertEqual(chip.frame.minY, before.minY, accuracy: 1, "the header does not scroll")
        let ring = app.descendants(matching: .any)["dayRing"].firstMatch
        app.scrollViews["homeScroll"].swipeDown()
        // the ring is under the header, centred between it and the status (HomeFitUITests checks the centring)
        XCTAssertGreaterThanOrEqual(ring.frame.minY, before.maxY - 0.5, "the ring is under the header")
        XCTAssertLessThan(ring.frame.minY, app.buttons["btn.asleep"].frame.minY, "and above the buttons")
    }

    /// The sky behind Home: it is drawn (the debug probe says which scene), hidden from VoiceOver, and the ring and the buttons take
    /// taps through it. Logging a nap changes the scene; the other tabs have no ambient sky.
    @MainActor func testTheAmbientBackdropIsBehindHomeHiddenAndTakesNoTaps() {
        let app = launch(extra: ["LULL_BACKDROP_PROBE": "1", "LULL_RING_FEEDS": "1"])
        let probe = app.staticTexts["ambientBackdrop.probe"]
        XCTAssertTrue(probe.waitForExistence(timeout: 8))
        XCTAssertTrue(probe.label.hasPrefix("dayAwake, live 15 fps"), probe.label)
        XCTAssertFalse(app.descendants(matching: .any)["ambientBackdrop"].exists, "hidden from VoiceOver")
        // a tap on the ring reaches the ring
        tap(app, "ring.entries")
        XCTAssertTrue(app.staticTexts["ringEntries.header"].waitForExistence(timeout: 5), "the ring took the tap")
        let outside = app.otherElements["PopoverDismissRegion"]
        if outside.exists { outside.tap() } else { app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.97)).tap() }
        XCTAssertTrue(app.staticTexts["ringEntries.header"].waitForNonExistence(timeout: 5))
        // and the buttons: Asleep, then the scene is a nap
        tap(app, "btn.asleep"); tap(app, "confirm.asleep")
        let nap = NSPredicate(format: "label BEGINSWITH 'dayNap'")
        expectation(for: nap, evaluatedWith: probe); waitForExpectations(timeout: 5)
        tap(app, "tab.settings")
        XCTAssertTrue(probe.waitForNonExistence(timeout: 5), "only Home has the ambient sky")
    }

    /// At night the feed shows tonight, then the day the night belongs to ("Earlier today" before midnight, "Yesterday" after), each
    /// with its own summary of the milk, the breastfeeding time and the diapers.
    @MainActor func testAtNightTheFeedShowsTonightThenTheDay() {
        for (now, dayTitle) in [("2026-12-08T21:00", "EARLIER TODAY"), ("2026-12-09T02:14", "YESTERDAY")] {
            let app = launch(now: now, extra: ["LULL_EVENING": "1"])
            XCTAssertTrue(app.descendants(matching: .any)["dayRing"].firstMatch.waitForExistence(timeout: 10))
            app.swipeLeft()
            let tonight = app.descendants(matching: .any)["timeline.heading.earlier"].firstMatch
            let day = app.descendants(matching: .any)["timeline.heading.day"].firstMatch
            XCTAssertTrue(tonight.waitForExistence(timeout: 5)); XCTAssertEqual(tonight.label.uppercased(), "EARLIER TONIGHT")
            XCTAssertTrue(day.exists, "the day before the night"); XCTAssertEqual(day.label.uppercased(), dayTitle)
            XCTAssertLessThan(tonight.frame.minY, day.frame.minY, "tonight first")
            let summaries = app.staticTexts.matching(identifier: "timeline.summary").allElementsBoundByIndex.map(\.label)
            XCTAssertTrue(summaries.contains("210 ml taken · breast 15 min · 2 diapers"), "\(summaries)")
            XCTAssertFalse(app.descendants(matching: .any)["timeline.heading.comingUp"].exists, "nothing before the morning")
            app.terminate()
        }
    }

    /// Swipe left: today's feed, newest first, with page dots; swipe right: the ring again.
    @MainActor func testSwipeLeftShowsTodaysFeedNewestFirstWithPageDots() {
        let app = launch(extra: ["LULL_BABIES": "2"])
        let ring = app.descendants(matching: .any)["dayRing"].firstMatch
        XCTAssertTrue(ring.waitForExistence(timeout: 8))
        XCTAssertTrue(app.descendants(matching: .any)["pageDots"].exists, "the page dots are above the bar")
        XCTAssertFalse(app.descendants(matching: .any)["todayTimeline"].firstMatch.isHittable, "the feed is the second page")
        app.swipeLeft()
        let feed = app.descendants(matching: .any)["todayTimeline"].firstMatch
        XCTAssertTrue(feed.waitForExistence(timeout: 5)); XCTAssertTrue(feed.isHittable)
        // Coming up, then Earlier today with its summary, the wake-up last; no Now row
        let up = app.descendants(matching: .any)["timeline.heading.comingUp"].firstMatch
        let earlier = app.descendants(matching: .any)["timeline.heading.earlier"].firstMatch
        let wake = app.descendants(matching: .any)["timeline.wake"].firstMatch
        XCTAssertTrue(up.exists, "Coming up"); XCTAssertTrue(earlier.exists, "Earlier today")
        XCTAssertEqual(earlier.label.uppercased(), "EARLIER TODAY")
        XCTAssertTrue(app.staticTexts["timeline.summary"].exists, "the day's summary")
        XCTAssertFalse(app.descendants(matching: .any)["timeline.now"].exists, "no Now row")
        XCTAssertLessThan(up.frame.minY, earlier.frame.minY, "Coming up first")
        if !wake.exists { feed.swipeUp() }
        XCTAssertTrue(wake.waitForExistence(timeout: 3), "wake row")
        XCTAssertLessThan(earlier.frame.minY, wake.frame.minY, "the wake-up is in Earlier today")
        XCTAssertTrue(app.buttons["babyChip"].firstMatch.exists, "the header is on this page too")
        app.swipeRight()
        XCTAssertTrue(app.buttons["btn.asleep"].waitForExistence(timeout: 5)); XCTAssertTrue(app.buttons["btn.asleep"].isHittable, "back on the ring")
    }

    /// The question card's swipe-to-skip keeps working inside the Home pager: the card skips and the page stays on the ring.
    @MainActor func testSwipingTheQuestionCardSkipsItAndTheRingStaysOnScreen() {
        let app = launch(extra: ["LULL_QUESTION": "1"])
        let card = app.descendants(matching: .any)["questionCard"].firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 10))
        let before = app.staticTexts.matching(NSPredicate(format: "identifier == 'questionCard'")).count
        let firstText = card.staticTexts.allElementsBoundByIndex.map(\.label).joined(separator: "|")
        // a slow drag, like a thumb (a flick would also turn the page)
        card.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.2)).press(forDuration: 0.1, thenDragTo: card.coordinate(withNormalizedOffset: CGVector(dx: 0.05, dy: 0.2)))
        let ring = app.descendants(matching: .any)["dayRing"].firstMatch
        XCTAssertTrue(ring.waitForExistence(timeout: 5))
        let screen = app.windows.firstMatch.frame
        XCTAssertTrue(ring.frame.minX >= -1 && ring.frame.maxX <= screen.width + 1, "the page stays on the ring: \(ring.frame)")
        XCTAssertFalse(app.descendants(matching: .any)["todayTimeline"].firstMatch.isHittable, "not the feed page")
        let nowCard = app.descendants(matching: .any)["questionCard"].firstMatch
        let nowText = nowCard.exists ? nowCard.staticTexts.allElementsBoundByIndex.map(\.label).joined(separator: "|") : ""
        XCTAssertNotEqual(nowText, firstText, "the question was skipped (it moved on or went away); before \(before)")
    }
}

extension XCUIElement {
    func waitForEnabled(timeout: TimeInterval) -> Bool {
        let e = XCTNSPredicateExpectation(predicate: NSPredicate(format: "isEnabled == true"), object: self)
        return XCTWaiter().wait(for: [e], timeout: timeout) == .completed
    }
}
