import XCTest

final class OnboardingTests: XCTestCase {
    @MainActor
    func testInvitationSurvivesInterruptionAndClearsWhenDismissed() throws {
        let app = XCUIApplication()
        app.launchEnvironment["TW_TEST_RUN"] = UUID().uuidString
        app.launchEnvironment["TW_TEST_SKIP_SETUP"] = "1"
        app.launch()
        app.open(try XCTUnwrap(URL(string:"theirweek://join?code=ABCDEFGHJK23")))
        XCTAssertTrue(app.navigationBars["Family invitation"].waitForExistence(timeout:6))
        app.terminate()
        app.launch()
        XCTAssertTrue(app.navigationBars["Family invitation"].waitForExistence(timeout:6))
        app.buttons["Close"].tap()
        app.terminate()
        app.launch()
        XCTAssertTrue(app.navigationBars["Calendar"].waitForExistence(timeout:6))
        XCTAssertFalse(app.navigationBars["Family invitation"].exists)
    }

    @MainActor
    func testJoinLinkOpensFamilyFromFirstSetupScreen() throws {
        let app = XCUIApplication()
        app.launchEnvironment["TW_TEST_RUN"] = UUID().uuidString
        app.launchEnvironment["TW_TEST_DEVICE_WORKSPACE"] = "1"
        app.launch()
        let first = app.textFields["child-first-name"]
        XCTAssertTrue(first.waitForExistence(timeout: 6))
        app.open(try XCTUnwrap(URL(string: "theirweek://join?code=ABCDEFGHJK23")))
        XCTAssertTrue(app.navigationBars["Family invitation"].waitForExistence(timeout: 6))
        app.buttons["Close"].tap()
        XCTAssertTrue(first.waitForExistence(timeout: 6))
        XCTAssertFalse(app.buttons["Save and continue"].isEnabled)
    }

    @MainActor
    func testFinishSetupOpensCalendarControlsAndEachFamilyTab() {
        let app = XCUIApplication()
        app.launchEnvironment["TW_TEST_RUN"] = UUID().uuidString
        app.launchEnvironment["TW_TEST_DEVICE_WORKSPACE"] = "1"
        app.launch()
        XCTAssertTrue(app.staticTexts["Add your children"].waitForExistence(timeout:8))
        for title in ["Add a co-parent", "Custody schedule", "Appearance"] {
            app.buttons["Skip for now"].tap()
            XCTAssertTrue(app.descendants(matching: .any)[title].firstMatch.waitForExistence(timeout: 5))
        }
        let nativeBarTop = app.navigationBars.firstMatch.frame.minY
        app.buttons["Open TheirWeek"].tap()
        assertCalendarReady(in: app)
        XCTAssertEqual(app.navigationBars["Calendar"].frame.minY, nativeBarTop, accuracy: 2,
                       "Calendar should begin at the same safe area as family setup.")
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "Calendar immediately after family setup"
        screenshot.lifetime = .keepAlways
        add(screenshot)

        app.buttons["Calendar options"].tap()
        let custody = app.buttons["Custody"]
        XCTAssertTrue(custody.waitForExistence(timeout: 5))
        custody.tap()
        app.buttons["Add event"].tap()
        XCTAssertTrue(app.textFields["Event title"].waitForExistence(timeout: 5))
        app.buttons["Cancel"].tap()
        assertCalendarReady(in: app)

        for tab in ["Meals", "School", "Stories", "Settings"] {
            app.tabBars.buttons[tab].tap()
            XCTAssertTrue(app.navigationBars[tab].waitForExistence(timeout: 5))
            assertTourControlsAbsent(in: app)
        }
        app.buttons["Appearance"].tap()
        XCTAssertTrue(app.buttons["Light"].isSelected)
        app.buttons["Dark"].tap()
        app.terminate()
        app.launch()
        assertCalendarReady(in: app)
        app.openFamilySettings()
        app.buttons["Appearance"].tap()
        XCTAssertTrue(app.buttons["Dark"].isSelected)
    }

    @MainActor
    func testReopeningCompletedSetupIgnoresLegacyTourPreferences() {
        let app = XCUIApplication()
        app.launchEnvironment["TW_TEST_RUN"] = UUID().uuidString
        app.launchEnvironment["TW_TEST_DEVICE_WORKSPACE"] = "1"
        // The old build stored only the offer flag. Starting, skipping, and completing
        // the tour all set it to false; the individual step was kept in memory.
        for offered in ["YES", "NO"] {
            app.launchArguments = ["-setup.finished", "YES", "-setup.offerTour", offered]
            app.launch()
            assertCalendarReady(in: app)
            app.tabBars.buttons["Meals"].tap()
            XCTAssertTrue(app.navigationBars["Meals"].waitForExistence(timeout: 5))
            app.terminate()
        }
    }

    @MainActor
    private func assertCalendarReady(in app: XCUIApplication) {
        let header = app.navigationBars["Calendar"]
        XCTAssertTrue(header.waitForExistence(timeout: 6))
        XCTAssertTrue(header.buttons["Calendar options"].isHittable)
        XCTAssertTrue(header.buttons["Add event"].isHittable)
        assertTourControlsAbsent(in: app)
    }

    @MainActor
    private func assertTourControlsAbsent(in app: XCUIApplication) {
        XCTAssertFalse(app.buttons.matching(NSPredicate(
            format: "label IN %@", ["Take a quick tour", "Skip tour", "Quick tour"]
        )).firstMatch.exists)
    }
}

final class FamilyAccountFormTests: XCTestCase {
    @MainActor
    func testPilotEnrollmentUnlocksChildrenAndContinuesDirectlyToSchedule() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment = ["TW_TEST_RUN": UUID().uuidString, "TW_TEST_AUTH": "new",
                                 "TW_TEST_ORGANIZER_ELIGIBILITY": "enroll-on-retry",
                                 "TW_TEST_PROVIDER_FIRST_NAME": "Morgan"]
        app.launch()
        app.buttons["Continue with Google"].tap()
        let recheck = app.buttons["organizer-check-access"]
        XCTAssertTrue(recheck.waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["Ask the pilot coordinator to enroll this account as an organizer, then check access again."].exists)
        let first = app.textFields["child-first-name"]
        XCTAssertFalse(first.exists)
        XCTAssertFalse(app.buttons["Save and continue"].exists)

        recheck.tap()
        XCTAssertTrue(first.waitForExistence(timeout: 8))
        first.tap()
        first.typeText("River\n")
        app.textFields["child-last-name"].typeText("Lee\n")
        app.buttons["Save and continue"].tap()
        XCTAssertTrue(app.staticTexts["Custody schedule"].waitForExistence(timeout: 8))
        XCTAssertFalse(app.textFields["invite-destination"].exists)
    }

    @MainActor
    func testFailedOrganizerLookupKeepsChildSetupClosedAndCodeEntryAvailable() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment = ["TW_TEST_RUN": UUID().uuidString, "TW_TEST_AUTH": "new",
                                 "TW_TEST_ORGANIZER_ELIGIBILITY": "unavailable"]
        app.launch()
        app.buttons["Continue with Google"].tap()
        let explanation = app.staticTexts["Couldn’t verify organizer access. Check your connection and try again."]
        XCTAssertTrue(explanation.waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons["organizer-check-access"].isEnabled)
        XCTAssertFalse(app.textFields["child-first-name"].exists)
        app.buttons["organizer-join-code"].tap()
        XCTAssertTrue(app.textFields["familyInvitationCode"].waitForExistence(timeout: 5))
    }

    @MainActor
    func testParentWithPendingInvitationCanReviewAndExplicitlyJoinByCode() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment = ["TW_TEST_RUN": UUID().uuidString, "TW_TEST_AUTH": "new",
                                 "TW_TEST_ORGANIZER_ELIGIBILITY": "invitation",
                                 "TW_TEST_PROVIDER_FIRST_NAME": "Rae"]
        app.launch()
        app.buttons["Continue with Apple"].tap()
        let recheck = app.buttons["organizer-check-access"]
        XCTAssertTrue(recheck.waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["Open your family invitation link or enter its code to review and join that family."].exists)
        recheck.tap()
        let joinByCode = app.buttons["organizer-join-code"]
        XCTAssertTrue(joinByCode.waitForExistence(timeout: 8))
        XCTAssertFalse(app.textFields["child-first-name"].exists)
        joinByCode.tap()
        let code = app.textFields["familyInvitationCode"]
        XCTAssertTrue(code.waitForExistence(timeout: 5))
        code.tap()
        code.typeText("ABCDEFGHJK23\n")
        XCTAssertTrue(app.staticTexts["Join Test family as a co-parent."].waitForExistence(timeout: 8))
        XCTAssertFalse(app.tabBars.buttons["Calendar"].exists)
        app.buttons["join-family-submit"].tap()
        XCTAssertTrue(app.navigationBars["Calendar"].waitForExistence(timeout: 8))
    }

    @MainActor
    func testParentCanDeliberatelyEnterAnInvitationCodeFromFamilySettings() {
        let app = XCUIApplication()
        app.launchEnvironment = ["TW_TEST_RUN": UUID().uuidString, "TW_TEST_AUTH": "returning"]
        app.launch()
        app.buttons["Continue with Google"].tap()
        XCTAssertTrue(app.navigationBars["Calendar"].waitForExistence(timeout: 8))
        app.openFamilySettings()
        app.buttons["Family"].firstMatch.tap()
        let joinAnother = app.buttons["Join another family"]
        for _ in 0..<4 where !joinAnother.isHittable { app.swipeUp() }
        joinAnother.tap()
        let code = app.textFields["familyInvitationCode"]
        for _ in 0..<4 where !code.isHittable { app.swipeUp() }
        XCTAssertTrue(code.isHittable)
        XCTAssertEqual(code.label, "Invitation code")
        XCTAssertFalse(app.textFields["familyFirstName"].exists)
        XCTAssertFalse(app.buttons["Request to join"].isEnabled)
    }

    @MainActor
    func testNewOrganizerSavesChildAndContinuesWithoutAFamilySheet() {
        let app = XCUIApplication()
        app.launchEnvironment = ["TW_TEST_RUN": UUID().uuidString, "TW_TEST_AUTH": "new",
                                 "TW_TEST_PREVIOUS_JOIN_REQUEST": "1",
                                 "TW_TEST_PROVIDER_FIRST_NAME": "Ada", "TW_TEST_PROVIDER_LAST_NAME": "Lovelace"]
        app.launch()
        app.buttons["Continue with Google"].tap()
        let first = app.textFields["child-first-name"]
        XCTAssertTrue(first.waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["Add your children"].exists)
        let childrenScreen = XCTAttachment(screenshot: app.screenshot())
        childrenScreen.name = "Add your children after Google fixture sign-in"
        childrenScreen.lifetime = .keepAlways
        add(childrenScreen)
        first.tap()
        first.typeText("River\n")
        app.textFields["child-last-name"].typeText("Lee\n")
        app.buttons["Save and continue"].tap()
        XCTAssertTrue(app.staticTexts["Custody schedule"].waitForExistence(timeout: 8))
        let scheduleScreen = XCTAttachment(screenshot: app.screenshot())
        scheduleScreen.name = "Custody schedule after saving River Lee"
        scheduleScreen.lifetime = .keepAlways
        add(scheduleScreen)
        XCTAssertFalse(app.textFields["familyGroupName"].exists)
        XCTAssertFalse(app.buttons["createFamilySubmit"].exists)
        app.buttons["Back"].tap()
        XCTAssertTrue(app.buttons["Edit River"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.buttons.matching(identifier: "Edit River").count, 1)
    }

    @MainActor
    func testSkippingChildrenLeavesFamilyCreationAnExplicitSettingsAction() {
        let app = XCUIApplication()
        app.launchEnvironment = ["TW_TEST_RUN": UUID().uuidString, "TW_TEST_AUTH": "new",
                                 "TW_TEST_PROVIDER_FIRST_NAME": "Ada"]
        app.launch()
        app.buttons["Continue with Google"].tap()
        XCTAssertTrue(app.textFields["child-first-name"].waitForExistence(timeout: 8))
        app.buttons["Skip for now"].tap()
        XCTAssertTrue(app.buttons["Open TheirWeek"].waitForExistence(timeout: 5))
        app.buttons["Open TheirWeek"].tap()
        XCTAssertTrue(app.buttons["Join with an invitation code"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.tabBars.buttons["Calendar"].exists)
        app.openFamilySettings()
        app.collectionViews.buttons["Family"].firstMatch.tap()
        XCTAssertTrue(app.textFields["familyInvitationCode"].waitForExistence(timeout: 5))
        app.buttons["Create family calendar"].tap()
        XCTAssertTrue(app.tabBars.buttons["Calendar"].waitForExistence(timeout: 8))
        XCTAssertFalse(app.textFields["familyGroupName"].exists)
    }

    @MainActor
    func testLostFamilyCreationResponseRestoresSubmittedChildrenAfterRelaunch() {
        let app = XCUIApplication()
        app.launchEnvironment = ["TW_TEST_RUN": UUID().uuidString, "TW_TEST_AUTH": "new",
                                 "TW_TEST_AUTH_USER_ID": UUID().uuidString,
                                 "TW_TEST_LOST_FAMILY_RESPONSE": "1",
                                 "TW_TEST_DEVICE_IMPORT": "1",
                                 "TW_TEST_PROVIDER_FIRST_NAME": "Ada"]
        app.launch()
        app.buttons["Continue with Apple"].tap()
        let first = app.textFields["child-first-name"]
        let last = app.textFields["child-last-name"]
        XCTAssertTrue(first.waitForExistence(timeout: 8))
        first.tap()
        first.typeText("River\n")
        last.typeText("Lee\n")
        app.buttons["Add another child"].tap()
        first.tap()
        first.typeText("Alex\n")
        last.typeText("Lee\n")
        app.buttons["Save and continue"].tap()
        XCTAssertTrue(app.staticTexts["child-name-error"].waitForExistence(timeout: 8))
        XCTAssertFalse(app.textFields["familyGroupName"].exists)
        app.terminate()
        app.launchEnvironment["TZ"] = "Asia/Tokyo"
        app.launch()
        if app.buttons["Continue with Apple"].waitForExistence(timeout: 4) {
            app.buttons["Continue with Apple"].tap()
        }
        XCTAssertTrue(app.buttons["Edit River"].waitForExistence(timeout: 8))
        XCTAssertEqual(first.value as? String, "Alex")
        XCTAssertEqual(last.value as? String, "Lee")
        XCTAssertFalse(app.buttons["device-calendar-close"].exists)
        app.buttons["Save and continue"].tap()
        XCTAssertTrue(app.staticTexts["Custody schedule"].waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["device-calendar-close"].exists)
        app.buttons["Back"].tap()
        XCTAssertTrue(app.buttons["Edit River"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.buttons.matching(identifier: "Edit River").count, 1)
        XCTAssertEqual(app.buttons.matching(identifier: "Edit Alex").count, 1)
    }
}

final class AppearanceAccessibilityTests: XCTestCase {
    private func visibleFormBounds(in app: XCUIApplication) -> CGRect {
        let top = app.navigationBars.firstMatch.frame.maxY
        return CGRect(x: 0, y: top, width: app.frame.width, height: app.tabBars.firstMatch.frame.minY - top)
    }

    private func revealFully(_ element: XCUIElement, in app: XCUIApplication, towardEnd: Bool) {
        for _ in 0..<5 {
            if !element.exists {
                if towardEnd { app.swipeUp() } else { app.swipeDown() }
                continue
            }
            let bounds = visibleFormBounds(in: app)
            let frame = element.frame
            if bounds.contains(frame) { return }
            if frame.maxY > bounds.maxY { app.swipeUp() } else { app.swipeDown() }
        }
        XCTAssertTrue(visibleFormBounds(in: app).contains(element.frame),
                      "\(element.label) at \(element.frame) should be inside \(visibleFormBounds(in: app)) before auditing")
    }

    @MainActor private func keepScreenshot(_ screenshot: XCUIScreenshot, named name: String) {
        let attachment = XCTAttachment(screenshot: screenshot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    @MainActor
    func testSettingsAndIndependentAccentsAtLargestTextSize() throws {
        let app = XCUIApplication()
        app.launchEnvironment["TW_TEST_RUN"] = UUID().uuidString
        app.launchEnvironment["TW_TEST_SKIP_SETUP"] = "1"
        app.launchEnvironment["TW_TEST_JOINED_FAMILY"] = "1"
        app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        app.launch()
        app.openFamilySettings()
        let custody = app.switches["Custody alerts"].firstMatch
        XCTAssertTrue(custody.waitForExistence(timeout: 5))
        XCTAssertEqual(custody.label, "Custody alerts")
        XCTAssertTrue(["0", "1"].contains(custody.value as? String ?? ""))
        revealFully(custody, in: app, towardEnd: true)
        try app.performAccessibilityAudit(for: [.sufficientElementDescription, .textClipped])
        let familyAccess = app.buttons["Family access"]
        revealFully(app.buttons["Sign out"], in: app, towardEnd: true)
        XCTAssertTrue(visibleFormBounds(in: app).contains(familyAccess.frame))
        XCTAssertFalse(app.buttons["Quick tour"].exists)
        keepScreenshot(familyAccess.screenshot(), named: "Fully visible Family access row")
        let appearance = app.buttons["Appearance"]
        revealFully(appearance, in: app, towardEnd: false)
        appearance.tap()

        let accent = app.buttons["Accent color"]
        for (mode, color) in [("Light", "Blue"), ("Dark", "Fern")] {
            let choice = app.buttons[mode]
            revealFully(choice, in: app, towardEnd: true)
            choice.tap()
            XCTAssertTrue(choice.isSelected)
            XCTAssertGreaterThanOrEqual(choice.frame.height, 44)
            revealFully(accent, in: app, towardEnd: true)
            XCTAssertGreaterThanOrEqual(accent.frame.height, 44)
            accent.tap()
            let selected = app.buttons["Plum"]
            XCTAssertTrue(selected.waitForExistence(timeout: 5))
            XCTAssertTrue(selected.isSelected)
            app.buttons[color].tap()
            XCTAssertEqual(accent.value as? String, color)
        }
        let light = app.buttons["Light"]
        revealFully(light, in: app, towardEnd: false)
        light.tap()
        revealFully(accent, in: app, towardEnd: true)
        XCTAssertEqual(accent.value as? String, "Blue")
        try app.performAccessibilityAudit(for: [.sufficientElementDescription, .textClipped])
    }

    @MainActor
    func testDayNightAndSystemPreviewOnIPhone() throws {
        let original = XCUIDevice.shared.appearance
        defer { XCUIDevice.shared.appearance = original }
        XCUIDevice.shared.appearance = .light
        let app = XCUIApplication()
        app.launchEnvironment["TW_TEST_RUN"] = UUID().uuidString
        app.launchEnvironment["TW_TEST_SKIP_SETUP"] = "1"
        app.launch()
        app.openFamilySettings()
        app.buttons["Appearance"].tap()
        let owl = app.images["Woodland owl"]
        XCTAssertTrue(owl.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Light"].isSelected)
        XCTAssertEqual(owl.value as? String, "Dozing in the sunshine")
        let available = visibleFormBounds(in: app)
        XCTAssertGreaterThanOrEqual(owl.frame.height / available.height, 0.35)
        XCTAssertGreaterThan(owl.frame.width / app.frame.width, 0.85)
        XCTAssertGreaterThanOrEqual(owl.frame.height / app.frame.height, 0.40)
        XCTAssertLessThanOrEqual(owl.frame.height / app.frame.height, 0.46)
        app.buttons["Accent color"].tap()
        let hues = ["Fern", "Lagoon", "Blue", "Iris", "Plum", "Berry", "Ember", "Ochre"]
        for name in hues {
            XCTAssertEqual(app.buttons[name].label, name)
        }
        XCTAssertTrue(app.buttons["Plum"].isSelected)
        keepScreenshot(app.screenshot(), named: "Daylight accent choices")
        app.buttons["Berry"].tap()
        keepScreenshot(app.screenshot(), named: "Daylight owl on iPhone Air")
        app.buttons["Dark"].tap()
        XCTAssertTrue(app.buttons["Dark"].isSelected)
        XCTAssertEqual(owl.value as? String, "Awake under the moon")
        app.buttons["Accent color"].tap()
        for name in hues {
            XCTAssertEqual(app.buttons[name].label, name)
        }
        XCTAssertTrue(app.buttons["Plum"].isSelected)
        keepScreenshot(app.screenshot(), named: "Moonlit accent choices")
        app.buttons["Fern"].tap()
        XCTAssertEqual(app.buttons["Accent color"].value as? String, "Fern")
        keepScreenshot(app.screenshot(), named: "Moonlit owl on iPhone Air")
        XCUIDevice.shared.appearance = .dark
        app.buttons["Auto"].tap()
        XCTAssertTrue(app.buttons["Auto"].isSelected)
        XCTAssertEqual(owl.value as? String, "Awake under the moon")
        XCUIDevice.shared.appearance = .light
        let daylight = NSPredicate(format: "value == %@", "Dozing in the sunshine")
        expectation(for: daylight, evaluatedWith: owl)
        waitForExpectations(timeout: 5)
        XCTAssertEqual(app.buttons["Accent color"].value as? String, "Berry")
        let orientation = XCUIDevice.shared.orientation
        defer { XCUIDevice.shared.orientation = orientation }
        XCUIDevice.shared.orientation = .landscapeLeft
        let sideBySide = NSPredicate { _, _ in
            app.frame.width > app.frame.height && owl.frame.maxX < app.buttons["Light"].frame.minX
        }
        expectation(for: sideBySide, evaluatedWith: app)
        waitForExpectations(timeout: 5)
        XCTAssertTrue(app.buttons["Accent color"].isHittable)
    }

    @MainActor
    func testOnboardingAppearanceModeAtLargestTextSize() {
        let app = XCUIApplication()
        app.launchEnvironment["TW_TEST_RUN"] = UUID().uuidString
        app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        app.launchEnvironment["TW_TEST_DEVICE_WORKSPACE"] = "1"
        app.launch()
        for _ in 0..<3 {
            let skip = app.buttons["Skip for now"]
            for _ in 0..<4 where !skip.isHittable { app.swipeUp() }
            skip.tap()
        }
        let owl = app.images["Woodland owl"]
        XCTAssertTrue(owl.waitForExistence(timeout: 5))
        keepScreenshot(app.screenshot(), named: "Onboarding owl at maximum text size")
        let light = app.buttons["Light"]
        for _ in 0..<4 where !light.isHittable { app.swipeUp() }
        XCTAssertTrue(light.isSelected)
        XCTAssertGreaterThanOrEqual(light.frame.height, 44)
        let dark = app.buttons["Dark"]
        for _ in 0..<4 where !dark.isHittable { app.swipeDown() }
        dark.tap()
        XCTAssertTrue(dark.isSelected)
        let accent = app.buttons["Accent color"]
        for _ in 0..<3 where !accent.isHittable || accent.frame.maxY > app.frame.maxY - 24 { app.swipeUp() }
        accent.tap()
        app.buttons["Fern"].tap()
        XCTAssertEqual(accent.value as? String, "Fern")
    }
}

extension AppearanceAccessibilityTests {
    /// Count matching sRGB pixels in the center of a rendered button, clear of its rounded corners.
    @MainActor
    private func buttonColors(_ element: XCUIElement, fill: [UInt8], ink: UInt8) throws -> (fill: Double, ink: Double, red: Double) {
        let image = try XCTUnwrap(element.screenshot().image.cgImage)
        let region = CGRect(x: 0, y: 0, width: image.width, height: image.height)
            .insetBy(dx: CGFloat(image.width) * 0.10, dy: CGFloat(image.height) * 0.22)
        let middle = try XCTUnwrap(image.cropping(to: region))
        let context = try XCTUnwrap(CGContext(data: nil, width: middle.width, height: middle.height,
                                              bitsPerComponent: 8, bytesPerRow: middle.width * 4,
                                              space: try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB)),
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(middle, in: CGRect(x: 0, y: 0, width: middle.width, height: middle.height))
        let pixels = try XCTUnwrap(context.data).assumingMemoryBound(to: UInt8.self)
        let total = middle.width * middle.height
        var filled = 0
        var labeled = 0
        var red = 0
        for index in 0..<total {
            let offset = index * 4
            if (0..<3).allSatisfy({ abs(Int(pixels[offset + $0]) - Int(fill[$0])) <= 6 }) { filled += 1 }
            if (0..<3).allSatisfy({ abs(Int(pixels[offset + $0]) - Int(ink)) <= 6 }) { labeled += 1 }
            let r = Int(pixels[offset])
            if r > 140, Int(pixels[offset + 1]) * 2 < r, Int(pixels[offset + 2]) * 2 < r { red += 1 }
        }
        return (Double(filled) / Double(total), Double(labeled) / Double(total), Double(red) / Double(total))
    }

    @MainActor
    func testPrimaryActionsFollowLiveAccentsInLightDarkAndAuto() throws {
        let original = XCUIDevice.shared.appearance
        defer { XCUIDevice.shared.appearance = original }
        XCUIDevice.shared.appearance = .light
        let app = XCUIApplication()
        app.launchEnvironment = ["TW_TEST_RUN": UUID().uuidString, "TW_TEST_SKIP_SETUP": "1",
                                 "TW_TEST_JOINED_FAMILY": "1", "TW_TEST_CALENDAR_NOVEMBER": "1",
                                 "TW_TEST_SIBLING_STAY": "four-children", "TW_TEST_STAY_VIA_HANDOFF": "1", "TW_TEST_CALENDAR_NOW": "2026-11-25T18:00:00Z"]
        app.launchCalendar()

        let blue: [UInt8] = [30, 91, 156]
        let berry: [UInt8] = [147, 54, 90]
        let fern: [UInt8] = [154, 217, 166]
        let adjust = app.buttons["calendar-stay-adjust"]

        func selectAppearance(_ mode: String, hue: String? = nil) {
            app.openFamilySettings()
            let accent = app.buttons["Accent color"]
            if !accent.exists { app.buttons["Appearance"].tap() }
            revealFully(app.buttons[mode], in: app, towardEnd: true)
            app.buttons[mode].tap()
            if let hue {
                revealFully(accent, in: app, towardEnd: true)
                accent.tap()
                app.buttons[hue].tap()
                XCTAssertEqual(accent.value as? String, hue)
            }
            app.tabBars.buttons["Calendar"].tap()
        }

        func openStay() {
            app.openWeeklyHandoff(on: "2026-11-25")
            XCTAssertTrue(adjust.waitForExistence(timeout: 5))
        }

        func assertTheme(_ button: XCUIElement, fill: [UInt8], ink: UInt8,
                         file: StaticString = #filePath, line: UInt = #line) throws {
            XCTAssertTrue(button.isHittable, file: file, line: line)
            let colors = try buttonColors(button, fill: fill, ink: ink)
            XCTAssertGreaterThan(colors.fill, 0.32, "\(button.label) accent coverage \(colors.fill)", file: file, line: line)
            XCTAssertGreaterThan(colors.ink, 0.002, "\(button.label) label coverage \(colors.ink)", file: file, line: line)
        }

        func waitForSystemTransition(fill: [UInt8], ink: UInt8) {
            // iOS crossfades the presentation, including the sheet, when its appearance changes.
            let settled = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                guard let colors = try? self.buttonColors(adjust, fill: fill, ink: ink) else { return false }
                return colors.fill > 0.32 && colors.ink > 0.002
            }, object: adjust)
            XCTAssertEqual(XCTWaiter.wait(for: [settled], timeout: 5), .completed,
                           "Stay should adopt the system's resolved accent and ink while still open")
        }

        app.buttons["calendar-child-picker"].tap()
        app.buttons["Everett"].tap()
        selectAppearance("Light", hue: "Blue")
        let ownNight = app.buttons["calendar-day-2026-11-26"]
        let otherNight = app.buttons["calendar-day-2026-11-28"]
        let ownBand = ownNight.screenshot().pngRepresentation
        let otherBand = otherNight.screenshot().pngRepresentation
        openStay()
        try assertTheme(adjust, fill: blue, ink: 255)
        app.buttons["calendar-stay-close"].tap()
        app.tabBars.buttons["Calendar"].tap()

        selectAppearance("Light", hue: "Berry")
        app.buttons["calendar-mode-month"].tap()
        XCTAssertEqual(ownNight.screenshot().pngRepresentation, ownBand, "Changing the accent must preserve the first parent's band")
        XCTAssertEqual(otherNight.screenshot().pngRepresentation, otherBand, "Changing the accent must preserve the second parent's band")
        openStay()
        try assertTheme(adjust, fill: berry, ink: 255)
        keepScreenshot(app.screenshot(), named: "Stay details with Light Berry accent")
        app.buttons["calendar-stay-close"].tap()
        app.tabBars.buttons["Calendar"].tap()

        app.tabBars.buttons["Meals"].tap()
        let addMeal = app.buttons["Add meal"]
        try assertTheme(addMeal, fill: berry, ink: 255)
        addMeal.press(forDuration: 2)
        let save = app.buttons["Save"]
        XCTAssertTrue(save.waitForExistence(timeout: 5))
        XCTAssertFalse(save.isEnabled)
        let disabled = try buttonColors(save, fill: [230, 230, 230], ink: 92)
        XCTAssertGreaterThan(disabled.fill, 0.32, "Incomplete meal should show a muted surface")
        XCTAssertGreaterThan(disabled.ink, 0.002, "Disabled Save should retain a readable label")
        let food = app.descendants(matching: .any)["meal-foods"].firstMatch
        food.tap()
        food.typeText("Apples")
        XCTAssertTrue(save.isEnabled)
        try assertTheme(save, fill: berry, ink: 255)
        app.buttons["Cancel"].tap()

        for (tab, action) in [("School", "Add update"), ("Stories", "Add story")] {
            app.tabBars.buttons[tab].tap()
            try assertTheme(app.buttons[action].firstMatch, fill: berry, ink: 255)
        }

        selectAppearance("Dark", hue: "Fern")
        openStay()
        try assertTheme(adjust, fill: fern, ink: 0)
        keepScreenshot(app.screenshot(), named: "Stay details with Dark Fern accent")
        app.buttons["calendar-stay-close"].tap()
        app.tabBars.buttons["Calendar"].tap()

        app.openFamilySettings()
        let delete = app.buttons["Delete account"]
        revealFully(delete, in: app, towardEnd: true)
        XCTAssertGreaterThan(try buttonColors(delete, fill: fern, ink: 0).red, 0.002)

        selectAppearance("Auto")
        openStay()
        try assertTheme(adjust, fill: berry, ink: 255)
        XCUIDevice.shared.appearance = .dark
        waitForSystemTransition(fill: fern, ink: 0)
        XCUIDevice.shared.appearance = .light
        waitForSystemTransition(fill: berry, ink: 255)
    }
}
