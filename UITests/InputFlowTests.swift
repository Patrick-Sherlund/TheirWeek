import XCTest
import UIKit

final class InputFlowTests: XCTestCase {
    override func setUpWithError() throws {
        try super.setUpWithError()
        continueAfterFailure = false
    }

    private func openChildren(largeText: Bool = false) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment["TW_TEST_RUN"] = UUID().uuidString
        if largeText {
            app.launchArguments = ["-UIPreferredContentSizeCategoryName", UIContentSizeCategory.accessibilityExtraExtraExtraLarge.rawValue]
        }
        app.launchEnvironment["TW_TEST_DEVICE_WORKSPACE"] = "1"
        app.launch()
        XCTAssertTrue(app.staticTexts["Add your children"].waitForExistence(timeout: 6))
        return app
    }

    private func capture(_ name: String, in app: XCUIApplication) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func reveal(_ element: XCUIElement, in app: XCUIApplication, towardEnd: Bool = true) {
        let content = app.scrollViews.firstMatch
        let screenOrigin = app.coordinate(withNormalizedOffset: .zero)
        for _ in 0..<8 where !element.isHittable {
            let keyboard = app.keyboards.firstMatch
            let top = max(content.frame.minY, 44)
            let bottom = min(content.frame.maxY, keyboard.exists ? keyboard.frame.minY : app.frame.maxY - 36)
            let high = screenOrigin.withOffset(CGVector(dx: app.frame.width * 0.46, dy: top + (bottom - top) * 0.2))
            let low = screenOrigin.withOffset(CGVector(dx: app.frame.width * 0.46, dy: top + (bottom - top) * 0.86))
            if towardEnd { low.press(forDuration: 0.08, thenDragTo: high) }
            else { high.press(forDuration: 0.08, thenDragTo: low) }
        }
        XCTAssertTrue(element.isHittable, element.debugDescription)
    }

    private func typeName(_ given: String, _ family: String, in app: XCUIApplication) {
        let first = app.textFields["child-first-name"]
        let last = app.textFields["child-last-name"]
        reveal(first, in: app)
        first.tap()
        first.typeText(given + "\n")
        XCTAssertTrue(app.keyboards.buttons["Done"].waitForExistence(timeout: 5))
        last.typeText(family + "\n")
    }

    private func checkActionAboveSoftwareKeyboard(_ action: XCUIElement, in app: XCUIApplication, focusedField: XCUIElement) {
        let keyboard = app.keyboards.firstMatch
        let visible = NSPredicate { _, _ in
            keyboard.exists && keyboard.frame.intersection(app.frame).height > 100
        }
        // XCTest typing can minimize the software keyboard as a hardware keyboard would.
        if !visible.evaluate(with: keyboard) { focusedField.tap() }
        let appeared = XCTNSPredicateExpectation(predicate: visible, object: keyboard)
        XCTAssertEqual(XCTWaiter.wait(for: [appeared], timeout: 5), .completed, keyboard.debugDescription)
        reveal(action, in: app)
        XCTAssertTrue(visible.evaluate(with: keyboard))
        XCTAssertLessThanOrEqual(action.frame.maxY, keyboard.frame.minY + 2)
    }

    private func cornerBrightness(_ screenshot: XCUIScreenshot) throws -> Double {
        let frame = try XCTUnwrap(screenshot.image.cgImage)
        let point = CGRect(x: 2, y: frame.height / 3, width: 1, height: 1)
        let single = try XCTUnwrap(frame.cropping(to: point))
        var rgba = [UInt8](repeating: 0, count: 4)
        return try rgba.withUnsafeMutableBytes { bytes in
            let context = try XCTUnwrap(CGContext(data: bytes.baseAddress, width: 1, height: 1, bitsPerComponent: 8,
                bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.draw(single, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            return (Double(bytes[0]) + Double(bytes[1]) + Double(bytes[2])) / (3 * 255)
        }
    }

    @MainActor
    func testFirstLaunchIsLightOnDarkDeviceAndOneChildSavesInOneTap() throws {
        let original = XCUIDevice.shared.appearance
        defer { XCUIDevice.shared.appearance = original }
        XCUIDevice.shared.appearance = .dark
        let app = openChildren()
        let first = app.textFields["child-first-name"]
        let last = app.textFields["child-last-name"]
        let save = app.buttons["Save and continue"]
        let add = app.buttons["Add another child"]
        XCTAssertTrue(app.staticTexts["Family setup"].exists)
        XCTAssertTrue(app.staticTexts["Child 1"].exists)
        XCTAssertTrue(app.staticTexts["Enter a first and last name to continue or add another child."].exists)
        XCTAssertFalse(app.buttons["Back"].exists)
        XCTAssertEqual(first.label, "First name")
        XCTAssertEqual(last.label, "Last name")
        XCTAssertLessThan(first.frame.maxY, last.frame.minY)
        XCTAssertTrue(save.exists && add.exists)
        XCTAssertTrue(app.buttons["Skip for now"].isEnabled)
        XCTAssertFalse(save.isEnabled)
        XCTAssertFalse(add.isEnabled)
        XCTAssertFalse(app.keyboards.firstMatch.exists)
        XCTAssertGreaterThan(try cornerBrightness(app.screenshot()), 0.85)
        capture("Empty child setup in light mode", in: app)
        try app.performAccessibilityAudit(for: [.sufficientElementDescription, .textClipped])

        reveal(first, in: app)
        first.tap()
        first.typeText("Mary Ann\n")
        XCTAssertTrue(app.keyboards.buttons["Done"].waitForExistence(timeout: 5))
        XCTAssertFalse(save.isEnabled)
        XCTAssertFalse(add.isEnabled)
        last.typeText(" ")
        XCTAssertFalse(save.isEnabled)
        last.typeText("Lee-Wong")
        XCTAssertTrue(save.isEnabled)
        XCTAssertTrue(add.isEnabled)
        last.typeText("\n")
        save.tap()
        XCTAssertTrue(app.staticTexts["Add a co-parent"].waitForExistence(timeout: 5))
        app.terminate()
        app.launch()
        XCTAssertTrue(app.buttons["Back"].waitForExistence(timeout: 5))
        app.buttons["Back"].tap()
        XCTAssertEqual(app.buttons.matching(identifier: "Edit Mary Ann").count, 1)
    }

    private func listEverett(in app: XCUIApplication) {
        typeName("Everett", "Sherlund", in: app)
        let add = app.buttons["Add another child"]
        reveal(add, in: app)
        add.tap()
        XCTAssertTrue(app.staticTexts["Child 2"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Edit Everett"].exists)
        XCTAssertTrue(app.staticTexts["Add another child, or continue with Everett."].exists)
        XCTAssertGreaterThanOrEqual(app.buttons["Cancel"].frame.height, 44)
        XCTAssertFalse(app.buttons["Skip for now"].exists)
        XCTAssertFalse(app.keyboards.firstMatch.exists)
        XCTAssertTrue(app.buttons["Save and continue"].isEnabled)
        XCTAssertFalse(add.isEnabled)
    }

    private func saveAndCheckStoredChildren(_ names: [String], in app: XCUIApplication) {
        let save = app.buttons["Save and continue"]
        reveal(save, in: app)
        save.tap()
        XCTAssertTrue(app.staticTexts["Add a co-parent"].waitForExistence(timeout: 5))
        app.terminate()
        app.launch()
        XCTAssertTrue(app.buttons["Back"].waitForExistence(timeout: 5))
        app.buttons["Back"].tap()
        XCTAssertTrue(app.staticTexts["Add your children"].waitForExistence(timeout: 5))
        let listed = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Edit "))
        XCTAssertEqual(listed.count, names.count)
        for name in names {
            XCTAssertEqual(app.buttons.matching(identifier: "Edit \(name)").count, 1)
        }
        XCTAssertFalse(app.textFields["child-first-name"].exists)
        XCTAssertFalse(app.buttons["Skip for now"].exists)
    }

    func testContinueWithEverettAndBlankSibling() throws {
        let app = openChildren()
        listEverett(in: app)
        let row = app.buttons["Edit Everett"]
        XCTAssertGreaterThanOrEqual(row.frame.height, 44)
        capture("Everett listed with empty sibling in light mode", in: app)
        try app.performAccessibilityAudit(for: [.sufficientElementDescription, .textClipped])
        saveAndCheckStoredChildren(["Everett"], in: app)
    }

    func testEditListedChildPreservesPartialSiblingAndSavesTwoExactlyOnce() {
        let app = openChildren()
        listEverett(in: app)
        let first = app.textFields["child-first-name"]
        let last = app.textFields["child-last-name"]
        let save = app.buttons["Save and continue"]
        let add = app.buttons["Add another child"]
        reveal(first, in: app)
        first.tap()
        first.typeText("Sam\n")
        last.typeText("\n")
        XCTAssertTrue(app.staticTexts["Enter both names, or cancel to continue."].exists)
        XCTAssertFalse(save.isEnabled)
        XCTAssertFalse(add.isEnabled)
        let row = app.buttons["Edit Everett"]
        reveal(app.staticTexts["Family setup"], in: app, towardEnd: false)
        XCTAssertTrue(row.isHittable)
        // Use the name end of the row, away from its visible Edit label.
        self.add(XCTAttachment(screenshot: app.screenshot()))
        row.coordinate(withNormalizedOffset: CGVector(dx: 0.15, dy: 0.5)).tap()
        XCTAssertTrue(app.buttons["Remove child"].waitForExistence(timeout: 5))
        XCTAssertEqual(first.value as? String, "Everett")
        XCTAssertEqual(last.value as? String, "Sherlund")
        XCTAssertFalse(app.buttons["Cancel"].exists)
        reveal(first, in: app)
        first.tap()
        first.typeText(" Lee\n")
        last.typeText("\n")
        let done = app.buttons["Done"]
        reveal(done, in: app, towardEnd: false)
        done.tap()
        XCTAssertEqual(first.value as? String, "Sam")
        XCTAssertTrue(app.buttons["Edit Everett Lee"].exists)
        XCTAssertTrue(app.staticTexts["Enter both names, or cancel to continue."].exists)
        XCTAssertFalse(save.isEnabled)
        reveal(last, in: app)
        last.tap()
        last.typeText("Sherlund\n")
        XCTAssertTrue(save.isEnabled)
        XCTAssertTrue(add.isEnabled)
        XCTAssertTrue(app.staticTexts["Add another child, or continue with both children."].exists)
        saveAndCheckStoredChildren(["Everett Lee", "Sam"], in: app)
    }

    func testCancelPartialSiblingDismissesKeyboardAndReopensEmptyForm() {
        let app = openChildren()
        listEverett(in: app)
        let first = app.textFields["child-first-name"]
        let last = app.textFields["child-last-name"]
        let cancel = app.buttons["Cancel"]
        reveal(first, in: app)
        first.tap()
        first.typeText("Nora")
        XCTAssertTrue(app.keyboards.firstMatch.exists)
        XCTAssertFalse(app.buttons["Remove child"].exists)
        XCTAssertTrue(app.staticTexts["Enter both names, or cancel to continue."].exists)
        let save = app.buttons["Save and continue"]
        let add = app.buttons["Add another child"]
        XCTAssertFalse(save.isEnabled)
        XCTAssertFalse(add.isEnabled)
        reveal(cancel, in: app, towardEnd: false)
        cancel.tap()
        XCTAssertFalse(app.keyboards.firstMatch.exists)
        XCTAssertFalse(first.exists)
        XCTAssertFalse(app.staticTexts["Child 2"].exists)
        XCTAssertTrue(app.buttons["Edit Everett"].exists)
        XCTAssertTrue(app.staticTexts["Add another child, or continue with Everett."].exists)
        XCTAssertTrue(save.isEnabled)
        XCTAssertTrue(add.isEnabled)
        reveal(add, in: app)
        add.tap()
        XCTAssertTrue(app.staticTexts["Child 2"].exists)
        XCTAssertEqual(first.value as? String ?? "", "")
        XCTAssertEqual(last.value as? String ?? "", "")
        XCTAssertTrue(save.isEnabled)
        XCTAssertFalse(add.isEnabled)

        reveal(first, in: app)
        first.tap()
        first.typeText("Nora\n")
        last.typeText("Sherlund")
        checkActionAboveSoftwareKeyboard(add, in: app, focusedField: last)
        add.tap()
        XCTAssertTrue(app.staticTexts["Child 3"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Add another child, or continue with the children listed."].exists)
        XCTAssertTrue(save.isEnabled)
        XCTAssertFalse(add.isEnabled)
        saveAndCheckStoredChildren(["Everett", "Nora"], in: app)
    }

    func testRemovingLastListedChildRestoresInitialSetupAndSkip() {
        let app = openChildren()
        listEverett(in: app)
        let edit = app.buttons["Edit Everett"]
        reveal(edit, in: app, towardEnd: false)
        edit.tap()
        let remove = app.buttons["Remove child"]
        reveal(remove, in: app)
        remove.tap()
        XCTAssertTrue(app.staticTexts["Child 1"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Enter a first and last name to continue or add another child."].exists)
        XCTAssertFalse(edit.exists)
        XCTAssertFalse(app.buttons["Add another child"].isEnabled)
        XCTAssertFalse(app.buttons["Save and continue"].isEnabled)
        let skip = app.buttons["Skip for now"]
        reveal(skip, in: app, towardEnd: false)
        skip.tap()
        XCTAssertTrue(app.staticTexts["Add a co-parent"].waitForExistence(timeout: 5))
    }

    func testSkipUntouchedAndConfirmBeforeDiscardingFirstNameEntry() {
        let app = openChildren()
        let skip = app.buttons["Skip for now"]
        skip.tap()
        XCTAssertTrue(app.staticTexts["Add a co-parent"].waitForExistence(timeout: 5))
        app.buttons["Back"].tap()
        typeName("Alex", "Kim", in: app)
        reveal(skip, in: app, towardEnd: false)
        skip.tap()
        let alert = app.alerts["Discard entered names?"]
        XCTAssertTrue(alert.waitForExistence(timeout: 5))
        alert.buttons["Keep editing"].tap()
        XCTAssertEqual(app.textFields["child-first-name"].value as? String, "Alex")
        XCTAssertEqual(app.textFields["child-last-name"].value as? String, "Kim")
        skip.tap()
        alert.buttons["Discard and skip"].tap()
        XCTAssertTrue(app.staticTexts["Add a co-parent"].waitForExistence(timeout: 5))
        app.buttons["Back"].tap()
        XCTAssertFalse(app.buttons["Edit Alex"].exists)
        XCTAssertTrue(app.staticTexts["Child 1"].exists)
        XCTAssertFalse(app.buttons["Save and continue"].isEnabled)
    }

    @MainActor
    func testSavedDarkPreferenceAppliesWhenReturningToChildSetup() throws {
        let original = XCUIDevice.shared.appearance
        defer { XCUIDevice.shared.appearance = original }
        XCUIDevice.shared.appearance = .light
        let app = openChildren()
        for screen in ["Add a co-parent", "Custody schedule", "Appearance"] {
            app.buttons["Skip for now"].tap()
            XCTAssertTrue(app.descendants(matching: .any)[screen].firstMatch.waitForExistence(timeout: 5))
        }
        app.buttons["Dark"].tap()
        for screen in ["Custody schedule", "Add a co-parent", "Add your children"] {
            app.buttons["Back"].tap()
            XCTAssertTrue(app.descendants(matching: .any)[screen].firstMatch.waitForExistence(timeout: 5))
        }
        app.terminate()
        app.launch()
        XCTAssertTrue(app.staticTexts["Child 1"].waitForExistence(timeout: 6))
        XCTAssertLessThan(try cornerBrightness(app.screenshot()), 0.2)
        capture("Empty child setup with saved dark theme", in: app)
        let save = app.buttons["Save and continue"]
        XCTAssertFalse(save.isEnabled)
        listEverett(in: app)
        XCTAssertLessThan(try cornerBrightness(app.screenshot()), 0.2)
        capture("Everett listed with empty sibling in dark mode", in: app)
        let field = app.textFields["child-first-name"]
        reveal(field, in: app)
        field.tap()
        field.typeText("Mia")
        XCTAssertFalse(save.isEnabled)
        XCTAssertFalse(app.buttons["Add another child"].isEnabled)
        let cancel = app.buttons["Cancel"]
        reveal(cancel, in: app, towardEnd: false)
        cancel.tap()
        XCTAssertTrue(save.isEnabled)
        XCTAssertTrue(app.buttons["Add another child"].isEnabled)
        saveAndCheckStoredChildren(["Everett"], in: app)
    }

    func testLastNameOnlyRemainsEditableAndSaveReachableAtLargestTextSize() throws {
        let app = openChildren(largeText: true)
        let first = app.textFields["child-first-name"]
        let last = app.textFields["child-last-name"]
        capture("Child setup at largest text", in: app)
        try app.performAccessibilityAudit(for: [.sufficientElementDescription])
        reveal(last, in: app)
        last.tap()
        last.typeText("Lee\n")
        XCTAssertEqual(last.value as? String, "Lee")
        let save = app.buttons["Save and continue"]
        XCTAssertFalse(save.isEnabled)
        reveal(first, in: app, towardEnd: false)
        first.tap()
        first.typeText("Robin")
        XCTAssertTrue(app.keyboards.firstMatch.exists)
        XCTAssertTrue(save.isEnabled)
        checkActionAboveSoftwareKeyboard(save, in: app, focusedField: first)
        capture("Child setup with large keyboard and actionable save", in: app)
        save.tap()
        XCTAssertTrue(app.staticTexts["Add a co-parent"].waitForExistence(timeout: 5))
    }

    func testSiblingAtLargestTextSizeCanSaveFromOpenKeyboard() {
        let app = openChildren(largeText: true)
        listEverett(in: app)
        let first = app.textFields["child-first-name"]
        reveal(first, in: app)
        first.tap()
        first.typeText("Mia\n")
        let last = app.textFields["child-last-name"]
        last.typeText("Sherlund")
        checkActionAboveSoftwareKeyboard(app.buttons["Save and continue"], in: app, focusedField: last)
        capture("Completed sibling at largest text with keyboard", in: app)
        saveAndCheckStoredChildren(["Everett", "Mia"], in: app)
    }

    func testFamilySetupResumesAppearanceAfterSavingAndKeepsCalendar() throws {
        let app = openChildren()
        let first = app.textFields["child-first-name"]
        first.tap()
        first.typeText("Avery\n")
        app.typeText("\n")
        XCTAssertFalse(app.buttons["Save and continue"].isEnabled)
        app.textFields["child-last-name"].tap()
        app.typeText("Rivera\n")
        app.buttons["Save and continue"].tap()
        XCTAssertTrue(app.staticTexts["Add a co-parent"].waitForExistence(timeout: 5))
        let inviteFirst = app.textFields["invite-first-name"]
        inviteFirst.tap()
        inviteFirst.typeText("Jordan\n")
        app.typeText("Rivera\n")
        app.typeText("jordan@example.com\n")
        capture("Co-parent contact", in: app)
        app.buttons["invite-primary"].tap()

        let parentName = app.textFields["schedule-parent-first-name"]
        XCTAssertTrue(parentName.waitForExistence(timeout: 5))
        parentName.tap()
        // typeText can toggle the simulator's hardware keyboard while the
        // compact name sheet moves. Use the visible keyboard for this tap path.
        let keyboard = app.keyboards.firstMatch
        XCTAssertTrue(keyboard.waitForExistence(timeout: 5))
        for letter in "Morgan" {
            keyboard.keys.matching(NSPredicate(format: "label ==[c] %@", String(letter))).firstMatch.tap()
        }
        let saveName = app.buttons["schedule-parent-name-save"]
        XCTAssertTrue(saveName.isHittable)
        saveName.tap()
        XCTAssertTrue(parentName.waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Custody schedule"].waitForExistence(timeout: 5))
        app.buttons["Save schedule"].tap()
        XCTAssertTrue(app.staticTexts["Appearance"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.navigationBars["Custody calendar"].exists)
        XCTAssertTrue(app.staticTexts["custody-save-confirmation"].label.contains("Avery"))
        app.terminate()
        app.launch()
        XCTAssertTrue(app.staticTexts["Appearance"].waitForExistence(timeout: 5))
        capture("Appearance in daylight", in: app)
        app.buttons["Dark"].tap()
        XCTAssertTrue(app.buttons["Dark"].isSelected)
        capture("Appearance at night", in: app)
        app.buttons["Open TheirWeek"].tap()
        XCTAssertTrue(app.navigationBars["Calendar"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.descendants(matching: .any)["custody-key-other"].firstMatch.label.contains("Jordan"))
    }

    #if compiler(>=6.4)
    @MainActor
    func testVoiceOverReadsNameFieldsInTypingOrder() throws {
        guard #available(iOS 27, *) else { throw XCTSkip("VoiceOver automation requires iOS 27.") }
        _ = openChildren()
        let voiceOver = XCUIDevice.shared.voiceOverService
        let wasEnabled = voiceOver.isEnabled
        defer {
            if !wasEnabled {
                do { try voiceOver.disable() } catch { XCTFail(error.localizedDescription) }
            }
        }
        if !wasEnabled { try voiceOver.enable() }
        // A newly enabled device can be silent until the first navigation gesture.
        var speech: String
        do { speech = try voiceOver.currentSpeech().utterance }
        catch let error as NSError where error.domain == XCUIVoiceOverServiceErrorDomain &&
            error.code == XCUIVoiceOverService.Error.noSpeech.rawValue { speech = "" }
        for _ in 0..<15 where !speech.localizedCaseInsensitiveContains("First name") {
            speech = try voiceOver.moveForward().utterance
        }
        XCTAssertTrue(speech.localizedCaseInsensitiveContains("First name"), speech)
        XCTAssertTrue(speech.localizedCaseInsensitiveContains("text field"), speech)
        let next = try voiceOver.moveForward().utterance
        XCTAssertTrue(next.localizedCaseInsensitiveContains("Last name"), next)
        XCTAssertTrue(next.localizedCaseInsensitiveContains("text field"), next)
        for name in ["Add another child", "Save and continue"] {
            var announcement = ""
            for _ in 0..<6 where !announcement.localizedCaseInsensitiveContains(name) {
                announcement = try voiceOver.moveForward().utterance
            }
            XCTAssertTrue(announcement.localizedCaseInsensitiveContains(name), announcement)
            XCTAssertTrue(announcement.localizedCaseInsensitiveContains("dimmed") ||
                          announcement.localizedCaseInsensitiveContains("disabled"), announcement)
        }
    }
    #endif
}
