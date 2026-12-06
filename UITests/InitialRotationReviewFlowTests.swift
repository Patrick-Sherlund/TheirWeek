import XCTest

@MainActor
final class InitialRotationReviewFlowTests: XCTestCase {
    private func launch(family: UUID, recipient: Bool, separate: Bool = false) -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment = [
            "TW_TEST_RUN": family.uuidString,
            "TW_TEST_JOINED_FAMILY": "1",
            "TW_TEST_SKIP_SETUP": "1",
            "TW_TEST_SIBLING_STAY": "weekly-agenda",
            "TW_TEST_WEEK_CASE": separate ? "initial-rotation-separate" : "initial-rotation",
            "TW_TEST_CALENDAR_NOW": "2026-11-28T18:00:00Z",
            "TW_TEST_CALENDAR_NOVEMBER": "1",
            "TW_TEST_SWAP_RECIPIENT": recipient ? "1" : "0"
        ]
        app.launchCalendar()
        return app
    }

    private func reviews(_ app: XCUIApplication) -> XCUIElementQuery {
        app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'home-request-' AND label CONTAINS 'Initial schedule'"))
    }

    private func checkSharedTerms(_ app: XCUIApplication) {
        XCTAssertTrue(app.staticTexts["initial-review-title"].waitForExistence(timeout: 5))
        let names = app.staticTexts["initial-review-children"].label
        XCTAssertTrue(names.contains("Everett") && names.contains("Elijah"), names)
        for (identifier, value) in [("initial-review-pattern", "2–2–3"), ("initial-review-start", "28"),
                                    ("initial-review-first-overnight", "Patrick")] {
            let detail = app.descendants(matching: .any).matching(identifier: identifier).firstMatch
            XCTAssertTrue(detail.exists, identifier)
            XCTAssertTrue((detail.label + (detail.value as? String ?? "")).contains(value), detail.description)
        }
        XCTAssertTrue(app.staticTexts["initial-review-preview"].exists)
    }

    func testGivenNamesStayConsistentFromReviewThroughCalendarForBothParents() {
        let family = UUID()
        func capture(_ name: String, in app: XCUIApplication) {
            let attachment = XCTAttachment(data: app.screenshot().pngRepresentation, uniformTypeIdentifier: "public.png")
            attachment.name = name
            attachment.lifetime = .keepAlways
            add(attachment)
        }

        for recipient in [true, false] {
            let app = launch(family: family, recipient: recipient)
            if recipient {
                app.openHomeTab()
                let pending = reviews(app).firstMatch
                XCTAssertTrue(pending.waitForExistence(timeout: 8))
                pending.tap()
                checkSharedTerms(app)
                XCTAssertFalse(app.staticTexts["initial-review-children"].label.contains("Sherlund"))
                capture("04-initial-review", in: app)
                app.buttons["initial-review-accept"].tap()
                app.tabBars.buttons["Calendar"].tap()
            }
            let next = app.buttons["Next month"]
            XCTAssertTrue(next.waitForExistence(timeout: 8))
            next.tap()
            app.buttons["calendar-day-2026-12-02"].tap()
            let heading = app.descendants(matching: .any)["calendar-stay-child"].firstMatch
            XCTAssertTrue(heading.waitForExistence(timeout: 5))
            XCTAssertEqual(heading.label, "With Patrick, 3 nights")
            XCTAssertEqual(heading.value as? String, "For Everett and Elijah")
            XCTAssertEqual(app.staticTexts["calendar-stay-dates"].label,
                           "3 nights with Patrick, Wednesday, December 2 through Friday, December 4, 2026")
            if recipient { capture("01-stay-details", in: app) }
            app.buttons["calendar-day-close"].tap()
            app.buttons["calendar-mode-week"].tap()
            for (key, label) in [("2026-12-02", "Patrick’s night"), ("2026-12-05", "Alexis’s night")] {
                let row = app.buttons["week-heading-" + key]
                XCTAssertEqual(row.value as? String, label)
            }
            if recipient { capture("02-week-agenda", in: app) }
            let picker = app.buttons["calendar-child-picker"]
            picker.tap()
            XCTAssertTrue(app.buttons["Everett"].waitForExistence(timeout: 5))
            XCTAssertTrue(app.buttons["Elijah"].exists)
            if recipient { capture("03-child-picker", in: app) }
            app.buttons["Elijah"].tap()
            XCTAssertEqual(picker.value as? String, "Elijah")
            app.terminate()
        }
    }

    func testJoiningLeavesOneDecisionAndOneAcceptanceAppliesBothSchedules() {
        let family = UUID()
        let sender = launch(family: family, recipient: false)
        sender.openHomeTab()
        let row = reviews(sender).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 8))
        XCTAssertEqual(reviews(sender).count, 1)
        row.tap()
        checkSharedTerms(sender)
        XCTAssertTrue(sender.staticTexts["initial-review-waiting"].exists)
        XCTAssertFalse(sender.buttons["initial-review-accept"].exists)
        sender.buttons["initial-review-close"].tap()
        sender.terminate()

        let recipient = launch(family: family, recipient: true)
        recipient.buttons["calendar-mode-week"].tap()
        recipient.buttons["Calendar options"].tap()
        recipient.buttons["calendar-initial-review"].tap()
        checkSharedTerms(recipient)
        recipient.buttons["initial-review-close"].tap()
        recipient.terminate()
        recipient.launch()
        recipient.openHomeTab()

        let pending = reviews(recipient).firstMatch
        XCTAssertTrue(pending.waitForExistence(timeout: 8))
        XCTAssertEqual(reviews(recipient).count, 1)
        pending.tap()
        recipient.buttons["initial-review-accept"].tap()
        recipient.tabBars.buttons["Calendar"].tap()
        XCTAssertTrue(recipient.buttons["calendar-mode-month"].waitForExistence(timeout: 8))
        recipient.buttons["Next month"].tap()
        recipient.buttons["Next month"].tap()
        let picker = recipient.buttons["calendar-child-picker"]
        for child in ["Everett", "Elijah"] {
            picker.tap()
            recipient.buttons[child].tap()
            let friday = recipient.buttons["calendar-day-2027-01-01"]
            let saturday = recipient.buttons["calendar-day-2027-01-02"]
            XCTAssertTrue(friday.label.contains("Patrick"), friday.label)
            XCTAssertTrue(saturday.label.contains("Alexis"), saturday.label)
        }
    }

    func testDifferentInitialRotationsKeepIndependentReviews() {
        let app = launch(family: UUID(), recipient: true, separate: true)
        app.openHomeTab()
        let rows = reviews(app)
        XCTAssertTrue(rows.firstMatch.waitForExistence(timeout: 8))
        XCTAssertEqual(rows.count, 2)
        let first = rows.element(boundBy: 0)
        let firstID = first.identifier
        first.tap()
        let children = app.staticTexts["initial-review-children"].label
        XCTAssertFalse(children.contains("Everett") && children.contains("Elijah"), children)
        app.buttons["initial-review-accept"].tap()
        XCTAssertTrue(app.buttons[firstID].waitForNonExistence(timeout: 8))
        XCTAssertEqual(rows.count, 1)
        XCTAssertNotEqual(rows.firstMatch.identifier, firstID)
    }
}
