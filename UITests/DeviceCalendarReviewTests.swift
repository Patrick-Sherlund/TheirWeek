import XCTest

@MainActor
final class DeviceCalendarReviewTests: XCTestCase {
    func testReviewOpensFromFamilySettingsAndConfirmedRecordsCannotBeSelectedAgain() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment = [
            "TW_TEST_RUN": UUID().uuidString, "TW_TEST_AUTH": "returning", "TW_TEST_DEVICE_IMPORT": "1"
        ]
        app.launch()
        app.buttons["Continue with Google"].tap()

        let close = app.buttons["device-calendar-close"]
        let calendarControl = app.buttons["calendar-mode-month"]
        XCTAssertTrue(calendarControl.waitForExistence(timeout: 12))
        XCTAssertTrue(calendarControl.isHittable)
        XCTAssertFalse(close.exists)
        app.openFamilySettings()
        app.buttons["Family"].tap()
        let settings = app.buttons["device-calendar-settings"]
        reveal(settings, in: app)
        settings.tap()
        XCTAssertTrue(close.waitForExistence(timeout: 6))
        let text = app.descendants(matching: .any)
        XCTAssertTrue(text.matching(NSPredicate(format: "label BEGINSWITH %@", "Signed in as")).firstMatch.exists)
        XCTAssertTrue(text.matching(NSPredicate(format: "label BEGINSWITH %@", "Destination family")).firstMatch.exists)
        capture(app, "Review iPhone records from Family settings")

        let concert = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'device-calendar-item-' AND label BEGINSWITH %@", "School concert")).firstMatch
        let child = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'device-calendar-item-' AND label BEGINSWITH %@", "Riley")).firstMatch
        reveal(child, in: app)
        XCTAssertEqual(child.value as? String, "Not selected")
        reveal(concert, in: app)
        concert.tap()
        reveal(child, in: app, scrollDown: true)
        XCTAssertEqual(child.value as? String, "Selected")
        let review = app.buttons["device-calendar-review-selection"]
        reveal(review, in: app)
        review.tap()
        let confirm = app.buttons["device-calendar-confirm"]
        reveal(confirm, in: app)
        XCTAssertEqual(confirm.label, "Import 2 records")
        capture(app, "Confirmed selection and destination")
        confirm.tap()
        XCTAssertTrue(close.waitForExistence(timeout: 8))
        let result = app.staticTexts["device-calendar-result"]
        XCTAssertTrue(result.waitForExistence(timeout: 4))
        XCTAssertTrue(result.isHittable)
        XCTAssertEqual(result.label, "2 records imported into Test family.")
        XCTAssertTrue(app.buttons["device-calendar-remaining"].isHittable)
        capture(app, "Import complete")
        app.buttons["device-calendar-remaining"].tap()
        let remaining = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'device-calendar-item-' AND label BEGINSWITH %@", "Library visit")).firstMatch
        reveal(remaining, in: app)
        XCTAssertEqual(remaining.value as? String, "Not selected")
        close.tap()

        settings.tap()
        XCTAssertTrue(close.waitForExistence(timeout: 6))
        let receipt = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "Already imported")).firstMatch
        reveal(receipt, in: app)
        XCTAssertFalse(concert.exists)
        XCTAssertFalse(child.exists)
        reveal(remaining, in: app)
        XCTAssertEqual(remaining.value as? String, "Not selected")
    }

    private func reveal(_ element: XCUIElement, in app: XCUIApplication, scrollDown: Bool = false) {
        for _ in 0..<6 where !element.exists || !element.isHittable {
            if scrollDown { app.swipeDown() } else { app.swipeUp() }
        }
        XCTAssertTrue(element.isHittable)
    }

    private func capture(_ app: XCUIApplication, _ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
