import XCTest
import UIKit

final class FamilyUpdateFlowTests: XCTestCase {
    @MainActor
    func testLogAndReuseLunchAndCheckStoryAudience() throws {
        let app = XCUIApplication()
        app.launchEnvironment["TW_TEST_RUN"] = UUID().uuidString
        app.launchEnvironment["TW_TEST_SKIP_SETUP"] = "1"
        app.launch()
        app.tabBars.buttons["Meals"].tap()
        app.buttons["Add meal"].firstMatch.tap()
        let food = app.descendants(matching: .any).matching(identifier: "meal-foods").firstMatch
        XCTAssertTrue(food.waitForExistence(timeout: 5))
        XCTAssertEqual(food.label, "Foods served")
        XCTAssertFalse(app.navigationBars.buttons["Save"].isEnabled)
        food.tap()
        let name = "Apple slices " + UUID().uuidString.prefix(6)
        food.typeText(name)
        attachScreenshot("Meal entry with keyboard focus", in: app)
        let next = app.buttons["update-next-field"]
        XCTAssertTrue(next.waitForExistence(timeout: 4))
        next.tap()
        let mealNote = app.descendants(matching: .any)["meal-note"].firstMatch
        XCTAssertEqual(mealNote.label, "Meal note (optional)")
        mealNote.typeText("Peeled today")
        app.buttons["update-done-typing"].tap()
        app.navigationBars.buttons["Save"].tap()
        XCTAssertTrue(app.staticTexts[name].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Peeled today"].exists)
        let cell = app.cells.containing(.staticText, identifier: name).firstMatch
        cell.buttons["Use again"].tap()
        XCTAssertEqual(food.value as? String, name)
        app.navigationBars.buttons["Save"].tap()
        let two = NSPredicate { _,_ in app.staticTexts.matching(identifier: name).count == 2 }
        expectation(for: two, evaluatedWith: app)
        awaitExpectations()
        app.tabBars.buttons["Stories"].tap()
        app.buttons["Add story"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["Parents only"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.navigationBars.buttons["Post"].isEnabled)
        app.navigationBars.buttons["Cancel"].tap()
        XCTAssertTrue(app.navigationBars["Stories"].exists)
    }

    @MainActor
    func testWeeklyObservationKeepsOriginalFocus() throws {
        let app = XCUIApplication()
        app.launchEnvironment["TW_TEST_RUN"] = UUID().uuidString
        app.launchEnvironment["TW_TEST_SKIP_SETUP"] = "1"
        app.launch()
        app.tabBars.buttons["School"].tap()
        app.buttons["Set learning focus"].tap()
        XCTAssertEqual(app.descendants(matching: .any)["school-focus"].firstMatch.label, "What are they working on?")
        enter("Short vowel words", field: "school-focus", in: app)
        app.navigationBars.buttons["Save"].tap()
        XCTAssertTrue(app.staticTexts["Short vowel words"].waitForExistence(timeout: 5))
        app.buttons["Add update"].firstMatch.tap()
        enter("Read cat and bat", field: "school-observation", in: app)
        attachScreenshot("Weekly observation with keyboard focus", in: app)
        app.buttons["update-next-field"].tap()
        let step = app.descendants(matching: .any)["school-next-step"].firstMatch
        XCTAssertEqual(step.label, "Next step (optional)")
        step.typeText("Try a new short word")
        app.buttons["update-done-typing"].tap()
        app.navigationBars.buttons["Save"].tap()
        XCTAssertTrue(app.staticTexts["Read cat and bat"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Next step: Try a new short word"].exists)
        app.buttons["Edit focus"].tap()
        let field = app.descendants(matching: .any).matching(identifier: "school-focus").firstMatch
        field.tap()
        field.typeText(" and blends")
        let edited = try XCTUnwrap(field.value as? String)
        XCTAssertNotEqual(edited, "Short vowel words")
        app.navigationBars.buttons["Save"].tap()
        XCTAssertTrue(app.staticTexts[edited].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Short vowel words"].exists)
    }

    @MainActor
    func testFamilyGuestSelectionAndReportReason() throws {
        let app = XCUIApplication()
        app.launchEnvironment["TW_TEST_RUN"] = UUID().uuidString
        app.launchEnvironment["TW_TEST_SKIP_SETUP"] = "1"
        app.launchEnvironment["TW_TEST_JOINED_FAMILY"] = "1"
        app.launch()
        app.tabBars.buttons["Stories"].tap()
        app.buttons["Add story"].tap()
        app.descendants(matching: .any)["Parents only"].firstMatch.tap()
        let guest = app.switches["Taylor"]
        XCTAssertTrue(guest.waitForExistence(timeout: 5))
        let switchControl = guest.switches.firstMatch
        if switchControl.exists { switchControl.tap() }
        else { guest.coordinate(withNormalizedOffset: CGVector(dx: 0.88, dy: 0.5)).tap() }
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Parents and selected guests")).firstMatch.waitForExistence(timeout: 5))
        app.navigationBars.buttons["Cancel"].tap()
        app.buttons["Open photo"].firstMatch.tap()
        app.buttons["Story options"].tap()
        app.buttons["Report story"].tap()
        let reason = app.descendants(matching: .any)["story-report-reason"].firstMatch
        XCTAssertTrue(reason.waitForExistence(timeout: 5))
        XCTAssertEqual(reason.label, "Reason for reporting")
        XCTAssertFalse(app.navigationBars.buttons["Send"].isEnabled)
        reason.tap()
        reason.typeText("Please check the picture.")
        XCTAssertTrue(app.navigationBars.buttons["Send"].isEnabled)
        attachScreenshot("Report reason with keyboard focus", in: app)
        app.buttons["update-done-typing"].tap()
        app.navigationBars.buttons["Cancel"].tap()
        XCTAssertTrue(app.navigationBars["Photo"].exists)
    }

    @MainActor
    func testUpdateInputsAtLargestTextInDarkAppearance() throws {
        let previousAppearance = XCUIDevice.shared.appearance
        XCUIDevice.shared.appearance = .dark
        defer { XCUIDevice.shared.appearance = previousAppearance }
        let app = XCUIApplication()
        let workspace = UUID().uuidString.lowercased()
        app.launchEnvironment["TW_TEST_RUN"] = workspace
        app.launchEnvironment["TW_TEST_SKIP_SETUP"] = "1"
        app.launchArguments += ["-UIPreferredContentSizeCategoryName", UIContentSizeCategory.accessibilityExtraExtraExtraLarge.rawValue,
                                "-appearance." + workspace + ".mode", "Dark"]
        app.launch()
        app.tabBars.buttons["Meals"].tap()
        app.buttons["Add meal"].firstMatch.tap()
        let food = app.descendants(matching: .any)["meal-foods"].firstMatch
        XCTAssertTrue(food.waitForExistence(timeout: 5))
        XCTAssertEqual(food.label, "Foods served")
        attachScreenshot("Meal entry at largest text", in: app)
        try auditInputs(in: app)
        let type = app.descendants(matching: .any)["meal-type"].firstMatch
        reveal(type, in: app)
        type.tap()
        app.descendants(matching: .any)["Snack"].firstMatch.tap()
        XCTAssertTrue(app.descendants(matching: .any)["meal-day"].firstMatch.exists)
        let note = app.descendants(matching: .any)["meal-note"].firstMatch
        reveal(note, in: app)
        XCTAssertEqual(note.label, "Meal note (optional)")
        app.navigationBars.buttons["Cancel"].tap()
        app.tabBars.buttons["School"].tap()
        let add = app.buttons["Add update"].firstMatch
        reveal(add, in: app)
        add.tap()
        XCTAssertTrue(app.descendants(matching: .any)["school-week-date"].firstMatch.waitForExistence(timeout: 5))
        let observation = app.descendants(matching: .any)["school-observation"].firstMatch
        reveal(observation, in: app)
        XCTAssertEqual(observation.label, "Observation")
        attachScreenshot("Weekly update at largest text", in: app)
        try auditInputs(in: app)
        app.navigationBars.buttons["Cancel"].tap()
        app.tabBars.buttons["Stories"].tap()
        app.buttons["Add story"].firstMatch.tap()
        let caption = app.descendants(matching: .any)["story-note"].firstMatch
        reveal(caption, in: app)
        XCTAssertEqual(caption.label, "Story note (optional)")
        attachScreenshot("Story entry at largest text", in: app)
        let audience = app.staticTexts["Parents only"].firstMatch
        let top = app.navigationBars.firstMatch.frame.maxY
        let viewport = CGRect(x: app.frame.minX, y: top, width: app.frame.width,
                              height: app.frame.maxY - top - 34)
        for _ in 0..<3 where !audience.exists || !viewport.contains(audience.frame) {
            app.swipeUp()
        }
        XCTAssertTrue(audience.isHittable && viewport.contains(audience.frame),
                      "The complete audience label must be readable above the home indicator.")
        attachScreenshot("Story audience at largest text", in: app)
        try auditInputs(in: app)
    }

    @MainActor private func auditInputs(in app: XCUIApplication) throws {
        try app.performAccessibilityAudit(for: [.contrast, .textClipped, .sufficientElementDescription]) { issue in
            guard issue.auditType == .contrast, let element = issue.element, element.elementType == .button else { return false }
            if ["Save", "Post"].contains(element.label), !element.isEnabled { return true }
            // The system contrast audit can flag black text on a light navigation material.
            // Only accept the native Cancel button if its rendered label independently passes.
            return element.label == "Cancel" && self.renderedTextContrast(element) >= 4.5
        }
    }

    @MainActor
    func testWrappedLastFieldsStayAboveDoneAtLargestText() throws {
        let app = XCUIApplication()
        app.launchEnvironment["TW_TEST_RUN"] = UUID().uuidString
        app.launchEnvironment["TW_TEST_SKIP_SETUP"] = "1"
        app.launchArguments += ["-UIPreferredContentSizeCategoryName", UIContentSizeCategory.accessibilityExtraExtraExtraLarge.rawValue]
        app.launch()
        app.tabBars.buttons["School"].tap()
        let add = app.buttons["Add update"].firstMatch
        reveal(add, in: app)
        add.tap()
        try assertWrappedEntry("school-next-step", text: "Read a new short word together.", in: app)
        app.navigationBars.buttons["Cancel"].tap()
        app.tabBars.buttons["Stories"].tap()
        app.buttons["Add story"].firstMatch.tap()
        try assertWrappedEntry("story-note", text: "Sam painted this blue sky today.", in: app)
    }

    @MainActor private func assertWrappedEntry(_ identifier: String, text: String, in app: XCUIApplication) throws {
        let input = app.descendants(matching: .any)[identifier].firstMatch
        reveal(input, in: app)
        input.tap()
        let initialHeight = input.frame.height
        input.typeText(text)
        let done = app.buttons["update-done-typing"]
        XCTAssertTrue(done.waitForExistence(timeout: 5))
        XCTAssertEqual(input.value as? String, text)
        XCTAssertGreaterThan(input.frame.height, initialHeight + 10, "The entered text should wrap.")
        XCTAssertLessThanOrEqual(input.frame.maxY, done.frame.minY + 2, "The last line must stay above the Done bar.")
        attachScreenshot(identifier + " wrapping above Done at largest text", in: app)
        done.tap()
    }

    @MainActor private func renderedTextContrast(_ element: XCUIElement) -> Double {
        guard let image = element.screenshot().image.cgImage, let gray = CGColorSpace(name: CGColorSpace.linearGray) else { return 0 }
        let width = 128, height = 48
        var pixels = [UInt8](repeating: 0, count: width * height)
        pixels.withUnsafeMutableBytes { buffer in
            let canvas = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                   bytesPerRow: width, space: gray, bitmapInfo: CGImageAlphaInfo.none.rawValue)
            canvas?.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        }
        // Exclude the glass button's outer stroke, corners and shadow.
        let samples = (12..<36).flatMap { y in pixels[(y * width + 24)..<(y * width + 104)] }.sorted()
        let darkest = Double(samples[samples.count / 20]) / 255
        let lightest = Double(samples[samples.count * 19 / 20]) / 255
        return (lightest + 0.05) / (darkest + 0.05)
    }

    @MainActor private func reveal(_ field: XCUIElement, in app: XCUIApplication) {
        for _ in 0..<5 where !field.isHittable { app.swipeUp() }
        XCTAssertTrue(field.isHittable)
    }

    @MainActor private func attachScreenshot(_ name: String, in app: XCUIApplication) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    #if THEIRWEEK_PICKER_WALKTHROUGH
    // Run on a dedicated simulator seeded with a synthetic photo dated November 23, 2034.
    @MainActor func testImportSyntheticPhotoAndOpenFullStory() throws {
        let app = XCUIApplication()
        app.launchEnvironment["TW_TEST_RUN"] = UUID().uuidString
        app.launchEnvironment["TW_TEST_SKIP_SETUP"] = "1"
        app.launch()
        app.tabBars.buttons["Stories"].tap()
        app.buttons["Add story"].firstMatch.tap()
        app.buttons["Choose photo"].tap()
        let fixture = app.images.matching(NSPredicate(format: "label CONTAINS %@", "November 23, 2034")).firstMatch
        if !fixture.waitForExistence(timeout: 8) { XCTFail("Seed the dedicated simulator with the dated synthetic photo before this walkthrough."); return }
        fixture.tap()
        XCTAssertTrue(app.buttons["Remove photo"].waitForExistence(timeout: 12))
        let note = app.descendants(matching: .any).matching(identifier: "story-note").firstMatch
        XCTAssertEqual(note.label, "Story note (optional)")
        note.tap()
        note.typeText("A day between homes")
        attachScreenshot("Story note with selected photo", in: app)
        app.navigationBars.buttons["Post"].tap()
        XCTAssertTrue(app.staticTexts["A day between homes"].waitForExistence(timeout: 6))
        app.buttons["Open photo"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["Photo"].waitForExistence(timeout: 6))
        XCTAssertTrue(app.images["A day between homes"].waitForExistence(timeout: 6))
        app.navigationBars.buttons["Done"].tap()
    }
    #endif

    @MainActor private func enter(_ text: String, field: String, in app: XCUIApplication) {
        let input = app.descendants(matching: .any).matching(identifier: field).firstMatch
        XCTAssertTrue(input.waitForExistence(timeout: 5))
        input.tap()
        input.typeText(text)
    }

    private func awaitExpectations() { waitForExpectations(timeout: 6) }
}

final class CoParentInvitationFlowTests: XCTestCase {
    @MainActor func testInvitationLinkCanBeReviewedWithoutReplacingTheParentsNameOrClaiming() throws {
        let app = XCUIApplication()
        app.launchEnvironment = ["TW_TEST_RUN": UUID().uuidString, "TW_TEST_AUTH": "new",
                                 "TW_TEST_PROVIDER_FIRST_NAME": "Ren", "TW_TEST_PROVIDER_LAST_NAME": "Kato"]
        app.launch()
        let link = try XCTUnwrap(URL(string: "theirweek://join?code=ABCDEFGHJK23&first=Avery&last=Lee"))
        app.open(link)
        XCTAssertTrue(app.navigationBars["Family invitation"].waitForExistence(timeout: 8))
        let close = app.navigationBars.buttons["Close"].firstMatch
        let presentedFrame = close.frame
        app.buttons["Continue with Apple"].firstMatch.tap()
        XCTAssertTrue(app.buttons["join-family-submit"].waitForExistence(timeout: 8))
        XCTAssertFalse(app.textFields["familyFirstName"].exists)
        XCTAssertFalse(app.textFields["parent-profile-first-name"].exists)
        XCTAssertFalse(app.tabBars.buttons["Calendar"].exists)
        // Switching account replaces the presentation. Its controls already
        // exist in the accessibility tree while the new sheet is sliding up.
        var previousFrame: CGRect?
        let settled = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            let frame = close.frame
            defer { previousFrame = frame }
            return close.isHittable && frame == presentedFrame && frame == previousFrame
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [settled], timeout: 5), .completed)
        close.tap()
        XCTAssertTrue(app.textFields["child-first-name"].waitForExistence(timeout: 8))
        XCTAssertNotEqual(app.textFields["child-first-name"].value as? String, "Avery")
    }

    @MainActor func testSaveFocusesFirstInvalidEntryAndKeepsOtherFieldsQuiet() {
        let app = application()
        app.launchEnvironment["TW_TEST_DEVICE_WORKSPACE"] = "1"
        app.launch()
        app.buttons["Skip for now"].tap()
        let save = app.buttons["invite-primary"]
        XCTAssertTrue(save.waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["invite-error"].exists)
        save.tap()
        XCTAssertEqual(app.staticTexts["invite-error"].label, "Enter a first name.")
        app.typeText("Alexis")
        XCTAssertEqual(app.textFields["invite-first-name"].value as? String, "Alexis")
        XCTAssertFalse(app.staticTexts["invite-error"].exists)
        reveal(save, in: app)
        save.tap()
        XCTAssertEqual(app.staticTexts["invite-error"].label, "Enter a last name.")
        app.typeText("Sherlund")
        XCTAssertEqual(app.textFields["invite-last-name"].value as? String, "Sherlund")
        XCTAssertFalse(app.staticTexts["invite-error"].exists)
    }

    @MainActor func testLocalOnboardingValidationAndSavedContact() {
        let app = application()
        app.launchEnvironment["TW_TEST_DEVICE_WORKSPACE"] = "1"
        app.launch()
        app.buttons["Skip for now"].tap()
        XCTAssertTrue(app.staticTexts["Add a co-parent"].waitForExistence(timeout: 5))
        input(app, "invite-first-name", "Alexis\n")
        input(app, "invite-last-name", "Sherlund\n")
        input(app, "invite-destination", "alexis@example.")
        XCTAssertFalse(app.staticTexts["invite-error"].exists)
        app.typeText("\n")
        XCTAssertEqual(app.staticTexts["invite-error"].label, "Complete the email address after @.")
        capture("Invalid email", in: app)
        input(app, "invite-destination", "com\n")
        XCTAssertFalse(app.staticTexts["invite-error"].exists)
        capture("Add a co-parent", in: app)
        let save = app.buttons["invite-primary"]
        XCTAssertEqual(save.label, "Save contact")
        save.tap()
        XCTAssertTrue(app.staticTexts["Custody schedule"].waitForExistence(timeout: 6))
        app.buttons["Back"].tap()
        XCTAssertEqual(app.textFields["invite-first-name"].value as? String, "Alexis")
        XCTAssertEqual(app.textFields["invite-last-name"].value as? String, "Sherlund")
        XCTAssertEqual(app.textFields["invite-destination"].value as? String, "alexis@example.com")
    }

    @MainActor func testSettingsSignInRestoresAddressAndRequiresExplicitSend() {
        let app = application(settings: true)
        app.launchEnvironment["TW_TEST_AUTH"] = "returning"
        app.launchEnvironment["TW_TEST_SINGLE_PARENT"] = "1"
        app.launchEnvironment["TW_TEST_INVITE_DELIVERY"] = "success"
        app.launch()
        openSettingsForm(app, link: "Add a co-parent")
        fill(app, address: "alexis+family@example.com")
        app.buttons["invite-connect"].tap()
        XCTAssertTrue(app.navigationBars["Family"].waitForExistence(timeout: 5))
        app.terminate()
        app.launch()
        XCTAssertTrue(app.buttons["Cancel"].waitForExistence(timeout: 8))
        app.buttons["Cancel"].tap()
        XCTAssertEqual(app.textFields["invite-destination"].value as? String, "alexis+family@example.com")
        app.buttons["invite-connect"].tap()
        app.buttons["Continue with Google"].tap()
        let primary = app.buttons["invite-primary"]
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate(format: "hittable == true"), object: primary)
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 8), .completed)
        XCTAssertEqual(primary.label, "Send invitation")
        XCTAssertEqual(app.textFields["invite-first-name"].value as? String, "Alexis")
        XCTAssertEqual(app.textFields["invite-last-name"].value as? String, "Sherlund")
        XCTAssertEqual(app.textFields["invite-destination"].value as? String, "alexis+family@example.com")
        capture("Connected filled form", in: app)
        primary.doubleTap()
        assertReceipt(app, address: "alexis+family@example.com", completion: "Done")
        capture("Invitation sent", in: app)
        app.buttons["invite-complete"].tap()
        XCTAssertTrue(app.navigationBars["Family"].waitForExistence(timeout: 6))
    }

    @MainActor func testOnboardingConnectionReturnsToFilledInvitationBeforeContinuingSetup() {
        let app = application()
        app.launchEnvironment["TW_TEST_AUTH"] = "returning"
        app.launchEnvironment["TW_TEST_SINGLE_PARENT"] = "1"
        app.launchEnvironment["TW_TEST_INVITE_DELIVERY"] = "success"
        app.launchEnvironment["TW_TEST_DEVICE_WORKSPACE"] = "1"
        app.launch()
        app.buttons["Skip for now"].tap()
        fill(app, address: "alexis+setup@example.org")
        app.buttons["invite-connect"].tap()
        XCTAssertTrue(app.navigationBars["Family"].waitForExistence(timeout: 6))
        app.terminate()
        app.launch()
        app.buttons["Continue with Google"].tap()
        XCTAssertTrue(app.staticTexts["Invite a co-parent"].waitForExistence(timeout: 7))
        XCTAssertEqual(app.textFields["invite-first-name"].value as? String, "Alexis")
        XCTAssertEqual(app.textFields["invite-last-name"].value as? String, "Sherlund")
        XCTAssertEqual(app.textFields["invite-destination"].value as? String, "alexis+setup@example.org")
        XCTAssertFalse(app.staticTexts["Invitation sent"].exists)
        capture("Connected onboarding invite", in: app)
        app.buttons["invite-primary"].tap()
        assertReceipt(app, address: "alexis+setup@example.org", completion: "Continue setup")
        capture("Onboarding invitation receipt", in: app)
    }

    @MainActor func testCompletedSoloParentCanInviteFromSettingsAndReturnThere() {
        let app = application(settings: true)
        connect(app, delivery: "success")
        app.launch()
        XCTAssertTrue(app.navigationBars["Calendar"].waitForExistence(timeout: 8))
        XCTAssertFalse(app.staticTexts["All set!"].exists)
        openSettingsForm(app, link: "Invite a co-parent")
        XCTAssertFalse(app.staticTexts["Invite a co-parent to share this calendar."].exists)
        input(app, "invite-destination", "later@example.test\n")
        app.buttons["invite-primary"].tap()
        XCTAssertTrue(app.staticTexts["Invitation sent to later@example.test."].waitForExistence(timeout: 6))
        XCTAssertTrue(app.navigationBars["Family"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["family-invitation-status"].exists)
    }

    @MainActor func testSettingsFailureAndRetryPreserveEmail() {
        let app = application(settings: true)
        connect(app, delivery: "fail-once")
        app.launch()
        openSettingsForm(app, link: "Invite a co-parent")
        input(app, "invite-destination", "alexis@example.test\n")
        app.buttons["invite-primary"].tap()
        XCTAssertTrue(app.staticTexts["invite-error"].waitForExistence(timeout: 7))
        XCTAssertEqual(app.textFields["invite-destination"].value as? String, "alexis@example.test")
        app.buttons["invite-primary"].tap()
        XCTAssertTrue(app.staticTexts["Invitation sent to alexis@example.test."].waitForExistence(timeout: 6))
        XCTAssertTrue(app.navigationBars["Family"].exists)
    }

    @MainActor func testSettingsLegacyContactAtLargeTextAndQuotaFailure() throws {
        let app = application(settings: true)
        connect(app, delivery: "quota")
        app.launchEnvironment["TW_TEST_INVITE_PHONE"] = "1"
        app.launchArguments = ["-UIPreferredContentSizeCategoryName", UIContentSizeCategory.accessibilityExtraExtraExtraLarge.rawValue]
        app.launch()
        app.openFamilySettings()
        app.buttons["Appearance"].tap()
        let dark = app.buttons["Dark"]
        reveal(dark, in: app)
        dark.tap()
        XCTAssertTrue(dark.isSelected)
        app.navigationBars.buttons.firstMatch.tap()
        openSettingsForm(app, link: "Invite a co-parent")
        let email = app.descendants(matching: .any)["invite-destination"].firstMatch
        XCTAssertEqual(email.label, "Co-parent’s email address")
        XCTAssertEqual(email.value as? String, "")
        XCTAssertFalse(app.textFields["invite-first-name"].exists)
        XCTAssertFalse(app.textFields["Mobile number"].exists)
        input(app, "invite-destination", "alexis@example.org\n")
        XCTAssertFalse(app.keyboards.firstMatch.exists)
        let primary = app.buttons["invite-primary"]
        reveal(primary, in: app)
        capture("Dark large text email form", in: app)
        try app.performAccessibilityAudit(for: [.sufficientElementDescription, .textClipped])
        primary.tap()
        XCTAssertTrue(app.staticTexts["invite-error"].waitForExistence(timeout: 5))
        XCTAssertEqual(email.value as? String, "alexis@example.org")
        XCTAssertTrue(app.staticTexts["invite-error"].label.contains("Try again after"))
        reveal(app.buttons["Maybe later"], in: app)
        capture("Quota message at large text", in: app)
    }

    @MainActor private func application(settings: Bool = false) -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["TW_TEST_RUN"] = UUID().uuidString
        if settings { app.launchEnvironment["TW_TEST_SKIP_SETUP"] = "1" }
        return app
    }

    @MainActor private func connect(_ app: XCUIApplication, delivery: String) {
        app.launchEnvironment["TW_TEST_JOINED_FAMILY"] = "1"
        app.launchEnvironment["TW_TEST_SINGLE_PARENT"] = "1"
        app.launchEnvironment["TW_TEST_INVITE_DELIVERY"] = delivery
    }

    @MainActor private func openSettingsForm(_ app: XCUIApplication, link: String) {
        app.openFamilySettings()
        app.buttons["Family"].firstMatch.tap()
        let row = app.buttons[link].firstMatch
        reveal(row, in: app)
        row.tap()
        XCTAssertTrue(app.descendants(matching: .any)["invite-destination"].firstMatch.waitForExistence(timeout: 5))
    }

    @MainActor private func fill(_ app: XCUIApplication, address: String) {
        input(app, "invite-first-name", "Alexis\n")
        input(app, "invite-last-name", "Sherlund\n")
        input(app, "invite-destination", address + "\n")
    }

    @MainActor private func assertReceipt(_ app: XCUIApplication, address: String, completion: String) {
        XCTAssertTrue(app.staticTexts["invite-status"].waitForExistence(timeout: 6))
        XCTAssertEqual(app.staticTexts["invite-status"].label, "Invitation sent")
        XCTAssertTrue(app.staticTexts["Waiting for Alexis to join."].exists)
        XCTAssertEqual(app.staticTexts["invite-receipt-email"].label, address)
        XCTAssertEqual(app.buttons["invite-complete"].label, completion)
    }

    @MainActor private func reveal(_ element: XCUIElement, in app: XCUIApplication) {
        for _ in 0..<5 where !element.isHittable { app.swipeUp() }
        XCTAssertTrue(element.isHittable)
    }

    @MainActor private func input(_ app: XCUIApplication, _ id: String, _ text: String) {
        let field = app.descendants(matching: .any)[id].firstMatch
        if !field.isHittable { reveal(field, in: app) }
        field.tap()
        field.typeText(text)
    }

    @MainActor private func capture(_ name: String, in app: XCUIApplication) {
        let item = XCTAttachment(screenshot: app.screenshot())
        item.name = name
        item.lifetime = .keepAlways
        add(item)
    }
}

#if THEIRWEEK_POSTGREST_INTEGRATION && DEBUG && targetEnvironment(simulator)
extension CoParentInvitationFlowTests {
    private struct DirectInviteFixture: Decodable {
        let code: String
        let firstName: String
        let lastName: String
        let familyName: String
    }

    @MainActor private func openWireAccount() throws -> (XCUIApplication, DirectInviteFixture) {
        let path = URL.cachesDirectory.appending(path: "TheirWeekDirectInvite.json")
        try XCTSkipUnless(FileManager.default.fileExists(atPath: path.path), "Requires a disposable direct-invitation fixture.")
        let fixture = try JSONDecoder().decode(DirectInviteFixture.self, from: Data(contentsOf: path))
        let app = application(settings: true)
        app.launchEnvironment["TW_WIRE_REVIEW"] = "1"
        app.launchArguments += ["-KeepWireAccountForLinkLaunches"]
        app.launch()
        continueAfterFailure = false
        return (app, fixture)
    }

    @MainActor func testAddressedRecipientCanCloseThenJoinFromTheSameLink() throws {
        let (app, fixture) = try openWireAccount()
        var link = URLComponents()
        link.scheme = "theirweek"
        link.host = "join"
        link.queryItems = [URLQueryItem(name: "code", value: fixture.code),
                           URLQueryItem(name: "first", value: fixture.firstName),
                           URLQueryItem(name: "last", value: fixture.lastName)]
        let url = try XCTUnwrap(link.url)
        let join = app.buttons["join-family-submit"].firstMatch
        let direct = NSPredicate(format: "label == 'Join family' AND enabled == true")
        app.open(url)
        let first = app.textFields["parent-profile-first-name"]
        let enteredName = first.waitForExistence(timeout: 3)
        if enteredName {
            first.tap()
            first.typeText("Ren\n")
            app.textFields["parent-profile-last-name"].typeText("Sato\n")
            app.buttons["parent-profile-submit"].tap()
        }
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: direct, object: join)], timeout: 8), .completed)
        capture("Addressed co-parent can choose to join", in: app)
        app.navigationBars.buttons["Close"].firstMatch.tap()
        XCTAssertTrue(app.tabBars.buttons["Family"].waitForExistence(timeout: 6))
        XCTAssertFalse(app.tabBars.buttons["Calendar"].exists)
        app.open(url)
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: direct, object: join)], timeout: 8), .completed)
        join.tap()
        XCTAssertTrue(app.tabBars.buttons["Calendar"].waitForExistence(timeout: 12))
        app.openFamilySettings()
        app.buttons["Family"].firstMatch.tap()
        if enteredName {
            XCTAssertTrue(app.staticTexts["Ren Sato"].waitForExistence(timeout: 6))
        }
        XCTAssertFalse(app.buttons["Approve"].exists)
        capture("Accepted family on the recipient iPhone", in: app)
    }

    @MainActor func testOpenSenderReceiptChangesFromWaitingToJoinedOnSync() throws {
        let (app, fixture) = try openWireAccount()
        XCTAssertTrue(app.tabBars.buttons["Calendar"].waitForExistence(timeout: 10))
        app.openFamilySettings()
        app.buttons["Family"].firstMatch.tap()
        app.buttons["Invite a co-parent"].firstMatch.tap()
        let status = app.staticTexts["invite-status"]
        XCTAssertTrue(app.staticTexts["Waiting for " + fixture.firstName + " to join."].waitForExistence(timeout: 8))
        capture("Waiting on the sender iPhone", in: app)
        let joined = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == 'Joined'"), object: status)
        XCTAssertEqual(XCTWaiter.wait(for: [joined], timeout: 120), .completed)
        XCTAssertFalse(app.buttons["Approve"].exists)
        capture("Joined on the sender iPhone", in: app)
    }
}
#endif
