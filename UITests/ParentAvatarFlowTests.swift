import CoreImage
import Vision
import XCTest

@MainActor
final class ParentAvatarFlowTests: XCTestCase {
    private let children = "Everett, Elijah, Jordon, and Julio"
    // Import the two dated QA images into Photos to exercise the system picker.
    private let portrait = "November 24, 2034"
    private let replacement = "November 23, 2034"

    func testReceiptFromBothParentsWithUploadedPortrait() throws {
        let app = familyApp()
        app.launchCalendar()
        try addPortrait(in: app)
        capture("Settings - Alexis - light", app)
        app.tabBars.buttons["Calendar"].tap()
        checkStay(in: app)
        capture("Stay details - Alexis - light", app)
        app.terminate()

        app.launchEnvironment["TW_TEST_SWAP_RECIPIENT"] = "0"
        setAppearance("Dark", app: app)
        app.launchCalendar()
        checkStay(in: app)
        capture("Stay details - Patrick - dark", app)
        app.buttons["calendar-stay-close"].tap()
        app.openFamilySettings()
        let row = profileRow(app)
        reveal(row, in: app)
        XCTAssertEqual(row.label, "Profile photo for Patrick")
        XCTAssertEqual(row.value as? String, "Initial")
        capture("Settings - Patrick - dark", app)
    }

    func testAccessibilitySizeWrapsNamesAndKeepsAdjustmentReachable() throws {
        let app = familyApp()
        app.launchCalendar()
        try addPortrait(in: app)
        app.terminate()
        setAppearance("Dark", app: app)
        app.launchArguments += ["-UIPreferredContentSizeCategoryName", UIContentSizeCategory.accessibilityExtraExtraExtraLarge.rawValue]
        app.launchCalendar()
        checkStay(in: app)
        capture("Stay details - accessibility - heading", app)
        let pickup = app.descendants(matching: .any)["stay-pickup-2026-11-27"].firstMatch
        let scroll = app.scrollViews["calendar-stay-content"]
        for _ in 0..<8 where pickup.frame.maxY > app.buttons["calendar-stay-adjust"].frame.minY {
            scroll.swipeUp()
        }
        XCTAssertLessThanOrEqual(pickup.frame.maxY, app.buttons["calendar-stay-adjust"].frame.minY + 1)
        capture("Stay details - accessibility - pickup", app)
        app.buttons["calendar-stay-close"].tap()
        app.openFamilySettings()
        let photo = profileRow(app)
        reveal(photo, in: app)
        XCTAssertEqual(photo.value as? String, "Photo set")
        capture("Settings - Alexis - accessibility", app)
    }

    func testDevicePhotoSurvivesCancellationFailedChangeRelaunchAndRemoval() throws {
        let app = XCUIApplication()
        app.launchEnvironment = ["TW_TEST_RUN": UUID().uuidString, "TW_TEST_SKIP_SETUP": "1",
                                 "TW_TEST_FAIL_PHOTO_REPLACEMENT": "1"]
        app.launch()
        try addPortrait(in: app)
        let row = profileRow(app)
        row.tap()
        dismissPicker(app)
        XCTAssertEqual(row.value as? String, "Photo set")
        row.tap()
        try select(replacement, in: app)
        let retry = app.buttons["settings.profilePhoto.retry"]
        XCTAssertTrue(retry.waitForExistence(timeout: 8))
        XCTAssertEqual(row.value as? String, "Photo set")
        capture("Settings - failed replacement", app)
        retry.tap()
        XCTAssertTrue(retry.waitForNonExistence(timeout: 8))
        waitForValue("Photo set", on: row)
        app.terminate()
        app.launch()
        app.openFamilySettings()
        reveal(row, in: app)
        XCTAssertEqual(row.value as? String, "Photo set")
        app.buttons["settings.profilePhoto.options"].tap()
        app.buttons["Remove photo"].tap()
        waitForValue("Initial", on: row)
        app.terminate()
        app.launch()
        app.openFamilySettings()
        reveal(row, in: app)
        XCTAssertEqual(row.value as? String, "Initial")
    }

    func testFridayDayPickupUsesItsOwnChildrenAndTime() throws {
        let app = familyApp()
        setAppearance("Dark", app: app)
        app.launchCalendar()
        let day = app.buttons["calendar-day-2026-11-26"]
        reveal(day, in: app)
        day.tap()
        let pickup = try verifyPickup(in: app, collector: "Patrick", source: "Alexis", children: "all 4 children")
        capture("Friday handoff - Alexis account", app)
        try checkHandoffSpeech(pickup)
    }

    private func normalized(_ text: String) -> String {
        text.replacingOccurrences(of: "\u{202f}", with: " ").replacingOccurrences(of: "\u{00a0}", with: " ")
    }

    /// The card exposes a single VoiceOver element, so verify its visible text on the rendered row as well.
    private func verifyPickup(in app: XCUIApplication, collector: String, source: String,
                              children: String, time: String = "9:00 AM") throws -> XCUIElement {
        let matches = app.descendants(matching: .any).matching(identifier: "stay-pickup-2026-11-27")
        let row = try XCTUnwrap(matches.allElementsBoundByIndex.first { normalized($0.label).contains(time) })
        let heading = app.dayStayHeadings.firstMatch
        XCTAssertTrue(heading.label.hasPrefix("With " + source + ","))
        XCTAssertTrue(app.descendants(matching: .any)["calendar-stay-next"].firstMatch.label.hasPrefix("With " + collector + " next,"))
        let spoken = normalized(row.label)
        XCTAssertTrue(spoken.contains("Friday, November 27, 2026, " + time + " pickup, " + collector + " picks up"), spoken)
        if matches.count > 1 {
            XCTAssertTrue(spoken.contains("For " + children), spoken)
        } else {
            let audience = children == "all 4 children" ? self.children : children
            XCTAssertEqual(heading.value as? String, "For " + audience)
        }
        revealDayRow(row, in: app)
        let image = try XCTUnwrap(row.screenshot().image.cgImage)
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        try VNImageRequestHandler(cgImage: image).perform([request])
        let visible = normalized((request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: " "))
        for word in [time, "pickup", collector + " picks up"] { XCTAssertTrue(visible.contains(word), visible) }
        return row
    }

    private func checkHandoffSpeech(_ pickup: XCUIElement) throws {
        if #available(iOS 27, *) {
            let voiceOver = XCUIDevice.shared.voiceOverService
            let wasEnabled = voiceOver.isEnabled
            defer { if !wasEnabled { try? voiceOver.disable() } }
            if !wasEnabled { try voiceOver.enable() }
            // Touch exploration selects the row before testing its spoken order.
            pickup.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            var spoken = (try? voiceOver.currentSpeech().utterance) ?? ""
            let sentence = normalized(pickup.label)
            for _ in 0..<75 where !normalized(spoken).localizedCaseInsensitiveContains(sentence) {
                spoken = try voiceOver.moveForward().utterance
            }
            XCTAssertEqual(normalized(spoken).lowercased().components(separatedBy: sentence.lowercased()).count, 2, spoken)
            let next = try voiceOver.moveForward().utterance
            XCTAssertFalse(normalized(next).localizedCaseInsensitiveContains(sentence), next)
        }
    }

    func testIncomingParentOpensTheFourChildStayAndFiltersToEverett() throws {
        let app = familyApp()
        app.launchEnvironment["TW_TEST_SWAP_RECIPIENT"] = "0"
        setAppearance("Dark", app: app)
        app.launchCalendar()
        let day = app.buttons["calendar-day-2026-11-26"]
        reveal(day, in: app)
        day.tap()
        let summary = try verifyPickup(in: app, collector: "Patrick", source: "Alexis", children: "all 4 children")
        capture("Friday handoff - Patrick account", app)
        try checkHandoffSpeech(summary)
        app.buttons["calendar-day-close"].tap()
        let friday = app.buttons["calendar-day-2026-11-27"]
        reveal(friday, in: app)
        friday.tap()
        let receipt = app.descendants(matching: .any)["calendar-stay-child"].firstMatch
        XCTAssertTrue(receipt.label.hasPrefix("With Patrick,"))
        XCTAssertEqual(receipt.value as? String, "For " + children)
        let all = app.dayAdjustment(for: children)
        revealDayRow(all, in: app)
        all.tap()
        XCTAssertEqual(app.buttons["swap-children"].value as? String, "All children")
        app.buttons["swap-back"].tap()
        app.buttons["calendar-day-close"].tap()
        app.buttons["calendar-child-picker"].tap()
        app.buttons["Everett"].tap()
        reveal(day, in: app)
        day.tap()
        _ = try verifyPickup(in: app, collector: "Patrick", source: "Alexis", children: "Everett")
        let filtered = app.dayAdjustment(for: "Everett")
        revealDayRow(filtered, in: app)
        filtered.tap()
        XCTAssertEqual(app.buttons["swap-children"].value as? String, "Everett")
    }

    func testFridayPickupReversesRecordedAdults() throws {
        let app = familyApp()
        app.launchEnvironment["TW_TEST_SIBLING_STAY"] = "four-children"
        setAppearance("Dark", app: app)
        app.launchCalendar()
        let day = app.buttons["calendar-day-2026-11-26"]
        reveal(day, in: app)
        day.tap()
        let row = try verifyPickup(in: app, collector: "Alexis", source: "Patrick", children: "all 4 children")
        capture("Friday handoff - reversed", app)
        try checkHandoffSpeech(row)
        app.buttons["calendar-day-close"].tap()
        let friday = app.buttons["calendar-day-2026-11-27"]
        reveal(friday, in: app)
        friday.tap()
        let receipt = app.descendants(matching: .any)["calendar-stay-child"].firstMatch
        XCTAssertTrue(receipt.label.hasPrefix("With Alexis,"))
        XCTAssertEqual(receipt.value as? String, "For " + children)
    }

    func testFridayPickupsRetainTheirChildGroupsBesideOneSharedStay() throws {
        let app = familyApp()
        app.launchEnvironment["TW_TEST_LATER_HANDOFF"] = "1"
        setAppearance("Dark", app: app)
        app.launchCalendar()
        let day = app.buttons["calendar-day-2026-11-26"]
        reveal(day, in: app)
        day.tap()
        let early = try verifyPickup(in: app, collector: "Patrick", source: "Alexis", children: "Everett, Elijah, and Jordon")
        _ = try verifyPickup(in: app, collector: "Patrick", source: "Alexis", children: "Julio", time: "10:00 AM")
        capture("Friday handoff - partial pickups", app)
        try checkHandoffSpeech(early)
        app.buttons["calendar-day-close"].tap()
        let friday = app.buttons["calendar-day-2026-11-27"]
        reveal(friday, in: app)
        friday.tap()
        XCTAssertEqual(app.dayStayHeadings.count, 1)
        let heading = app.dayStayHeadings.firstMatch
        XCTAssertTrue(heading.label.hasPrefix("With Patrick,"))
        XCTAssertEqual(heading.value as? String, "For " + children)
        let action = app.dayAdjustment(for: children)
        revealDayRow(action, in: app)
        action.tap()
        XCTAssertEqual(app.buttons["swap-children"].value as? String, "All children")
    }

    func testFamilyViewerOpensSharedStoriesWithoutCalendarAccess() {
        let app = familyApp()
        app.launchEnvironment["TW_TEST_FAMILY_VIEWER"] = "1"
        app.launch()
        XCTAssertTrue(app.tabBars.buttons["Stories"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.tabBars.buttons["Calendar"].exists)
        XCTAssertFalse(app.descendants(matching: .any)["calendar-pickup"].firstMatch.exists)
    }

    func testPickupListsOnlyTheChildrenWhoTransfer() {
        let app = familyApp()
        app.launchEnvironment["TW_TEST_SIBLING_STAY"] = "december-ranges"
        app.launchEnvironment["TW_TEST_INDEPENDENT_PICKUP"] = "1"
        setAppearance("Dark", app: app)
        app.launchCalendar()
        app.buttons["Next month"].tap()
        app.buttons["calendar-day-2026-12-01"].tap()
        let rows = app.dayStayHeadings
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'calendar-day-adjust-'")).count, 1)
        let transfers = app.weekHandoffLabelsRestoringDay(on: "2026-12-01")
        XCTAssertTrue(transfers.contains { label in
            ["Patrick picks up", "10:00 AM", "Julan", "South Library"].allSatisfy { normalized(label).contains($0) }
        })
        capture("Separate stays - Julan pickup recorded in Week", app)
        for child in ["Everett", "Julan"] {
            app.chooseStayChild(child)
            XCTAssertTrue(app.segmentedControls["calendar-stay-child-picker"].buttons[child].isSelected)
            let action = app.dayAdjustment(for: child)
            revealDayRow(action, in: app)
            action.tap()
            XCTAssertEqual(app.buttons["swap-children"].value as? String, child)
            app.buttons["swap-back"].tap()
            XCTAssertTrue(app.staticTexts["calendar-day-title"].label.contains("December 1"))
        }
    }

    func testFridayPickupIsReadableInTheDayScrollAtLargestText() {
        let app = familyApp()
        setAppearance("Dark", app: app)
        app.launchArguments += ["-UIPreferredContentSizeCategoryName", UIContentSizeCategory.accessibilityExtraExtraExtraLarge.rawValue]
        app.launchCalendar()
        let day = app.buttons["calendar-day-2026-11-26"]
        reveal(day, in: app)
        day.tap()
        let scroll = app.scrollViews["calendar-day-content"]
        let pickup = app.descendants(matching: .any)["stay-pickup-2026-11-27"].firstMatch
        XCTAssertTrue(pickup.waitForExistence(timeout: 5))
        // On an SE this card can be taller than the viewport. Walk its two edges
        // into view separately, just as a parent would read the wrapped names.
        func showEdge(bottom: Bool) {
            for _ in 0..<15 {
                let viewport = scroll.frame
                let target = bottom ? viewport.maxY - 6 : viewport.minY + 6
                let delta = (bottom ? pickup.frame.maxY : pickup.frame.minY) - target
                if abs(delta) < 12 { break }
                let distance = min(viewport.height * 0.65, max(30, abs(delta))) * (delta > 0 ? 1.0 : -1.0)
                let start = scroll.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
                    .withOffset(CGVector(dx: 0, dy: distance / 2))
                let end = start.withOffset(CGVector(dx: 0, dy: -distance))
                start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.2)
            }
        }
        showEdge(bottom: false)
        XCTAssertGreaterThanOrEqual(pickup.frame.minY + 12, scroll.frame.minY)
        capture("Friday handoff - maximum text heading", app)
        showEdge(bottom: true)
        XCTAssertLessThanOrEqual(pickup.frame.maxY, scroll.frame.maxY + 1)
        XCTAssertEqual(normalized(pickup.label), "Friday, November 27, 2026, 9:00 AM pickup, Patrick picks up")
        capture("Friday handoff - maximum text adults", app)
    }

    func testDayRestoresCompactAndExpandedHeightAfterEditingHoliday() throws {
        let app = familyApp()
        setAppearance("Dark", app: app)
        app.launchCalendar()
        let date = app.buttons["calendar-day-2026-11-27"]
        reveal(date, in: app)
        // With four children the stay and handoff rows can cover the month heading.
        // The tinted Add event button stays visible above this sheet in the Calendar toolbar.
        let backdropControl = app.navigationBars.buttons["Add event"]
        XCTAssertTrue(backdropControl.isHittable)
        let backdropFrame = backdropControl.frame
        let undimmed = try maximumBrightness(in: backdropFrame, app: app)
        XCTAssertGreaterThan(undimmed, 15, "Expected visible toolbar ink within \(backdropFrame)")
        date.tap()
        let header = app.staticTexts["calendar-day-title"]
        let event = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Thanksgiving Break,'")).firstMatch
        let back = app.buttons["calendar-event-back"]
        let save = app.buttons["calendar-event-save"]
        XCTAssertTrue(event.waitForExistence(timeout: 5))
        let savedRow = app.buttons[event.identifier]
        let compact = header.frame.minY
        XCTAssertLessThan(backdropFrame.maxY, compact)
        let dimmed = try maximumBrightness(in: backdropFrame, app: app)
        XCTAssertLessThan(dimmed, undimmed - 15)
        capture("Day after", app)
        for attempt in 1...2 {
            event.tap()
            XCTAssertTrue(app.navigationBars["Edit event"].exists)
            XCTAssertFalse(app.navigationBars.buttons["Save"].exists)
            XCTAssertTrue(app.buttons["calendar-event-close"].isHittable)
            XCTAssertTrue(save.isHittable)
            XCTAssertGreaterThan(save.frame.midY, app.frame.height * 0.8)
            if attempt == 1 { capture("Editor after", app) }
            back.tap()
            verifyHeader(header, at: compact)
            XCTAssertEqual(try maximumBrightness(in: backdropFrame, app: app), dimmed, accuracy: 3,
                           "The toolbar behind the restored Day sheet changed brightness.")
            if attempt == 1 { capture("Day restored after", app) }
        }

        app.buttons["calendar-day-close"].tap()
        let picker = app.buttons["calendar-child-picker"]
        picker.tap()
        app.buttons["Everett"].tap()
        reveal(date, in: app)
        // The saved event title can change the height of its band in the grid.
        // The month heading, above that band, anchors the scroll position.
        let monthHeading = app.staticTexts["November 2026"]
        let previousMonthY = monthHeading.frame.minY
        date.tap()
        let filteredCompact = header.frame.minY
        let close = app.buttons["calendar-day-close"]
        let grabber = app.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: app.frame.midX, dy: close.frame.minY - 10))
        grabber.press(forDuration: 0.1, thenDragTo: grabber.withOffset(CGVector(dx: 0, dy: -filteredCompact * 0.75)))
        let expanded = header.frame.minY
        XCTAssertLessThanOrEqual(expanded, filteredCompact)
        capture("Day expanded", app)
        for attempt in 1...2 {
            event.tap()
            back.tap()
            verifyHeader(header, at: expanded)
            if attempt == 1 { capture("Day expanded restored", app) }
        }
        event.tap()
        let title = app.textFields["Event title"]
        title.tap()
        title.typeText(" updated")
        let expandedEdit = (title.value as? String) ?? ""
        XCTAssertTrue(expandedEdit.contains("updated"))
        verifySaveAboveKeyboard(save, field: title, app: app, screenshot: "Editor with keyboard")
        save.tap()
        verifyHeader(header, at: expanded)
        XCTAssertTrue(savedRow.label.hasPrefix(expandedEdit + ","), savedRow.label)
        XCTAssertTrue(header.label.contains("Friday, November 27"))
        close.tap()
        XCTAssertTrue(date.isSelected)
        XCTAssertEqual(picker.value as? String, "Everett")
        verifyHeader(monthHeading, at: previousMonthY)

        date.tap()
        let newCompact = header.frame.minY
        XCTAssertGreaterThan(newCompact, expanded + 100)
        savedRow.tap()
        XCTAssertEqual(title.value as? String, expandedEdit)
        title.tap()
        title.typeText(" again")
        let compactEdit = (title.value as? String) ?? ""
        XCTAssertTrue(compactEdit.contains("again"))
        save.tap()
        verifyHeader(header, at: newCompact)
        XCTAssertTrue(savedRow.label.hasPrefix(compactEdit + ","), savedRow.label)
    }

    private func verifyHeader(_ header: XCUIElement, at y: CGFloat) {
        let restored = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            header.exists && abs(header.frame.minY - y) <= 2
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [restored], timeout: 5), .completed,
                       "Expected Day header at \(y), found \(header.frame.minY)")
    }

    func testDayBackdropDismissesWithoutActivatingCalendarInLightAndDark() throws {
        continueAfterFailure = false
        for mode in ["Light", "Dark"] {
            let app = familyApp()
            setAppearance(mode, app: app)
            app.launchCalendar()
            let friday = app.buttons["calendar-day-2026-11-27"]
            reveal(friday, in: app)
            let otherDate = app.buttons["calendar-day-2026-11-03"]
            let picker = app.buttons["calendar-child-picker"]
            let add = app.buttons["Add event"]
            let monthTitle = app.staticTexts["November 2026"].frame
            let baseline = try maximumBrightness(in: monthTitle, app: app)
            let fridayFrame = friday.frame
            let header = app.staticTexts["calendar-day-title"]
            let targets = [otherDate.frame, picker.frame, add.frame]
            let event = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Thanksgiving Break,'")).firstMatch
            for (index, target) in targets.enumerated() {
                friday.tap()
                XCTAssertTrue(event.waitForExistence(timeout: 5))
                let originalY = header.frame.minY
                let presented = try maximumBrightness(in: monthTitle, app: app)
                XCTAssertLessThan(presented, baseline - 15, mode)
                XCTAssertLessThan(target.maxY, originalY - 12)
                if index == 0 {
                    capture("Day backdrop - " + mode, app)
                    event.tap()
                    XCTAssertTrue(app.navigationBars["Edit event"].waitForExistence(timeout: 5))
                    app.buttons["calendar-event-back"].tap()
                    verifyHeader(header, at: originalY)
                    XCTAssertEqual(try maximumBrightness(in: monthTitle, app: app), presented, accuracy: 3)
                    capture("Day backdrop after Back - " + mode, app)
                }
                app.coordinate(withNormalizedOffset: .zero)
                    .withOffset(CGVector(dx: target.midX, dy: target.midY)).tap()
                XCTAssertTrue(header.waitForNonExistence(timeout: 5))
                XCTAssertTrue(friday.isSelected)
                XCTAssertFalse(otherDate.isSelected)
                XCTAssertEqual(friday.frame.minY, fridayFrame.minY, accuracy: 1)
                XCTAssertEqual(picker.value as? String, "All children")
                XCTAssertFalse(app.buttons["Everett"].exists)
                XCTAssertFalse(app.textFields["Event title"].exists)
                XCTAssertEqual(try maximumBrightness(in: monthTitle, app: app), baseline, accuracy: 3)
            }
            friday.tap()
            let close = app.buttons["calendar-day-close"]
            XCTAssertTrue(close.waitForExistence(timeout: 5))
            header.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            XCTAssertTrue(header.exists)
            // The top-left cutout shows the calendar through the native sheet's rounded corner.
            app.coordinate(withNormalizedOffset: .zero)
                .withOffset(CGVector(dx: 12, dy: close.frame.minY - 15)).tap()
            XCTAssertTrue(header.waitForNonExistence(timeout: 5))
            XCTAssertTrue(friday.isSelected)
            friday.tap()
            close.tap()
            XCTAssertTrue(header.waitForNonExistence(timeout: 5))
            friday.tap()
            let grabber = app.coordinate(withNormalizedOffset: .zero)
                .withOffset(CGVector(dx: app.frame.midX, dy: app.buttons["calendar-day-close"].frame.minY - 10))
            grabber.press(forDuration: 0.1, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.99)))
            XCTAssertTrue(header.waitForNonExistence(timeout: 5))
            XCTAssertTrue(friday.isSelected)
            app.terminate()
        }
    }

    func testVoiceOverFocusAndCloseActionOnDay() throws {
        guard #available(iOS 27, *) else { throw XCTSkip("VoiceOver automation requires iOS 27.") }
        let app = familyApp()
        app.launchCalendar()
        let date = app.buttons["calendar-day-2026-11-27"]
        reveal(date, in: app)
        date.tap()
        let header = app.staticTexts["calendar-day-title"]
        XCTAssertTrue(header.waitForExistence(timeout: 5))
        let service = XCUIDevice.shared.voiceOverService
        let wasEnabled = service.isEnabled
        defer { if !wasEnabled { try? service.disable() } }
        if !wasEnabled { try service.enable() }
        header.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        let initial = try service.currentSpeech().utterance
        XCTAssertTrue(initial.contains("Friday, November 27"), initial)
        var spoken = [initial]
        for _ in 0..<9 {
            do { spoken.append(try service.moveForward().utterance) }
            catch let error as NSError where error.domain == XCUIVoiceOverServiceErrorDomain &&
                error.code == XCUIVoiceOverService.Error.noSpeech.rawValue { break }
        }
        let transcript = spoken.joined(separator: "\n")
        XCTAssertTrue(transcript.contains("Adjust schedule") && transcript.contains("Thanksgiving Break") &&
                      transcript.contains("Add event"), transcript)
        for background in ["Calendar options", "Next month", "Previous month", "Calendar, tab", "Sunday, November 1"] {
            XCTAssertFalse(transcript.localizedCaseInsensitiveContains(background), transcript)
        }
        XCTAssertFalse(app.buttons["calendar-child-picker"].isHittable)
        let close = app.buttons["calendar-day-close"]
        close.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        let closeSpeech = try service.currentSpeech().utterance
        XCTAssertTrue(closeSpeech.localizedCaseInsensitiveContains("Close"), closeSpeech)
        close.doubleTap()
        XCTAssertTrue(header.waitForNonExistence(timeout: 5))
        XCTAssertTrue(date.isSelected)
    }

    private func maximumBrightness(in frame: CGRect, app: XCUIApplication) throws -> Int {
        let screenshot = try XCTUnwrap(app.screenshot().image.cgImage)
        let scale = CGFloat(screenshot.width) / app.frame.width
        let crop = try XCTUnwrap(screenshot.cropping(to: frame.applying(.init(scaleX: scale, y: scale))))
        let image = CIImage(cgImage: crop)
        let maximum = image.applyingFilter("CIAreaMaximum", parameters: [kCIInputExtentKey: CIVector(cgRect: image.extent)])
        var pixel = [UInt8](repeating: 0, count: 4)
        CIContext().render(maximum, toBitmap: &pixel, rowBytes: 4, bounds: maximum.extent,
                           format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
        return Int(pixel[0])
    }

    private func verifySaveAboveKeyboard(_ save: XCUIElement, field: XCUIElement, app: XCUIApplication,
                                         screenshot: String) {
        let keyboard = app.keyboards.firstMatch
        let visible = NSPredicate { _, _ in
            keyboard.exists && keyboard.frame.intersection(app.frame).height > 100
        }
        if !visible.evaluate(with: keyboard) { field.tap() }
        let appeared = XCTNSPredicateExpectation(predicate: visible, object: keyboard)
        XCTAssertEqual(XCTWaiter.wait(for: [appeared], timeout: 5), .completed)
        XCTAssertTrue(save.isHittable)
        XCTAssertLessThanOrEqual(save.frame.maxY, keyboard.frame.minY + 2)
        let image = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        image.name = screenshot
        image.lifetime = .keepAlways
        add(image)
    }

    func testInlineStayAndAdjustmentPreserveDayBackdropInLightAndDark() throws {
        for mode in ["Dark", "Light"] {
            let app = familyApp()
            setAppearance(mode, app: app)
            app.launchCalendar()
            for day in ["27", "26"] {
                let date = app.buttons["calendar-day-2026-11-" + day]
                reveal(date, in: app)
                let otherDate = app.buttons["calendar-day-2026-11-03"]
                let outside = otherDate.frame
                let month = app.staticTexts["November 2026"].frame
                let undimmed = try maximumBrightness(in: month, app: app)
                date.tap()

                let adjust = app.dayAdjustment(for: children)
                let dayTitle = app.staticTexts["calendar-day-title"]
                XCTAssertTrue(adjust.waitForExistence(timeout: 5))
                revealDayRow(adjust, in: app)
                let originalY = dayTitle.frame.minY
                let dayColors = try surfaceColors(besideAndInside: adjust, app: app)
                let dimmed = try maximumBrightness(in: month, app: app)
                XCTAssertLessThan(dimmed, undimmed - 15)
                capture("November " + day + " - " + mode + " - Day", app)

                let dateCard = app.descendants(matching: .any)["calendar-stay-dates"].firstMatch
                XCTAssertTrue(dateCard.exists)
                adjust.tap()
                let childRow = app.buttons["swap-children"]
                XCTAssertTrue(childRow.waitForExistence(timeout: 5))
                XCTAssertEqual(childRow.value as? String, "All children")
                let adjustColors = try surfaceColors(besideAndInside: childRow, app: app)
                for (surface, first, second) in [("sheet", dayColors.sheet, adjustColors.sheet),
                                                 ("card", dayColors.card, adjustColors.card)] {
                    XCTAssertTrue(zip(first, second).allSatisfy { abs($0 - $1) <= 3 },
                                  "\(mode) Nov \(day) \(surface) Day \(first), Adjust \(second)")
                }
                capture("November " + day + " - " + mode + " - Adjust", app)
                app.buttons["swap-back"].tap()
                verifyHeader(dayTitle, at: originalY)
                XCTAssertEqual(try maximumBrightness(in: month, app: app), dimmed, accuracy: 3)
                app.coordinate(withNormalizedOffset: .zero)
                    .withOffset(CGVector(dx: outside.midX, dy: outside.midY)).tap()
                XCTAssertTrue(dayTitle.waitForNonExistence(timeout: 5))
                XCTAssertTrue(date.isSelected)
                XCTAssertFalse(otherDate.isSelected)
                XCTAssertEqual(try maximumBrightness(in: month, app: app), undimmed, accuracy: 3)
            }
            app.terminate()
        }
    }

    private func surfaceColors(besideAndInside card: XCUIElement, app: XCUIApplication) throws -> (sheet: [Int], card: [Int]) {
        let screenshot = try XCTUnwrap(app.screenshot().image.cgImage)
        let scale = CGFloat(screenshot.width) / app.frame.width
        let frame = card.frame
        func rgb(at x: CGFloat) throws -> [Int] {
            // The flat left gutter and left card padding avoid content, edges and corner antialiasing.
            let sample = CGRect(x: x, y: frame.midY - 1, width: 3, height: 3)
            let crop = try XCTUnwrap(screenshot.cropping(to: sample.applying(.init(scaleX: scale, y: scale))))
            let image = CIImage(cgImage: crop)
            let average = image.applyingFilter("CIAreaAverage", parameters: [kCIInputExtentKey: CIVector(cgRect: image.extent)])
            var pixel = [UInt8](repeating: 0, count: 4)
            CIContext().render(average, toBitmap: &pixel, rowBytes: 4, bounds: average.extent,
                               format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
            return pixel.prefix(3).map(Int.init)
        }
        return (try rgb(at: frame.minX - 7), try rgb(at: frame.minX + 6))
    }

    func testAvatarAndMiniCalendarAreInformationalAndAdjustmentOpensForTheStay() throws {
        let app = familyApp()
        setAppearance("Dark", app: app)
        app.launchCalendar()
        for (day, caregiver) in [("27", "Patrick"), ("26", "Alexis")] {
            let date = app.buttons["calendar-day-2026-11-" + day]
            reveal(date, in: app)
            date.tap()
            let heading = app.dayStayHeadings.firstMatch
            XCTAssertTrue(heading.waitForExistence(timeout: 5))
            XCTAssertTrue(heading.label.hasPrefix("With " + caregiver + ","), heading.label)
            XCTAssertEqual(heading.value as? String, "For " + children)
            let strip = app.descendants(matching: .any)["calendar-stay-dates"].firstMatch
            for informational in [heading, strip] {
                revealDayRow(informational, in: app)
                informational.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
                XCTAssertTrue(app.staticTexts["calendar-day-title"].exists)
                XCTAssertFalse(app.navigationBars["Stay details"].exists)
            }
            let action = app.dayAdjustment(for: children)
            XCTAssertEqual(action.label, "Adjust schedule, With " + caregiver)
            revealDayRow(action, in: app)
            action.tap()
            XCTAssertEqual(app.buttons["swap-children"].value as? String, "All children")
            app.buttons["swap-back"].tap()
            app.buttons["calendar-day-close"].tap()
        }
    }

    func testEditEventFooterWithKeyboardAtLargestText() {
        let app = familyApp()
        setAppearance("Dark", app: app)
        app.launchArguments += ["-UIPreferredContentSizeCategoryName", UIContentSizeCategory.accessibilityExtraExtraExtraLarge.rawValue]
        app.launchCalendar()
        let date = app.buttons["calendar-day-2026-11-27"]
        reveal(date, in: app)
        date.tap()
        let event = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Thanksgiving Break,'")).firstMatch
        let scroll = app.scrollViews["calendar-day-content"]
        for _ in 0..<8 where !event.isHittable || event.frame.midY > scroll.frame.maxY { scroll.swipeUp() }
        event.tap()
        let save = app.buttons["calendar-event-save"]
        XCTAssertTrue(save.waitForExistence(timeout: 5) && save.isHittable)
        capture("Editor at maximum text", app)
        let form = app.scrollViews["calendar-event-form"]
        let options = form.buttons["More options"]
        for _ in 0..<8 where !options.isHittable || options.frame.maxY > save.frame.minY { form.swipeUp() }
        XCTAssertTrue(options.isHittable)
        XCTAssertLessThanOrEqual(options.frame.maxY, save.frame.minY)
        let title = app.textFields["Event title"]
        for _ in 0..<8 where !title.isHittable { form.swipeDown() }
        title.tap()
        title.typeText(" revised")
        let editedTitle = (title.value as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        XCTAssertTrue(editedTitle.contains("revised"))
        verifySaveAboveKeyboard(save, field: title, app: app, screenshot: "Editor at maximum text with keyboard")
        save.tap()
        XCTAssertTrue(app.staticTexts["calendar-day-title"].waitForExistence(timeout: 5))
        let editedEvent = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", editedTitle + ",")).firstMatch
        for _ in 0..<4 where !editedEvent.exists { scroll.swipeUp() }
        XCTAssertTrue(editedEvent.exists, editedTitle)
    }

    private func familyApp() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment = ["TW_TEST_RUN": UUID().uuidString, "TW_TEST_SKIP_SETUP": "1",
                                 "TW_TEST_JOINED_FAMILY": "1", "TW_TEST_CALENDAR_NOVEMBER": "1",
                                 "TW_TEST_SIBLING_STAY": "avatar-stay", "TW_TEST_STAY_VIA_HANDOFF": "1", "TW_TEST_SWAP_RECIPIENT": "1",
                                 "TW_TEST_CALENDAR_NOW": "2026-11-25T18:00:00Z"]
        return app
    }

    private func setAppearance(_ mode: String, app: XCUIApplication) {
        guard let value = app.launchEnvironment["TW_TEST_RUN"], let fixture = UUID(uuidString: value) else { return }
        // Set the actual per-account preference for both parent IDs in this isolated test family.
        for suffix: UInt8 in [1, 3] {
            var bytes = fixture.uuid
            bytes.15 ^= suffix
            let id = UUID(uuid: bytes).uuidString.lowercased()
            app.launchArguments += ["-appearance." + id + ".mode", mode]
        }
    }

    private func checkStay(in app: XCUIApplication) {
        app.openWeeklyHandoff(on: "2026-11-25")
        let heading = app.descendants(matching: .any)["calendar-stay-child"].firstMatch
        XCTAssertTrue(heading.waitForExistence(timeout: 5))
        XCTAssertEqual(heading.label, "2 nights with Alexis")
        XCTAssertEqual(heading.value as? String, "For " + children)
        let calendar = app.scrollViews["calendar-stay-content"]
        for key in ["2026-11-25", "2026-11-26"] {
            XCTAssertTrue((calendar.buttons["week-date-" + key].value as? String)?.contains("Alexis") == true)
        }
        let pickup = app.descendants(matching: .any).matching(identifier: "stay-pickup-2026-11-27")
        XCTAssertEqual(pickup.count, 1)
        let announcement = pickup.firstMatch.label.replacingOccurrences(of: "\u{202f}", with: " ")
        XCTAssertEqual(announcement, "Patrick picks up on Fri, Nov 27 at 9:00 AM")
        XCTAssertTrue(app.buttons["calendar-stay-adjust"].isHittable)
    }

    private func profileRow(_ app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any)["settings.profilePhoto"].firstMatch
    }

    private func addPortrait(in app: XCUIApplication) throws {
        app.openFamilySettings()
        let row = profileRow(app)
        reveal(row, in: app)
        XCTAssertEqual(row.value as? String, "Initial")
        row.tap()
        try select(portrait, in: app)
        waitForValue("Photo set", on: row)
    }

    private func select(_ date: String, in app: XCUIApplication) throws {
        let photo = app.images.matching(NSPredicate(format: "label CONTAINS %@", date)).firstMatch
        try XCTSkipUnless(photo.waitForExistence(timeout: 8), "Import the dated QA image for " + date + " into this simulator.")
        photo.tap()
    }

    private func dismissPicker(_ app: XCUIApplication) {
        let photo = app.images.matching(NSPredicate(format: "label CONTAINS %@", portrait)).firstMatch
        XCTAssertTrue(photo.waitForExistence(timeout: 8))
        let close = app.buttons.matching(NSPredicate(format: "label BEGINSWITH[c] 'cancel' OR label BEGINSWITH[c] 'close' OR label BEGINSWITH[c] 'dismiss'")).firstMatch
        if close.exists { close.tap() }
        else {
            // Pull the system picker down by its top bar to cancel without selecting an asset.
            let bar = app.segmentedControls.firstMatch
            let start = bar.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            start.press(forDuration: 0.1, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.94)))
        }
        XCTAssertTrue(photo.waitForNonExistence(timeout: 5))
    }

    private func waitForValue(_ value: String, on element: XCUIElement) {
        let changed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", value), object: element)
        XCTAssertEqual(XCTWaiter.wait(for: [changed], timeout: 10), .completed)
    }

    private func revealDayRow(_ row: XCUIElement, in app: XCUIApplication) {
        let scroll = app.scrollViews["calendar-day-content"]
        for _ in 0..<8 {
            let viewport = scroll.frame.insetBy(dx: 0, dy: 4)
            if row.isHittable && viewport.contains(row.frame) { break }
            if row.frame.minY < viewport.minY { scroll.swipeDown(velocity: .slow) }
            else { scroll.swipeUp(velocity: .slow) }
        }
        XCTAssertTrue(row.isHittable, row.label)
    }

    private func reveal(_ element: XCUIElement, in app: XCUIApplication) {
        for _ in 0..<10 where !element.exists || !element.isHittable { app.swipeUp() }
        XCTAssertTrue(element.exists && element.isHittable)
    }

    private func capture(_ name: String, _ app: XCUIApplication) {
        let image = XCTAttachment(screenshot: app.screenshot())
        image.name = name
        image.lifetime = .keepAlways
        add(image)
    }
}
