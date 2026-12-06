import CoreImage
import XCTest

@MainActor
final class CalendarInvitationSheetTests: XCTestCase {
    private func organizer(delivery: String = "success") -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment = [
            "TW_TEST_RUN": UUID().uuidString, "TW_TEST_AUTH": "new",
            "TW_TEST_AUTH_USER_ID": UUID().uuidString,
            "TW_TEST_PROVIDER_FIRST_NAME": "Patrick", "TW_TEST_INVITE_DELIVERY": delivery
        ]
        app.launch()
        return app
    }

    private func reachAppearance(_ app: XCUIApplication) {
        app.buttons["Continue with Google"].tap()
        let first = app.textFields["child-first-name"]
        XCTAssertTrue(first.waitForExistence(timeout: 10))
        first.tap()
        first.typeText("Robin\n")
        app.textFields["child-last-name"].typeText("Lake\n")
        app.buttons["Save and continue"].tap()
        let save = app.buttons["schedule-primary"]
        XCTAssertTrue(save.waitForExistence(timeout: 8))
        XCTAssertFalse(app.textFields["invite-destination"].exists)
        save.tap()
        let finish = app.buttons["Finish setup"]
        XCTAssertTrue(finish.waitForExistence(timeout: 8))
    }

    private func finishSetup(_ app: XCUIApplication) {
        reachAppearance(app)
        app.buttons["Finish setup"].tap()
        XCTAssertTrue(app.staticTexts["All set!"].waitForExistence(timeout: 8))
    }

    /// Sample the center of the leading accent swatch or a solid area of a primary button.
    private func renderedColor(_ element: XCUIElement, leading: CGFloat = 31) throws -> [UInt8] {
        let image = try XCTUnwrap(CIImage(image: element.screenshot().image))
        let scale = image.extent.width / element.frame.width
        let sample = CGRect(x: round(leading * scale), y: round(image.extent.midY), width: 1, height: 1)
        var rgba = [UInt8](repeating: 0, count: 4)
        CIContext().render(image, toBitmap: &rgba, rowBytes: 4, bounds: sample, format: .RGBA8,
                           colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
        return Array(rgba.prefix(3))
    }

    func testSendUsesTheSelectedSwatchAtSetupAndFromFamilySettings() throws {
        let app = organizer(delivery: "slow-success")
        reachAppearance(app)

        func select(_ mode: String, _ hue: String) throws -> [UInt8] {
            app.buttons[mode].tap()
            let accent = app.buttons["Accent color"]
            for _ in 0..<3 where !accent.isHittable { app.swipeUp() }
            accent.tap()
            app.buttons[hue].tap()
            XCTAssertEqual(accent.value as? String, hue)
            return try renderedColor(accent)
        }

        let ember = try select("Dark", "Ember")
        app.buttons["Finish setup"].tap()
        XCTAssertTrue(app.staticTexts["All set!"].waitForExistence(timeout: 8))
        XCTAssertEqual(try renderedColor(app.buttons["invite-primary"]), ember)
        app.buttons["Maybe later"].tap()
        checkCalendar(app)

        app.openFamilySettings()
        app.buttons["Appearance"].tap()
        let lagoon = try select("Light", "Lagoon")
        XCTAssertNotEqual(ember, lagoon)
        app.navigationBars.buttons.firstMatch.tap()
        app.buttons["Family"].firstMatch.tap()
        app.buttons["Invite a co-parent"].tap()
        let send = app.buttons["invite-primary"]
        XCTAssertTrue(send.waitForExistence(timeout: 8))
        XCTAssertEqual(try renderedColor(send), lagoon)

        let email = app.textFields["invite-destination"]
        email.tap()
        email.typeText("coparent@example.test\n")
        send.tap()
        XCTAssertEqual(send.label, "Sending invitation…")
        XCTAssertFalse(send.isEnabled)
        XCTAssertTrue(app.staticTexts["Invitation sent to coparent@example.test."].waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons["family-invitation-status"].waitForExistence(timeout: 5))
    }

    private func capture(_ name: String, in app: XCUIApplication) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func checkCalendar(_ app: XCUIApplication) {
        XCTAssertTrue(app.navigationBars["Calendar"].waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["Maybe later"].exists)
        let days = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'calendar-day-'"))
        XCTAssertTrue(days.firstMatch.waitForExistence(timeout: 5))
        let otherNights = days.matching(NSPredicate(format: "label CONTAINS %@", "Co-parent"))
        if !otherNights.firstMatch.exists {
            // Setup can start on the last weekend of the month.
            app.buttons["Next month"].tap()
            XCTAssertTrue(otherNights.firstMatch.waitForExistence(timeout: 5))
            app.buttons["Previous month"].tap()
        }
    }

    private func signOut(_ app: XCUIApplication) {
        app.openFamilySettings()
        let action = app.buttons["Sign out"]
        for _ in 0..<4 where !action.isHittable { app.swipeUp() }
        action.tap()
        app.sheets.buttons["Sign out"].tap()
        XCTAssertTrue(app.buttons["Continue with Google"].waitForExistence(timeout: 8))
    }

    func testKeyboardFitsInvitationAndDoneRetainsDraftAtBothEntryPoints() {
        let app = organizer()
        finishSetup(app)

        func editDraft(_ address: String, heading title: String) {
            let heading = app.staticTexts["calendar-invite-heading"]
            XCTAssertTrue(heading.waitForExistence(timeout: 8))
            XCTAssertEqual(heading.label, title)
            let restingTop = heading.frame.minY
            let email = app.textFields["invite-destination"]
            let later = app.buttons["calendar-invite-later"]
            let keyboard = app.keyboards.firstMatch
            email.tap()
            XCTAssertTrue(keyboard.waitForExistence(timeout: 5))
            let done = keyboard.buttons.matching(NSPredicate(format: "label ==[c] %@", "Done")).firstMatch
            XCTAssertTrue(done.waitForExistence(timeout: 5))
            XCTAssertTrue(app.buttons["invite-primary"].isHittable)
            XCTAssertTrue(later.isHittable)
            let gap = keyboard.frame.minY - later.frame.maxY
            XCTAssertGreaterThanOrEqual(gap, -2)
            XCTAssertLessThanOrEqual(gap, 44, "Blank space below Maybe later while editing")
            email.typeText(address)
            // XCTest can temporarily minimize the software keyboard while injecting text.
            if !done.isHittable { email.tap() }
            XCTAssertTrue(done.isHittable)
            done.tap()
            XCTAssertTrue(keyboard.waitForNonExistence(timeout: 5))
            XCTAssertEqual(heading.frame.minY, restingTop, accuracy: 4)
            XCTAssertEqual(email.value as? String, address)
            XCTAssertEqual(app.buttons["invite-primary"].label, "Send invitation")
            later.tap()
        }

        editDraft("onboarding@example.test", heading: "All set!")
        checkCalendar(app)
        app.openFamilySettings()
        app.buttons["Family"].firstMatch.tap()
        app.buttons["Invite a co-parent"].tap()
        editDraft("settings@example.test", heading: "Invite a co-parent")
        XCTAssertTrue(app.buttons["Invite a co-parent"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["family-invitation-status"].exists)
    }

    func testFreshSetupShowsSheetOnceAndKeepsAnotherOrganizersOfferIndependent() {
        let app = organizer()
        finishSetup(app)
        XCTAssertFalse(app.keyboards.firstMatch.exists)
        XCTAssertEqual(app.textFields["invite-destination"].placeholderValue, "name@example.com")
        capture("All set over the saved calendar", in: app)
        app.buttons["Maybe later"].tap()
        checkCalendar(app)
        capture("Calendar after Maybe later", in: app)
        app.openFamilySettings()
        app.tabBars.buttons["Calendar"].tap()
        checkCalendar(app)
        XCUIDevice.shared.press(.home)
        app.activate()
        checkCalendar(app)
        app.terminate()
        app.launch()
        if app.buttons["Continue with Google"].waitForExistence(timeout: 2) {
            app.buttons["Continue with Google"].tap()
        } else if app.tabBars.buttons["Home"].isSelected {
            app.tabBars.buttons["Calendar"].tap()
        }
        checkCalendar(app)
        signOut(app)
        app.buttons["Continue with Google"].tap()
        checkCalendar(app)
        signOut(app)
        app.terminate()
        app.launchEnvironment["TW_TEST_AUTH_USER_ID"] = UUID().uuidString
        app.launch()
        finishSetup(app)
        let grabber = app.buttons["Sheet Grabber"].firstMatch
        XCTAssertTrue(grabber.exists)
        let start = grabber.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.97))
        start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .fast, thenHoldForDuration: 0)
        XCTAssertTrue(app.buttons["Maybe later"].waitForNonExistence(timeout: 4))
        checkCalendar(app)
    }

    func testEmailValidationDeliveryRetryAndPendingInvitationInSettings() {
        let app = organizer(delivery: "fail-once")
        finishSetup(app)
        let email = app.textFields["invite-destination"]
        let send = app.buttons["invite-primary"]
        send.tap()
        let error = app.staticTexts["invite-error"]
        XCTAssertTrue(error.waitForExistence(timeout: 5))
        XCTAssertEqual(error.label, "Enter a valid email address.")
        XCTAssertTrue(app.keyboards.firstMatch.exists)
        email.typeText("coparent@")
        send.tap()
        XCTAssertEqual(email.value as? String, "coparent@")
        XCTAssertEqual(error.label, "Enter a valid email address.")
        email.typeText("example.test\n")
        send.tap()
        XCTAssertTrue(app.staticTexts["invite-error"].waitForExistence(timeout: 6))
        XCTAssertEqual(email.value as? String, "coparent@example.test")
        send.doubleTap()
        let confirmation = app.staticTexts["Invitation sent to coparent@example.test."]
        XCTAssertTrue(confirmation.waitForExistence(timeout: 6))
        capture("Calendar after confirmed test send", in: app)
        checkCalendar(app)
        app.openFamilySettings()
        app.buttons["Family"].firstMatch.tap()
        XCTAssertTrue(app.buttons["family-invitation-status"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["All set!"].exists)
    }
}
