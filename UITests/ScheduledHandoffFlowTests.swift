import XCTest

@MainActor
final class ScheduledHandoffFlowTests: XCTestCase {
    private func launch(_ scenario: String = "shared", family: UUID = UUID(), asAlexis: Bool = false,
                        appearance: String = "Dark") -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment = [
            "TW_TEST_RUN": family.uuidString, "TW_TEST_SKIP_SETUP": "1", "TW_TEST_JOINED_FAMILY": "1",
            "TW_TEST_CALENDAR_NOVEMBER": "1", "TW_TEST_SIBLING_STAY": "handoffs", "TW_TEST_HANDOFF_CASE": scenario,
            "TW_TEST_CALENDAR_NOW": scenario.hasPrefix("december") ? "2026-11-28T16:00:00Z" : "2026-11-27T15:49:00Z",
            "TW_TEST_SWAP_RECIPIENT": asAlexis ? "1" : "0"
        ]
        for suffix: UInt8 in [1, 3] {
            var bytes = family.uuid
            bytes.15 ^= suffix
            let key = "-appearance." + UUID(uuid: bytes).uuidString.lowercased()
            app.launchArguments += [key + ".mode", appearance, key + ".dark", "blue"]
        }
        app.launchCalendar()
        return app
    }

    private func buttons(_ prefix: String, in app: XCUIApplication) -> XCUIElementQuery {
        app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", prefix))
    }

    private func tapDay(_ date: String, in app: XCUIApplication) {
        if !app.tabBars.buttons["Calendar"].isSelected { app.tabBars.buttons["Calendar"].tap() }
        if app.buttons["calendar-mode-week"].isSelected { app.buttons["calendar-mode-month"].tap() }
        let day = app.buttons["calendar-day-" + date]
        if date.hasPrefix("2026-12-"), !day.exists { app.buttons["Next month"].tap() }
        XCTAssertTrue(day.waitForExistence(timeout: 5))
        for _ in 0..<4 where !day.isHittable { app.swipeUp() }
        day.tap()
        XCTAssertTrue(app.staticTexts["calendar-day-title"].waitForExistence(timeout: 5))
    }

    private func dayStayDescriptions(in app: XCUIApplication) -> [String] {
        app.descendants(matching: .any).matching(identifier: "calendar-stay-child").allElementsBoundByIndex.map(rowText)
    }

    private func child(_ name: String, in app: XCUIApplication) -> XCUIElement {
        buttons("handoff-child-", in: app).matching(NSPredicate(format: "label BEGINSWITH %@", name)).firstMatch
    }

    private func rowText(_ row: XCUIElement) -> String {
        row.label + " " + (row.value as? String ?? "")
    }

    private func checkHandoffTitle(_ title: String, in app: XCUIApplication) {
        let summary = app.descendants(matching: .any).matching(identifier: "handoff-summary").firstMatch
        XCTAssertTrue(summary.waitForExistence(timeout: 5))
        XCTAssertTrue(summary.label.contains(title), summary.label)
    }

    func testDecemberFourthPickupToSwapRestoresFittedHeight() {
        let app = launch("december-none")
        tapDay("2026-12-04", in: app)
        buttons("calendar-day-adjust-", in: app).firstMatch.tap()
        let types = app.segmentedControls["swap-request-type"]
        let header = app.buttons["swap-back"]
        let footer = app.buttons["swap-primary"]
        XCTAssertTrue(footer.waitForExistence(timeout: 5))
        let swapTop = header.frame.minY
        let swapBottom = footer.frame.maxY

        types.buttons["Pickup/drop-off"].tap()
        let emptyPickup = app.staticTexts["handoff-empty-day"]
        XCTAssertTrue(emptyPickup.waitForExistence(timeout: 5))
        XCTAssertTrue(emptyPickup.label.contains("Dec 4"), emptyPickup.label)
        let pickupTop = app.buttons["swap-selection-back"].frame.minY
        XCTAssertGreaterThan(pickupTop, swapTop + 20, "The empty pickup chooser should use less space.")

        types.buttons["Swap days"].tap()
        XCTAssertTrue(footer.waitForExistence(timeout: 5))
        let restored = NSPredicate { _, _ in
            abs(header.frame.minY - swapTop) <= 2 && abs(footer.frame.maxY - swapBottom) <= 2
        }
        let restoredHeight = XCTNSPredicateExpectation(predicate: restored, object: app)
        XCTAssertEqual(XCTWaiter.wait(for: [restoredHeight], timeout: 5), .completed,
                       "Expected Swap days at \(swapTop), got \(header.frame.minY) after Pickup/drop-off at \(pickupTop).")
        XCTAssertTrue(app.buttons["swap-giving"].isHittable)
        XCTAssertTrue(app.buttons["swap-taking"].isHittable)
        XCTAssertLessThanOrEqual(app.buttons["swap-taking"].frame.maxY, footer.frame.minY)

        types.buttons["Pickup/drop-off"].tap()
        XCTAssertTrue(emptyPickup.waitForExistence(timeout: 5))
        types.buttons["Change nights"].tap()
        XCTAssertTrue(app.buttons["overnight-review"].waitForExistence(timeout: 5))
        XCTAssertLessThan(header.frame.minY, pickupTop - 20)
        XCTAssertTrue(app.buttons["overnight-nights"].isHittable)
    }

    func testDecemberNextPickupDraftAndTwoChildAcceptance() {
        let family = UUID()
        let sender = launch("december", family: family)
        open(sender, date: "2026-12-15")
        let emptyDay = sender.staticTexts["No pickup or drop-off on Tue, Dec 15."]
        XCTAssertTrue(emptyDay.waitForExistence(timeout: 5))
        XCTAssertTrue(sender.segmentedControls["swap-request-type"].buttons["Pickup/drop-off"].isSelected)
        let next = sender.buttons["handoff-next-0"]
        let earlier = sender.buttons["handoff-other-0"]
        XCTAssertEqual(buttons("handoff-next-", in: sender).count, 1)
        XCTAssertEqual(buttons("handoff-other-", in: sender).count, 1)
        for text in ["Alexis picks up from Patrick", "Wed, Dec 16", "9:00", "All 4 children"] {
            XCTAssertTrue(rowText(next).contains(text), rowText(next))
        }
        for text in ["Patrick picks up from Alexis", "Mon, Dec 14", "9:00", "All 4 children"] {
            XCTAssertTrue(rowText(earlier).contains(text), rowText(earlier))
        }
        screenshot("december-15-next-handoff", sender)
        earlier.tap()
        checkHandoffTitle("Patrick picks up from Alexis", in: sender)
        sender.buttons["swap-selection-back"].tap()
        XCTAssertTrue(emptyDay.exists)
        next.tap()
        checkHandoffTitle("Alexis picks up from Patrick", in: sender)
        XCTAssertTrue(rowText(sender.buttons["handoff-field-date"]).contains("Dec 16"))
        let children = sender.buttons["handoff-children"]
        XCTAssertTrue(rowText(children).contains("All 4 children"))
        children.tap()
        XCTAssertEqual(buttons("handoff-child-", in: sender).count, 4)
        for name in ["Elijah", "Jordon", "Julio"] { child(name, in: sender).tap() }
        sender.buttons["handoff-field-done"].tap()
        XCTAssertTrue(rowText(children).contains("Everett"))
        XCTAssertFalse(sender.buttons["handoff-send"].isEnabled)
        children.tap()
        child("Elijah", in: sender).tap()
        sender.buttons["handoff-field-done"].tap()
        sender.buttons["handoff-field-time"].tap()
        sender.pickerWheels.firstMatch.adjust(toPickerWheelValue: "10")
        sender.buttons["handoff-field-done"].tap()
        children.tap()
        child("Julio", in: sender).tap()
        sender.buttons["handoff-field-cancel"].tap()
        sender.buttons["swap-selection-back"].tap()
        XCTAssertTrue(emptyDay.exists)
        XCTAssertTrue(sender.segmentedControls["swap-request-type"].buttons["Pickup/drop-off"].isSelected)
        sender.buttons["swap-selection-back"].tap()
        let dayTitle = sender.staticTexts["calendar-day-title"]
        XCTAssertTrue(dayTitle.waitForExistence(timeout: 5))
        XCTAssertTrue(dayTitle.label.contains("December 15"), dayTitle.label)
        buttons("calendar-day-adjust-", in: sender).firstMatch.tap()
        XCTAssertTrue(emptyDay.waitForExistence(timeout: 5))
        XCTAssertTrue(sender.segmentedControls["swap-request-type"].buttons["Pickup/drop-off"].isSelected)
        next.tap()
        XCTAssertTrue(rowText(children).contains("Everett") && rowText(children).contains("Elijah"))
        XCTAssertFalse(rowText(children).contains("Julio"))
        XCTAssertTrue(rowText(sender.buttons["handoff-field-time"]).contains("10:00"))
        XCTAssertTrue(sender.buttons["handoff-send"].isEnabled)
        screenshot("december-16-two-child-editor", sender)
        sender.buttons["handoff-send"].tap()
        XCTAssertTrue(sender.staticTexts["handoff-sent-confirmation"].waitForExistence(timeout: 6))
        tapDay("2026-12-16", in: sender)
        let pendingDay = sender.weekHandoffLabelsRestoringDay(on: "2026-12-16")
        XCTAssertEqual(pendingDay.count, 1)
        XCTAssertTrue((pendingDay.first ?? "").contains("9:00"))
        sender.terminate()

        let reviewer = launch("december", family: family, asAlexis: true)
        receipt(reviewer)
        reviewer.buttons["schedule-request-approve"].tap()
        XCTAssertTrue(reviewer.staticTexts["handoff-accepted-confirmation"].waitForExistence(timeout: 7))
        reviewer.terminate()
        let returning = launch("december", family: family)
        tapDay("2026-12-16", in: returning)
        let groups = returning.weekHandoffLabelsRestoringDay(on: "2026-12-16")
        XCTAssertEqual(groups.count, 2)
        let expected = [
            ["Jordon", "Julio", "9:00", "Alexis picks up"],
            ["Everett", "Elijah", "10:00", "Alexis picks up"]
        ]
        for (index, labels) in expected.enumerated() {
            for label in labels {
                XCTAssertTrue(groups[index].contains(label), groups[index])
            }
        }
    }

    func testDecemberStayBoundariesAndIndividualChildEntry() {
        let app = launch("december")
        open(app, date: "2026-12-15", stay: true)
        let rows = buttons("handoff-choice-", in: app).allElementsBoundByIndex
        XCTAssertEqual(rows.count, 2)
        for (index, terms) in [["Patrick picks up from Alexis", "Dec 14"], ["Alexis picks up from Patrick", "Dec 16"]].enumerated() {
            for term in terms + ["All 4 children"] { XCTAssertTrue(rowText(rows[index]).contains(term), rowText(rows[index])) }
        }
        rows[1].tap()
        app.buttons["swap-selection-back"].tap()
        XCTAssertEqual(buttons("handoff-choice-", in: app).count, 2)
        XCTAssertTrue(app.segmentedControls["swap-request-type"].buttons["Pickup/drop-off"].isSelected)
        app.buttons["swap-selection-back"].tap()
        XCTAssertTrue(app.buttons["calendar-stay-adjust"].exists)
        app.buttons["calendar-stay-close"].tap()
        app.buttons["calendar-child-picker"].tap()
        app.buttons["Everett"].tap()
        open(app, date: "2026-12-16")
        checkHandoffTitle("Alexis picks up from Patrick", in: app)
        XCTAssertFalse(rowText(app.buttons["handoff-children"]).contains("All 4 children"))
        app.buttons["handoff-children"].tap()
        let options = buttons("handoff-child-", in: app)
        XCTAssertEqual(options.count, 4)
        XCTAssertEqual(options.allElementsBoundByIndex.filter(\.isSelected).map(\.label), ["Everett"])
        child("Elijah", in: app).tap()
        app.buttons["handoff-field-done"].tap()
        XCTAssertTrue(rowText(app.buttons["handoff-children"]).contains("Elijah"))
    }

    func testNextHandoffsAtSameTimeKeepDifferentPlacesAndNoUpcoming() {
        let app = launch("december-places")
        open(app, date: "2026-12-15")
        let next = buttons("handoff-next-", in: app).allElementsBoundByIndex
        XCTAssertEqual(next.count, 2)
        let labels = next.map(rowText)
        XCTAssertTrue(labels.allSatisfy { $0.contains("9:00") && !$0.contains("All 4 children") })
        XCTAssertTrue(labels.contains { $0.contains("Everett") && $0.contains("Elijah") && $0.contains("Library") })
        XCTAssertTrue(labels.contains { $0.contains("Jordon") && $0.contains("Julio") && $0.contains("School entrance") })
        next[0].tap()
        app.buttons["handoff-children"].tap()
        XCTAssertEqual(buttons("handoff-child-", in: app).count, 2)
        app.terminate()
        let none = launch("december-none")
        open(none, date: "2026-12-15")
        XCTAssertTrue(none.staticTexts["No pickup or drop-off on Tue, Dec 15."].exists)
        XCTAssertTrue(none.staticTexts.matching(NSPredicate(format: "label CONTAINS[c] %@", "no upcoming")).firstMatch.exists)
        XCTAssertEqual(buttons("handoff-next-", in: none).count, 0)
        XCTAssertEqual(buttons("handoff-other-", in: none).count, 0)
        XCTAssertFalse(none.buttons["handoff-view-overnight"].exists)
    }

    private func open(_ app: XCUIApplication, date: String = "2026-11-27", stay: Bool = false) {
        tapDay(date, in: app)
        if stay {
            app.openWeeklyHandoffFromDay(on: date == "2026-12-15" ? "2026-12-14" : date)
            app.buttons["calendar-stay-adjust"].tap()
        } else {
            buttons("calendar-day-adjust-", in: app).firstMatch.tap()
        }
        app.buttons["Pickup/drop-off"].tap()
    }

    private func screenshot(_ name: String, _ app: XCUIApplication) {
        let image = XCTAttachment(data: app.screenshot().pngRepresentation, uniformTypeIdentifier: "public.png")
        image.name = name
        image.lifetime = .keepAlways
        add(image)
    }

    private func selectPair(_ app: XCUIApplication) {
        app.buttons["handoff-children"].tap()
        for name in ["Jordon", "Julio"] {
            let row = buttons("handoff-child-", in: app).matching(NSPredicate(format: "label == %@", name)).firstMatch
            row.tap()
        }
        app.buttons["handoff-field-done"].tap()
    }

    private func school(_ app: XCUIApplication) {
        app.buttons["handoff-field-location"].tap()
        app.buttons["School entrance"].tap()
        app.buttons["handoff-field-done"].tap()
    }

    private func receipt(_ app: XCUIApplication) {
        app.openHomeTab()
        let rows = buttons("home-request-", in: app)
        let pending = rows.firstMatch
        for _ in 0..<4 where !pending.isHittable { app.swipeUp() }
        XCTAssertTrue(pending.waitForExistence(timeout: 5))
        XCTAssertEqual(rows.count, 1)
        pending.tap()
    }

    func testSharedPickupSubsetSentAndAcceptedAcrossAccounts() {
        let family = UUID()
        let app = launch(family: family)
        open(app)
        XCTAssertFalse(app.buttons["handoff-send"].isEnabled)
        selectPair(app)
        XCTAssertFalse(app.buttons["handoff-send"].isEnabled)
        app.buttons["handoff-field-time"].tap()
        app.pickerWheels.firstMatch.adjust(toPickerWheelValue: "10")
        app.buttons["handoff-field-done"].tap()
        school(app)
        XCTAssertTrue(app.buttons["handoff-send"].isEnabled)
        screenshot("02-subset-editor", app)
        app.buttons["handoff-send"].tap()
        XCTAssertTrue(app.staticTexts["handoff-sent-confirmation"].waitForExistence(timeout: 6))
        tapDay("2026-11-27", in: app)
        let original = app.weekHandoffLabelsRestoringDay(on: "2026-11-27")
        XCTAssertEqual(original.count, 1)
        XCTAssertTrue((original.first ?? "").contains("9:00"))
        app.terminate()
        let other = launch(family: family, asAlexis: true)
        receipt(other)
        XCTAssertTrue(other.staticTexts["Proposed pickup"].exists)
        let approve = other.buttons["schedule-request-approve"]
        for _ in 0..<4 where !approve.isHittable { other.swipeUp() }
        approve.tap()
        XCTAssertTrue(other.staticTexts["handoff-accepted-confirmation"].waitForExistence(timeout: 7))
        other.terminate()
        let returning = launch(family: family)
        tapDay("2026-11-27", in: returning)
        let rows = returning.weekHandoffLabelsRestoringDay(on: "2026-11-27")
        XCTAssertEqual(rows.count, 2)
        for (index, terms) in [["Jordon", "Julio", "9:00", "Alexis’s home"], ["Everett", "Elijah", "10:00", "School entrance"]].enumerated() {
            for term in terms + ["Patrick picks up"] { XCTAssertTrue(rows[index].contains(term), rows[index]) }
        }
        screenshot("05-accepted-two-rows", returning)
        XCTAssertEqual(dayStayDescriptions(in: returning).count, 1, "A pickup-time change should keep the shared stay in one card.")
        returning.buttons["calendar-day-close"].tap()
        returning.openHomeRequestList()
        let receipt = buttons("schedule-request-", in: returning)
            .matching(NSPredicate(format: "label CONTAINS %@", "Pickup change")).firstMatch
        XCTAssertTrue(receipt.waitForExistence(timeout: 5))
        receipt.tap()
        XCTAssertTrue(returning.staticTexts["Accepted pickup"].exists)
        XCTAssertTrue(returning.staticTexts["School entrance"].exists)
        XCTAssertFalse(returning.buttons["schedule-request-approve"].exists)
        XCTAssertFalse(returning.buttons["schedule-request-withdraw"].exists)
    }

    private func reviewValue(_ id: String, _ app: XCUIApplication) -> String {
        let item = app.descendants(matching: .any).matching(identifier: id).firstMatch
        XCTAssertTrue(item.exists || item.waitForExistence(timeout: 5), id + "\n" + app.debugDescription)
        return item.label
    }

    private func stageChristmasDate(_ day: Int, in app: XCUIApplication) {
        app.buttons["handoff-field-date"].tap()
        let date = app.buttons["handoff-date-2026-12-" + String(day)]
        for _ in 0..<4 where !date.isHittable { app.swipeUp() }
        date.tap()
        app.buttons["handoff-field-done"].tap()
    }

    private func christmasPickup(_ app: XCUIApplication, deselect: [String] = ["Elijah", "Jordon"]) {
        open(app, date: "2026-12-24")
        let next = app.buttons["handoff-next-0"]
        XCTAssertTrue(rowText(next).contains("Dec 25"))
        next.tap()
        if !deselect.isEmpty {
            app.buttons["handoff-children"].tap()
            for name in deselect { child(name, in: app).tap() }
            app.buttons["handoff-field-done"].tap()
        }
        app.buttons["handoff-field-location"].tap()
        app.buttons["House"].tap()
        app.buttons["handoff-field-done"].tap()
    }

    private func reviewChristmas(_ app: XCUIApplication, nightCount: Int) {
        XCTAssertFalse(app.buttons["handoff-send"].exists)
        let review = app.buttons["handoff-change-nights"]
        XCTAssertEqual(review.label, nightCount == 1 ? "Review Friday night" : "Review 2 nights")
        XCTAssertTrue(review.isEnabled && review.isHittable)
        let warning = reviewValue("handoff-overnight-warning", app)
        XCTAssertTrue(warning.contains("Everett and Julio"), warning)
        if nightCount == 2 {
            XCTAssertTrue(warning.contains("2 nights would change") && warning.contains("Dec") && warning.contains("25") && warning.contains("26"), warning)
        }
        review.tap()
        assertChristmasTerms(app, nightCount: nightCount)
        let send = app.buttons["combined-handoff-send"]
        XCTAssertEqual(send.label, "Send request to Alexis")
        XCTAssertTrue(send.isEnabled)
        XCTAssertTrue(send.isHittable)
    }

    func testJanuaryFridayFooterReviewsAllFourWithoutSending() {
        let app = launch("december-christmas")
        app.buttons["Next month"].tap()
        XCTAssertTrue(app.buttons["calendar-day-2026-12-21"].waitForExistence(timeout: 5))
        app.buttons["Next month"].tap()
        open(app, date: "2027-01-21")
        let next = app.buttons["handoff-next-0"]
        XCTAssertTrue(rowText(next).contains("Jan 22"))
        next.tap()
        checkHandoffTitle("Alexis picks up from Patrick", in: app)
        XCTAssertTrue(rowText(app.buttons["handoff-children"]).contains("All 4 children"))
        app.buttons["handoff-field-date"].tap()
        app.buttons["handoff-date-2027-01-23"].tap()
        app.buttons["handoff-field-done"].tap()
        let review = app.buttons["handoff-change-nights"]
        XCTAssertTrue(review.waitForExistence(timeout: 5))
        XCTAssertEqual(review.label, "Review Friday night")
        XCTAssertTrue(review.isEnabled && review.isHittable)
        XCTAssertFalse(app.buttons["handoff-send"].exists)
        XCTAssertEqual(app.buttons.matching(identifier: "handoff-change-nights").count, 1)
        let warning = reviewValue("handoff-overnight-warning", app)
        XCTAssertTrue(warning.contains("Friday night would change"), warning)
        XCTAssertTrue(warning.contains("All 4 children would stay with Patrick instead of Alexis."), warning)
        screenshot("handoff-friday-warning", app)
        review.tap()
        XCTAssertEqual(reviewValue("combined-overnight-title-0", app), "Friday night")
        XCTAssertTrue(reviewValue("combined-overnight-dates-0", app).contains("Jan 22"))
        XCTAssertTrue(reviewValue("combined-handoff-proposed-date", app).contains("Jan 23"))
        app.buttons["swap-selection-back"].tap()
        XCTAssertTrue(review.waitForExistence(timeout: 5))
        XCTAssertTrue(rowText(app.buttons["handoff-children"]).contains("All 4 children"))
        XCTAssertTrue(rowText(app.buttons["handoff-field-date"]).contains("Jan 23"))
        app.buttons["handoff-field-date"].tap()
        app.buttons["handoff-date-2027-01-22"].tap()
        app.buttons["handoff-field-done"].tap()
        let send = app.buttons["handoff-send"]
        XCTAssertTrue(send.waitForExistence(timeout: 5))
        XCTAssertFalse(send.isEnabled)
        XCTAssertFalse(review.exists)
        app.buttons["swap-selection-close"].tap()
        app.openHomeTab()
        XCTAssertTrue(app.staticTexts["No open requests"].waitForExistence(timeout: 5))
    }

    private func assertChristmasTerms(_ app: XCUIApplication, nightCount: Int) {
        XCTAssertEqual(reviewValue("combined-handoff-heading", app), "Pickup and overnight")
        XCTAssertEqual(reviewValue("combined-handoff-children", app), "Everett and Julio")
        XCTAssertEqual(reviewValue("combined-overnight-title-0", app), nightCount == 1 ? "Friday night" : "2 nights")
        let dates = reviewValue("combined-overnight-dates-0", app)
        XCTAssertTrue(dates.contains("Dec 25"), dates)
        XCTAssertEqual(dates.contains("Dec 26"), nightCount == 2)
        XCTAssertTrue(reviewValue("combined-handoff-actor", app).contains("Alexis picks up"))
        let current = reviewValue("combined-handoff-current-date", app)
        let proposed = reviewValue("combined-handoff-proposed-date", app)
        XCTAssertTrue(current.contains("Dec 25") && current.contains("9:00"), current)
        XCTAssertTrue(proposed.contains(nightCount == 1 ? "Dec 26" : "Dec 27") && proposed.contains("9:00"), proposed)
        let details = app.descendants(matching: .any)
        XCTAssertTrue(details.matching(NSPredicate(format: "label CONTAINS 'House'")).firstMatch.exists)
        XCTAssertTrue(details.matching(NSPredicate(format: "label CONTAINS 'Not set'")).firstMatch.exists)
    }

    private func verifyAcceptedChristmasCalendar(_ app: XCUIApplication, nightCount: Int) {
        tapDay("2026-12-25", in: app)
        let friday = dayStayDescriptions(in: app) + app.weekHandoffLabelsRestoringDay(on: "2026-12-25")
        XCTAssertTrue(friday.contains { $0.contains("Alexis picks up") && $0.contains("Elijah") && $0.contains("Jordon") }, friday.description)
        XCTAssertTrue(friday.contains { $0.contains("Patrick") && $0.contains("Everett") && $0.contains("Julio") }, friday.description)
        app.buttons["calendar-day-close"].tap()
        if nightCount == 2 {
            tapDay("2026-12-26", in: app)
            let middle = dayStayDescriptions(in: app)
            XCTAssertTrue(middle.contains { $0.contains("Patrick") && $0.contains("Everett") && $0.contains("Julio") }, middle.description)
            XCTAssertTrue(middle.contains { $0.contains("Alexis") && $0.contains("Elijah") && $0.contains("Jordon") }, middle.description)
            app.buttons["calendar-day-close"].tap()
        }
        tapDay(nightCount == 1 ? "2026-12-26" : "2026-12-27", in: app)
        let destination = app.weekHandoffLabelsRestoringDay(on: nightCount == 1 ? "2026-12-26" : "2026-12-27")
        let arrival = destination.first { $0.contains("Alexis picks up") }
        XCTAssertTrue(arrival?.contains("9:00") == true && arrival?.contains("House") == true, destination.description)
        XCTAssertTrue(arrival?.contains("Everett") == true && arrival?.contains("Julio") == true)
        let adjusts = buttons("calendar-day-adjust-", in: app).allElementsBoundByIndex
        XCTAssertTrue(adjusts.allSatisfy { $0.label.contains("With Alexis") }, adjusts.map(\.label).description)
    }

    func testChristmasPickupOneNightSubmissionAndAcceptance() {
        let family = UUID()
        let app = launch("december-christmas", family: family)
        christmasPickup(app)
        XCTAssertFalse(app.buttons["handoff-field-actor"].exists)
        stageChristmasDate(26, in: app)
        XCTAssertTrue(reviewValue("handoff-overnight-warning", app).contains("Everett and Julio would stay with Patrick instead of Alexis."))
        screenshot("christmas-01-conflict", app)
        reviewChristmas(app, nightCount: 1)
        screenshot("christmas-02-review", app)
        app.buttons["swap-selection-back"].tap()
        XCTAssertTrue(rowText(app.buttons["handoff-children"]).contains("Everett and Julio"))
        XCTAssertTrue(rowText(app.buttons["handoff-field-location"]).contains("House"))
        XCTAssertTrue(rowText(app.buttons["handoff-field-date"]).contains("Dec 26"))
        reviewChristmas(app, nightCount: 1)
        app.buttons["combined-handoff-send"].tap()
        XCTAssertTrue(app.staticTexts["handoff-sent-confirmation"].waitForExistence(timeout: 6))
        receipt(app)
        assertChristmasTerms(app, nightCount: 1)
        XCTAssertTrue(app.buttons["schedule-request-withdraw"].exists)
        app.terminate()

        let recipient = launch("december-christmas", family: family, asAlexis: true)
        tapDay("2026-12-25", in: recipient)
        let before = recipient.weekHandoffLabelsRestoringDay(on: "2026-12-25")
        XCTAssertEqual(before.count, 1)
        XCTAssertTrue((before.first ?? "").contains("Alexis picks up") && (before.first ?? "").contains("All children"))
        XCTAssertTrue(buttons("calendar-day-adjust-", in: recipient).firstMatch.label.contains("With Alexis"))
        recipient.buttons["calendar-day-close"].tap()
        receipt(recipient)
        assertChristmasTerms(recipient, nightCount: 1)
        screenshot("christmas-03-recipient", recipient)
        recipient.buttons["schedule-request-approve"].tap()
        XCTAssertTrue(recipient.staticTexts["handoff-accepted-confirmation"].waitForExistence(timeout: 7))
        recipient.terminate()
        let returning = launch("december-christmas", family: family)
        verifyAcceptedChristmasCalendar(returning, nightCount: 1)
        returning.buttons["calendar-day-close"].tap()
        returning.openHomeRequestList()
        let history = buttons("schedule-request-", in: returning).matching(NSPredicate(format: "label CONTAINS[c] 'Pickup and overnight'"))
        XCTAssertEqual(history.count, 1, returning.debugDescription)
        history.firstMatch.tap()
        assertChristmasTerms(returning, nightCount: 1)
        XCTAssertFalse(returning.buttons["schedule-request-approve"].exists)
        XCTAssertFalse(returning.buttons["schedule-request-withdraw"].exists)
    }

    func testChristmasTwoNightReviewRevertAndAccept() {
        let family = UUID()
        let app = launch("december-christmas", family: family)
        christmasPickup(app)
        stageChristmasDate(27, in: app)
        reviewChristmas(app, nightCount: 2)
        screenshot("christmas-04-multiple-nights", app)
        app.buttons["swap-selection-back"].tap()
        stageChristmasDate(26, in: app)
        reviewChristmas(app, nightCount: 1)
        app.buttons["swap-selection-back"].tap()
        stageChristmasDate(25, in: app)
        app.buttons["handoff-field-time"].tap()
        app.pickerWheels.firstMatch.adjust(toPickerWheelValue: "10")
        app.buttons["handoff-field-done"].tap()
        XCTAssertFalse(app.buttons["handoff-change-nights"].exists)
        XCTAssertTrue(app.buttons["handoff-send"].isEnabled)
        app.buttons["handoff-field-time"].tap()
        app.pickerWheels.firstMatch.adjust(toPickerWheelValue: "9")
        app.buttons["handoff-field-done"].tap()
        stageChristmasDate(27, in: app)
        reviewChristmas(app, nightCount: 2)
        app.buttons["combined-handoff-send"].tap()
        XCTAssertTrue(app.staticTexts["handoff-sent-confirmation"].waitForExistence(timeout: 6))
        app.terminate()
        let recipient = launch("december-christmas", family: family, asAlexis: true)
        receipt(recipient)
        assertChristmasTerms(recipient, nightCount: 2)
        recipient.buttons["schedule-request-approve"].tap()
        XCTAssertTrue(recipient.staticTexts["handoff-accepted-confirmation"].waitForExistence(timeout: 7))
        recipient.terminate()
        let returning = launch("december-christmas", family: family)
        verifyAcceptedChristmasCalendar(returning, nightCount: 2)
    }

    func testTwoNightFooterWithDifferentSiblingEffects() {
        let app = launch("december-christmas-split", appearance: "Light")
        christmasPickup(app)
        stageChristmasDate(27, in: app)
        let warning = reviewValue("handoff-overnight-warning", app)
        XCTAssertTrue(warning.contains("2 nights would change"), warning)
        XCTAssertTrue(warning.contains("Dec") && warning.contains("25") && warning.contains("26"), warning)
        XCTAssertTrue(warning.contains("Everett and Julio"), warning)
        XCTAssertFalse(warning.contains("Elijah") || warning.contains("Jordon"), warning)
        let review = app.buttons["handoff-change-nights"]
        XCTAssertFalse(app.buttons["handoff-send"].exists)
        XCTAssertEqual(review.label, "Review 2 nights")
        XCTAssertTrue(review.isEnabled)
        screenshot("handoff-split-warning", app)
        review.tap()
        XCTAssertEqual(reviewValue("combined-handoff-children", app), "Everett and Julio")
        XCTAssertEqual(reviewValue("combined-overnight-title-0", app), "Friday night")
        XCTAssertEqual(reviewValue("combined-overnight-dates-0", app), "Dec 25")
        XCTAssertEqual(reviewValue("combined-overnight-title-1", app), "Saturday night")
        let saturday = app.staticTexts["combined-overnight-dates-1"]
        XCTAssertEqual(saturday.label, "Dec 26")
        let subset = app.staticTexts["Everett"]
        XCTAssertTrue(subset.exists)
        XCTAssertGreaterThanOrEqual(subset.frame.minY, saturday.frame.maxY)
        XCTAssertFalse(app.staticTexts["Julio"].exists)
        XCTAssertFalse(app.staticTexts["combined-overnight-title-2"].exists)
    }

    func testChristmasDeclineAndWithdrawRetainBothTerms() {
        for withdraw in [false, true] {
            let family = UUID()
            let app = launch("december-christmas", family: family)
            christmasPickup(app)
            stageChristmasDate(26, in: app)
            reviewChristmas(app, nightCount: 1)
            app.buttons["combined-handoff-send"].tap()
            XCTAssertTrue(app.staticTexts["handoff-sent-confirmation"].waitForExistence(timeout: 6))
            app.terminate()
            let resolver = launch("december-christmas", family: family, asAlexis: !withdraw)
            receipt(resolver)
            assertChristmasTerms(resolver, nightCount: 1)
            if withdraw {
                resolver.buttons["schedule-request-withdraw"].tap()
                resolver.alerts.buttons["Withdraw request"].tap()
                XCTAssertTrue(resolver.staticTexts["request-withdrawn-confirmation"].waitForExistence(timeout: 6))
            } else {
                resolver.buttons["schedule-request-decline"].tap()
                XCTAssertTrue(resolver.staticTexts.matching(NSPredicate(format: "label CONTAINS[c] 'declined'")).firstMatch.waitForExistence(timeout: 6))
            }
            resolver.terminate()
            let returning = launch("december-christmas", family: family)
            tapDay("2026-12-25", in: returning)
            let original = returning.weekHandoffLabelsRestoringDay(on: "2026-12-25")
            XCTAssertEqual(original.count, 1)
            XCTAssertTrue((original.first ?? "").contains("Alexis picks up") && (original.first ?? "").contains("All children"))
            XCTAssertTrue(buttons("calendar-day-adjust-", in: returning).firstMatch.label.contains("With Alexis"))
            returning.terminate()
        }
    }

    #if compiler(>=6.4)
    func testVoiceOverSpeaksCombinedNightAndProposedPickup() throws {
        guard #available(iOS 27, *) else { throw XCTSkip("VoiceOver automation requires iOS 27.") }
        let service = XCUIDevice.shared.voiceOverService
        let wasEnabled = service.isEnabled
        addTeardownBlock { @MainActor in
            if wasEnabled && !service.isEnabled { try service.enable() }
            if !wasEnabled && service.isEnabled { try service.disable() }
        }
        if wasEnabled { try service.disable() }
        let family = UUID()
        let app = launch("december-christmas", family: family)
        christmasPickup(app)
        stageChristmasDate(26, in: app)
        reviewChristmas(app, nightCount: 1)

        func readReview(in app: XCUIApplication, through action: String) throws -> [String] {
            try service.enable()
            let heading = app.descendants(matching: .any).matching(identifier: "combined-handoff-heading").firstMatch
            heading.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.5)).tap()
            var spoken = [(try? service.currentSpeech().utterance.lowercased()) ?? ""]
            for _ in 0..<30 {
                let next = try service.moveForward().utterance.lowercased()
                if next == spoken.last { break }
                spoken.append(next)
                if next.contains(action) { break }
            }
            let report = spoken.joined(separator: "\n")
            XCTAssertTrue(spoken.contains { $0.contains("current") && $0.contains("alexis") }, report)
            XCTAssertTrue(spoken.contains { $0.contains("if accepted") && $0.contains("patrick") }, report)
            XCTAssertTrue(spoken.contains { $0.contains("if accepted") && ($0.contains("26") || $0.contains("sixth")) }, report)
            XCTAssertTrue(spoken.contains { $0.contains(action) }, report)
            let speech = XCTAttachment(string: report)
            speech.name = "Combined review VoiceOver " + action
            speech.lifetime = .keepAlways
            add(speech)
            try service.disable()
            return spoken
        }

        _ = try readReview(in: app, through: "send request to alexis")
        app.buttons["combined-handoff-send"].tap()
        XCTAssertTrue(app.staticTexts["handoff-sent-confirmation"].waitForExistence(timeout: 6))
        app.terminate()
        let recipient = launch("december-christmas", family: family, asAlexis: true)
        receipt(recipient)
        let spoken = try readReview(in: recipient, through: "decline request")
        XCTAssertTrue(spoken.contains { $0.contains("accept request") }, spoken.joined(separator: "\n"))
    }
    #endif

    func testChristmasCombinedCounterReturnsBothNightsToOriginalSender() {
        let family = UUID()
        let sender = launch("december-christmas", family: family)
        christmasPickup(sender)
        stageChristmasDate(26, in: sender)
        reviewChristmas(sender, nightCount: 1)
        sender.buttons["combined-handoff-send"].tap()
        XCTAssertTrue(sender.staticTexts["handoff-sent-confirmation"].waitForExistence(timeout: 6))
        sender.terminate()

        let recipient = launch("december-christmas", family: family, asAlexis: true)
        receipt(recipient)
        recipient.buttons["combined-request-actions"].tap()
        recipient.buttons["Counterproposal"].tap()
        XCTAssertTrue(recipient.buttons["handoff-field-date"].waitForExistence(timeout: 5))
        stageChristmasDate(27, in: recipient)
        XCTAssertTrue(rowText(recipient.buttons["handoff-field-date"]).contains("Dec 27"))
        XCTAssertTrue(reviewValue("handoff-overnight-warning", recipient).contains("2 nights would change"))
        recipient.buttons["handoff-change-nights"].tap()
        XCTAssertTrue(recipient.buttons["combined-handoff-send"].waitForExistence(timeout: 8), recipient.debugDescription)
        XCTAssertEqual(reviewValue("combined-overnight-title-0", recipient), "2 nights", recipient.debugDescription)
        assertChristmasTerms(recipient, nightCount: 2)
        let send = recipient.buttons["combined-handoff-send"]
        XCTAssertEqual(send.label, "Send request to Patrick")
        send.tap()
        XCTAssertTrue(recipient.staticTexts["handoff-sent-confirmation"].waitForExistence(timeout: 6))
        recipient.terminate()

        let reviewer = launch("december-christmas", family: family)
        receipt(reviewer)
        assertChristmasTerms(reviewer, nightCount: 2)
        XCTAssertTrue(reviewer.buttons["schedule-request-approve"].isEnabled)
        reviewer.buttons["schedule-request-approve"].tap()
        XCTAssertTrue(reviewer.staticTexts["handoff-accepted-confirmation"].waitForExistence(timeout: 6))
        verifyAcceptedChristmasCalendar(reviewer, nightCount: 2)
    }

    func testEarlierDropoffFromAlexisWithOneChildAndAllChildren() {
        let app = launch("december-christmas-dropoff", asAlexis: true, appearance: "Light")
        christmasPickup(app, deselect: ["Elijah", "Jordon", "Julio"])
        checkHandoffTitle("Patrick drops off with Alexis", in: app)
        stageChristmasDate(24, in: app)
        let review = app.buttons["handoff-change-nights"]
        XCTAssertEqual(review.label, "Review Thursday night")
        XCTAssertTrue(review.isEnabled)
        XCTAssertFalse(app.buttons["handoff-send"].exists)
        XCTAssertTrue(reviewValue("handoff-overnight-warning", app).contains("Everett would stay with Alexis instead of Patrick."))
        review.tap()
        XCTAssertEqual(reviewValue("combined-handoff-heading", app), "Drop-off and overnight")
        XCTAssertEqual(reviewValue("combined-handoff-children", app), "Everett")
        XCTAssertEqual(reviewValue("combined-overnight-title-0", app), "Thursday night")
        XCTAssertEqual(app.buttons["combined-handoff-send"].label, "Send request to Patrick")
        app.buttons["swap-selection-back"].tap()
        app.buttons["handoff-children"].tap()
        app.buttons["handoff-select-all"].tap()
        app.buttons["handoff-field-done"].tap()
        XCTAssertEqual(review.label, "Review Thursday night")
        XCTAssertTrue(reviewValue("handoff-overnight-warning", app).contains("All 4 children would stay with Alexis instead of Patrick."))
        review.tap()
        let selected = reviewValue("combined-handoff-children", app)
        XCTAssertTrue(selected.contains("All 4") || ["Everett", "Elijah", "Jordon", "Julio"].allSatisfy(selected.contains), selected)
        XCTAssertEqual(reviewValue("combined-overnight-title-0", app), "Thursday night")
        XCTAssertFalse(app.descendants(matching: .any).matching(identifier: "combined-overnight-title-1").firstMatch.exists)
    }

    func testStayChooserAndDropoffBack() {
        let app = launch()
        open(app, stay: true)
        XCTAssertEqual(buttons("handoff-choice-", in: app).count, 2)
        XCTAssertTrue(app.buttons["handoff-choice-0"].label.contains("picks up"))
        XCTAssertTrue(app.buttons["handoff-choice-1"].label.contains("drops off"))
        screenshot("01-chooser", app)
        app.buttons["handoff-choice-1"].tap()
        XCTAssertTrue(app.staticTexts["Change drop-off"].exists)
        checkHandoffTitle("Patrick drops off with Alexis", in: app)
        app.buttons["handoff-children"].tap()
        child("Julio", in: app).tap()
        app.buttons["handoff-field-cancel"].tap()
        XCTAssertTrue(rowText(app.buttons["handoff-children"]).contains("All 4 children"))
        app.buttons["handoff-children"].tap()
        for name in ["Elijah", "Jordon", "Julio"] { child(name, in: app).tap() }
        app.buttons["handoff-field-done"].tap()
        app.buttons["swap-selection-back"].tap()
        XCTAssertTrue(app.buttons["handoff-choice-0"].exists)
        app.buttons["handoff-choice-1"].tap()
        let children = app.buttons["handoff-children"]
        XCTAssertTrue(rowText(children).contains("Everett"))
        children.tap()
        child("Elijah", in: app).tap()
        app.buttons["handoff-field-done"].tap()
        XCTAssertTrue(rowText(children).contains("Elijah"))
        app.buttons["swap-selection-back"].tap()
        app.buttons["swap-selection-back"].tap()
        XCTAssertTrue(app.buttons["calendar-stay-adjust"].exists)
    }

    func testSplitDateAndConflictOnSharedPickup() {
        let app = launch("split-date")
        open(app)
        selectPair(app)
        app.buttons["handoff-field-date"].tap()
        app.buttons["handoff-date-2026-11-28"].tap()
        screenshot("03-split-date", app)
        app.buttons["handoff-field-done"].tap()
        // Elijah has a separate Saturday transfer. Reuse the staged Saturday date for Everett.
        XCTAssertFalse(app.buttons["handoff-send"].isEnabled)
        XCTAssertFalse(app.buttons["handoff-change-nights"].exists)
        app.buttons["handoff-children"].tap()
        child("Elijah", in: app).tap()
        app.buttons["handoff-field-done"].tap()
        XCTAssertTrue(reviewValue("handoff-overnight-warning", app).contains("Everett would stay with Alexis instead of Patrick."))
        XCTAssertEqual(app.buttons["handoff-change-nights"].label, "Review Friday night")
        XCTAssertFalse(app.buttons["handoff-send"].exists)
        screenshot("04-overnight-conflict", app)
        app.buttons["handoff-change-nights"].tap()
        XCTAssertEqual(reviewValue("combined-handoff-children", app), "Everett")
        XCTAssertEqual(reviewValue("combined-overnight-title-0", app), "Friday night")
    }

    func testSplitGroupsOppositeDirectionsAndNoHandoff() {
        let split = launch("split")
        open(split)
        let choices = buttons("handoff-choice-", in: split).allElementsBoundByIndex
        XCTAssertEqual(choices.count, 2)
        XCTAssertTrue(choices.allSatisfy { $0.label.contains("Patrick picks up from Alexis") })
        choices[0].tap()
        split.buttons["handoff-children"].tap()
        XCTAssertEqual(buttons("handoff-child-", in: split).count, 2)
        XCTAssertTrue(split.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "3:00")).firstMatch.exists)
        split.terminate()

        let opposite = launch("opposite")
        tapDay("2026-11-27", in: opposite)
        let cards = buttons("calendar-day-adjust-", in: opposite)
        XCTAssertEqual(cards.count, 2)
        for (caregiver, other, firstChild) in [("Patrick", "Alexis", "Everett"), ("Alexis", "Patrick", "Jordon")] {
            let card = cards.matching(NSPredicate(format: "label CONTAINS %@", caregiver)).firstMatch
            for _ in 0..<4 where !card.isHittable { opposite.swipeUp() }
            card.tap()
            opposite.buttons["Pickup/drop-off"].tap()
            checkHandoffTitle("\(caregiver) picks up from \(other)", in: opposite)
            XCTAssertTrue(rowText(opposite.buttons["handoff-children"]).contains(firstChild))
            XCTAssertTrue(rowText(opposite.buttons["handoff-field-time"]).contains("9:00"))
            XCTAssertTrue(rowText(opposite.buttons["handoff-field-location"]).contains("Library"))
            opposite.buttons["swap-selection-back"].tap()
            XCTAssertTrue(opposite.staticTexts["calendar-day-title"].waitForExistence(timeout: 5))
        }
        opposite.terminate()

        let app = launch()
        open(app, date: "2026-11-28")
        XCTAssertTrue(app.staticTexts["No pickup or drop-off on Sat, Nov 28."].exists)
        let next = app.buttons["handoff-next-0"]
        XCTAssertTrue(next.exists)
        next.tap()
        XCTAssertTrue(app.staticTexts["Change drop-off"].waitForExistence(timeout: 5))
        app.buttons["swap-selection-back"].tap()
        XCTAssertTrue(next.exists)
    }

    func testIndependentPickupMovesBetweenDaysAfterAcceptance() {
        let family = UUID()
        let app = launch("errand", family: family)
        open(app, date: "2026-11-28")
        app.buttons["handoff-field-date"].tap()
        app.buttons["handoff-date-2026-11-30"].tap()
        app.buttons["handoff-field-done"].tap()
        XCTAssertTrue(app.buttons["handoff-send"].isEnabled)
        app.buttons["handoff-send"].tap()
        XCTAssertTrue(app.staticTexts["handoff-sent-confirmation"].waitForExistence(timeout: 5))
        app.terminate()
        let reviewer = launch("errand", family: family, asAlexis: true)
        receipt(reviewer)
        reviewer.buttons["schedule-request-approve"].tap()
        XCTAssertTrue(reviewer.staticTexts["handoff-accepted-confirmation"].waitForExistence(timeout: 5))
        reviewer.terminate()
        let calendar = launch("errand", family: family)
        tapDay("2026-11-28", in: calendar)
        let original = calendar.weekHandoffLabelsRestoringDay(on: "2026-11-28")
        XCTAssertFalse(original.contains { $0.contains("South Library") && $0.contains("Everett") })
        calendar.buttons["calendar-day-close"].tap()
        tapDay("2026-11-30", in: calendar)
        let moved = calendar.weekHandoffLabelsRestoringDay(on: "2026-11-30")
        XCTAssertEqual(moved.filter { $0.contains("South Library") && $0.contains("Everett") }.count, 1)
    }

    func testOriginFilterPreselectsOneParticipantOnSharedHandoff() {
        let app = launch()
        app.buttons["calendar-child-picker"].tap()
        app.buttons["Everett"].tap()
        open(app)
        let children = app.buttons["handoff-children"]
        XCTAssertTrue(children.exists)
        XCTAssertTrue(children.label.contains("Everett") || (children.value as? String)?.contains("Everett") == true)
        children.tap()
        let participants = buttons("handoff-child-", in: app)
        XCTAssertEqual(participants.count, 4)
        XCTAssertEqual(participants.allElementsBoundByIndex.filter(\.isSelected).map(\.label), ["Everett"])
    }

    func testFieldDismissRestoresDraftAndCompactSheetHeight() {
        let app = launch()
        open(app)
        let field = app.buttons["handoff-field-location"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        let nav = app.navigationBars["Adjust schedule"]
        let top = nav.frame.minY
        let original = field.value as? String
        field.tap()
        app.buttons["School entrance"].tap()
        let header = app.navigationBars["Pickup location"]
        XCTAssertGreaterThan(header.frame.minY, top)
        app.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: app.frame.midX, dy: header.frame.minY - 24)).tap()
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        XCTAssertEqual(field.value as? String, original)
        XCTAssertFalse(app.buttons["handoff-send"].isEnabled)
        XCTAssertEqual(nav.frame.minY, top, accuracy: 2)
        app.buttons["swap-selection-back"].tap()
        XCTAssertTrue(app.staticTexts["calendar-day-title"].waitForExistence(timeout: 5))
    }

    func testCounterKeepsOccurrenceAndReturnsDecisionToOriginalSender() {
        let family = UUID()
        let app = launch(family: family)
        open(app)
        school(app)
        app.buttons["handoff-send"].tap()
        XCTAssertTrue(app.staticTexts["handoff-sent-confirmation"].waitForExistence(timeout: 5))
        app.terminate()
        let reviewer = launch(family: family, asAlexis: true)
        receipt(reviewer)
        reviewer.buttons["Counterproposal"].tap()
        XCTAssertTrue(reviewer.buttons["handoff-field-location"].waitForExistence(timeout: 5))
        XCTAssertTrue((reviewer.buttons["handoff-field-location"].value as? String)?.contains("School entrance") == true)
        reviewer.buttons["handoff-field-time"].tap()
        reviewer.pickerWheels.firstMatch.adjust(toPickerWheelValue: "11")
        reviewer.buttons["handoff-field-done"].tap()
        XCTAssertEqual(reviewer.buttons["handoff-send"].label, "Send request to Patrick")
        reviewer.buttons["handoff-send"].tap()
        XCTAssertTrue(reviewer.staticTexts["handoff-sent-confirmation"].waitForExistence(timeout: 5))
        reviewer.terminate()
        let sender = launch(family: family)
        receipt(sender)
        XCTAssertTrue(sender.staticTexts["Proposed pickup"].exists)
        sender.buttons["schedule-request-approve"].tap()
        XCTAssertTrue(sender.staticTexts["handoff-accepted-confirmation"].waitForExistence(timeout: 6))
        tapDay("2026-11-27", in: sender)
        let changed = sender.weekHandoffLabelsRestoringDay(on: "2026-11-27").first ?? ""
        XCTAssertTrue(changed.contains("11:00"))
        XCTAssertTrue(changed.contains("School entrance"))
        XCTAssertTrue(changed.contains("All children"))
    }

    func testDeclineAndWithdrawRetainAgreedHandoff() {
        for withdraw in [false, true] {
            let family = UUID()
            let sender = launch(family: family)
            open(sender)
            school(sender)
            sender.buttons["handoff-send"].tap()
            XCTAssertTrue(sender.staticTexts["handoff-sent-confirmation"].waitForExistence(timeout: 5))
            sender.terminate()
            let reviewer = launch(family: family, asAlexis: !withdraw)
            receipt(reviewer)
            if withdraw {
                reviewer.buttons["schedule-request-withdraw"].tap()
                reviewer.alerts.buttons["Withdraw request"].tap()
            } else { reviewer.buttons["schedule-request-decline"].tap() }
            let expected = withdraw ? reviewer.staticTexts["request-withdrawn-confirmation"] : reviewer.staticTexts["schedule-request-status"]
            XCTAssertTrue(expected.waitForExistence(timeout: 5))
            if !withdraw {
                let declined = NSPredicate(format: "label CONTAINS[c] 'declined'")
                expectation(for: declined, evaluatedWith: expected)
                waitForExpectations(timeout: 8)
            }
            reviewer.terminate()
            let returning = launch(family: family)
            tapDay("2026-11-27", in: returning)
            let rows = returning.weekHandoffLabelsRestoringDay(on: "2026-11-27")
            XCTAssertEqual(rows.count, 1)
            XCTAssertTrue((rows.first ?? "").contains("Alexis’s home"))
            returning.terminate()
        }
    }
}

#if THEIRWEEK_POSTGREST_INTEGRATION
extension ScheduledHandoffFlowTests {
    private func launchChristmasAccount() -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment = ["TW_WIRE_REVIEW": "1", "TW_TEST_SKIP_SETUP": "1",
            "TW_TEST_RUN": UUID().uuidString, "TW_TEST_CALENDAR_NOVEMBER": "1",
            "TW_TEST_CALENDAR_NOW": "2026-11-28T16:00:00Z"]
        app.launchCalendar()
        XCTAssertTrue(app.buttons["calendar-child-picker"].waitForExistence(timeout: 15))
        return app
    }

    func testAuthenticatedChristmasSenderSubmitsOneCombinedRequest() {
        let app = launchChristmasAccount()
        christmasPickup(app)
        stageChristmasDate(26, in: app)
        reviewChristmas(app, nightCount: 1)
        app.buttons["combined-handoff-send"].tap()
        XCTAssertTrue(app.staticTexts["handoff-sent-confirmation"].waitForExistence(timeout: 10), app.debugDescription)
        receipt(app)
        assertChristmasTerms(app, nightCount: 1)
        XCTAssertTrue(app.buttons["schedule-request-withdraw"].exists)
    }

    func testAuthenticatedChristmasRecipientApprovesBothChanges() {
        let app = launchChristmasAccount()
        tapDay("2026-12-25", in: app)
        let agreed = app.weekHandoffLabelsRestoringDay(on: "2026-12-25")
        XCTAssertEqual(agreed.count, 1)
        XCTAssertTrue((agreed.first ?? "").contains("All children"))
        XCTAssertTrue(buttons("calendar-day-adjust-", in: app).firstMatch.label.contains("With Alexis"))
        app.buttons["calendar-day-close"].tap()
        receipt(app)
        assertChristmasTerms(app, nightCount: 1)
        app.buttons["schedule-request-approve"].tap()
        XCTAssertTrue(app.staticTexts["handoff-accepted-confirmation"].waitForExistence(timeout: 10), app.debugDescription)
    }

    func testAuthenticatedChristmasSenderReopensApprovedCalendar() {
        let app = launchChristmasAccount()
        app.openHomeTab()
        XCTAssertTrue(app.staticTexts["No open requests"].waitForExistence(timeout: 5))
        verifyAcceptedChristmasCalendar(app, nightCount: 1)
    }
}
#endif
