import XCTest

@MainActor
final class WeeklyCalendarTests: XCTestCase {
    private func launch(_ scenario: String = "standard", recipient: Bool = false,
                        appearance: String = "Dark", size: UIContentSizeCategory = .large,
                        calendarNow: String? = nil, timedPickup: Bool = false) -> XCUIApplication {
        continueAfterFailure = false
        let family = UUID()
        let app = XCUIApplication()
        let februaryDetails = scenario == "day-details" || scenario == "day-details-split"
        let now = februaryDetails ? "2028-01-28T18:00:00Z" : scenario == "spring-clock" ? "2027-03-14T16:00:00Z" : "2026-11-28T18:00:00Z"
        app.launchEnvironment = ["TW_TEST_RUN": family.uuidString, "TW_TEST_JOINED_FAMILY": "1",
                                 "TW_TEST_SKIP_SETUP": "1", "TW_TEST_SIBLING_STAY": "weekly-agenda",
                                 "TW_TEST_WEEK_CASE": scenario, "TW_TEST_CALENDAR_NOVEMBER": februaryDetails || scenario == "spring-clock" ? "0" : "1",
                                 "TW_TEST_CALENDAR_NOW": now,
                                 "TW_TEST_SWAP_RECIPIENT": recipient ? "1" : "0",
                                 "TW_TEST_SINGLE_PARENT": scenario == "unnamed-co-parent" ? "1" : "0"]
        if scenario.hasPrefix("agenda-") {
            app.launchEnvironment["TW_TEST_CALENDAR_NOW"] = "2026-11-29T18:00:00Z"
            app.launchEnvironment["TW_TEST_CALENDAR_NOVEMBER"] = "0"
        }
        if timedPickup { app.launchEnvironment["TW_TEST_STAY_VIA_HANDOFF"] = "1" }
        if let calendarNow {
            app.launchEnvironment["TW_TEST_CALENDAR_NOW"] = calendarNow
            app.launchEnvironment["TW_TEST_CALENDAR_NOVEMBER"] = "0"
        }
        app.launchArguments = ["-UIPreferredContentSizeCategoryName", size.rawValue]
        for suffix: UInt8 in [1, 3] {
            var bytes = family.uuid
            bytes.15 ^= suffix
            let key = "-appearance." + UUID(uuid: bytes).uuidString.lowercased()
            app.launchArguments += [key + ".mode", appearance, key + ".dark", "ember", key + ".light", "plum"]
        }
        app.launchCalendar()
        if scenario != "loading" && scenario != "unavailable" {
            XCTAssertTrue(app.buttons["calendar-mode-week"].waitForExistence(timeout: 15))
        }
        return app
    }

    private func row(_ prefix: String, _ app: XCUIApplication, containing text: String? = nil) -> XCUIElement {
        let rows = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", prefix))
        guard let text else { return rows.firstMatch }
        return rows.matching(NSPredicate(format: "label CONTAINS[c] %@", text)).firstMatch
    }

    private func date(_ number: Int, mode: String = "week", in app: XCUIApplication) -> XCUIElement {
        let prefix = mode == "week" ? "week-date-" : "calendar-day-"
        return app.buttons[prefix + "2026-11-" + String(number)]
    }

    private func reviewDay(_ cell: XCUIElement, in app: XCUIApplication) {
        XCTAssertTrue(cell.waitForExistence(timeout: 4))
        let expectedDate = cell.label
        cell.tap()
        let title = app.staticTexts["calendar-day-title"]
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        XCTAssertEqual(title.label, expectedDate)
        app.buttons["calendar-day-close"].tap()
        XCTAssertTrue(cell.isSelected, cell.label)
    }

    private func openWeek(_ number: Int, in app: XCUIApplication) {
        app.buttons["calendar-mode-week"].tap()
        reviewDay(date(number, in: app), in: app)
    }

    /// Move the agenda by hand when an interaction needs a row outside the viewport.
    private func reveal(_ element: XCUIElement, in app: XCUIApplication) {
        let agenda = app.scrollViews["week-agenda"]
        for _ in 0..<12 where !element.isHittable {
            let goingDown = element.frame.midY >= agenda.frame.midY
            let top = agenda.coordinate(withNormalizedOffset: CGVector(dx: 0.6, dy: 0.3))
            let bottom = agenda.coordinate(withNormalizedOffset: CGVector(dx: 0.6, dy: 0.7))
            (goingDown ? bottom : top).press(forDuration: 0.04, thenDragTo: goingDown ? top : bottom,
                                             withVelocity: .slow, thenHoldForDuration: 0.1)
        }
        XCTAssertTrue(element.isHittable, element.description)
    }

    private func child(_ name: String, in app: XCUIApplication) {
        let picker = app.buttons["calendar-child-picker"]
        picker.tap()
        app.buttons[name].tap()
        XCTAssertEqual(picker.value as? String, name)
    }

    private func contains(_ element: XCUIElement, _ parts: [String],
                          file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(element.waitForExistence(timeout: 4), element.description, file: file, line: line)
        let text = [element.label, element.value as? String ?? ""].joined(separator: " ")
        for part in parts { XCTAssertTrue(text.contains(part), text, file: file, line: line) }
    }

    private func capture(_ name: String, _ app: XCUIApplication) {
        let attachment = XCTAttachment(data: app.screenshot().pngRepresentation, uniformTypeIdentifier: "public.png")
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    func testDayDetailsShowsTheSameStayWithTheTappedMonthOrWeekDate() {
        let app = launch("day-details")
        app.buttons["Next month"].tap()
        let february = app.buttons["calendar-day-2028-02-01"]
        XCTAssertTrue(february.waitForExistence(timeout: 5))
        february.tap()
        let title = app.staticTexts["calendar-day-title"]
        let stay = app.descendants(matching: .any)["calendar-stay-child"].firstMatch
        let strip = app.descendants(matching: .any)["calendar-stay-dates"].firstMatch
        contains(title, ["Tuesday, February 1"])
        contains(stay, ["With Patrick, 2 nights", "For Everett and Elijah"])
        contains(strip, ["Monday, January 31", "Tuesday, February 1, 2028"])
        XCTAssertTrue((strip.value as? String ?? "").contains("Tuesday, February 1"))
        XCTAssertFalse(app.buttons["calendar-day-stay"].exists)
        let school = row("calendar-day-event-", app, containing: "School closed")
        let piano = row("calendar-day-event-", app, containing: "Piano lesson")
        contains(school, ["All day", "All children"])
        contains(piano, ["4:00", "Everett"])
        capture("01-February-1-Day-Details", app)

        piano.tap()
        XCTAssertTrue(app.navigationBars["Edit event"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.textFields["Event title"].value as? String, "Piano lesson")
        app.buttons["calendar-event-back"].tap()
        contains(title, ["Tuesday, February 1"])
        app.buttons["calendar-day-add-event"].tap()
        contains(app.buttons["event-date-Starts"], ["Feb 1, 2028"])
        app.buttons["Cancel"].tap()
        contains(title, ["Tuesday, February 1"])
        app.buttons["calendar-day-close"].tap()
        XCTAssertTrue(february.isSelected)
        app.buttons["calendar-mode-week"].tap()
        let january = app.buttons["week-date-2028-01-31"]
        XCTAssertTrue(january.waitForExistence(timeout: 5))
        january.tap()
        contains(title, ["Monday, January 31"])
        contains(stay, ["With Patrick, 2 nights", "For Everett and Elijah"])
        contains(strip, ["Monday, January 31", "Tuesday, February 1, 2028"])
        XCTAssertTrue((strip.value as? String ?? "").contains("Monday, January 31"))
        XCTAssertTrue(school.exists)
        XCTAssertFalse(piano.exists)
        capture("January-31-Day-Details", app)
        app.buttons["calendar-day-close"].tap()
        XCTAssertTrue(january.isSelected)
    }

    func testDifferentStaysScopeTheirAdjustmentsAndFilteredEvents() {
        let app = launch("day-details-split")
        app.buttons["Next month"].tap()
        let february = app.buttons["calendar-day-2028-02-01"]
        XCTAssertTrue(february.waitForExistence(timeout: 5))
        february.tap()
        let stays = app.descendants(matching: .any).matching(identifier: "calendar-stay-child")
        let selector = app.segmentedControls["calendar-stay-child-picker"]
        XCTAssertTrue(selector.waitForExistence(timeout: 5))
        XCTAssertEqual(stays.count, 1)
        let adjustments = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'calendar-day-adjust-'"))
        XCTAssertEqual(adjustments.count, 1)
        capture("02-Separate-Stays-Day-Details", app)
        for (caregiver, childName) in [("With Patrick, 2 nights", "Everett"), ("With Alexis, 7 nights", "Elijah")] {
            selector.buttons[childName].tap()
            XCTAssertTrue(selector.buttons[childName].isSelected)
            contains(stays.firstMatch, [caregiver])
            let adjust = adjustments.matching(NSPredicate(format: "value == %@", childName)).firstMatch
            XCTAssertTrue(adjust.isHittable)
            adjust.tap()
            let modes = app.segmentedControls["swap-request-type"]
            XCTAssertTrue(modes.waitForExistence(timeout: 5))
            modes.buttons["Swap days"].tap()
            contains(app.buttons["swap-children"], [childName])
            modes.buttons["Change nights"].tap()
            contains(app.buttons["overnight-children"], [childName])
            contains(app.buttons["overnight-nights"], ["Feb 1"])
            app.buttons.matching(NSPredicate(format: "label == 'Back to Day'")).firstMatch.tap()
            contains(app.staticTexts["calendar-day-title"], ["Tuesday, February 1"])
            XCTAssertTrue(selector.buttons[childName].isSelected)
            contains(stays.firstMatch, [caregiver])
        }
        app.buttons["calendar-day-close"].tap()
        child("Elijah", in: app)
        app.buttons["calendar-mode-week"].tap()
        app.buttons["week-date-2028-02-01"].tap()
        XCTAssertEqual(stays.count, 1)
        contains(stays.firstMatch, ["With Alexis, 7 nights", "For Elijah"])
        XCTAssertTrue(row("calendar-day-event-", app, containing: "School closed").exists)
        XCTAssertFalse(row("calendar-day-event-", app, containing: "Piano lesson").exists)
        app.buttons["calendar-day-close"].tap()
        XCTAssertEqual(app.buttons["calendar-child-picker"].value as? String, "Elijah")
    }

    func testEmptyAndBusyDaysFitThenScrollToTheLastEvent() {
        let app = launch("day-details", appearance: "Light")
        app.buttons["Next month"].tap()
        let emptyDate = app.buttons["calendar-day-2028-02-04"]
        XCTAssertTrue(emptyDate.waitForExistence(timeout: 5))
        emptyDate.tap()
        let title = app.staticTexts["calendar-day-title"]
        contains(title, ["Friday, February 4"])
        XCTAssertTrue(app.staticTexts["No events scheduled"].exists)
        XCTAssertTrue(app.buttons["calendar-day-add-event"].isHittable)
        let emptyTop = title.frame.minY
        app.buttons["calendar-day-close"].tap()
        app.buttons["calendar-day-2028-02-07"].tap()
        contains(title, ["Monday, February 7"])
        let events = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'calendar-day-event-'"))
        XCTAssertEqual(events.count, 8)
        XCTAssertLessThan(title.frame.minY, emptyTop - 30)
        let dinner = row("calendar-day-event-", app, containing: "Family dinner")
        let scroll = app.scrollViews["calendar-day-content"]
        for _ in 0..<5 where !dinner.isHittable { scroll.swipeUp() }
        dinner.tap()
        XCTAssertEqual(app.textFields["Event title"].value as? String, "Family dinner")
        app.buttons["calendar-event-back"].tap()
        contains(title, ["Monday, February 7"])
        XCTAssertTrue(dinner.isHittable)
    }

    func testDayDetailsAtAccessibilitySizeCanScrollFromStayToEvents() {
        let app = launch("day-details", size: .accessibilityExtraExtraLarge)
        app.buttons["Next month"].tap()
        let day = app.buttons["calendar-day-2028-02-01"]
        XCTAssertTrue(day.waitForExistence(timeout: 5))
        day.tap()
        let strip = app.descendants(matching: .any)["calendar-stay-dates"].firstMatch
        contains(strip, ["Tuesday, February 1, 2028"])
        let piano = row("calendar-day-event-", app, containing: "Piano lesson")
        let scroll = app.scrollViews["calendar-day-content"]
        for _ in 0..<5 where !piano.isHittable { scroll.swipeUp() }
        XCTAssertTrue(app.buttons["calendar-day-add-event"].isHittable)
        piano.tap()
        XCTAssertTrue(app.navigationBars["Edit event"].waitForExistence(timeout: 5))
        app.buttons["calendar-event-back"].tap()
        XCTAssertTrue(piano.isHittable)
    }

    func testSameGivenNameSelectsEachChildsOwnEventAndOvernight() {
        let app = launch("duplicate-given-names")
        app.buttons["calendar-mode-week"].tap()
        for (name, owner, event, otherEvent) in [
            ("Mary Ann (A.)", "Patrick", "Art class", "Piano lesson"),
            ("Mary Ann (B.)", "Alexis", "Piano lesson", "Art class")
        ] {
            child(name, in: app)
            let day = app.buttons["week-heading-2026-11-25"]
            XCTAssertEqual(day.value as? String, owner + "’s night")
            reveal(day, in: app)
            day.tap()
            let events = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'calendar-day-event-'"))
            XCTAssertTrue(events.matching(NSPredicate(format: "label CONTAINS %@", event)).firstMatch.exists)
            XCTAssertFalse(events.matching(NSPredicate(format: "label CONTAINS %@", otherEvent)).firstMatch.exists)
            app.buttons["calendar-day-close"].tap()
        }
    }

    func testUnnamedCoParentUsesTheLegendNameInTheWeeklyAgenda() {
        let app = launch("unnamed-co-parent")
        app.buttons["calendar-mode-week"].tap()
        XCTAssertEqual(app.buttons["week-heading-2026-11-24"].value as? String, "Patrick’s night")
        XCTAssertEqual(app.buttons["week-heading-2026-11-25"].value as? String, "Co-parent’s night")
    }

    func testWeekDateOpensDayDetailsOnEveryTapAndKeepsAllSevenDaysInPlace() {
        let app = launch()
        app.buttons["calendar-mode-week"].tap()
        for _ in 0..<2 { app.buttons["week-next"].tap() }
        let keys = ["06", "07", "08", "09", "10", "11", "12"].map { "2026-12-" + $0 }
        let headings = keys.map { app.buttons["week-heading-" + $0] }
        XCTAssertTrue(headings[0].waitForExistence(timeout: 4))
        XCTAssertEqual(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'week-heading-'")).count, 7)
        XCTAssertTrue(headings[0].isHittable)
        let positions = headings.map { $0.frame.minY }
        XCTAssertEqual(positions.sorted(), positions)
        let thursday = app.buttons["week-date-2026-12-10"]
        XCTAssertEqual(thursday.label, "Thursday, December 10, 2026")
        XCTAssertFalse(app.buttons["calendar-day-close"].exists)
        for _ in 0..<2 {
            reviewDay(thursday, in: app)
            for (heading, y) in zip(headings, positions) {
                XCTAssertTrue(heading.exists)
                XCTAssertEqual(heading.frame.minY, y, accuracy: 1)
            }
            XCTAssertTrue(headings[0].isHittable)
        }
        app.buttons["week-today"].tap()
        XCTAssertTrue(date(28, in: app).isSelected)
        XCTAssertFalse(app.buttons["calendar-day-close"].exists)
    }

    func testStripDayUsesChildFilterAndReturnsToManuallyScrolledPopulatedAgenda() {
        let app = launch("split")
        app.buttons["calendar-mode-week"].tap()
        child("Elijah", in: app)
        let sunday = app.buttons["week-heading-2026-11-22"]
        let top = sunday.frame.minY
        let agenda = app.scrollViews["week-agenda"].frame
        let visibleBottom = min(agenda.maxY, app.tabBars.firstMatch.frame.minY)
        let screen = app.coordinate(withNormalizedOffset: .zero)
        let start = screen.withOffset(CGVector(dx: agenda.midX, dy: visibleBottom - 16))
        let end = screen.withOffset(CGVector(dx: agenda.midX, dy: agenda.minY + 16))
        start.press(forDuration: 0.04, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.1)
        XCTAssertLessThan(sunday.frame.minY, top - 20)
        let friday = app.buttons["week-heading-2026-11-27"]
        reveal(friday, in: app)
        let position = friday.frame.minY
        let wednesday = date(25, in: app)
        wednesday.tap()
        contains(app.staticTexts["calendar-day-title"], ["Wednesday, November 25"])
        let sheetEvents = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'calendar-day-event-'"))
        XCTAssertTrue(sheetEvents.matching(NSPredicate(format: "label CONTAINS[c] 'Piano lesson'")).firstMatch.exists)
        XCTAssertFalse(sheetEvents.matching(NSPredicate(format: "label CONTAINS[c] 'Art class'")).firstMatch.exists)
        app.buttons["calendar-day-close"].tap()
        XCTAssertTrue(wednesday.isSelected)
        XCTAssertEqual(app.buttons["calendar-child-picker"].value as? String, "Elijah")
        XCTAssertEqual(friday.frame.minY, position, accuracy: 1)
    }

    func testWeekOpensOnMonthSelectionAndReturnsToEventAtSamePosition() {
        let app = launch()
        date(24, mode: "month", in: app).tap()
        app.buttons["calendar-day-close"].tap()
        app.buttons["calendar-mode-week"].tap()
        XCTAssertTrue(date(24, in: app).isSelected)
        let swim = row("week-event-2026-11-24-", app, containing: "Swim lesson")
        contains(swim, ["4–5", "PM", "Everett"])
        contains(row("week-handoff-2026-11-25-", app), ["Alexis", "8:00", "Patrick’s home"])
        reveal(swim, in: app)
        capture("02-week-at-a-glance", app)
        let originalY = swim.frame.midY
        swim.tap()
        XCTAssertTrue(app.buttons["calendar-event-close"].waitForExistence(timeout: 4))
        XCTAssertEqual(app.textFields["Event title"].value as? String, "Swim lesson")
        contains(app.buttons["event-time-Starts"], ["4:00"])
        contains(app.buttons["event-time-Ends"], ["5:00"])
        contains(app.textFields["event-location"], ["Aquatic Center"])
        contains(app.buttons["event-responsible-adult"], ["Patrick"])
        app.buttons["calendar-event-close"].tap()
        XCTAssertTrue(swim.waitForExistence(timeout: 4))
        XCTAssertEqual(swim.frame.midY, originalY, accuracy: 3)
        XCTAssertTrue(date(24, in: app).isSelected)
        app.buttons["calendar-mode-month"].tap()
        XCTAssertTrue(date(24, mode: "month", in: app).isSelected)
    }

    func testSplitWednesdayAndChildFiltering() {
        let app = launch("split")
        openWeek(25, in: app)
        let wednesday = app.buttons["week-heading-2026-11-25"]
        reveal(wednesday, in: app)
        contains(wednesday, ["Everett with Patrick", "Elijah with Alexis"])
        contains(row("week-handoff-2026-11-25-", app), ["Elijah", "Alexis"])
        capture("07-siblings-different-overnights", app)
        child("Everett", in: app)
        XCTAssertEqual(wednesday.value as? String, "Patrick’s night")
        XCTAssertTrue(row("week-event-2026-11-25-", app, containing: "Art class").exists)
        XCTAssertFalse(row("week-event-2026-11-25-", app, containing: "Piano lesson").exists)
        XCTAssertFalse(row("week-handoff-2026-11-25-", app).exists)
        for day in 25...27 {
            contains(row("week-event-2026-11-\(day)-", app, containing: "School break"), ["All day"])
        }
        child("Elijah", in: app)
        XCTAssertEqual(wednesday.value as? String, "Alexis’s night")
        XCTAssertTrue(row("week-event-2026-11-25-", app, containing: "Piano lesson").exists)
        XCTAssertFalse(row("week-event-2026-11-25-", app, containing: "Art class").exists)
        contains(row("week-handoff-2026-11-25-", app), ["Alexis"])
        app.buttons["calendar-mode-month"].tap()
        XCTAssertTrue(date(25, mode: "month", in: app).isSelected)
        XCTAssertEqual(app.buttons["calendar-child-picker"].value as? String, "Elijah")
    }

    func testFilteringAChildSpecificClosureKeepsTheSharedPickupAndDetails() {
        let app = launch("scoped-closure", appearance: "Light")
        openWeek(25, in: app)
        child("Everett", in: app)
        for day in 25...27 {
            XCTAssertFalse(row("week-event-2026-11-\(day)-", app, containing: "School break").exists)
        }
        XCTAssertFalse(row("week-event-2026-11-25-", app, containing: "Piano lesson").exists)
        let handoff = row("week-handoff-2026-11-25-", app)
        contains(handoff, ["Alexis", "8:00", "Patrick’s home"])
        reveal(handoff, in: app)
        handoff.tap()
        XCTAssertTrue(app.buttons["calendar-stay-close"].waitForExistence(timeout: 4))
        app.buttons["calendar-stay-close"].tap()
        app.buttons["week-heading-2026-11-25"].tap()
        XCTAssertTrue(app.buttons["calendar-day-close"].waitForExistence(timeout: 4))
        app.buttons["calendar-day-close"].tap()
        XCTAssertTrue(date(25, in: app).isSelected)
    }

    private func openThursdayRequest(in app: XCUIApplication) {
        app.openHomeTab()
        let pending = row("home-request-", app, containing: "Overnight change")
        XCTAssertTrue(pending.waitForExistence(timeout: 5))
        for _ in 0..<4 where !pending.isHittable { app.swipeUp() }
        pending.tap()
    }

    private func approveThursday(in app: XCUIApplication) {
        openThursdayRequest(in: app)
        let approve = app.buttons["schedule-request-approve"]
        XCTAssertTrue(approve.waitForExistence(timeout: 5))
        for _ in 0..<4 where !approve.isHittable { app.swipeUp() }
        approve.tap()
        XCTAssertTrue(app.staticTexts["overnight-accepted-confirmation"].waitForExistence(timeout: 6))
        app.tabBars.buttons["Calendar"].tap()
        XCTAssertTrue(date(26, in: app).waitForExistence(timeout: 6))
        XCTAssertFalse(row("week-pending-2026-11-26-", app).exists)
    }

    func testPendingThenAcceptedChangesThursdayAndItsHandoffsInBothModes() {
        let app = launch("pending", recipient: true)
        openWeek(26, in: app)
        contains(date(26, in: app), ["Alexis"])
        contains(app.buttons["week-heading-2026-11-26"], ["Alexis’s night"])
        XCTAssertFalse(row("week-pending-", app).exists)
        capture("24-confirmed-week-while-request-is-pending", app)
        approveThursday(in: app)
        contains(date(25, in: app), ["Alexis"])
        contains(date(26, in: app), ["Patrick"])
        contains(date(27, in: app), ["Alexis"])
        contains(row("week-handoff-2026-11-26-", app), ["Patrick", "8:00", "Alexis’s home"])
        contains(row("week-handoff-2026-11-27-", app), ["Alexis", "8:00", "Patrick’s home"])
        contains(row("week-event-2026-11-26-", app, containing: "School break"), ["All day"])
        capture("28-accepted-in-week", app)
        app.buttons["calendar-mode-month"].tap()
        for name in ["Everett", "Elijah"] {
            child(name, in: app)
            for (number, owner) in [(25, "Alexis"), (26, "Patrick"), (27, "Alexis")] {
                contains(date(number, mode: "month", in: app), [owner])
            }
        }
    }

    func testAcceptingEverettOnlyKeepsElijahsAgreementInBothModes() {
        let app = launch("pending-single", recipient: true)
        openWeek(26, in: app)
        approveThursday(in: app)
        contains(app.buttons["week-heading-2026-11-26"], ["Everett with Patrick", "Elijah with Alexis"])
        contains(row("week-handoff-2026-11-26-", app), ["Everett"])
        app.buttons["calendar-mode-month"].tap()
        child("Elijah", in: app)
        contains(date(26, mode: "month", in: app), ["Alexis"])
        child("Everett", in: app)
        contains(date(26, mode: "month", in: app), ["Patrick"])
        contains(date(27, mode: "month", in: app), ["Alexis"])
    }
    func testUnassignedNightsAndSimultaneousEventsBeforeAnUntimedPickup() {
        let unassigned = launch("unassigned")
        openWeek(24, in: unassigned)
        contains(date(24, in: unassigned), ["unassigned"])
        XCTAssertEqual(unassigned.buttons["week-heading-2026-11-24"].value as? String, "Unassigned night")
        contains(row("week-event-2026-11-24-", unassigned, containing: "Swim lesson"), ["4–5", "PM", "Everett"])
        XCTAssertFalse(row("week-handoff-", unassigned).exists)
        unassigned.terminate()

        let overlapping = launch("simultaneous")
        openWeek(25, in: overlapping)
        let piano = row("week-event-2026-11-25-", overlapping, containing: "Piano lesson")
        let art = row("week-event-2026-11-25-", overlapping, containing: "Art class")
        let pickup = row("week-handoff-2026-11-25-", overlapping)
        contains(piano, ["3:30", "Elijah"])
        contains(art, ["3:30", "Everett"])
        contains(pickup, ["Time not set", "Alexis picks up", "Both children"])
        XCTAssertLessThan(max(piano.frame.maxY, art.frame.maxY), pickup.frame.midY)
    }

    func testSpringClockChangeKeepsLocalPickupAndTravelEndpoints() {
        let app = launch("spring-clock")
        app.buttons["calendar-mode-week"].tap()
        let sunday = app.buttons["week-date-2027-03-14"]
        XCTAssertTrue(sunday.waitForExistence(timeout: 4))
        reviewDay(sunday, in: app)
        contains(row("week-event-2027-03-14-", app, containing: "Early train"), ["1:45", "3:15", "AM"])
        contains(row("week-handoff-2027-03-14-", app), ["8:00", "Patrick"])
    }

    func testTheDayAndToolbarStartEventsOnTheirOwnDatesForAllChildren() {
        let app = launch()
        openWeek(25, in: app)
        child("Everett", in: app)
        let heading = app.buttons["week-heading-2026-11-25"]
        reveal(heading, in: app)
        heading.tap()
        app.buttons["calendar-day-add-event"].tap()
        let assigned = app.descendants(matching: .any)["event-children"].firstMatch
        XCTAssertEqual(assigned.value as? String, "All children")
        contains(app.buttons["event-date-Starts"], ["25"])
        app.buttons["Cancel"].tap()
        app.buttons["calendar-day-close"].tap()
        app.buttons["week-next"].tap()
        app.buttons["Add event"].tap()
        XCTAssertEqual(assigned.value as? String, "All children")
        contains(app.buttons["event-date-Starts"], ["28"])
        app.buttons["Cancel"].tap()
        XCTAssertTrue(app.buttons["week-date-2026-12-02"].isSelected)
        XCTAssertEqual(app.buttons["calendar-child-picker"].value as? String, "Everett")
    }

    func testOfflineWeekLoadingAndRetry() {
        let cached = launch("offline")
        openWeek(24, in: cached)
        XCTAssertTrue(cached.staticTexts["Offline · showing saved calendar"].exists)
        child("Everett", in: cached)
        cached.buttons["week-next"].tap()
        XCTAssertTrue(cached.buttons["week-date-2026-12-01"].isSelected)
        XCTAssertTrue(cached.buttons["week-heading-2026-12-05"].exists)
        cached.buttons["week-previous"].tap()
        XCTAssertTrue(date(24, in: cached).isSelected)
        XCTAssertEqual(cached.buttons["calendar-child-picker"].value as? String, "Everett")
        XCTAssertTrue(cached.staticTexts["Offline · showing saved calendar"].exists)
        let swim = row("week-event-2026-11-24-", cached, containing: "Swim lesson")
        contains(swim, ["4–5", "PM"])
        XCTAssertFalse([swim.label, swim.value as? String ?? ""].joined().contains("Everett"))
        cached.terminate()

        let loading = launch("loading")
        XCTAssertTrue(loading.buttons["calendar-mode-week"].waitForExistence(timeout: 6))
        loading.buttons["calendar-mode-week"].tap()
        let progress = loading.descendants(matching: .any)["week-calendar-loading"].firstMatch
        XCTAssertTrue(progress.waitForExistence(timeout: 6))
        XCTAssertFalse(row("week-heading-", loading).exists)
        loading.terminate()

        let unavailable = launch("unavailable")
        XCTAssertTrue(unavailable.buttons["calendar-mode-week"].waitForExistence(timeout: 6))
        unavailable.buttons["calendar-mode-week"].tap()
        date(24, in: unavailable).tap()
        let retry = unavailable.buttons["week-calendar-retry"]
        XCTAssertTrue(retry.waitForExistence(timeout: 6))
        XCTAssertFalse(row("week-heading-", unavailable).exists)
        retry.tap()
        XCTAssertTrue(unavailable.buttons["calendar-mode-week"].waitForExistence(timeout: 6))
        XCTAssertTrue(date(24, in: unavailable).isSelected)
        contains(row("week-event-2026-11-24-", unavailable, containing: "Swim lesson"), ["Everett"])
    }

    func testDecliningOrWithdrawingKeepsTheAgreedThursdayNight() {
        for recipient in [true, false] {
            let app = launch("pending", recipient: recipient)
            openWeek(26, in: app)
            openThursdayRequest(in: app)
            let action = app.buttons[recipient ? "schedule-request-decline" : "schedule-request-withdraw"]
            XCTAssertTrue(action.waitForExistence(timeout: 5))
            for _ in 0..<4 where !action.isHittable { app.swipeUp() }
            action.tap()
            if recipient {
                XCTAssertTrue(app.staticTexts["Declined"].waitForExistence(timeout: 4))
                app.buttons["schedule-request-close"].tap()
            } else {
                app.alerts.buttons["Withdraw request"].tap()
            }
            XCTAssertTrue(row("home-request-", app).waitForNonExistence(timeout: 6))
            app.tabBars.buttons["Calendar"].tap()
            contains(date(26, in: app), ["Alexis"])
            XCTAssertFalse(row("week-pending-2026-11-26-", app).exists)
        }
    }

    func testOvernightTravelOverlappingRangesAndYearRollover() {
        let app = launch("travel")
        openWeek(26, in: app)
        contains(row("week-event-2026-11-25-", app, containing: "Train trip"), ["Starts 9", "Through Thu, Nov 26"])
        let lastDay = row("week-event-2026-11-26-", app, containing: "Train trip")
        contains(lastDay, ["Ends 6:30", "AM"])
        contains(row("week-event-2026-11-26-", app, containing: "School trip"), ["All day", "Everett"])
        contains(row("week-event-2026-11-26-", app, containing: "School break"), ["All day"])
        reveal(lastDay, in: app)
        lastDay.tap()
        contains(app.buttons["event-date-Starts"], ["Nov 25, 2026"])
        contains(app.buttons["event-date-Ends"], ["Nov 26, 2026"])
        contains(app.textFields["event-location"], ["Union Station"])
        app.buttons["calendar-event-close"].tap()
        for _ in 0..<5 { app.buttons["week-next"].tap() }
        XCTAssertTrue(app.buttons["week-date-2027-01-02"].waitForExistence(timeout: 4))
        for day in ["2026-12-27", "2026-12-31", "2027-01-01", "2027-01-02"] {
            contains(row("week-event-\(day)-", app, containing: "Winter break"), ["All day"])
            contains(app.buttons["week-date-\(day)"], ["Event"])
        }
        app.buttons["week-today"].tap()
        XCTAssertTrue(date(28, in: app).isSelected)
    }

    func testStayAndCalendarShowTheSameWeekWithEventsOnlyInCalendar() {
        let app = launch("agenda-weekdays", calendarNow: "2026-12-16T15:35:00Z", timedPickup: true)
        let expected = ["Patrick", "Alexis", "Alexis", "Patrick", "Patrick", "Patrick", "Alexis"]
        func checkWeek(_ surface: XCUIElement, showsEvents: Bool) {
            let dates = surface.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'week-date-'"))
            XCTAssertEqual(dates.count, 7)
            for (offset, owner) in expected.enumerated() {
                let cell = surface.buttons["week-date-2026-12-" + String(13 + offset)]
                let summary = cell.value as? String ?? ""
                XCTAssertTrue(summary.contains(owner), summary)
                XCTAssertTrue(summary.contains("Everett") && summary.contains("Elijah"), summary)
                XCTAssertEqual(summary.contains("Today"), offset == 3)
                XCTAssertEqual(summary.localizedCaseInsensitiveContains("event"), showsEvents && (1...5).contains(offset))
            }
        }

        app.buttons["calendar-mode-week"].tap()
        checkWeek(app, showsEvents: true)
        reviewDay(app.buttons["week-date-2026-12-14"], in: app)
        XCTAssertTrue(app.buttons["week-date-2026-12-14"].isSelected)
        checkWeek(app, showsEvents: true)

        app.openWeeklyHandoff(on: "2026-12-16")
        let sheet = app.scrollViews["calendar-stay-content"]
        let current = app.descendants(matching: .any)["calendar-stay-child"].firstMatch
        let following = app.descendants(matching: .any)["calendar-stay-next"].firstMatch
        let heading = sheet.descendants(matching: .any)["week-title"].firstMatch
        checkWeek(sheet, showsEvents: false)
        XCTAssertTrue(sheet.buttons["week-date-2026-12-16"].isSelected)
        XCTAssertFalse(sheet.descendants(matching: .any)["week-agenda"].exists)
        contains(heading, ["Sunday, December 13, 2026", "Saturday, December 19, 2026"])

        sheet.buttons["week-date-2026-12-14"].tap()
        XCTAssertTrue(sheet.buttons["week-date-2026-12-14"].isSelected)
        checkWeek(sheet, showsEvents: false)
        contains(current, ["3 nights with Patrick", "Everett and Elijah"])
        contains(following, ["2 nights with Alexis"])
        XCTAssertFalse(app.staticTexts["calendar-day-title"].exists)

        let previous = sheet.buttons["week-previous"]
        let next = sheet.buttons["week-next"]
        previous.tap()
        contains(heading, ["Sunday, December 6, 2026", "Saturday, December 12, 2026"])
        XCTAssertFalse((sheet.buttons["week-date-2026-12-09"].value as? String ?? "").contains("Today"))
        next.tap()
        next.tap()
        contains(heading, ["Sunday, December 20, 2026", "Saturday, December 26, 2026"])
        next.tap()
        contains(heading, ["Sunday, December 27, 2026", "Saturday, January 2, 2027"])
        contains(sheet.buttons["week-date-2027-01-01"], ["Patrick"])
        contains(sheet.buttons["week-date-2027-01-02"], ["Alexis"])
        contains(current, ["3 nights with Patrick", "Everett and Elijah"])
        contains(following, ["2 nights with Alexis"])
        XCTAssertTrue(app.buttons["calendar-stay-adjust"].isHittable)
        app.buttons["calendar-stay-adjust"].tap()
        app.segmentedControls["swap-request-type"].buttons["Change nights"].tap()
        contains(app.buttons["overnight-nights"], ["Dec 16"])
        contains(app.buttons["overnight-children"], ["All 2 children"])
    }

    func testStayWeekMovesTodayAtFamilyMidnightWithoutMovingTheSelection() async throws {
        try await checkStayAcrossFamilyMidnight(inBackground: false)
    }

    func testStayWeekRefreshesTodayWhenReturningFromBackground() async throws {
        try await checkStayAcrossFamilyMidnight(inBackground: true)
    }

    private func checkStayAcrossFamilyMidnight(inBackground: Bool) async throws {
        let app = launch("agenda-weekdays", calendarNow: "2026-12-17T05:59:36Z", timedPickup: true)
        app.openWeeklyHandoff(on: "2026-12-16")
        let sheet = app.scrollViews["calendar-stay-content"]
        let wednesday = sheet.buttons["week-date-2026-12-16"]
        let thursday = sheet.buttons["week-date-2026-12-17"]
        contains(wednesday, ["Today", "Patrick"])
        sheet.buttons["week-date-2026-12-14"].tap()
        if inBackground {
            XCUIDevice.shared.press(.home)
            // Let the fixture's advancing clock pass midnight in Chicago while the app is suspended.
            try await Task.sleep(for: .seconds(25))
            app.activate()
        }
        let midnight = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value CONTAINS %@", "Today"), object: thursday)
        await fulfillment(of: [midnight], timeout: 32)
        XCTAssertFalse((wednesday.value as? String ?? "").contains("Today"))
        XCTAssertTrue(sheet.buttons["week-date-2026-12-14"].isSelected)
        contains(app.descendants(matching: .any)["calendar-stay-child"].firstMatch, ["3 nights with Patrick"])
    }

    func testWeekPagingTargetsRemainFixedAcrossNewYear() throws {
        let app = launch()
        app.buttons["calendar-mode-week"].tap()
        let next = app.buttons["week-next"]
        let previous = app.buttons["week-previous"]
        let today = app.buttons["week-today"]
        XCTAssertTrue(next.waitForExistence(timeout: 5))
        XCTAssertFalse(today.exists)

        let nextFrame = next.frame
        let previousFrame = previous.frame
        let screen = app.coordinate(withNormalizedOffset: .zero)
        let nextPoint = screen.withOffset(CGVector(dx: nextFrame.midX, dy: nextFrame.midY))
        let previousPoint = screen.withOffset(CGVector(dx: previousFrame.midX, dy: previousFrame.midY))
        for _ in 0..<4 { nextPoint.tap() }

        let december = app.buttons["week-date-2026-12-20"]
        XCTAssertTrue(december.waitForExistence(timeout: 4))
        let stripTop = december.frame.minY
        func checkWeek(from sunday: String, through saturday: String) {
            let first = app.buttons["week-date-" + sunday]
            let last = app.buttons["week-date-" + saturday]
            XCTAssertTrue(first.waitForExistence(timeout: 4))
            let heading = app.descendants(matching: .any)["week-title"].firstMatch
            contains(heading, [first.label, last.label])
            XCTAssertEqual(first.frame.minX, app.frame.minX + 16, accuracy: 1)
            XCTAssertEqual(last.frame.maxX, app.frame.maxX - 16, accuracy: 1)
            XCTAssertEqual(first.frame.width, (app.frame.width - 32) / 7, accuracy: 1)
            XCTAssertEqual(first.frame.minY, stripTop, accuracy: 1)
            for (button, initial) in [(previous, previousFrame), (next, nextFrame)] {
                XCTAssertEqual(button.frame.midX, initial.midX, accuracy: 1)
                XCTAssertEqual(button.frame.midY, initial.midY, accuracy: 1)
            }
            for button in [today, previous, next] {
                XCTAssertGreaterThanOrEqual(button.frame.width, 44)
                XCTAssertGreaterThanOrEqual(button.frame.height, 44)
            }
        }

        checkWeek(from: "2026-12-20", through: "2026-12-26")
        nextPoint.tap()
        checkWeek(from: "2026-12-27", through: "2027-01-02")
        nextPoint.tap()
        checkWeek(from: "2027-01-03", through: "2027-01-09")
        previousPoint.tap()
        checkWeek(from: "2026-12-27", through: "2027-01-02")
        if #available(iOS 27, *) {
            let voiceOver = XCUIDevice.shared.voiceOverService
            let wasEnabled = voiceOver.isEnabled
            defer { if !wasEnabled { try? voiceOver.disable() } }
            if !wasEnabled { try voiceOver.enable() }
            let heading = app.descendants(matching: .any)["week-title"].firstMatch
            heading.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            let spoken = try voiceOver.currentSpeech().utterance
            for endpoint in ["Sunday, December 27, 2026", "Saturday, January 2, 2027"] {
                XCTAssertTrue(spoken.localizedCaseInsensitiveContains(endpoint), spoken)
            }
        }
        previousPoint.tap()
        checkWeek(from: "2026-12-20", through: "2026-12-26")
    }

    func testSharedCalendarHeaderKeepsItsControlsInPlaceAtAccessibilitySize() {
        let app = launch("agenda-mixed", size: .accessibilityExtraLarge)
        let title = app.staticTexts["Calendar"].firstMatch
        let options = app.buttons["Calendar options"]
        let addEvent = app.buttons["Add event"]
        let children = app.buttons["calendar-child-picker"]
        let month = app.buttons["calendar-mode-month"]
        let week = app.buttons["calendar-mode-week"]
        let elements = [title, options, addEvent, children, month, week]

        week.tap()
        let weekDate = app.buttons["week-date-2026-11-29"]
        XCTAssertTrue(weekDate.waitForExistence(timeout: 5))
        let initialFrames = elements.map(\.frame)
        for segment in [week, month, week] {
            if !segment.isSelected { segment.tap() }
            XCTAssertTrue(segment.isSelected)
            for (element, initial) in zip(elements, initialFrames) {
                XCTAssertTrue(element.isHittable, element.label)
                XCTAssertTrue(app.frame.contains(element.frame), element.label)
                XCTAssertEqual(element.frame, initial, element.label)
            }
            XCTAssertLessThanOrEqual(title.frame.maxX, options.frame.minX)
            XCTAssertLessThanOrEqual(options.frame.maxX, addEvent.frame.minX)
            XCTAssertGreaterThanOrEqual(children.frame.minY, title.frame.maxY - 1)
            XCTAssertFalse(children.frame.intersects(month.frame))
            let activeDate = segment == month ? app.buttons["calendar-day-2026-11-29"] : weekDate
            XCTAssertTrue(activeDate.isSelected)
            capture("Calendar header at accessibility text - " + segment.label, app)
        }
    }

    func testAccessibilitySizeCanOpenAndCloseWeeklyContent() {
        let app = launch(size: .accessibilityExtraLarge)
        app.buttons["calendar-mode-week"].tap()
        let cell = date(26, in: app)
        XCTAssertTrue(cell.waitForExistence(timeout: 5))
        reviewDay(cell, in: app)
        let heading = app.buttons["week-heading-2026-11-26"]
        reveal(heading, in: app)
        capture("32-week-accessibility-text", app)
        heading.tap()
        XCTAssertTrue(app.buttons["calendar-day-close"].waitForExistence(timeout: 4))
        app.buttons["calendar-day-close"].tap()
        XCTAssertTrue(heading.isHittable)
    }
    func testCompactLightWeekReachesSaturdayAndRetainsFilter() {
        let app = launch(appearance: "Light")
        openWeek(25, in: app)
        child("Everett", in: app)
        contains(row("week-handoff-2026-11-25-", app), ["Everett", "Alexis"])
        capture("31-compact-light-week", app)
        reviewDay(date(28, in: app), in: app)
        let saturday = app.buttons["week-heading-2026-11-28"]
        reveal(saturday, in: app)
        contains(date(28, in: app), ["Today", "Alexis"])
        capture("04-compact-selected-saturday", app)
        saturday.tap()
        app.buttons["calendar-day-close"].tap()
        XCTAssertTrue(date(28, in: app).isSelected)
        XCTAssertTrue(saturday.isHittable)
        XCTAssertEqual(app.buttons["calendar-child-picker"].value as? String, "Everett")
    }

}

extension WeeklyCalendarTests {
    private var agendaDays: [String] {
        ["2026-11-29", "2026-11-30", "2026-12-01", "2026-12-02", "2026-12-03", "2026-12-04", "2026-12-05"]
    }

    private func openAgenda(_ scenario: String, appearance: String = "Dark",
                            size: UIContentSizeCategory = .large) -> XCUIApplication {
        let app = launch("agenda-" + scenario, appearance: appearance, size: size)
        app.buttons["calendar-mode-week"].tap()
        reviewDay(app.buttons["week-date-2026-12-01"], in: app)
        return app
    }

    private func agendaEvents(_ day: String, in app: XCUIApplication) -> XCUIElementQuery {
        app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "week-event-" + day + "-"))
    }

    private func checkAgendaDays(_ expectedCounts: [Int], in app: XCUIApplication,
                                 file: StaticString = #filePath, line: UInt = #line) {
        for (day, expected) in zip(agendaDays, expectedCounts) {
            XCTAssertTrue(app.buttons["week-heading-" + day].exists, day, file: file, line: line)
            XCTAssertEqual(agendaEvents(day, in: app).count, expected, day, file: file, line: line)
            let cell = app.buttons["week-date-" + day]
            let hasEvent = (cell.value as? String ?? "").localizedCaseInsensitiveContains("event")
            XCTAssertEqual(hasEvent, expected > 0, cell.debugDescription, file: file, line: line)
        }
    }

    private func checkAgendaText(_ event: XCUIElement, _ expected: String,
                                 file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(event.exists, event.description, file: file, line: line)
        let text = [event.label, event.value as? String ?? ""].joined(separator: " ")
            .replacingOccurrences(of: "\u{202F}", with: " ")
            .replacingOccurrences(of: "\u{00A0}", with: " ")
            .replacingOccurrences(of: "\u{2009}", with: " ")
            .replacingOccurrences(of: " – ", with: "–")
        XCTAssertTrue(text.contains(expected), text, file: file, line: line)
    }

    func testAgendaMixedWeekScopeAndDayNavigation() {
        let app = openAgenda("mixed")
        checkAgendaDays([0, 1, 3, 2, 2, 1, 0], in: app)
        let tuesday = agendaEvents("2026-12-01", in: app)
        let expected = ["Family visit", "Dentist appointment", "Karate practice"]
        for (index, title) in expected.enumerated() {
            checkAgendaText(tuesday.element(boundBy: index), title)
        }
        checkAgendaText(tuesday.element(boundBy: 0), "Continues through Thu, Dec 3")
        checkAgendaText(tuesday.element(boundBy: 1), "9–9:45 AM · Elijah")
        checkAgendaText(tuesday.element(boundBy: 2), "5:30–6:30 PM · Everett")
        capture("01-Mixed", app)

        child("Everett", in: app)
        XCTAssertEqual(tuesday.count, 2)
        XCTAssertFalse(row("week-event-2026-12-01-", app, containing: "Dentist appointment").exists)
        let karate = row("week-event-2026-12-01-", app, containing: "Karate practice")
        checkAgendaText(karate, "5:30–6:30 PM")
        XCTAssertFalse((karate.label + (karate.value as? String ?? "")).contains("Everett"))
        let heading = app.buttons["week-heading-2026-12-01"]
        reveal(heading, in: app)
        let before = heading.frame.minY
        heading.coordinate(withNormalizedOffset: CGVector(dx: 0.75, dy: 0.5)).tap()
        contains(app.staticTexts["calendar-day-title"], ["Tuesday, December 1, 2026"])
        contains(app.dayStayHeadings.firstMatch, ["Alexis", "Everett"])
        contains(app.descendants(matching: .any)["calendar-stay-dates"].firstMatch, ["Selected date: Tuesday, December 1"])
        XCTAssertTrue(app.buttons["calendar-day-add-event"].exists)
        XCTAssertFalse(row("calendar-day-event-", app, containing: "Dentist appointment").exists)
        XCTAssertTrue(row("calendar-day-event-", app, containing: "Karate practice").exists)
        app.buttons["calendar-day-close"].tap()
        XCTAssertTrue(app.buttons["week-date-2026-12-01"].isSelected)
        XCTAssertEqual(heading.frame.minY, before, accuracy: 2)
        child("Elijah", in: app)
        XCTAssertEqual(tuesday.count, 2)
        XCTAssertTrue(row("week-event-2026-12-01-", app, containing: "Family visit").exists)
        XCTAssertTrue(row("week-event-2026-12-01-", app, containing: "Dentist appointment").exists)
        XCTAssertFalse(karate.exists)
    }

    func testAgendaIndividualAppointments() {
        let app = openAgenda("individual")
        checkAgendaDays([0, 1, 2, 1, 1, 1, 0], in: app)
        let monday = app.buttons["week-heading-2026-11-30"]
        let caregiver = monday.staticTexts["Alexis’s night"]
        let haircut = agendaEvents("2026-11-30", in: app).firstMatch
        checkAgendaText(haircut, "4–4:30 PM · Elijah")
        XCTAssertGreaterThan(caregiver.frame.minY, monday.staticTexts["Mon, Nov 30"].frame.maxY)
        for line in haircut.staticTexts.allElementsBoundByIndex {
            XCTAssertEqual(line.frame.minX, caregiver.frame.minX, accuracy: 1)
        }
        checkAgendaText(agendaEvents("2026-12-02", in: app).firstMatch, "All day")
        capture("02-Individual", app)
        let dentist = row("week-event-2026-12-01-", app, containing: "Dentist appointment")
        reveal(dentist, in: app)
        dentist.tap()
        contains(app.textFields["Event title"], ["Dentist appointment"])
        contains(app.buttons["event-date-Starts"], ["Dec 1, 2026"])
        contains(app.buttons["event-time-Ends"], ["9:45"])
        app.buttons["calendar-event-close"].tap()
        XCTAssertTrue(dentist.isHittable)
        XCTAssertTrue(app.buttons["week-date-2026-12-01"].isSelected)
        let karate = row("week-event-2026-12-01-", app, containing: "Karate practice")
        reveal(karate, in: app)
        karate.tap()
        contains(app.textFields["Event title"], ["Karate practice"])
        contains(app.buttons["event-time-Ends"], ["6:30"])
        app.buttons["calendar-event-close"].tap()
        child("Everett", in: app)
        XCTAssertEqual(agendaEvents("2026-11-30", in: app).count, 0)
        XCTAssertEqual(app.buttons["week-heading-2026-11-30"].value as? String, "Alexis’s night")
        XCTAssertEqual(agendaEvents("2026-12-01", in: app).count, 1)
        XCTAssertTrue(karate.exists)
    }

    func testAgendaWeekdayOccurrences() {
        let app = openAgenda("weekdays")
        checkAgendaDays([0, 1, 1, 1, 1, 1, 0], in: app)
        for day in agendaDays.dropFirst().dropLast() {
            let practice = agendaEvents(day, in: app).firstMatch
            checkAgendaText(practice, "3–4 PM · Everett")
            XCTAssertTrue(practice.identifier.hasSuffix(day), practice.identifier)
        }
        capture("03-Weekday-Practices", app)
        for (key, date) in [("2026-12-01", "Dec 1, 2026"), ("2026-12-08", "Dec 8, 2026")] {
            if key == "2026-12-08" { app.buttons["Next week"].tap() }
            let practice = row("week-event-" + key + "-", app, containing: "After-school practice")
            reveal(practice, in: app)
            practice.tap()
            contains(app.textFields["Event title"], ["After-school practice"])
            contains(app.buttons["event-date-Starts"], [date])
            app.buttons["calendar-event-close"].tap()
            XCTAssertTrue(practice.isHittable)
        }
    }

    func testAgendaContinuousEventEndpoints() {
        let app = openAgenda("continuous")
        checkAgendaDays([0, 1, 1, 1, 1, 0, 0], in: app)
        checkAgendaText(agendaEvents("2026-11-30", in: app).firstMatch, "Starts 3 PM · Through Thu, Dec 3")
        for day in ["2026-12-01", "2026-12-02"] {
            checkAgendaText(agendaEvents(day, in: app).firstMatch, "Continues through Thu, Dec 3")
        }
        checkAgendaText(agendaEvents("2026-12-03", in: app).firstMatch, "Ends 4 PM")
        capture("04-Continuous", app)
        let interior = agendaEvents("2026-12-01", in: app).firstMatch
        reveal(interior, in: app)
        interior.tap()
        contains(app.buttons["event-date-Starts"], ["Nov 30, 2026"])
        contains(app.buttons["event-date-Ends"], ["Dec 3, 2026"])
        contains(app.buttons["event-time-Starts"], ["3:00"])
        contains(app.buttons["event-time-Ends"], ["4:00"])
        app.buttons["calendar-event-close"].tap()
        XCTAssertTrue(interior.isHittable)
    }

    func testAgendaCompactLight() throws {
        let app = openAgenda("mixed", appearance: "Light")
        let karate = row("week-event-2026-12-01-", app, containing: "Karate practice")
        reveal(karate, in: app)
        checkAgendaText(karate, "5:30–6:30 PM · Everett")
        XCTAssertGreaterThanOrEqual(karate.frame.height, 44)
        capture("05-Compact-Light-Mixed", app)
        karate.tap()
        contains(app.textFields["Event title"], ["Karate practice"])
        app.buttons["calendar-event-close"].tap()
        XCTAssertTrue(karate.isHittable)
        if #available(iOS 27, *) {
            let voiceOver = XCUIDevice.shared.voiceOverService
            let wasEnabled = voiceOver.isEnabled
            defer { if !wasEnabled { try? voiceOver.disable() } }
            if !wasEnabled { try voiceOver.enable() }
            karate.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: 0.5)).tap()
            let spoken = try voiceOver.currentSpeech().utterance
            for word in ["Karate practice", "Everett"] {
                XCTAssertTrue(spoken.localizedCaseInsensitiveContains(word), spoken)
            }
            karate.doubleTap()
            contains(app.textFields["Event title"], ["Karate practice"])
        }
    }

    func testAgendaLongTitleAtLargeText() {
        let app = openAgenda("long", appearance: "Light", size: .accessibilityExtraLarge)
        let title = "After-school rehearsal and costume fitting for the winter concert"
        let rehearsal = row("week-event-2026-12-01-", app, containing: title)
        reveal(rehearsal, in: app)
        let agenda = app.scrollViews["week-agenda"]
        let tabBar = app.tabBars.firstMatch
        for _ in 0..<6 where rehearsal.frame.maxY > tabBar.frame.minY - 12 {
            let bottom = agenda.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.7))
            let top = agenda.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.43))
            bottom.press(forDuration: 0.05, thenDragTo: top, withVelocity: .slow, thenHoldForDuration: 0.1)
        }
        XCTAssertLessThanOrEqual(rehearsal.frame.maxY, tabBar.frame.minY - 12)
        XCTAssertGreaterThanOrEqual(rehearsal.frame.minY, agenda.frame.minY)
        checkAgendaText(rehearsal, "5:30–6:30 PM · Everett")
        XCTAssertGreaterThan(rehearsal.frame.height, 80)
        capture("06-Compact-Accessibility-Long-Title", app)
        rehearsal.tap()
        contains(app.textFields["Event title"], [title])
        app.buttons["calendar-event-close"].tap()
        XCTAssertTrue(rehearsal.isHittable)
    }
}

extension WeeklyCalendarTests {
    private func openAdultChecklist(in app: XCUIApplication) -> (patrick: XCUIElement, alexis: XCUIElement) {
        let field = app.buttons["event-responsible-adult"]
        XCTAssertEqual(field.label, "Responsible adults")
        field.tap()
        func adult(_ name: String) -> XCUIElement {
            app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'event-adult-' AND label == %@", name)).firstMatch
        }
        let patrick = adult("Patrick")
        let alexis = adult("Alexis")
        XCTAssertTrue(patrick.waitForExistence(timeout: 4) && alexis.exists)
        XCTAssertGreaterThanOrEqual(patrick.frame.height, 44)
        return (patrick, alexis)
    }

    func testEditorFitsTheSameContinuousEventFromWeekAndDayOnFirstTap() {
        let app = launch("agenda-continuous")
        app.buttons["calendar-mode-week"].tap()
        let day = "2026-12-01"
        let weekly = row("week-event-" + day, app, containing: "New event")
        reveal(weekly, in: app)

        func checkEditor() -> CGRect {
            let header = app.navigationBars["Edit event"]
            XCTAssertTrue(header.waitForExistence(timeout: 5))
            let title = app.textFields["Event title"]
            XCTAssertEqual(title.value as? String, "New event")
            contains(app.buttons["event-date-Starts"], ["Nov 30, 2026"])
            contains(app.buttons["event-time-Starts"], ["3:00"])
            contains(app.buttons["event-date-Ends"], ["Dec 3, 2026"])
            contains(app.buttons["event-time-Ends"], ["4:00"])
            let options = app.buttons["More options"]
            let save = app.buttons["calendar-event-save"]
            XCTAssertTrue(title.isHittable && options.isHittable && save.isHittable)
            XCTAssertGreaterThanOrEqual(title.frame.minY, header.frame.maxY - 1)
            XCTAssertLessThanOrEqual(options.frame.maxY, save.frame.minY + 1)
            XCTAssertFalse(app.buttons["Delete event"].exists)
            return header.frame
        }

        weekly.tap()
        let weekFrame = checkEditor()
        capture("01-Initial-Edit-Event", app)
        app.buttons["calendar-event-close"].tap()
        app.buttons["week-date-" + day].tap()
        row("calendar-day-event-", app, containing: "New event").tap()
        let dayFrame = checkEditor()
        XCTAssertEqual(dayFrame.minY, weekFrame.minY, accuracy: 3)
        app.buttons["calendar-event-back"].tap()
        contains(app.staticTexts["calendar-day-title"], ["Tuesday, December 1"])
        app.buttons["calendar-day-close"].tap()
        XCTAssertTrue(weekly.isHittable)
    }

    func testNewEventSavesBothResponsibleAdultsOnOneEvent() {
        let app = launch("agenda-continuous")
        app.buttons["calendar-mode-week"].tap()
        app.buttons["week-date-2026-12-01"].tap()
        app.buttons["calendar-day-add-event"].tap()
        let title = "Family volunteer shift"
        let titleField = app.textFields["Event title"]
        XCTAssertTrue(titleField.waitForExistence(timeout: 5))
        titleField.typeText(title + "\n")
        XCTAssertFalse(app.buttons["More options"].exists)
        let field = app.buttons["event-responsible-adult"]
        XCTAssertEqual(field.value as? String, "Unassigned")
        let rows = openAdultChecklist(in: app)
        XCTAssertFalse(rows.patrick.isSelected || rows.alexis.isSelected)
        rows.patrick.coordinate(withNormalizedOffset: CGVector(dx: 0.72, dy: 0.5)).tap()
        XCTAssertTrue(rows.patrick.isSelected)
        XCTAssertFalse(rows.alexis.isSelected)
        rows.alexis.coordinate(withNormalizedOffset: CGVector(dx: 0.24, dy: 0.5)).tap()
        XCTAssertTrue(rows.patrick.isSelected && rows.alexis.isSelected)
        capture("02-Both-Responsible-Adults", app)
        app.buttons["event-adults-done"].tap()
        XCTAssertEqual(field.value as? String, "Patrick and Alexis")
        app.buttons["calendar-event-save"].tap()
        let event = row("calendar-day-event-", app, containing: title)
        XCTAssertTrue(event.waitForExistence(timeout: 5))
        XCTAssertEqual(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'calendar-day-event-' AND label CONTAINS %@", title)).count, 1)
        event.tap()
        XCTAssertEqual(field.value as? String, "Patrick and Alexis")
        let reopened = openAdultChecklist(in: app)
        XCTAssertTrue(reopened.patrick.isSelected && reopened.alexis.isSelected)
        app.buttons["event-adults-done"].tap()
        app.buttons["calendar-event-close"].tap()
        XCTAssertEqual(agendaEvents("2026-12-01", in: app).count, 2)
    }

    func testSavedSingleAdultCanBeClearedOrReplaced() {
        let app = launch()
        app.buttons["calendar-mode-week"].tap()
        // Swim lesson predates the multi-adult field. The fixture stores its single legacy ID.
        let event = row("week-event-2026-11-24", app, containing: "Swim lesson")
        reveal(event, in: app)
        let field = app.buttons["event-responsible-adult"]
        let done = app.buttons["event-adults-done"]
        let save = app.buttons["calendar-event-save"]
        let originalID = event.identifier
        event.tap()
        XCTAssertEqual(field.value as? String, "Patrick")
        let adults = openAdultChecklist(in: app)
        XCTAssertTrue(adults.patrick.isSelected)
        XCTAssertFalse(adults.alexis.isSelected)
        adults.alexis.tap()
        done.tap()
        XCTAssertEqual(field.value as? String, "Patrick and Alexis")
        app.buttons["calendar-event-close"].tap()
        event.tap()
        XCTAssertEqual(field.value as? String, "Patrick")
        _ = openAdultChecklist(in: app)
        adults.patrick.tap()
        XCTAssertFalse(adults.patrick.isSelected || adults.alexis.isSelected)
        done.tap()
        XCTAssertEqual(field.value as? String, "Unassigned")
        save.tap()
        XCTAssertTrue(event.waitForExistence(timeout: 4))
        event.tap()
        XCTAssertEqual(field.value as? String, "Unassigned")
        _ = openAdultChecklist(in: app)
        XCTAssertFalse(adults.patrick.isSelected || adults.alexis.isSelected)
        adults.alexis.tap()
        done.tap()
        save.tap()
        event.tap()
        XCTAssertEqual(field.value as? String, "Alexis")
        _ = openAdultChecklist(in: app)
        XCTAssertFalse(adults.patrick.isSelected)
        XCTAssertTrue(adults.alexis.isSelected)
        done.tap()
        app.buttons["calendar-event-close"].tap()
        XCTAssertEqual(event.identifier, originalID)
        XCTAssertEqual(app.buttons["week-heading-2026-11-24"].value as? String, "Patrick’s night")
    }

    func testCompactEditOptionsScrollAboveSaveAndRestoreHeight() {
        let app = launch("agenda-continuous", appearance: "Light", size: .accessibilityMedium)
        app.buttons["calendar-mode-week"].tap()
        let event = row("week-event-2026-12-01", app, containing: "New event")
        reveal(event, in: app)
        event.tap()
        let header = app.navigationBars["Edit event"]
        XCTAssertTrue(header.waitForExistence(timeout: 4))
        let form = app.scrollViews["calendar-event-form"]
        let save = app.buttons["calendar-event-save"]
        func show(_ control: XCUIElement) {
            for _ in 0..<10 {
                let bottomY = min(form.frame.maxY, save.frame.minY)
                if control.isHittable && control.frame.maxY <= bottomY + 1 && control.frame.minY >= form.frame.minY - 1 { return }
                let upward = control.frame.maxY > bottomY || control.frame == .zero
                let upper = form.coordinate(withNormalizedOffset: CGVector(dx: 0.04, dy: 0.28))
                let lower = form.coordinate(withNormalizedOffset: CGVector(dx: 0.04, dy: 0.76))
                (upward ? lower : upper).press(forDuration: 0.05, thenDragTo: upward ? upper : lower,
                                               withVelocity: .slow, thenHoldForDuration: 0.1)
            }
            XCTFail("Could not reveal " + control.debugDescription)
        }

        let timedTop = header.frame.minY
        let allDay = app.switches["All day"].firstMatch
        show(allDay)
        allDay.tap()
        XCTAssertTrue(app.buttons["event-dates"].exists)
        let compactTop = header.frame.minY
        XCTAssertGreaterThan(compactTop, timedTop + 10)
        let options = app.buttons["More options"]
        show(options)
        options.tap()
        let category = app.buttons["event-category"]
        let repeatWeekly = app.switches["Repeat weekly"].firstMatch
        let export = app.buttons["Add to device calendar"]
        let delete = app.buttons["Delete event"]
        show(delete)
        XCTAssertLessThan(header.frame.minY, compactTop - 10)
        XCTAssertTrue(save.isHittable)
        XCTAssertLessThan(category.frame.midY, repeatWeekly.frame.midY)
        XCTAssertLessThan(repeatWeekly.frame.midY, export.frame.midY)
        XCTAssertLessThan(export.frame.midY, delete.frame.midY)
        XCTAssertLessThanOrEqual(delete.frame.maxY, save.frame.minY + 1)
        capture("03-Expanded-Options-Above-Save", app)
        delete.tap()
        let confirm = app.sheets["Delete this event?"]
        XCTAssertTrue(confirm.buttons["Delete event"].waitForExistence(timeout: 4))
        if confirm.buttons["Cancel"].exists {
            confirm.buttons["Cancel"].tap()
        } else {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.02, dy: 0.45)).tap()
        }
        show(options)
        options.tap()
        XCTAssertFalse(delete.exists)
        XCTAssertEqual(header.frame.minY, compactTop, accuracy: 3)
        app.buttons["calendar-event-close"].tap()
        XCTAssertTrue(event.exists)
    }
}
