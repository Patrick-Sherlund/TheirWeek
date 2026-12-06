import XCTest

final class HandoffAccessibilityTests: XCTestCase {
    private func launch(asAlexis: Bool, largeText: Bool = false, example: String? = nil, appearance: String = "Light",
                        incomingHandoff: Bool = false) -> XCUIApplication {
        continueAfterFailure = false
        let family = UUID()
        let app = XCUIApplication()
        app.launchEnvironment = [
            "TW_TEST_RUN": family.uuidString, "TW_TEST_SKIP_SETUP": "1", "TW_TEST_JOINED_FAMILY": "1",
            "TW_TEST_CALENDAR_NOVEMBER": "1", "TW_TEST_CALENDAR_NOW": "2026-11-27T12:00:00Z",
            "TW_TEST_SIBLING_STAY": "handoffs", "TW_TEST_SWAP_RECIPIENT": asAlexis ? "1" : "0"
        ]
        app.launchEnvironment["TW_TEST_HANDOFF_CASE"] = example
        if incomingHandoff { app.launchEnvironment["TW_TEST_HANDOFF_PENDING_ON_REFRESH"] = "1" }
        for suffix: UInt8 in [1, 3] {
            var bytes = family.uuid
            bytes.15 ^= suffix
            let key = "-appearance." + UUID(uuid: bytes).uuidString.lowercased()
            app.launchArguments += [key + ".mode", appearance]
        }
        if largeText { app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"] }
        app.launchCalendar()
        return app
    }

    private func bringIntoView(_ element: XCUIElement, app: XCUIApplication) {
        for _ in 0..<35 where !element.isHittable {
            let below = element.frame.midY > app.frame.midY
            let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.52, dy: below ? 0.55 : 0.39))
            let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.52, dy: below ? 0.36 : 0.55))
            start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.1)
        }
        XCTAssertTrue(element.isHittable, element.debugDescription)
    }

    private func openEditor(_ app: XCUIApplication, dateKey: String = "2026-11-27") {
        let date = app.buttons["calendar-day-" + dateKey]
        XCTAssertTrue(date.waitForExistence(timeout: 8))
        bringIntoView(date, app: app)
        date.tap()
        let adjust = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'calendar-day-adjust-'")).firstMatch
        XCTAssertTrue(adjust.waitForExistence(timeout: 5))
        bringIntoView(adjust, app: app)
        adjust.tap()
        let segment = app.segmentedControls["swap-request-type"].buttons["Pickup/drop-off"]
        if segment.waitForExistence(timeout: 1) {
            segment.tap()
        } else {
            app.buttons["swap-request-type"].tap()
            app.buttons["Pickup/drop-off"].tap()
        }
        XCTAssertTrue(app.buttons["handoff-send"].waitForExistence(timeout: 5))
    }

    func testAlexisStagesFieldsAndDelegatesPickupInLightMode() throws {
        let old = XCUIDevice.shared.appearance
        defer { XCUIDevice.shared.appearance = old }
        XCUIDevice.shared.appearance = .light
        let app = launch(asAlexis: true)
        openEditor(app)
        let send = app.buttons["handoff-send"]
        XCTAssertEqual(send.label, "Send request to Patrick")
        XCTAssertFalse(send.isEnabled)
        let location = app.buttons["handoff-field-location"]
        bringIntoView(location, app: app)
        location.tap()
        app.buttons["School entrance"].tap()
        app.buttons["handoff-field-cancel"].tap()
        XCTAssertFalse(send.isEnabled)
        XCTAssertEqual(location.value as? String, "Current Alexis’s home. Proposed Alexis’s home.")
        location.tap()
        app.buttons["School entrance"].tap()
        app.buttons["handoff-field-done"].tap()
        XCTAssertTrue(send.isEnabled)
        location.tap()
        app.buttons["Clear location"].tap()
        XCTAssertFalse(app.buttons["Clear location"].exists)
        let entry = app.textFields["handoff-location-entry"]
        XCTAssertTrue(entry.exists)
        entry.tap()
        entry.typeText("East entrance")
        XCTAssertTrue(app.buttons["handoff-field-done"].isHittable)
        app.buttons["handoff-field-done"].tap()
        XCTAssertEqual(location.value as? String, "Current Alexis’s home. Proposed East entrance.")
        let adult = app.buttons["handoff-field-actor"]
        bringIntoView(adult, app: app)
        adult.tap()
        let morgan = app.buttons["Morgan"]
        XCTAssertTrue(morgan.waitForExistence(timeout: 3))
        XCTAssertTrue(app.buttons["Patrick"].exists)
        XCTAssertFalse(app.buttons["Alexis"].exists)
        morgan.tap()
        XCTAssertEqual(adult.value as? String, "Current Patrick. Proposed Morgan.")
        let time = app.buttons["handoff-field-time"]
        let originalTime = time.value as? String
        XCTAssertTrue(originalTime?.contains("9:00") == true)
        time.tap()
        XCTAssertTrue(app.datePickers["handoff-time-wheel"].waitForExistence(timeout: 3))
        app.buttons["handoff-field-cancel"].tap()
        XCTAssertEqual(time.value as? String, originalTime)
        XCTAssertTrue(send.isHittable)
    }

    func testDropoffDateAndTimeCancelRestoreAgreedValues() {
        let old = XCUIDevice.shared.appearance
        defer { XCUIDevice.shared.appearance = old }
        XCUIDevice.shared.appearance = .dark
        let app = launch(asAlexis: false, appearance: "Dark")
        openEditor(app, dateKey: "2026-11-29")
        XCTAssertTrue(app.staticTexts["Change drop-off"].exists)
        let summary = app.descendants(matching: .any).matching(identifier: "handoff-summary").firstMatch
        XCTAssertTrue(summary.label.contains("Patrick drops off with Alexis"))
        XCTAssertTrue(summary.label.contains("Sun, Nov 29"))
        let editor = XCTAttachment(screenshot: app.screenshot())
        editor.name = "compact-dropoff-editor"
        editor.lifetime = .keepAlways
        add(editor)
        let date = app.buttons["handoff-field-date"]
        let originalDate = date.value as? String
        date.tap()
        XCTAssertTrue(app.navigationBars["Drop-off date"].waitForExistence(timeout: 4))
        app.buttons["handoff-date-2026-11-30"].tap()
        let picker = XCTAttachment(screenshot: app.screenshot())
        picker.name = "compact-dropoff-date"
        picker.lifetime = .keepAlways
        add(picker)
        app.buttons["handoff-field-cancel"].tap()
        XCTAssertEqual(date.value as? String, originalDate)
        let time = app.buttons["handoff-field-time"]
        let originalTime = time.value as? String
        time.tap()
        app.pickerWheels.firstMatch.adjust(toPickerWheelValue: "10")
        app.buttons["handoff-field-cancel"].tap()
        XCTAssertEqual(time.value as? String, originalTime)
        XCTAssertFalse(app.buttons["handoff-send"].isEnabled)

        let children = app.buttons["handoff-children"]
        let rows = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'handoff-child-'"))
        children.tap()
        for child in ["Elijah", "Jordon", "Julio"] { rows.matching(NSPredicate(format: "label == %@", child)).firstMatch.tap() }
        app.buttons["handoff-field-cancel"].tap()
        XCTAssertTrue(children.label.contains("All 4 children"))
        children.tap()
        for child in ["Elijah", "Jordon", "Julio"] { rows.matching(NSPredicate(format: "label == %@", child)).firstMatch.tap() }
        app.buttons["handoff-field-done"].tap()
        XCTAssertTrue(children.label.contains("Everett"))
        children.tap()
        rows.matching(NSPredicate(format: "label == 'Elijah'")).firstMatch.tap()
        app.buttons["handoff-field-done"].tap()
        XCTAssertTrue(children.label.contains("Everett and Elijah"))
        XCTAssertTrue(summary.label.contains("Patrick drops off with Alexis"))
        XCTAssertFalse(app.buttons["handoff-send"].isEnabled)
    }

    func testNewPendingConflictCanExcludeOneChildAndKeepEditedTime() throws {
        let app = launch(asAlexis: false, incomingHandoff: true)
        openEditor(app)
        let time = app.buttons["handoff-field-time"]
        time.tap()
        app.pickerWheels.firstMatch.adjust(toPickerWheelValue: "10")
        app.buttons["handoff-field-done"].tap()
        let send = app.buttons["handoff-send"]
        XCTAssertTrue(send.isEnabled)
        let run = try XCTUnwrap(app.launchEnvironment["TW_TEST_RUN"]).lowercased()
        let signal = CFNotificationName(("app.theirweek.test.pending-handoff." + run) as CFString)
        CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(), signal, nil, nil, true)
        let conflict = app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Everett' AND label CONTAINS 'pending schedule request'")).firstMatch
        XCTAssertTrue(conflict.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(send.isEnabled)
        let children = app.buttons["handoff-children"]
        children.tap()
        let everett = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'handoff-child-' AND label CONTAINS 'Everett'")).firstMatch
        XCTAssertTrue(everett.isSelected)
        XCTAssertTrue(everett.isEnabled)
        everett.tap()
        XCTAssertFalse(everett.isEnabled)
        app.buttons["handoff-select-all"].tap()
        XCTAssertFalse(everett.isSelected)
        app.buttons["handoff-field-done"].tap()
        XCTAssertTrue(children.label.contains("Elijah"))
        XCTAssertFalse(children.label.contains("Everett"))
        XCTAssertTrue((time.value as? String)?.contains("Proposed 10:00") == true)
        XCTAssertTrue(send.isEnabled)
        send.tap()
        XCTAssertTrue(app.staticTexts["handoff-sent-confirmation"].waitForExistence(timeout: 5))
    }

    func testNewReservationWhileCombinedReviewIsOpenKeepsUnblockedChildren() throws {
        let app = launch(asAlexis: false, incomingHandoff: true)
        openEditor(app)
        app.buttons["handoff-field-date"].tap()
        app.buttons["handoff-date-2026-11-28"].tap()
        app.buttons["handoff-field-done"].tap()
        app.buttons["handoff-change-nights"].tap()
        let send = app.buttons["combined-handoff-send"]
        XCTAssertTrue(send.isEnabled)
        let run = try XCTUnwrap(app.launchEnvironment["TW_TEST_RUN"]).lowercased()
        let signal = CFNotificationName(("app.theirweek.test.pending-handoff." + run) as CFString)
        CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(), signal, nil, nil, true)
        let stale = NSPredicate(format: "label CONTAINS 'Everett' AND label CONTAINS 'pending'")
        XCTAssertTrue(app.staticTexts.matching(stale).firstMatch.waitForExistence(timeout: 8))
        XCTAssertFalse(send.isEnabled)
        app.buttons["swap-selection-back"].tap()
        XCTAssertFalse(app.buttons["handoff-change-nights"].exists)
        XCTAssertFalse(app.descendants(matching: .any).matching(identifier: "handoff-overnight-warning").firstMatch.exists)
        XCTAssertTrue(app.staticTexts.matching(stale).firstMatch.exists)
        app.buttons["handoff-children"].tap()
        let everett = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'handoff-child-' AND label CONTAINS 'Everett'")).firstMatch
        XCTAssertTrue(everett.isSelected)
        everett.tap()
        app.buttons["handoff-field-done"].tap()
        let warning = app.descendants(matching: .any).matching(identifier: "handoff-overnight-warning").firstMatch
        XCTAssertTrue(warning.waitForExistence(timeout: 4))
        XCTAssertTrue(["Elijah", "Jordon", "Julio"].allSatisfy(warning.label.contains), warning.label)
        XCTAssertFalse(warning.label.contains("Everett"), warning.label)
        app.buttons["handoff-change-nights"].tap()
        XCTAssertTrue(send.isEnabled)
        let children = app.descendants(matching: .any).matching(identifier: "combined-handoff-children").firstMatch
        XCTAssertFalse(children.label.contains("Everett"))
        XCTAssertTrue(["Elijah", "Jordon", "Julio"].allSatisfy(children.label.contains))
    }

    func testOneChildHandoffShowsStaticChildAndUsesThatSchedule() {
        let app = launch(asAlexis: false, example: "single")
        openEditor(app)
        XCTAssertFalse(app.buttons["handoff-children"].exists)
        let child = app.descendants(matching: .any).matching(identifier: "handoff-children").firstMatch
        XCTAssertTrue(child.label.contains("Everett"))
        app.buttons["handoff-field-date"].tap()
        XCTAssertTrue(app.staticTexts["Agreed schedule · Everett"].waitForExistence(timeout: 3))
        let later = app.buttons["handoff-date-2026-11-28"]
        later.tap()
        XCTAssertTrue(later.isSelected)
        app.buttons["handoff-field-cancel"].tap()
        XCTAssertFalse(app.buttons["handoff-send"].isEnabled)
        XCTAssertTrue((app.buttons["handoff-field-date"].value as? String)?.contains("Proposed Fri, Nov 27") == true)
    }

    func testManuallyExpandedHandoffEditorKeepsItsHeightAfterFieldDismissal() {
        let app = launch(asAlexis: false)
        openEditor(app)
        let nav = app.navigationBars["Adjust schedule"]
        let back = app.buttons["swap-selection-back"]
        let compactTop = nav.frame.minY
        let screen = app.coordinate(withNormalizedOffset: .zero)
        let grabber = screen.withOffset(.init(dx: app.frame.midX, dy: back.frame.minY - 12))
        let top = screen.withOffset(.init(dx: app.frame.midX, dy: 70))
        grabber.press(forDuration: 0.1, thenDragTo: top, withVelocity: .fast, thenHoldForDuration: 0.1)
        let expandedTop = nav.frame.minY
        XCTAssertLessThan(expandedTop, compactTop - 30)
        XCTAssertLessThan(expandedTop, app.frame.height * 0.2)

        let location = app.buttons["handoff-field-location"]
        let original = location.value as? String
        location.tap()
        app.buttons["School entrance"].tap()
        let fieldNav = app.navigationBars["Pickup location"]
        XCTAssertGreaterThan(fieldNav.frame.minY, expandedTop)
        screen.withOffset(.init(dx: app.frame.midX, dy: fieldNav.frame.minY - 24)).tap()
        XCTAssertTrue(location.waitForExistence(timeout: 5))
        XCTAssertEqual(location.value as? String, original)
        XCTAssertEqual(nav.frame.minY, expandedTop, accuracy: 2)

        location.tap()
        app.buttons["School entrance"].tap()
        app.buttons["handoff-field-done"].tap()
        XCTAssertTrue(location.waitForExistence(timeout: 5))
        XCTAssertTrue((location.value as? String)?.contains("Proposed School entrance") == true)
        XCTAssertEqual(nav.frame.minY, expandedTop, accuracy: 2)
    }

    func testMaximumTextPreservesLabeledComparisonAndSelectedDate() throws {
        let app = launch(asAlexis: false, largeText: true)
        openEditor(app)
        let date = app.buttons["handoff-field-date"]
        bringIntoView(date, app: app)
        XCTAssertEqual(date.label, "Change pickup date")
        XCTAssertTrue((date.value as? String)?.contains("Proposed Fri, Nov 27") == true)
        date.tap()
        let gridDate = app.buttons["handoff-date-2026-11-28"]
        XCTAssertTrue(gridDate.waitForExistence(timeout: 5))
        bringIntoView(gridDate, app: app)
        XCTAssertTrue(gridDate.label.contains("Saturday"))
        XCTAssertTrue(gridDate.label.contains("Patrick"))
        gridDate.tap()
        XCTAssertTrue(gridDate.isSelected)
        let done = app.buttons["handoff-field-done"]
        XCTAssertTrue(done.isHittable)
        done.tap()
        let conflict = app.buttons["handoff-change-nights"]
        XCTAssertTrue(conflict.waitForExistence(timeout: 4))
        XCTAssertEqual(conflict.label, "Review Friday night")
        XCTAssertTrue(conflict.isEnabled && conflict.isHittable)
        XCTAssertFalse(app.buttons["handoff-send"].exists)
        let warning = app.descendants(matching: .any).matching(identifier: "handoff-overnight-warning").firstMatch
        bringIntoView(warning, app: app)
        XCTAssertTrue(warning.label.contains("Friday night would change"))
        XCTAssertTrue(warning.label.contains("All 4 children"))
        XCTAssertGreaterThanOrEqual(conflict.frame.height, 44)
        try app.performAccessibilityAudit(for: [.elementDetection, .sufficientElementDescription])
        conflict.tap()
        let sendCombined = app.buttons["combined-handoff-send"]
        XCTAssertTrue(sendCombined.waitForExistence(timeout: 4))
        XCTAssertTrue(sendCombined.isHittable)
        XCTAssertTrue(sendCombined.isEnabled)
        try app.performAccessibilityAudit(for: [.elementDetection, .sufficientElementDescription])
        app.buttons["swap-selection-back"].tap()
        XCTAssertTrue(conflict.waitForExistence(timeout: 4))
        XCTAssertTrue((date.value as? String)?.contains("Proposed Sat, Nov 28") == true)
    }
    #if compiler(>=6.4)
    @MainActor func testVoiceOverSpeaksCurrentProposedAndChildren() throws {
        guard #available(iOS 27, *) else { throw XCTSkip("VoiceOver automation requires iOS 27.") }
        let app = launch(asAlexis: false)
        openEditor(app)
        let service = XCUIDevice.shared.voiceOverService
        let enabled = service.isEnabled
        addTeardownBlock { @MainActor in
            if !enabled && service.isEnabled { try service.disable() }
        }
        if !enabled { try service.enable() }
        let children = app.buttons["handoff-children"]
        children.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.5)).tap()
        let childSpeech = try service.currentSpeech().utterance.lowercased()
        XCTAssertTrue(childSpeech.contains("children"), childSpeech)
        let date = app.buttons["handoff-field-date"]
        date.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.5)).tap()
        let dateSpeech = try service.currentSpeech().utterance.lowercased()
        XCTAssertTrue(dateSpeech.contains("change pickup date") && dateSpeech.contains("current") &&
                      dateSpeech.contains("proposed") && dateSpeech.contains("27"), dateSpeech)
        let timeSpeech = try service.moveForward().utterance.lowercased()
        XCTAssertTrue(timeSpeech.contains("change pickup time") && (timeSpeech.contains("9") || timeSpeech.contains("nine")), timeSpeech)
        let speech = XCTAttachment(string: [childSpeech, dateSpeech, timeSpeech].joined(separator: "\n"))
        speech.name = "Handoff editor VoiceOver"
        speech.lifetime = .keepAlways
        add(speech)
    }
    #endif

}
