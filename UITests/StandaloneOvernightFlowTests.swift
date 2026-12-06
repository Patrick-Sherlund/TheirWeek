import XCTest

@MainActor
final class StandaloneOvernightFlowTests: XCTestCase {
    private func launch(family: UUID = UUID(), asAlexis: Bool = false, wire: Bool = false,
                        appearance: String = "Dark", size: UIContentSizeCategory = .large) -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment = ["TW_TEST_RUN": family.uuidString, "TW_TEST_SKIP_SETUP": "1",
                                 "TW_TEST_CALENDAR_NOW": "2027-01-20T16:00:00Z"]
        if wire {
            app.launchEnvironment["TW_WIRE_REVIEW"] = "1"
        } else {
            app.launchEnvironment["TW_TEST_JOINED_FAMILY"] = "1"
            app.launchEnvironment["TW_TEST_SIBLING_STAY"] = "handoffs"
            app.launchEnvironment["TW_TEST_HANDOFF_CASE"] = "december-christmas"
            app.launchEnvironment["TW_TEST_CALENDAR_NOVEMBER"] = "1"
            app.launchEnvironment["TW_TEST_SWAP_RECIPIENT"] = asAlexis ? "1" : "0"
        }
        app.launchArguments = ["-UIPreferredContentSizeCategoryName", size.rawValue, "-AppleInterfaceStyle", appearance]
        for suffix: UInt8 in [1, 3] {
            var bytes = family.uuid
            bytes.15 ^= suffix
            let key = "-appearance." + UUID(uuid: bytes).uuidString.lowercased()
            app.launchArguments += [key + ".mode", appearance, key + ".dark", "blue"]
        }
        if wire, let id = ProcessInfo.processInfo.environment["TW_WIRE_ACCOUNT_ID"] {
            app.launchArguments += ["-appearance." + id + ".mode", appearance, "-appearance." + id + ".dark", "blue"]
        }
        app.launchCalendar()
        XCTAssertTrue(app.buttons["calendar-child-picker"].waitForExistence(timeout: 15))
        return app
    }

    private func buttons(_ prefix: String, in app: XCUIApplication) -> XCUIElementQuery {
        app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", prefix))
    }

    private func tap(_ element: XCUIElement, in app: XCUIApplication) {
        XCTAssertTrue(element.waitForExistence(timeout: 6), element.description)
        for _ in 0..<5 where !element.isHittable { app.swipeUp() }
        element.tap()
    }

    private func openDay(_ key: String, in app: XCUIApplication) {
        if !app.tabBars.buttons["Calendar"].isSelected { app.tabBars.buttons["Calendar"].tap() }
        if app.buttons["calendar-mode-week"].isSelected { app.buttons["calendar-mode-month"].tap() }
        for _ in 0..<2 where !app.buttons["calendar-day-" + key].exists { app.buttons["Next month"].tap() }
        tap(app.buttons["calendar-day-" + key], in: app)
        XCTAssertTrue(app.staticTexts["calendar-day-title"].waitForExistence(timeout: 5))
    }

    private func openComposer(_ app: XCUIApplication, day: String = "2027-01-22", stay: Bool = false) {
        openDay(day, in: app)
        if stay {
            app.openWeeklyHandoffFromDay(on: "2027-01-22")
            tap(app.buttons["calendar-stay-adjust"], in: app)
        } else {
            tap(buttons("calendar-day-adjust-", in: app).firstMatch, in: app)
        }
        if !app.buttons["Change nights"].exists && app.buttons["swap-request-type"].exists {
            tap(app.buttons["swap-request-type"], in: app)
        }
        tap(app.buttons["Change nights"], in: app)
        XCTAssertTrue(app.buttons["overnight-children"].waitForExistence(timeout: 5))
    }

    private func selectEverettAndJulio(_ app: XCUIApplication) {
        tap(app.buttons["overnight-children"], in: app)
        for name in ["Elijah", "Jordon"] {
            let row = buttons("event-child-", in: app).matching(NSPredicate(format: "label == %@", name)).firstMatch
            XCTAssertTrue(row.isSelected, name)
            row.tap()
        }
        app.buttons["Done"].tap()
        XCTAssertEqual(app.buttons["overnight-children"].value as? String, "Everett and Julio")
    }

    private func capture(_ name: String, _ app: XCUIApplication) {
        let attachment = XCTAttachment(data: app.screenshot().pngRepresentation, uniformTypeIdentifier: "public.png")
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func checkTerms(in app: XCUIApplication) {
        XCTAssertTrue(app.staticTexts["1 night"].waitForExistence(timeout: 6))
        XCTAssertEqual(app.staticTexts["schedule-request-children"].label, "Everett and Julio")
        for part in ["Alexis picks up", "Sat, Jan 23", "Fri, Jan 22", "9:00"] {
            let value = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", part)).firstMatch
            XCTAssertTrue(value.exists, "Missing \(part) in review")
        }
    }

    private func sendFirstNight(_ app: XCUIApplication) {
        openComposer(app)
        selectEverettAndJulio(app)
        XCTAssertEqual(app.buttons["overnight-review"].label, "Review 1 night")
        XCTAssertTrue(app.buttons["overnight-review"].isEnabled)
        let preview = app.descendants(matching: .any)["overnight-handoff-preview"].firstMatch
        XCTAssertTrue(preview.label.contains("Alexis would pick up Sat, Jan 23") && preview.label.contains("9:00"), preview.label)
        capture("01-composer", app)
        tap(app.buttons["overnight-nights"], in: app)
        let today = app.buttons["overnight-night-2027-01-20"]
        XCTAssertTrue(today.label.contains("Today") && today.label.contains("Patrick"), today.label)
        XCTAssertTrue(app.buttons["overnight-night-2027-01-22"].isSelected)
        for day in [23, 24, 27, 28] {
            let cell = app.buttons["overnight-night-2027-01-\(day)"]
            XCTAssertTrue(cell.label.contains("Alexis"), cell.label)
            XCTAssertEqual(cell.value as? String, "Available")
        }
        capture("02-night-picker", app)
        tap(app.buttons["overnight-night-2027-01-21"], in: app)
        let explanation = app.staticTexts["swap-month-inspection-reason"]
        XCTAssertTrue(explanation.waitForExistence(timeout: 3))
        XCTAssertTrue(explanation.label.contains("Patrick"), explanation.label)
        capture("03-blocked-night", app)
        XCTAssertEqual(app.staticTexts["overnight-selected-count"].label, "1 night selected")
        app.buttons["overnight-nights-done"].tap()
        tap(app.buttons["overnight-review"], in: app)
        checkTerms(in: app)
        capture("04-sender-review", app)
        app.buttons["swap-selection-back"].tap()
        XCTAssertEqual(app.buttons["overnight-nights"].value as? String, "Fri, Jan 22")
        XCTAssertEqual(app.buttons["overnight-children"].value as? String, "Everett and Julio")
        tap(app.buttons["overnight-review"], in: app)
        tap(app.buttons["overnight-send"], in: app)
        app.openHomeTab()
        let pending = buttons("home-request-", in: app)
        XCTAssertTrue(pending.firstMatch.waitForExistence(timeout: 12))
        XCTAssertEqual(pending.count, 1)
        tap(pending.firstMatch, in: app)
        checkTerms(in: app)
        XCTAssertTrue(app.buttons["schedule-request-withdraw"].exists)
        capture("05-sender-pending", app)
    }

    private func acceptFirstNight(_ app: XCUIApplication) {
        openDay("2027-01-22", in: app)
        let agreed = app.weekHandoffLabelsRestoringDay(on: "2027-01-22")
        XCTAssertEqual(agreed.count, 1)
        let transfer = agreed.first ?? ""
        XCTAssertTrue(transfer.contains("Alexis picks up") && transfer.contains("All children"), transfer)
        app.buttons["calendar-day-close"].tap()
        app.openHomeTab()
        tap(buttons("home-request-", in: app).firstMatch, in: app)
        checkTerms(in: app)
        capture("06-recipient-review", app)
        tap(app.buttons["schedule-request-approve"], in: app)
        XCTAssertTrue(app.staticTexts["overnight-accepted-confirmation"].waitForExistence(timeout: 12))
    }

    private func checkAccepted(_ app: XCUIApplication) {
        openDay("2027-01-22", in: app)
        let stays = app.descendants(matching: .any).matching(identifier: "calendar-stay-child").allElementsBoundByIndex
        let rows = stays.map { $0.label + " " + ($0.value as? String ?? "") } + app.weekHandoffLabelsRestoringDay(on: "2027-01-22")
        XCTAssertTrue(rows.contains { $0.contains("Alexis picks up") && $0.contains("Elijah") && $0.contains("Jordon") }, rows.description)
        XCTAssertTrue(rows.contains { $0.contains("Patrick") && $0.contains("Everett") && $0.contains("Julio") }, rows.description)
        capture("07-accepted-friday", app)
        app.buttons["calendar-day-close"].tap()
        openDay("2027-01-23", in: app)
        let moved = app.weekHandoffLabelsRestoringDay(on: "2027-01-23")
        XCTAssertTrue(moved.contains { $0.contains("Alexis picks up") && $0.contains("9:00") && $0.contains("Everett") && $0.contains("Julio") }, moved.description)
    }

    func testJanuaryRequestRoundTripsWithBothParentsAfterRestart() {
        let family = UUID()
        let sender = launch(family: family)
        sendFirstNight(sender)
        sender.terminate()
        let recipient = launch(family: family, asAlexis: true)
        acceptFirstNight(recipient)
        recipient.terminate()
        checkAccepted(launch(family: family))
    }

    func testStayEntryGivingRecipientNightsStagesDatesAndOverflow() {
        let app = launch(asAlexis: true, appearance: "Light")
        openComposer(app, day: "2027-01-23", stay: true)
        let recipient = app.buttons["overnight-caregiver"]
        XCTAssertTrue(recipient.label.contains("Patrick"), recipient.label)
        let review = app.buttons["overnight-review"]
        XCTAssertEqual(review.label, "Review 1 night")
        tap(app.buttons["overnight-nights"], in: app)
        let originallySelected = buttons("overnight-night-", in: app).allElementsBoundByIndex.first(where: \.isSelected)
        XCTAssertNotNil(originallySelected)
        originallySelected?.tap()
        XCTAssertEqual(app.staticTexts["overnight-selected-count"].label, "0 nights selected")
        app.buttons["overnight-nights-cancel"].tap()
        XCTAssertEqual(review.label, "Review 1 night")
        tap(app.buttons["overnight-nights"], in: app)
        for day in [22, 23, 24, 27, 28] {
            let cell = app.buttons["overnight-night-2027-01-\(day)"]
            if !cell.isSelected { tap(cell, in: app) }
        }
        app.scrollViews["overnight-month-content"].buttons["Next month"].tap()
        let next = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'overnight-night-2027-02-' AND value == 'Available'")).firstMatch
        tap(next, in: app)
        let more = app.buttons["swap-selected-more"]
        tap(more, in: app)
        let first = buttons("swap-selected-night-", in: app).firstMatch
        XCTAssertTrue(first.isSelected)
        first.tap()
        XCTAssertFalse(first.isSelected)
        first.tap()
        app.buttons["swap-selected-done"].tap()
        XCTAssertEqual(app.staticTexts["overnight-month-title"].label, "February 2027")
        app.buttons["overnight-nights-done"].tap()
        XCTAssertEqual(review.label, "Review 6 nights")
        review.tap()
        XCTAssertEqual(app.buttons["overnight-send"].label, "Send request to Patrick")
        XCTAssertTrue(app.buttons["overnight-send"].isHittable)
    }

    func testBlockingRequestCanBeInspectedAndWithdrawnFromThePicker() {
        let family = UUID()
        let app = launch(family: family)
        openComposer(app)
        selectEverettAndJulio(app)
        tap(app.buttons["overnight-review"], in: app)
        tap(app.buttons["overnight-send"], in: app)
        XCTAssertTrue(app.staticTexts["overnight-sent-confirmation"].waitForExistence(timeout: 8))

        openComposer(app, day: "2027-01-27")
        selectEverettAndJulio(app)
        tap(app.buttons["overnight-nights"], in: app)
        let reserved = app.buttons["overnight-night-2027-01-22"]
        XCTAssertTrue((reserved.value as? String)?.contains("pending") == true, reserved.description)
        tap(reserved, in: app)
        let link = buttons("swap-inspected-request-", in: app).firstMatch
        XCTAssertTrue(link.waitForExistence(timeout: 3))
        link.tap()
        XCTAssertTrue(app.buttons["schedule-request-withdraw"].waitForExistence(timeout: 5))
        app.buttons["schedule-request-back"].tap()
        XCTAssertTrue(app.buttons["overnight-night-2027-01-27"].isSelected)
        tap(reserved, in: app)
        link.tap()
        tap(app.buttons["schedule-request-withdraw"], in: app)
        app.alerts.buttons["Withdraw request"].tap()
        XCTAssertTrue(reserved.waitForExistence(timeout: 5))
        XCTAssertEqual(reserved.value as? String, "Available")
        reserved.tap()
        XCTAssertEqual(app.staticTexts["overnight-selected-count"].label, "2 nights selected")
        app.buttons["overnight-nights-cancel"].tap()
        XCTAssertEqual(app.buttons["overnight-review"].label, "Review 1 night")
    }

    func testLargerTypeNoHandoffDayAndDraftRecovery() {
        let app = launch(appearance: "Light", size: .accessibilityExtraExtraLarge)
        openComposer(app, day: "2027-01-23")
        let chooser = app.buttons["overnight-children"]
        tap(chooser, in: app)
        let unchecked = buttons("event-child-", in: app).firstMatch
        unchecked.tap()
        app.buttons["Cancel"].tap()
        XCTAssertTrue((chooser.value as? String)?.contains("4 children") == true)
        tap(app.buttons["overnight-nights"], in: app)
        let selected = app.buttons["overnight-night-2027-01-23"]
        tap(selected, in: app)
        app.buttons["overnight-nights-done"].tap()
        let review = app.buttons["overnight-review"]
        XCTAssertEqual(review.label, "Review nights")
        XCTAssertFalse(review.isEnabled)
    }

    #if compiler(>=6.4)
    func testVoiceOverIdentifiesSelectedAvailableAndBlockedNights() throws {
        guard #available(iOS 27, *) else { throw XCTSkip("VoiceOver automation needs iOS 27.") }
        let service = XCUIDevice.shared.voiceOverService
        let wasEnabled = service.isEnabled
        addTeardownBlock { @MainActor in
            if wasEnabled && !service.isEnabled { try service.enable() }
            if !wasEnabled && service.isEnabled { try service.disable() }
        }
        if wasEnabled { try service.disable() }
        let app = launch()
        openComposer(app)
        tap(app.buttons["overnight-nights"], in: app)
        try service.enable()
        let selected = app.buttons["overnight-night-2027-01-22"]
        selected.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.75)).tap()
        let speech = try service.currentSpeech().utterance.lowercased()
        XCTAssertTrue(speech.contains("alexis") && speech.contains("selected"), speech)
        let available = try service.moveForward().utterance.lowercased()
        XCTAssertTrue(available.contains("alexis") && available.contains("available"), available)
        let blocked = app.buttons["overnight-night-2027-01-21"]
        blocked.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.75)).tap()
        let unavailable = try service.currentSpeech().utterance.lowercased()
        XCTAssertTrue(unavailable.contains("patrick") && unavailable.contains("unavailable"), unavailable)
    }
    #endif

    #if THEIRWEEK_POSTGREST_INTEGRATION
    func testWirePatrickSendsJanuaryOvernight() { sendFirstNight(launch(wire: true)) }
    func testWireAlexisAcceptsJanuaryOvernight() { acceptFirstNight(launch(wire: true)) }
    func testWirePatrickReopensJanuaryResult() { checkAccepted(launch(wire: true)) }
    #endif
}

extension StandaloneOvernightFlowTests {
    func testCounterproposalReturnsAllRevisedTermsToTheOriginalSender() {
        let family = UUID()
        var app = launch(family: family)
        openComposer(app)
        selectEverettAndJulio(app)
        tap(app.buttons["overnight-review"], in: app)
        tap(app.buttons["overnight-send"], in: app)
        app.openHomeTab()
        let first = buttons("home-request-", in: app).firstMatch
        XCTAssertTrue(first.waitForExistence(timeout: 8))
        let originalID = first.identifier
        app.terminate()

        app = launch(family: family, asAlexis: true)
        app.openHomeTab()
        tap(app.buttons[originalID], in: app)
        tap(app.buttons["combined-request-actions"], in: app)
        tap(app.buttons["Counterproposal"], in: app)
        XCTAssertEqual(app.buttons["overnight-children"].value as? String, "Everett and Julio")
        tap(app.buttons["overnight-nights"], in: app)
        tap(app.buttons["overnight-night-2027-01-23"], in: app)
        tap(app.buttons["overnight-nights-done"], in: app)
        XCTAssertEqual(app.buttons["overnight-review"].label, "Review 2 nights")
        tap(app.buttons["overnight-review"], in: app)
        XCTAssertEqual(app.buttons["overnight-send"].label, "Send request to Patrick")
        tap(app.buttons["overnight-send"], in: app)
        XCTAssertTrue(app.staticTexts["overnight-sent-confirmation"].waitForExistence(timeout: 8))
        app.terminate()

        app = launch(family: family)
        app.openHomeTab()
        XCTAssertEqual(buttons("home-request-", in: app).count, 1)
        tap(app.buttons[originalID], in: app)
        XCTAssertTrue(app.staticTexts["2 nights"].exists)
        XCTAssertEqual(app.staticTexts["schedule-request-children"].label, "Everett and Julio")
        tap(app.buttons["schedule-request-decline"], in: app)
        XCTAssertTrue(app.staticTexts["Declined"].waitForExistence(timeout: 5))
        tap(app.buttons["schedule-request-close"], in: app)
        openDay("2027-01-22", in: app)
        let stay = app.descendants(matching: .any).matching(identifier: "calendar-stay-child").firstMatch
        XCTAssertTrue(stay.label.contains("Alexis"), stay.label)
    }

    func testChangingCaregiverPreservesInvalidDatesUntilTheyAreRemoved() {
        let app = launch()
        openComposer(app)
        let review = app.buttons["overnight-review"]
        XCTAssertTrue(review.isEnabled)
        tap(app.buttons["overnight-caregiver"], in: app)
        tap(app.buttons["Alexis"], in: app)
        tap(app.buttons["Cancel"], in: app)
        XCTAssertTrue(review.isEnabled)
        tap(app.buttons["overnight-caregiver"], in: app)
        tap(app.buttons["Alexis"], in: app)
        tap(app.buttons["Done"], in: app)
        XCTAssertEqual(app.buttons["overnight-nights"].value as? String, "Fri, Jan 22")
        XCTAssertFalse(review.isEnabled)
        tap(app.buttons["overnight-nights"], in: app)
        tap(app.buttons["swap-chip-2027-01-22"], in: app)
        tap(app.buttons["overnight-night-2027-01-21"], in: app)
        tap(app.buttons["overnight-nights-done"], in: app)
        XCTAssertTrue(review.isEnabled)
        XCTAssertEqual(app.buttons["overnight-nights"].value as? String, "Thu, Jan 21")
    }
}
