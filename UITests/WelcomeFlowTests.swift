import XCTest

@MainActor
final class WelcomeFlowTests: XCTestCase {
    private func launch(auth: String, largeText: Bool = false, delayed: Bool = false,
                        name: (first: String, last: String)? = nil) -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment = ["TW_TEST_RUN": UUID().uuidString, "TW_TEST_AUTH": auth]
        if let name {
            app.launchEnvironment["TW_TEST_PROVIDER_FIRST_NAME"] = name.first
            app.launchEnvironment["TW_TEST_PROVIDER_LAST_NAME"] = name.last
        }
        if delayed { app.launchEnvironment["TW_TEST_DELAY_SIGN_IN"] = "1" }
        if largeText {
            app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        }
        app.launch()
        return app
    }

    private func assertWelcome(in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(app.buttons["Continue with Apple"].waitForExistence(timeout: 8), file: file, line: line)
        XCTAssertTrue(app.buttons["Continue with Google"].exists, file: file, line: line)
        XCTAssertFalse(app.buttons["Set up on this iPhone only"].exists, file: file, line: line)
        XCTAssertFalse(app.staticTexts["Saved on this iPhone without a backup."].exists, file: file, line: line)
        XCTAssertFalse(app.tabBars.buttons["Calendar"].exists, file: file, line: line)
        XCTAssertFalse(app.textFields["child-first-name"].exists, file: file, line: line)
    }

    func testNewParentCanStartSetupImmediately() {
        let app = launch(auth: "new", name: ("Harper", "King"))
        assertWelcome(in: app)
        app.buttons["Continue with Apple"].tap()
        XCTAssertTrue(app.textFields["child-first-name"].waitForExistence(timeout: 8))
        XCTAssertFalse(app.navigationBars["Parent profile"].exists)
        XCTAssertNotEqual(app.textFields["child-first-name"].value as? String, "Harper")
        XCTAssertNotEqual(app.textFields["child-last-name"].value as? String, "King")
    }

    func testFirstNameOnlyFromGoogleOpensChildrenWithoutAProfileForm() {
        let app = launch(auth: "new", name: ("Ren", ""))
        app.buttons["Continue with Google"].tap()
        XCTAssertTrue(app.textFields["child-first-name"].waitForExistence(timeout: 8))
        XCTAssertFalse(app.navigationBars["Parent profile"].exists)
        XCTAssertNotEqual(app.textFields["child-first-name"].value as? String, "Ren")
    }

    func testFirstAppleAuthorizationWithoutANameCompletesParentProfile() {
        let app = launch(auth: "new-missing-name")
        app.buttons["Continue with Apple"].tap()
        let first = app.textFields["parent-profile-first-name"]
        let last = app.textFields["parent-profile-last-name"]
        XCTAssertTrue(app.navigationBars["Parent profile"].waitForExistence(timeout: 8))
        XCTAssertEqual(first.label, "First name")
        XCTAssertEqual(last.label, "Last name (optional)")
        let submit = app.buttons["parent-profile-submit"]
        XCTAssertEqual(submit.label, "Continue")
        XCTAssertFalse(submit.isEnabled)
        first.tap()
        first.typeText("Ash\n")
        last.typeText("\n")
        XCTAssertTrue(submit.isEnabled)
        submit.tap()
        XCTAssertTrue(app.textFields["child-first-name"].waitForExistence(timeout: 8))
        XCTAssertNotEqual(app.textFields["child-first-name"].value as? String, "Ash")
        XCTAssertFalse(app.segmentedControls.buttons["Create family"].exists)
    }

    func testGoogleInviteWaitsForParentProfileThenExplicitAcceptance() throws {
        let app = launch(auth: "new-missing-name", name: ("", "Sato"))
        app.open(try XCTUnwrap(URL(string: "theirweek://join?code=ABCDEFGHJK23&first=Avery&last=Lee")))
        XCTAssertTrue(app.navigationBars["Family invitation"].waitForExistence(timeout: 8))
        app.buttons["Continue with Google"].firstMatch.tap()
        let first = app.textFields["parent-profile-first-name"]
        let last = app.textFields["parent-profile-last-name"]
        XCTAssertTrue(first.waitForExistence(timeout: 8))
        XCTAssertNotEqual(first.value as? String, "Avery")
        XCTAssertEqual(last.value as? String, "Sato")
        first.tap()
        first.typeText("Ren\n")
        last.typeText("\n")
        app.buttons["parent-profile-submit"].tap()
        XCTAssertTrue(app.staticTexts["Join Test family as a co-parent."].waitForExistence(timeout: 8))
        XCTAssertFalse(app.tabBars.buttons["Calendar"].exists)
        XCTAssertFalse(app.textFields["familyGroupName"].exists)
        let join = app.buttons["join-family-submit"]
        for _ in 0..<4 where !join.isHittable { app.swipeUp() }
        join.tap()
        XCTAssertTrue(app.navigationBars["Calendar"].waitForExistence(timeout: 8))
    }

    func testReturningFamilyOpensCalendar() {
        let app = launch(auth: "returning")
        app.buttons["Continue with Google"].tap()
        XCTAssertTrue(app.navigationBars["Calendar"].waitForExistence(timeout: 8))
    }

    func testSavedProfileSurvivesAppleRepeatSignInAndStaysWithItsAccount() {
        let app = launch(auth: "returning", name: ("Patrick", "Lane"))
        func openProfile() {
            XCTAssertTrue(app.navigationBars["Calendar"].waitForExistence(timeout: 8))
            app.openFamilySettings()
            app.buttons["Parent profile"].firstMatch.tap()
        }
        func signOut() {
            let action = app.buttons["Sign out"]
            for _ in 0..<5 where !action.isHittable { app.swipeUp() }
            action.tap()
            app.sheets.buttons["Sign out"].tap()
            assertWelcome(in: app)
        }
        func clear(_ field: XCUIElement) {
            field.tap()
            if let value = field.value as? String, !value.isEmpty {
                field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: value.count))
            }
        }
        app.buttons["Continue with Google"].tap()
        openProfile()
        let first = app.textFields["parent-profile-first-name"]
        let last = app.textFields["parent-profile-last-name"]
        XCTAssertTrue(first.waitForExistence(timeout: 6))
        clear(first)
        first.typeText("Pat\n")
        clear(last)
        last.typeText("\n")
        app.buttons["parent-profile-submit"].tap()
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 6))
        signOut()
        app.terminate()
        app.launchEnvironment["TW_TEST_PROVIDER_FIRST_NAME"] = ""
        app.launchEnvironment["TW_TEST_PROVIDER_LAST_NAME"] = ""
        app.launch()
        app.buttons["Continue with Apple"].tap()
        openProfile()
        XCTAssertEqual(first.value as? String, "Pat")
        XCTAssertTrue((last.value as? String ?? "").isEmpty)
        app.navigationBars.buttons.firstMatch.tap()
        signOut()
        app.terminate()
        app.launchEnvironment["TW_TEST_AUTH"] = "new-missing-name"
        app.launchEnvironment["TW_TEST_AUTH_USER_ID"] = UUID().uuidString
        app.launchEnvironment["TW_TEST_PROVIDER_LAST_NAME"] = "Smith"
        app.launch()
        app.buttons["Continue with Google"].tap()
        XCTAssertTrue(first.waitForExistence(timeout: 8))
        XCTAssertTrue((first.value as? String ?? "").isEmpty)
        XCTAssertEqual(last.value as? String, "Smith")
    }

    func testUnconfiguredWelcomeExplainsEachProviderAndKeepsActionsInPlace() {
        let app = launch(auth: "")
        assertWelcome(in: app)
        let apple = app.buttons["Continue with Apple"]
        let google = app.buttons["Continue with Google"]
        XCTAssertTrue(apple.isHittable && google.isHittable)
        XCTAssertLessThan(apple.frame.maxY, google.frame.minY)
        let original = google.frame
        apple.tap()
        XCTAssertTrue(app.staticTexts["Apple sign-in is unavailable in this build."].waitForExistence(timeout: 4))
        google.tap()
        XCTAssertTrue(app.staticTexts["Google sign-in is unavailable in this build."].waitForExistence(timeout: 4))
        XCTAssertEqual(google.frame, original)
        assertWelcome(in: app)
    }

    func testPendingProviderDisablesBothActionsAndInterruptedLaunchRemainsSignedOut() {
        let app = launch(auth: "returning", delayed: true)
        app.buttons["Continue with Google"].tap()
        XCTAssertTrue(app.staticTexts["Signing in…"].waitForExistence(timeout: 3))
        XCTAssertFalse(app.buttons["Continue with Apple"].isEnabled)
        XCTAssertFalse(app.buttons["Continue with Google"].isEnabled)
        app.terminate()
        app.launch()
        assertWelcome(in: app)
        XCTAssertTrue(app.buttons["Continue with Google"].isEnabled)
    }

    func testRestoredFamilyCannotReopenAfterSignOutOrOnAnotherAccountsSignIn() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment = [
            "TW_TEST_RUN": UUID().uuidString, "TW_TEST_JOINED_FAMILY": "1",
            "TW_TEST_CALENDAR_NOVEMBER": "1", "TW_TEST_CALENDAR_NOW": "2026-11-10T18:00:00Z"
        ]
        app.launchCalendar()
        let day = app.buttons["calendar-day-2026-11-10"]
        XCTAssertTrue(day.waitForExistence(timeout: 8))
        XCTAssertTrue(day.label.contains("School conference"), day.label)
        app.terminate()
        app.launchCalendar()
        XCTAssertTrue(day.waitForExistence(timeout: 8))
        XCTAssertTrue(day.label.contains("School conference"), day.label)
        app.openFamilySettings()
        app.buttons["Sign out"].tap()
        app.sheets.buttons["Sign out"].tap()
        assertWelcome(in: app)
        app.terminate()
        app.launchEnvironment["TW_TEST_AUTH"] = "new"
        app.launch()
        assertWelcome(in: app)
        app.buttons["Continue with Apple"].tap()
        XCTAssertTrue(app.textFields["child-first-name"].waitForExistence(timeout: 8))
        XCTAssertFalse(day.exists)
    }

    func testCancelledProviderCanRetryAndWelcomeSurvivesRelaunch() {
        let app = launch(auth: "cancel")
        let google = app.buttons["Continue with Google"]
        google.tap()
        expectation(for: NSPredicate(format: "enabled == true"), evaluatedWith: google)
        waitForExpectations(timeout: 8)
        XCTAssertFalse(app.staticTexts["Sign-in didn’t finish. Try again."].exists)
        assertWelcome(in: app)
        app.terminate()
        app.launchEnvironment["TW_TEST_AUTH"] = "new"
        app.launch()
        assertWelcome(in: app)
        app.buttons["Continue with Google"].tap()
        XCTAssertTrue(app.textFields["child-first-name"].waitForExistence(timeout: 8))
    }

    func testFailedProviderPreservesButtonPositionsAndRetry() {
        let app = launch(auth: "failure")
        let google = app.buttons["Continue with Google"]
        let original = google.frame
        google.tap()
        let failure = app.staticTexts["Check your internet connection and try again."]
        XCTAssertTrue(failure.waitForExistence(timeout: 8))
        XCTAssertEqual(google.frame, original)
        XCTAssertTrue(app.buttons["Continue with Apple"].isEnabled && google.isEnabled)
        google.tap()
        XCTAssertTrue(failure.waitForExistence(timeout: 8))
        assertWelcome(in: app)
    }

    func testLargestTextKeepsProvidersReachable() throws {
        let app = launch(auth: "cancel", largeText: true)
        let google = app.buttons["Continue with Google"]
        for _ in 0..<6 where !google.isHittable { app.swipeUp() }
        XCTAssertTrue(google.isHittable)
        try app.performAccessibilityAudit(for: [.sufficientElementDescription, .textClipped])
    }

    func testLandscapeKeepsProvidersReachable() {
        let device = XCUIDevice.shared
        let app = launch(auth: "cancel")
        defer { device.orientation = .portrait }
        device.orientation = .landscapeLeft
        let google = app.buttons["Continue with Google"]
        for _ in 0..<6 where !google.isHittable { app.swipeUp() }
        XCTAssertGreaterThan(app.frame.width, app.frame.height)
        XCTAssertTrue(google.isHittable)
    }

    func testInvitationSurvivesCancellationAndRequiresParentAcceptance() throws {
        let app = launch(auth: "cancel")
        app.open(try XCTUnwrap(URL(string: "theirweek://join?code=ABCDEFGHJK23&first=Avery&last=Lee")))
        XCTAssertTrue(app.navigationBars["Family invitation"].waitForExistence(timeout: 8))
        let google = app.buttons["Continue with Google"].firstMatch
        google.tap()
        expectation(for: NSPredicate(format: "enabled == true"), evaluatedWith: google)
        waitForExpectations(timeout: 8)
        XCTAssertTrue(app.navigationBars["Family invitation"].exists)
        app.terminate()
        app.launchEnvironment["TW_TEST_AUTH"] = "new"
        app.launch()
        XCTAssertTrue(app.navigationBars["Family invitation"].waitForExistence(timeout: 8))
        app.buttons["Continue with Google"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["Join Test family as a co-parent."].waitForExistence(timeout: 8))
        let join = app.buttons["join-family-submit"]
        for _ in 0..<4 where !join.isHittable { app.swipeUp() }
        XCTAssertTrue(join.isEnabled)
        join.tap()
        XCTAssertTrue(app.navigationBars["Calendar"].waitForExistence(timeout: 8))
        XCTAssertFalse(app.textFields["child-first-name"].exists)
    }
}
